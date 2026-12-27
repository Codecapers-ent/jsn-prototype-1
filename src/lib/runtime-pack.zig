//
// Reads a runtime package: the runtime for one processor as build.zig builds it into the
// compiler, in the form src/pack-runtime.zig writes from the relocatable object the runtime is
// compiled to. A package is the runtime cut into nodes: each function, each piece of data and
// each string the runtime holds is one node, with its bytes, its size and alignment, the nodes
// it refers to and the relocations that fix up its references once it has an address. The
// linker keeps only the nodes a program reaches from the runtime functions its code calls
// (runtime-shake.zig), so an executable holds no runtime code it can never run
// (docs/tree-shaking.md).
//
// Everything here borrows the package's bytes, which are the compiler's own, so reading a
// package copies nothing and touches only the parts the compile uses.
//
// The package is little-endian, starts with a Header and then holds each array the header counts,
// in the order Header lists them, each starting at a multiple of 8 bytes:
//
//   node_info       u32 per node: its kind, alignment and whether its references keep nothing
//   node_size       u32 per node: its size in bytes
//   node_content    u32 per node: where its bytes start in `content` (0 for a bss node)
//   node_name       u32 per node: where its name starts in `names`
//   node_edges      u32 per node and one more: where its list starts in `edges`
//   node_relocations u32 per node and one more: where its list starts in `relocations`
//   edges           u32 per edge: the nodes each node refers to
//   relocations     Relocation per relocation, in node order and by offset within each node
//   symbols         Symbol per exported symbol, sorted by name
//   names           the names, each ending in a zero byte
//   content         the nodes' bytes
//
// The nodes come in layout order: every read-only data node, then every code node, then every
// writable data node and then every bss node, so the linker places them in one pass.
//

const std = @import("std");
const builtin = @import("builtin");
const target_module = @import("target.zig");

const assert = std.debug.assert;
const Processor = target_module.Processor;

//
// The error read_runtime_pack returns when the bytes are not a package it can read.
//
pub const PackError = error{InvalidRuntimePack};

//
// The first 8 bytes of every package, with the version of the format in its last byte.
//
pub const magic = "jsnpack1".*;

//
// The node index an edge or a relocation names when it refers to an undefined weak symbol, whose
// address is zero.
//
pub const no_node: u32 = std.math.maxInt(u32);

//
// The packages are read in place on a little-endian machine, as they are written.
//
comptime {
    assert(builtin.cpu.arch.endian() == .little);
    assert(@sizeOf(Header) == 64);
    assert(@sizeOf(Relocation) == 16);
    assert(@sizeOf(Symbol) == 12);
}

//
// The header at the start of a package.
//
pub const Header = extern struct {
    //
    // The bytes of `magic`.
    //
    magic: [8]u8,

    //
    // The processor of the runtime's code, as a Processor's integer value.
    //
    processor: u32,

    //
    // How many nodes the package holds.
    //
    node_count: u32,

    //
    // How many edges all the nodes' lists hold together.
    //
    edge_count: u32,

    //
    // How many relocations all the nodes hold together.
    //
    relocation_count: u32,

    //
    // How many exported symbols the package lists.
    //
    symbol_count: u32,

    //
    // How many bytes the names take.
    //
    names_size: u32,

    //
    // How many bytes the nodes' contents take.
    //
    content_size: u64,

    //
    // The alignment, in bytes, the linker gives each segment of the runtime: a page the
    // processor's operating systems can protect on their own.
    //
    page_size: u32,

    //
    // Unused, zero, to keep the header a whole number of 8-byte words.
    //
    reserved: [5]u32,
};

//
// What a node holds, which decides the segment it goes in.
//
pub const NodeKind = enum(u2) {
    //
    // Read-only data, such as tables and strings.
    //
    rodata = 0,

    //
    // Machine code.
    //
    code = 1,

    //
    // Data the runtime writes, with its initial bytes.
    //
    data = 2,

    //
    // Data the runtime writes that starts as zeros and takes no bytes in the file.
    //
    bss = 3,
};

//
// How a relocation fixes up the bytes at its offset, with S the address of its target plus its
// addend and P the address of the bytes it changes.
//
pub const RelocationKind = enum(u32) {
    //
    // x86_64 R_X86_64_PC32 and R_X86_64_PLT32: the 32-bit S - P.
    //
    x86_64_pc32 = 0,

    //
    // R_X86_64_64 and R_AARCH64_ABS64: the 64-bit S, which also depends on where the runtime is
    // placed, so the executable lists the slot for its loader or startup code.
    //
    absolute64 = 1,

    //
    // R_AARCH64_CALL26 and R_AARCH64_JUMP26: a `bl` or `b` to S.
    //
    aarch64_branch26 = 2,

    //
    // R_AARCH64_ADR_PREL_PG_HI21: an `adrp` of the page of S.
    //
    aarch64_page21 = 3,

    //
    // R_AARCH64_ADD_ABS_LO12_NC: an `add` of the low 12 bits of S.
    //
    aarch64_add_lo12 = 4,

    //
    // R_AARCH64_LDST8_ABS_LO12_NC to R_AARCH64_LDST128_ABS_LO12_NC: a load or store at the low 12
    // bits of S, scaled by the access size, 1 << (kind - aarch64_load_store8_lo12) bytes.
    //
    aarch64_load_store8_lo12 = 5,
    aarch64_load_store16_lo12 = 6,
    aarch64_load_store32_lo12 = 7,
    aarch64_load_store64_lo12 = 8,
    aarch64_load_store128_lo12 = 9,

    //
    // R_AARCH64_PREL32: the 32-bit S - P.
    //
    aarch64_prel32 = 10,
};

