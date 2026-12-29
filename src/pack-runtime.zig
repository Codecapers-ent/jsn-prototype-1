//
// The pack-runtime command, which build.zig runs once per processor while it builds the compiler:
// it reads the relocatable ELF object the runtime is compiled to, every function and every piece
// of data in a section of its own, and writes the runtime package the compiler carries
// (src/lib/runtime-pack.zig), so the linker can keep only the parts of the runtime a program
// reaches (docs/tree-shaking.md). It runs only in the build: none of it goes into the compiler or
// an executable.
//
// Each allocated section becomes a node, but a section of strings, which the object merges into
// a few sections, becomes one node per string. Each relocation becomes a Relocation of the node
// that holds its bytes, aimed at the node that holds its target, and each node lists the nodes
// its relocations aim at. A relocation of a kind the linker cannot apply, an undefined symbol and
// thread-local data are errors, so a runtime the linker could not place fails the build.
//

const std = @import("std");
const runtime_pack = @import("lib/runtime-pack.zig");
const target_module = @import("lib/target.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeKind = runtime_pack.NodeKind;
const Processor = target_module.Processor;
const RelocationKind = runtime_pack.RelocationKind;

//
// Packs the object the first argument names into the package the second names, then exits, with
// 1 and a message on standard error when the object cannot be packed.
//
pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [1024]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writer(init.io, &stderr_buffer);
    const stderr = &stderr_writer.interface;
    if (arguments.len != 3) {
        try stderr.writeAll(usage_text);
        try stderr.flush();
        std.process.exit(2);
    }
    const gpa = init.arena.allocator();
    const cwd = std.Io.Dir.cwd();
    const object = try cwd.readFileAlloc(init.io, arguments[1], gpa, .unlimited);
    var problem: Problem = .{};
    const pack = pack_object(gpa, object, &problem) catch |err| switch (err) {
        error.InvalidObject => {
            try stderr.print("pack-runtime: {s}: {s}{s}\n", .{ arguments[1], problem.message, problem.name });
            try stderr.flush();
            std.process.exit(1);
        },
        else => |other| return other,
    };
    try cwd.writeFile(init.io, .{ .sub_path = arguments[2], .data = pack });
}

//
// The text main prints when the arguments are wrong.
//
pub const usage_text =
    \\Usage: pack-runtime <object> <package>
    \\Writes the runtime package of the relocatable runtime object <object> to <package>.
    \\
;

//
// The error pack_object returns for an object it cannot pack, with the reason in a Problem.
//
pub const PackObjectError = error{InvalidObject} || Allocator.Error;

//
// Why pack_object refused an object: a message and, where there is one, the name of the symbol or
// section it is about, which borrows the object.
//
pub const Problem = struct {
    //
    // What is wrong.
    //
    message: []const u8 = "",

    //
    // The symbol or section it is about, or empty.
    //
    name: []const u8 = "",
};

//
// The ELF file header, with plain integer fields, as the object holds it.
//
pub const FileHeader = extern struct {
    ident: [16]u8,
    type: u16,
    machine: u16,
    version: u32,
    entry: u64,
    phoff: u64,
    shoff: u64,
    flags: u32,
    ehsize: u16,
    phentsize: u16,
    phnum: u16,
    shentsize: u16,
    shnum: u16,
    shstrndx: u16,
};

//
// An ELF section header, with plain integer fields.
//
pub const SectionHeader = extern struct {
    name: u32,
    type: u32,
    flags: u64,
    addr: u64,
    offset: u64,
    size: u64,
    link: u32,
    info: u32,
    addralign: u64,
    entsize: u64,
};

//
// An ELF symbol, with plain integer fields.
//
pub const RawSymbol = extern struct {
    name: u32,
    info: u8,
    other: u8,
    shndx: u16,
    value: u64,
    size: u64,
};

//
// An ELF symbol as pack_object uses it: a RawSymbol with its section index widened, since an
// object of more than 65,279 sections, as a debug build of the runtime is, gives the index of a
// symbol's section in the SHT_SYMTAB_SHNDX table when its own field holds SHN_XINDEX.
//
pub const Symbol = struct {
    //
    // The offset of its name in the symbol names.
    //
    name: u32,

    //
    // Its binding, in the high four bits, and its type, in the low four.
    //
    info: u8,

    //
    // Its visibility, in the low two bits.
    //
    other: u8,

    //
    // The index of its section, SHN_UNDEF, or reserved_section for a reserved index such as
    // SHN_ABS, which places it in no section.
    //
    section: u32,

    //
    // Its offset in its section.
    //
    value: u64,
};

//
// An ELF relocation with an addend, with plain integer fields.
//
pub const RawRela = extern struct {
    offset: u64,
    info: u64,
    addend: i64,
};

//
// The ELF numbers pack_object reads.
//
pub const ET_REL: u16 = 1;
pub const EM_X86_64: u16 = 62;
pub const EM_AARCH64: u16 = 183;
pub const SHT_PROGBITS: u32 = 1;
pub const SHT_SYMTAB: u32 = 2;
pub const SHT_RELA: u32 = 4;
pub const SHT_NOBITS: u32 = 8;
pub const SHT_REL: u32 = 9;
pub const SHT_SYMTAB_SHNDX: u32 = 18;
pub const SHF_WRITE: u64 = 0x1;
pub const SHF_ALLOC: u64 = 0x2;
pub const SHF_EXECINSTR: u64 = 0x4;
pub const SHF_MERGE: u64 = 0x10;
pub const SHF_STRINGS: u64 = 0x20;
pub const SHF_TLS: u64 = 0x400;
pub const STB_GLOBAL: u8 = 1;
pub const STB_WEAK: u8 = 2;
pub const STT_SECTION: u8 = 3;
pub const STV_DEFAULT: u8 = 0;
pub const SHN_UNDEF: u16 = 0;
pub const SHN_LORESERVE: u16 = 0xff00;
pub const SHN_XINDEX: u16 = 0xffff;

//
// The section of a Symbol whose own index is reserved, such as SHN_ABS, kept apart from every real
// section index, which an object of many sections can make as large as a reserved one.
//
pub const reserved_section: u32 = std.math.maxInt(u32);
pub const R_X86_64_NONE: u32 = 0;
pub const R_X86_64_64: u32 = 1;
pub const R_X86_64_PC32: u32 = 2;
pub const R_X86_64_PLT32: u32 = 4;
pub const R_X86_64_GOTPCREL: u32 = 9;
pub const R_X86_64_GOTPCRELX: u32 = 41;
pub const R_X86_64_REX_GOTPCRELX: u32 = 42;
pub const R_AARCH64_NONE: u32 = 0;
pub const R_AARCH64_NONE_WITHDRAWN: u32 = 256;
pub const R_AARCH64_ABS64: u32 = 257;
pub const R_AARCH64_PREL32: u32 = 261;
pub const R_AARCH64_ADR_PREL_PG_HI21: u32 = 275;
pub const R_AARCH64_ADD_ABS_LO12_NC: u32 = 277;
pub const R_AARCH64_LDST8_ABS_LO12_NC: u32 = 278;
pub const R_AARCH64_JUMP26: u32 = 282;
pub const R_AARCH64_CALL26: u32 = 283;
pub const R_AARCH64_LDST16_ABS_LO12_NC: u32 = 284;
pub const R_AARCH64_LDST32_ABS_LO12_NC: u32 = 285;
pub const R_AARCH64_LDST64_ABS_LO12_NC: u32 = 286;
pub const R_AARCH64_LDST128_ABS_LO12_NC: u32 = 299;
pub const R_AARCH64_ADR_GOT_PAGE: u32 = 311;
pub const R_AARCH64_LD64_GOT_LO12_NC: u32 = 312;

//
// The alignment the linker gives each segment of an x86_64 runtime: 4 KiB pages.
//
pub const x86_64_page_size: u32 = 0x1000;

//
// The alignment the linker gives each segment of an aarch64 runtime: 64 KiB, the largest page an
// aarch64 Linux kernel may use, which macOS's 16 KiB pages also fit.
//
pub const aarch64_page_size: u32 = 0x10000;

//
// One allocated section of the object, as pack_object reads it.
//
pub const Section = struct {
    //
    // Its section header.
    //
    header: SectionHeader,

    //
    // Its name.
    //
    name: []const u8,

    //
    // The node of its kind it becomes, or of its first string.
    //
    first_node: u32,

    //
    // For a section of strings, the offset of each string in it, in order; empty otherwise.
    //
    piece_starts: []u32,

    //
    // What it holds.
    //
    kind: NodeKind,
};