//
// One relocation of a node.
//
pub const Relocation = extern struct {
    //
    // The offset in the node of the bytes it changes.
    //
    offset: u32,

    //
    // The node it refers to, or no_node for an undefined weak symbol.
    //
    target: u32,

    //
    // The offset from the start of the target node, the ELF addend included, so S is the target
    // node's address plus this.
    //
    addend: i32,

    //
    // Its RelocationKind.
    //
    kind: u32,
};

//
// One exported symbol: a runtime function or object the compiler finds by name.
//
pub const Symbol = extern struct {
    //
    // Where its name starts in the names.
    //
    name: u32,

    //
    // The node that holds it.
    //
    node: u32,

    //
    // Its offset from the start of that node.
    //
    offset: u32,
};

//
// A package read by read_runtime_pack. Every slice borrows the package's bytes.
//
pub const RuntimePack = struct {
    //
    // The whole package.
    //
    bytes: []const u8,

    //
    // The processor its code runs on.
    //
    processor: Processor,

    //
    // The alignment the linker gives each segment of the runtime.
    //
    page_size: u32,

    //
    // Each node's kind and alignment, as node_kind_of and node_alignment_of read them.
    //
    node_info: []align(1) const u32,

    //
    // Each node's size in bytes.
    //
    node_size: []align(1) const u32,

    //
    // Where each node's bytes start in `content`.
    //
    node_content: []align(1) const u32,

    //
    // Where each node's name starts in `names`.
    //
    node_name: []align(1) const u32,

    //
    // Where each node's edges start in `edges`, with one more entry for the end of the last.
    //
    node_edges: []align(1) const u32,

    //
    // Where each node's relocations start in `relocations`, with one more entry for the end of
    // the last.
    //
    node_relocations: []align(1) const u32,

    //
    // The nodes each node refers to.
    //
    edges: []align(1) const u32,

    //
    // Every node's relocations.
    //
    relocations: []align(1) const Relocation,

    //
    // The exported symbols, sorted by name.
    //
    symbols: []align(1) const Symbol,

    //
    // The names of the nodes and the symbols.
    //
    names: []const u8,

    //
    // The nodes' bytes.
    //
    content: []const u8,
};

//
// Returns the kind of node `node`.
//
pub fn node_kind_of(pack: *const RuntimePack, node: u32) NodeKind {
    return @enumFromInt(@as(u2, @truncate(pack.node_info[node])));
}

//
// Returns the alignment of node `node` in bytes.
//
pub fn node_alignment_of(pack: *const RuntimePack, node: u32) u64 {
    return @as(u64, 1) << @intCast((pack.node_info[node] >> 2) & 0x3f);
}

//
// Packs a node's kind and alignment into its node_info entry, as src/pack-runtime.zig writes it.
//
pub fn node_info_of(kind: NodeKind, alignment: u64) u32 {
    assert(std.math.isPowerOfTwo(alignment));

    return @as(u32, @intFromEnum(kind)) | (@as(u32, std.math.log2_int(u64, alignment)) << 2);
}

//
// The node_info bit of a node whose references keep nothing: a table the runtime reads at run
// time whose entries the linker sets to zero when it leaves their targets out, such as the table
// of the built-in areas startup installs. Its section's name holds `.jsn_weak.`.
//
pub const weak_references_bit: u32 = 1 << 8;

//
// Whether node `node`'s references keep nothing.
//
pub fn has_weak_references(pack: *const RuntimePack, node: u32) bool {
    return pack.node_info[node] & weak_references_bit != 0;
}

//
// Returns the bytes of node `node`, which must not be a bss node.
//
pub fn node_bytes(pack: *const RuntimePack, node: u32) []const u8 {
    assert(node_kind_of(pack, node) != .bss);

    return pack.content[pack.node_content[node]..][0..pack.node_size[node]];
}

//
// Returns the name of node `node`: the function or data it holds, as the runtime's object file
// names its section, for the compiler's listing of the runtime in a program.
//
pub fn node_name_of(pack: *const RuntimePack, node: u32) []const u8 {
    return name_at(pack, pack.node_name[node]);
}