//
// Packs the relocatable ELF object `object` into a runtime package, allocated with `gpa`.
// Returns error.InvalidObject, with the reason in `problem`, when the object is not one the
// linker can place.
//
pub fn pack_object(gpa: Allocator, object: []const u8, problem: *Problem) PackObjectError![]u8 {
    const header = try read_struct(FileHeader, object, 0, problem);
    if (!std.mem.eql(u8, header.ident[0..4], "\x7fELF") or
        header.ident[4] != 2 or
        header.ident[5] != 1 or
        header.type != ET_REL)
    {
        return refuse(problem, "not a 64-bit little-endian relocatable ELF object", "");
    }
    const processor: Processor = switch (header.machine) {
        EM_X86_64 => .x86_64,
        EM_AARCH64 => .aarch64,
        else => return refuse(problem, "not an x86_64 or aarch64 object", ""),
    };
    if (header.shentsize != @sizeOf(SectionHeader)) {
        return refuse(problem, "unexpected section header size", "");
    }
    // An object of SHN_LORESERVE sections or more, as a debug build of the runtime is, keeps the
    // count of its sections in the first section header's size and the index of its section
    // name table in that header's link, with 0 and SHN_XINDEX in the file header's fields.
    var section_count: u64 = header.shnum;
    var names_index: u64 = header.shstrndx;
    if (header.shoff != 0 and (header.shnum == 0 or header.shstrndx == SHN_XINDEX)) {
        const first = try read_struct(SectionHeader, object, header.shoff, problem);
        if (header.shnum == 0) section_count = first.size;
        if (header.shstrndx == SHN_XINDEX) names_index = first.link;
    }
    if (section_count > object.len / @sizeOf(SectionHeader)) {
        return refuse(problem, "more section headers than the object holds", "");
    }
    const headers = try gpa.alloc(SectionHeader, @intCast(section_count));
    defer gpa.free(headers);
    for (headers, 0..) |*section_header, index| {
        section_header.* = try read_struct(SectionHeader, object, header.shoff + index * @sizeOf(SectionHeader), problem);
    }
    if (names_index >= headers.len) {
        return refuse(problem, "no section name table", "");
    }
    const section_names = try section_bytes(object, headers[@intCast(names_index)], problem);

    // The allocated sections, by section index, and the symbol table.
    const sections = try gpa.alloc(?Section, headers.len);
    defer {
        for (sections) |maybe| {
            if (maybe) |section| gpa.free(section.piece_starts);
        }
        gpa.free(sections);
    }
    @memset(sections, null);
    var symbol_table: ?SectionHeader = null;
    var symbol_table_index: usize = 0;
    var extended_indexes: ?SectionHeader = null;
    for (headers, sections, 0..) |section_header, *slot, index| {
        slot.* = null;
        const name = name_in(section_names, section_header.name);
        if (section_header.type == SHT_SYMTAB) {
            symbol_table = section_header;
            symbol_table_index = index;
            continue;
        }
        if (section_header.type == SHT_SYMTAB_SHNDX) {
            extended_indexes = section_header;
            continue;
        }
        if (section_header.flags & SHF_ALLOC == 0) {
            continue;
        }
        if (section_header.flags & SHF_TLS != 0) {
            return refuse(problem, "thread-local data, which the runtime cannot have: ", name);
        }
        const kind: NodeKind = if (section_header.flags & SHF_EXECINSTR != 0)
            .code
        else if (section_header.type == SHT_NOBITS)
            .bss
        else if (section_header.flags & SHF_WRITE != 0)
            .data
        else
            .rodata;
        if (section_header.type != SHT_PROGBITS and section_header.type != SHT_NOBITS) {
            return refuse(problem, "an allocated section of a type the linker cannot place: ", name);
        }
        var piece_starts: []u32 = &.{};
        if (section_header.flags & SHF_STRINGS != 0 and section_header.flags & SHF_MERGE != 0) {
            piece_starts = try string_starts(gpa, try section_bytes(object, section_header, problem), section_header.entsize, problem, name);
        }
        slot.* = .{
            .header = section_header,
            .name = name,
            .first_node = 0,
            .piece_starts = piece_starts,
            .kind = kind,
        };
    }
    const symbols_header = symbol_table orelse return refuse(problem, "no symbol table", "");
    if (symbols_header.entsize != @sizeOf(RawSymbol) or symbols_header.link >= headers.len) {
        return refuse(problem, "an unexpected symbol table", "");
    }
    const symbol_bytes = try section_bytes(object, symbols_header, problem);
    const raw_symbols = std.mem.bytesAsSlice(RawSymbol, symbol_bytes);
    const symbol_names = try section_bytes(object, headers[symbols_header.link], problem);
    var section_indexes: []align(1) const u32 = &.{};
    if (extended_indexes) |indexes_header| {
        if (indexes_header.link != symbol_table_index) {
            return refuse(problem, "an extended section index table of another symbol table", "");
        }
        section_indexes = std.mem.bytesAsSlice(u32, try section_bytes(object, indexes_header, problem));
    }
    const symbols = try gpa.alloc(Symbol, raw_symbols.len);
    defer gpa.free(symbols);
    for (raw_symbols, symbols, 0..) |raw, *symbol, index| {
        var section: u32 = raw.shndx;
        if (raw.shndx >= SHN_LORESERVE and raw.shndx != SHN_XINDEX) {
            section = reserved_section;
        } else if (raw.shndx == SHN_XINDEX) {
            if (index >= section_indexes.len) {
                return refuse(problem, "a symbol whose section index is in no extended index table: ", name_in(symbol_names, raw.name));
            }
            section = section_indexes[index];
        }
        symbol.* = .{ .name = raw.name, .info = raw.info, .other = raw.other, .section = section, .value = raw.value };
    }

    // The relocation section of each allocated section.
    const rela_of = try gpa.alloc(?SectionHeader, headers.len);
    defer gpa.free(rela_of);
    @memset(rela_of, null);
    for (headers) |section_header| {
        if (section_header.type == SHT_REL) {
            return refuse(problem, "a relocation section without addends", name_in(section_names, section_header.name));
        }
        if (section_header.type != SHT_RELA) continue;
        if (section_header.info >= headers.len) continue;
        const target = sections[section_header.info] orelse continue;
        if (target.piece_starts.len > 0) {
            return refuse(problem, "relocations in a section of strings: ", target.name);
        }
        if (section_header.entsize != @sizeOf(RawRela)) {
            return refuse(problem, "an unexpected relocation entry size", "");
        }
        rela_of[section_header.info] = section_header;
    }

    // The symbols the code reaches through a global offset table, each of which gets an 8-byte
    // node of its own that holds its address, placed after the writable data.
    var got_symbols: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    defer got_symbols.deinit(gpa);
    for (rela_of) |maybe| {
        const rela_header = maybe orelse continue;
        const entries = std.mem.bytesAsSlice(RawRela, try section_bytes(object, rela_header, problem));
        for (entries) |entry| {
            if (is_got_relocation(processor, @truncate(entry.info))) {
                try got_symbols.put(gpa, @intCast(entry.info >> 32), {});
            }
        }
    }

    // Number the nodes in layout order: read-only data, code, writable data, bss.
    var node_count: u32 = 0;
    var first_got_node: u32 = 0;
    for ([_]NodeKind{ .rodata, .code, .data, .bss }) |kind| {
        for (sections) |*maybe| {
            const section = &(maybe.* orelse continue);
            if (section.kind != kind) continue;
            section.first_node = node_count;
            node_count += if (section.piece_starts.len > 0) @intCast(section.piece_starts.len) else 1;
        }
        if (kind == .data) {
            first_got_node = node_count;
            node_count += @intCast(got_symbols.count());
        }
    }

    var writer: PackWriter = try .init(gpa, node_count);
    defer writer.deinit(gpa);

    // The nodes' sizes, alignments, names and bytes.
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(gpa);
    var content: std.ArrayList(u8) = .empty;
    defer content.deinit(gpa);
    for ([_]NodeKind{ .rodata, .code, .data, .bss }) |kind| {
        for (sections) |maybe| {
            const section = maybe orelse continue;
            if (section.kind != kind) continue;
            const alignment = @max(section.header.addralign, 1);
            if (!std.math.isPowerOfTwo(alignment)) {
                return refuse(problem, "a section alignment that is not a power of two: ", section.name);
            }
            if (section.piece_starts.len == 0) {
                const node = section.first_node;
                writer.node_info[node] = runtime_pack.node_info_of(kind, alignment);
                if (is_weak_section(section.name)) writer.node_info[node] |= runtime_pack.weak_references_bit;
                writer.node_size[node] = try fit_u32(section.header.size, problem, section.name);
                writer.node_name[node] = try fit_u32(names.items.len, problem, section.name);
                try names.appendSlice(gpa, section.name);
                try names.append(gpa, 0);
                if (kind != .bss) {
                    try pad_content(gpa, &content, alignment);
                    writer.node_content[node] = try fit_u32(content.items.len, problem, section.name);
                    try content.appendSlice(gpa, try section_bytes(object, section.header, problem));
                } else {
                    writer.node_content[node] = 0;
                }
            } else {
                const bytes = try section_bytes(object, section.header, problem);
                for (section.piece_starts, 0..) |start, index| {
                    const end = if (index + 1 < section.piece_starts.len) section.piece_starts[index + 1] else bytes.len;
                    const node: u32 = section.first_node + @as(u32, @intCast(index));
                    writer.node_info[node] = runtime_pack.node_info_of(kind, alignment);
                    writer.node_size[node] = @intCast(end - start);
                    writer.node_name[node] = try fit_u32(names.items.len, problem, section.name);
                    try names.appendSlice(gpa, section.name);
                    try names.print(gpa, "#{d}", .{start});
                    try names.append(gpa, 0);
                    try pad_content(gpa, &content, alignment);
                    writer.node_content[node] = try fit_u32(content.items.len, problem, section.name);
                    try content.appendSlice(gpa, bytes[start..end]);
                }
            }
        }
        if (kind == .data) {
            for (got_symbols.keys(), 0..) |symbol_index, index| {
                const node = first_got_node + @as(u32, @intCast(index));
                writer.node_info[node] = runtime_pack.node_info_of(.data, 8);
                writer.node_size[node] = 8;
                writer.node_name[node] = try fit_u32(names.items.len, problem, "");
                try names.appendSlice(gpa, "got:");
                if (symbol_index < symbols.len) try names.appendSlice(gpa, name_in(symbol_names, symbols[symbol_index].name));
                try names.append(gpa, 0);
                try pad_content(gpa, &content, 8);
                writer.node_content[node] = try fit_u32(content.items.len, problem, "");
                try content.appendNTimes(gpa, 0, 8);
            }
        }
    }

    // Each node's relocations and edges, in node order.
    var relocations: std.ArrayList(runtime_pack.Relocation) = .empty;
    defer relocations.deinit(gpa);
    var edges: std.ArrayList(u32) = .empty;
    defer edges.deinit(gpa);
    var node_edges: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    defer node_edges.deinit(gpa);
    for ([_]NodeKind{ .rodata, .code, .data, .bss }) |kind| {
        for (sections, 0..) |maybe, section_index| {
            const section = maybe orelse continue;
            if (section.kind != kind) continue;
            if (section.piece_starts.len > 0) {
                for (0..section.piece_starts.len) |index| {
                    const piece = section.first_node + @as(u32, @intCast(index));
                    writer.node_relocations[piece] = @intCast(relocations.items.len);
                    writer.node_edges[piece] = @intCast(edges.items.len);
                }
                continue;
            }
            const node = section.first_node;
            writer.node_relocations[node] = @intCast(relocations.items.len);
            writer.node_edges[node] = @intCast(edges.items.len);
            const rela_header = rela_of[section_index] orelse continue;
            const first = relocations.items.len;
            node_edges.clearRetainingCapacity();
            const entries = std.mem.bytesAsSlice(RawRela, try section_bytes(object, rela_header, problem));
            for (entries) |entry| {
                const relocation_type: u32 = @truncate(entry.info);
                const symbol_index: u32 = @intCast(entry.info >> 32);
                if (got_relocation_kind_of(processor, relocation_type)) |got_kind| {
                    const got_node = first_got_node + @as(u32, @intCast(got_symbols.getIndex(symbol_index).?));
                    if (entry.offset > section.header.size) {
                        return refuse(problem, "a relocation past the end of its section, in ", section.name);
                    }
                    try relocations.append(gpa, .{
                        .offset = @intCast(entry.offset),
                        .target = got_node,
                        .addend = try fit_i32(entry.addend, problem, section.name),
                        .kind = @intFromEnum(got_kind),
                    });
                    try node_edges.put(gpa, got_node, {});
                    continue;
                }
                const relocation_kind = relocation_kind_of(processor, relocation_type) orelse {
                    if (!is_none_relocation(processor, relocation_type)) {
                        return refuse(problem, "a relocation kind the linker cannot apply, in ", section.name);
                    }
                    // An empty relocation changes no bytes but keeps what it names: the runtime
                    // leaves one to the built-in area an intrinsic comes from
                    // (runtime_state.keep_area).
                    if (symbol_index == 0) continue;
                    if (symbol_index >= symbols.len) {
                        return refuse(problem, "a relocation of a symbol past the symbol table, in ", section.name);
                    }
                    const kept = try resolve_target(sections, symbols[symbol_index], symbol_names, 0, processor, .absolute64, problem);
                    if (kept.node != runtime_pack.no_node and !is_weak_section(section.name)) {
                        try node_edges.put(gpa, kept.node, {});
                    }
                    continue;
                };
                if (symbol_index >= symbols.len) {
                    return refuse(problem, "a relocation of a symbol past the symbol table, in ", section.name);
                }
                const target = try resolve_target(sections, symbols[symbol_index], symbol_names, entry.addend, processor, relocation_kind, problem);
                if (entry.offset > section.header.size) {
                    return refuse(problem, "a relocation past the end of its section, in ", section.name);
                }
                try relocations.append(gpa, .{
                    .offset = @intCast(entry.offset),
                    .target = target.node,
                    .addend = target.addend,
                    .kind = @intFromEnum(relocation_kind),
                });
                if (target.node != runtime_pack.no_node and !is_weak_section(section.name)) {
                    try node_edges.put(gpa, target.node, {});
                }
            }
            std.mem.sort(runtime_pack.Relocation, relocations.items[first..], {}, relocation_is_before);
            try edges.appendSlice(gpa, node_edges.keys());
        }
        if (kind == .data) {
            for (got_symbols.keys(), 0..) |symbol_index, index| {
                const node = first_got_node + @as(u32, @intCast(index));
                writer.node_relocations[node] = @intCast(relocations.items.len);
                writer.node_edges[node] = @intCast(edges.items.len);
                if (symbol_index >= symbols.len) {
                    return refuse(problem, "a relocation of a symbol past the symbol table", "");
                }
                const target = try resolve_target(sections, symbols[symbol_index], symbol_names, 0, processor, .absolute64, problem);
                // An undefined weak symbol's slot stays zero, its address.
                if (target.node == runtime_pack.no_node) continue;
                try relocations.append(gpa, .{ .offset = 0, .target = target.node, .addend = target.addend, .kind = @intFromEnum(RelocationKind.absolute64) });
                try edges.append(gpa, target.node);
            }
        }
    }
    writer.node_relocations[node_count] = @intCast(relocations.items.len);
    writer.node_edges[node_count] = @intCast(edges.items.len);

    // The exported symbols, sorted by name.
    var exported: std.ArrayList(runtime_pack.Symbol) = .empty;
    defer exported.deinit(gpa);
    for (symbols) |symbol| {
        const binding = symbol.info >> 4;
        if (binding != STB_GLOBAL and binding != STB_WEAK) continue;
        if (symbol.other & 0x3 != STV_DEFAULT) continue;
        if (symbol.section == SHN_UNDEF or symbol.section == reserved_section) continue;
        const name = name_in(symbol_names, symbol.name);
        if (name.len == 0) continue;
        const place = try resolve_target(sections, symbol, symbol_names, 0, processor, .absolute64, problem);
        try exported.append(gpa, .{
            .name = try fit_u32(names.items.len, problem, name),
            .node = place.node,
            .offset = @intCast(place.addend),
        });
        try names.appendSlice(gpa, name);
        try names.append(gpa, 0);
    }
    const SymbolOrder = struct {
        names: []const u8,
        fn before(context: @This(), a: runtime_pack.Symbol, b: runtime_pack.Symbol) bool {
            return std.mem.order(u8, name_in(context.names, a.name), name_in(context.names, b.name)) == .lt;
        }
    };
    std.mem.sort(runtime_pack.Symbol, exported.items, SymbolOrder{ .names = names.items }, SymbolOrder.before);
    if (exported.items.len > 1) for (exported.items[1..], 0..) |symbol, index| {
        const previous = exported.items[index];
        if (std.mem.eql(u8, name_in(names.items, previous.name), name_in(names.items, symbol.name))) {
            return refuse(problem, "a symbol exported twice", "");
        }
    };

    const page_size = switch (processor) {
        .x86_64 => x86_64_page_size,
        .aarch64 => aarch64_page_size,
    };
    return writer.finish(gpa, .{
        .processor = processor,
        .page_size = page_size,
        .edges = edges.items,
        .relocations = relocations.items,
        .symbols = exported.items,
        .names = names.items,
        .content = content.items,
    });
}

//
// A relocation's or symbol's target: the node it is in and its offset from the node's start, the
// ELF addend included.
//
pub const Target = struct {
    //
    // The node, or runtime_pack.no_node for an undefined weak symbol.
    //
    node: u32,

    //
    // The offset from the node's start.
    //
    addend: i32,
};

//
// Works out the node and offset that `symbol` plus `addend` lands on. For a section symbol in a
// section of strings, the string is found from the addend, as a linker that merges strings finds
// it, and an x86_64 PC-relative relocation's addend also counts the 4 bytes of its field.
//
pub fn resolve_target(
    sections: []const ?Section,
    symbol: Symbol,
    symbol_names: []const u8,
    addend: i64,
    processor: Processor,
    kind: RelocationKind,
    problem: *Problem,
) PackObjectError!Target {
    const name = name_in(symbol_names, symbol.name);
    if (symbol.section == SHN_UNDEF) {
        if (symbol.info >> 4 == STB_WEAK) {
            return .{ .node = runtime_pack.no_node, .addend = try fit_i32(addend, problem, name) };
        }
        return refuse(problem, "an undefined symbol: ", name);
    }
    if (symbol.section >= sections.len) {
        return refuse(problem, "a symbol outside the object's sections: ", name);
    }
    const section = sections[symbol.section] orelse return refuse(problem, "a reference into a section the linker does not place: ", name);
    const is_section_symbol = symbol.info & 0xf == STT_SECTION;
    const place: i64 = @as(i64, @intCast(symbol.value)) + addend;
    if (section.piece_starts.len == 0) {
        return .{ .node = section.first_node, .addend = try fit_i32(place, problem, name) };
    }
    var lookup: i64 = @intCast(symbol.value);
    if (is_section_symbol) {
        lookup += addend;
        if (processor == .x86_64 and kind == .x86_64_pc32) lookup += 4;
    }
    if (lookup < 0 or lookup >= section.header.size) {
        return refuse(problem, "a reference outside its section of strings: ", section.name);
    }
    const index = std.sort.upperBound(u32, section.piece_starts, @as(u32, @intCast(lookup)), order_u32) - 1;
    const start = section.piece_starts[index];
    return .{
        .node = section.first_node + @as(u32, @intCast(index)),
        .addend = try fit_i32(place - start, problem, name),
    };
}