//
// Returns the nodes node `node` refers to.
//
pub fn node_edges_of(pack: *const RuntimePack, node: u32) []align(1) const u32 {
    return pack.edges[pack.node_edges[node]..pack.node_edges[node + 1]];
}

//
// Returns the relocations of node `node`.
//
pub fn node_relocations_of(pack: *const RuntimePack, node: u32) []align(1) const Relocation {
    return pack.relocations[pack.node_relocations[node]..pack.node_relocations[node + 1]];
}

//
// Returns the name that starts at `offset` in the names.
//
pub fn name_at(pack: *const RuntimePack, offset: u32) []const u8 {
    const rest = pack.names[offset..];
    const end = std.mem.indexOfScalar(u8, rest, 0) orelse rest.len;
    return rest[0..end];
}

//
// Returns the index in pack.symbols of the exported symbol `name`, or null when the runtime
// exports no such symbol. The symbols are sorted by name, so it is a binary search.
//
pub fn find_symbol(pack: *const RuntimePack, name: []const u8) ?u32 {
    assert(name.len > 0);

    var low: usize = 0;
    var high: usize = pack.symbols.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        switch (std.mem.order(u8, name_at(pack, pack.symbols[middle].name), name)) {
            .lt => low = middle + 1,
            .gt => high = middle,
            .eq => return @intCast(middle),
        }
    }
    return null;
}

//
// Returns the offset of the array that starts `size` bytes after `offset`, rounded up to 8, as
// the writer and the reader both lay the arrays out.
//
pub fn next_array_offset(offset: u64, size: u64) u64 {
    return std.mem.alignForward(u64, offset + size, 8);
}

//
// Reads the package `bytes` into `pack`, borrowing the bytes. Returns error.InvalidRuntimePack
// when they are not a package of this version or an array runs past their end.
//
pub fn read_runtime_pack(bytes: []const u8, pack: *RuntimePack) PackError!void {
    if (bytes.len < @sizeOf(Header)) {
        return error.InvalidRuntimePack;
    }
    const header = std.mem.bytesToValue(Header, bytes[0..@sizeOf(Header)]);
    if (!std.mem.eql(u8, &header.magic, &magic)) {
        return error.InvalidRuntimePack;
    }
    const processor: Processor = switch (header.processor) {
        @intFromEnum(Processor.x86_64) => .x86_64,
        @intFromEnum(Processor.aarch64) => .aarch64,
        else => return error.InvalidRuntimePack,
    };
    if (header.page_size == 0 or !std.math.isPowerOfTwo(header.page_size)) {
        return error.InvalidRuntimePack;
    }
    var cursor: ArrayCursor = .{ .bytes = bytes, .offset = @sizeOf(Header) };
    const node_count = header.node_count;
    pack.* = .{
        .bytes = bytes,
        .processor = processor,
        .page_size = header.page_size,
        .node_info = try cursor.take(u32, node_count),
        .node_size = try cursor.take(u32, node_count),
        .node_content = try cursor.take(u32, node_count),
        .node_name = try cursor.take(u32, node_count),
        .node_edges = try cursor.take(u32, @as(u64, node_count) + 1),
        .node_relocations = try cursor.take(u32, @as(u64, node_count) + 1),
        .edges = try cursor.take(u32, header.edge_count),
        .relocations = try cursor.take(Relocation, header.relocation_count),
        .symbols = try cursor.take(Symbol, header.symbol_count),
        .names = try cursor.take_bytes(header.names_size),
        .content = try cursor.take_bytes(header.content_size),
    };
    if (pack.node_edges[node_count] != header.edge_count) {
        return error.InvalidRuntimePack;
    }
    if (pack.node_relocations[node_count] != header.relocation_count) {
        return error.InvalidRuntimePack;
    }
}

//
// Walks the arrays of a package in order, for read_runtime_pack.
//
pub const ArrayCursor = struct {
    //
    // The package.
    //
    bytes: []const u8,

    //
    // Where the next array starts.
    //
    offset: u64,

    //
    // Returns the next array, of `count` values of T, and moves past it.
    //
    pub fn take(cursor: *ArrayCursor, comptime T: type, count: u64) PackError![]align(1) const T {
        const bytes = try cursor.take_bytes(count * @sizeOf(T));
        return std.mem.bytesAsSlice(T, bytes);
    }

    //
    // Returns the next `size` bytes and moves past them.
    //
    pub fn take_bytes(cursor: *ArrayCursor, size: u64) PackError![]const u8 {
        if (cursor.offset > cursor.bytes.len or cursor.bytes.len - cursor.offset < size) {
            return error.InvalidRuntimePack;
        }
        const taken = cursor.bytes[@intCast(cursor.offset)..][0..@intCast(size)];
        cursor.offset = next_array_offset(cursor.offset, size);
        return taken;
    }
};

test {
    _ = @import("runtime-pack.test.zig");
}