//
// Orders two u32 values, for upperBound.
//
fn order_u32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

//
// Returns the RelocationKind of ELF relocation type `relocation_type` on `processor`, or null for
// one the linker does not apply.
//
pub fn relocation_kind_of(processor: Processor, relocation_type: u32) ?RelocationKind {
    switch (processor) {
        .x86_64 => return switch (relocation_type) {
            R_X86_64_PC32, R_X86_64_PLT32 => .x86_64_pc32,
            R_X86_64_64 => .absolute64,
            else => null,
        },
        .aarch64 => return switch (relocation_type) {
            R_AARCH64_CALL26, R_AARCH64_JUMP26 => .aarch64_branch26,
            R_AARCH64_ADR_PREL_PG_HI21 => .aarch64_page21,
            R_AARCH64_ADD_ABS_LO12_NC => .aarch64_add_lo12,
            R_AARCH64_LDST8_ABS_LO12_NC => .aarch64_load_store8_lo12,
            R_AARCH64_LDST16_ABS_LO12_NC => .aarch64_load_store16_lo12,
            R_AARCH64_LDST32_ABS_LO12_NC => .aarch64_load_store32_lo12,
            R_AARCH64_LDST64_ABS_LO12_NC => .aarch64_load_store64_lo12,
            R_AARCH64_LDST128_ABS_LO12_NC => .aarch64_load_store128_lo12,
            R_AARCH64_ABS64 => .absolute64,
            R_AARCH64_PREL32 => .aarch64_prel32,
            else => null,
        },
    }
}

//
// Whether the section `name` holds a table whose references keep nothing (runtime_pack's
// weak_references_bit): its name holds `.jsn_weak.`.
//
pub fn is_weak_section(name: []const u8) bool {
    return std.mem.indexOf(u8, name, ".jsn_weak.") != null;
}

//
// Whether `relocation_type` reaches its symbol through a global offset table.
//
pub fn is_got_relocation(processor: Processor, relocation_type: u32) bool {
    return got_relocation_kind_of(processor, relocation_type) != null;
}

//
// Returns the RelocationKind that aims a global offset table relocation of type
// `relocation_type` at the symbol's 8-byte slot, or null when it is not one: the instruction
// still loads the address from the slot, which pack_object makes a node of its own.
//
pub fn got_relocation_kind_of(processor: Processor, relocation_type: u32) ?RelocationKind {
    return switch (processor) {
        .x86_64 => switch (relocation_type) {
            R_X86_64_GOTPCREL, R_X86_64_GOTPCRELX, R_X86_64_REX_GOTPCRELX => .x86_64_pc32,
            else => null,
        },
        .aarch64 => switch (relocation_type) {
            R_AARCH64_ADR_GOT_PAGE => .aarch64_page21,
            R_AARCH64_LD64_GOT_LO12_NC => .aarch64_load_store64_lo12,
            else => null,
        },
    };
}

//
// Whether `relocation_type` is the processor's empty relocation, which changes no bytes: the
// packer keeps only the link to the node it names.
//
pub fn is_none_relocation(processor: Processor, relocation_type: u32) bool {
    return switch (processor) {
        .x86_64 => relocation_type == R_X86_64_NONE,
        .aarch64 => relocation_type == R_AARCH64_NONE or relocation_type == R_AARCH64_NONE_WITHDRAWN,
    };
}

//
// Orders relocations by offset, so the linker patches a node from start to end.
//
fn relocation_is_before(context: void, a: runtime_pack.Relocation, b: runtime_pack.Relocation) bool {
    _ = context;
    return a.offset < b.offset;
}

//
// Returns the offset of each string in the bytes of a section of strings of `entry_size`-byte
// characters: the first at 0 and each after the terminating zero of the one before. The caller
// owns the list.
//
pub fn string_starts(
    gpa: Allocator,
    bytes: []const u8,
    entry_size: u64,
    problem: *Problem,
    name: []const u8,
) PackObjectError![]u32 {
    const size = @max(entry_size, 1);
    if (bytes.len % size != 0) {
        return refuse(problem, "a section of strings that ends inside a character: ", name);
    }
    var starts: std.ArrayList(u32) = .empty;
    errdefer starts.deinit(gpa);
    var at: usize = 0;
    var start: usize = 0;
    while (at < bytes.len) : (at += size) {
        const is_zero = std.mem.allEqual(u8, bytes[at..][0..size], 0);
        if (is_zero) {
            try starts.append(gpa, @intCast(start));
            start = at + size;
        }
    }
    if (start < bytes.len) {
        try starts.append(gpa, @intCast(start));
    }
    if (starts.items.len == 0) {
        try starts.append(gpa, 0);
    }
    return starts.toOwnedSlice(gpa);
}

//
// Collects a package's arrays and writes it, for pack_object.
//
pub const PackWriter = struct {
    //
    // Each node's runtime_pack.node_info_of entry.
    //
    node_info: []u32,

    //
    // Each node's size.
    //
    node_size: []u32,

    //
    // Where each node's bytes start in the content.
    //
    node_content: []u32,

    //
    // Where each node's name starts in the names.
    //
    node_name: []u32,

    //
    // Where each node's edges start, with one more entry.
    //
    node_edges: []u32,

    //
    // Where each node's relocations start, with one more entry.
    //
    node_relocations: []u32,

    //
    // The arrays that are not per node, for finish.
    //
    pub const Rest = struct {
        processor: Processor,
        page_size: u32,
        edges: []const u32,
        relocations: []const runtime_pack.Relocation,
        symbols: []const runtime_pack.Symbol,
        names: []const u8,
        content: []const u8,
    };

    //
    // Makes a writer for `node_count` nodes.
    //
    pub fn init(gpa: Allocator, node_count: u32) Allocator.Error!PackWriter {
        var writer: PackWriter = undefined;
        writer.node_info = try gpa.alloc(u32, node_count);
        writer.node_size = try gpa.alloc(u32, node_count);
        writer.node_content = try gpa.alloc(u32, node_count);
        writer.node_name = try gpa.alloc(u32, node_count);
        writer.node_edges = try gpa.alloc(u32, @as(usize, node_count) + 1);
        writer.node_relocations = try gpa.alloc(u32, @as(usize, node_count) + 1);
        return writer;
    }

    //
    // Frees the writer's arrays.
    //
    pub fn deinit(writer: *PackWriter, gpa: Allocator) void {
        gpa.free(writer.node_info);
        gpa.free(writer.node_size);
        gpa.free(writer.node_content);
        gpa.free(writer.node_name);
        gpa.free(writer.node_edges);
        gpa.free(writer.node_relocations);
        writer.* = undefined;
    }

    //
    // Returns the package, allocated with `gpa`.
    //
    pub fn finish(writer: *const PackWriter, gpa: Allocator, rest: Rest) Allocator.Error![]u8 {
        const header: runtime_pack.Header = .{
            .magic = runtime_pack.magic,
            .processor = @intFromEnum(rest.processor),
            .node_count = @intCast(writer.node_info.len),
            .edge_count = @intCast(rest.edges.len),
            .relocation_count = @intCast(rest.relocations.len),
            .symbol_count = @intCast(rest.symbols.len),
            .names_size = @intCast(rest.names.len),
            .content_size = rest.content.len,
            .page_size = rest.page_size,
            .reserved = @splat(0),
        };
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try append_array(gpa, &out, std.mem.asBytes(&header));
        try append_array(gpa, &out, std.mem.sliceAsBytes(writer.node_info));
        try append_array(gpa, &out, std.mem.sliceAsBytes(writer.node_size));
        try append_array(gpa, &out, std.mem.sliceAsBytes(writer.node_content));
        try append_array(gpa, &out, std.mem.sliceAsBytes(writer.node_name));
        try append_array(gpa, &out, std.mem.sliceAsBytes(writer.node_edges));
        try append_array(gpa, &out, std.mem.sliceAsBytes(writer.node_relocations));
        try append_array(gpa, &out, std.mem.sliceAsBytes(rest.edges));
        try append_array(gpa, &out, std.mem.sliceAsBytes(rest.relocations));
        try append_array(gpa, &out, std.mem.sliceAsBytes(rest.symbols));
        try append_array(gpa, &out, rest.names);
        try append_array(gpa, &out, rest.content);
        return out.toOwnedSlice(gpa);
    }
};

//
// Pads the content with zeros to a multiple of `alignment`, so each node's bytes sit at an offset
// its alignment divides and a run of nodes the linker keeps side by side can be copied as it is.
//
fn pad_content(gpa: Allocator, content: *std.ArrayList(u8), alignment: u64) Allocator.Error!void {
    const padded = std.mem.alignForward(u64, content.items.len, alignment);
    try content.appendNTimes(gpa, 0, @intCast(padded - content.items.len));
}

//
// Appends `bytes` to `out` and pads it to a multiple of 8 bytes, as runtime_pack lays the
// arrays out.
//
fn append_array(gpa: Allocator, out: *std.ArrayList(u8), bytes: []const u8) Allocator.Error!void {
    try out.appendSlice(gpa, bytes);
    const padded = runtime_pack.next_array_offset(out.items.len, 0);
    try out.appendNTimes(gpa, 0, padded - out.items.len);
}

//
// Returns the struct of type T at `offset` in `bytes`, or refuses the object when it does not fit.
//
fn read_struct(comptime T: type, bytes: []const u8, offset: u64, problem: *Problem) PackObjectError!T {
    if (offset > bytes.len or bytes.len - offset < @sizeOf(T)) {
        return refuse(problem, "a header past the end of the object", "");
    }
    return std.mem.bytesToValue(T, bytes[@intCast(offset)..][0..@sizeOf(T)]);
}

//
// Returns the bytes of the section `header` describes, or refuses the object when they run past
// its end.
//
fn section_bytes(object: []const u8, header: SectionHeader, problem: *Problem) PackObjectError![]const u8 {
    if (header.type == SHT_NOBITS) {
        return &.{};
    }
    if (header.offset > object.len or object.len - header.offset < header.size) {
        return refuse(problem, "a section past the end of the object", "");
    }
    return object[@intCast(header.offset)..][0..@intCast(header.size)];
}

//
// Returns the zero-terminated name at `offset` in the string table `table`.
//
pub fn name_in(table: []const u8, offset: u32) []const u8 {
    if (offset >= table.len) return "";
    const rest = table[offset..];
    return rest[0 .. std.mem.indexOfScalar(u8, rest, 0) orelse rest.len];
}

//
// Returns `value` as a u32, or refuses the object when it does not fit.
//
fn fit_u32(value: u64, problem: *Problem, name: []const u8) PackObjectError!u32 {
    return std.math.cast(u32, value) orelse refuse(problem, "a size or offset past 4 GiB: ", name);
}

//
// Returns `value` as an i32, or refuses the object when it does not fit.
//
fn fit_i32(value: i64, problem: *Problem, name: []const u8) PackObjectError!i32 {
    return std.math.cast(i32, value) orelse refuse(problem, "an addend past 2 GiB: ", name);
}

//
// Sets `problem` and returns error.InvalidObject.
//
fn refuse(problem: *Problem, message: []const u8, name: []const u8) error{InvalidObject} {
    problem.* = .{ .message = message, .name = name };
    return error.InvalidObject;
}

test {
    _ = @import("pack-runtime.test.zig");
}
