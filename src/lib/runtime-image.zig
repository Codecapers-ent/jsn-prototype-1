//
// Reads a runtime image: the static position-independent ELF executable build.zig compiles from
// src/runtime for one processor and builds into the compiler, which reads it from its own file
// when it compiles a program. The linker places the image's loadable segments
// in every executable it writes, so it needs the segments, the address of each function the
// generated code calls, found by name in the image's symbol table, and the slots the image's
// R_X86_64_RELATIVE or R_AARCH64_RELATIVE relocations name, which hold absolute addresses that
// depend on where the image is placed. Everything here borrows the image's bytes, so reading an
// image copies none of it.
//

const std = @import("std");
const builtin = @import("builtin");
const runtime_pack = @import("runtime-pack.zig");
const target_module = @import("target.zig");

const assert = std.debug.assert;
const elf = std.elf;
const Allocator = std.mem.Allocator;
const Processor = target_module.Processor;

//
// The error read_runtime_image returns when the bytes are not a runtime image it can place: a
// build of src/runtime with the wrong options, or bytes that are not an ELF file at all.
//
pub const ImageError = error{InvalidRuntimeImage};

//
// The headers are read by copying the native structs out of the bytes, so the compiler must run
// on a little-endian machine, as the image is.
//
comptime {
    assert(builtin.cpu.arch.endian() == .little);
    assert(@sizeOf(elf.Elf64.Ehdr) == 64);
    assert(@sizeOf(elf.Elf64.Phdr) == 56);
    assert(@sizeOf(elf.Elf64.Shdr) == 64);
    assert(@sizeOf(elf.Elf64.Sym) == 24);
    assert(@sizeOf(elf.Elf64.Rela) == 24);
}

//
// The smallest page alignment a loadable segment may have: 4 KiB, the page size of x86_64 and
// the smallest of aarch64, so every segment can get the memory protection it asks for.
//
pub const page_size_min: u64 = 0x1000;

//
// One loadable segment of the image, as its PT_LOAD program header describes it. Addresses count
// from the image's own base address, 0 for a position-independent image.
//
pub const Segment = struct {
    //
    // The offset of the segment's first byte in the image's bytes.
    //
    file_offset: u64,

    //
    // How many bytes of the segment the file holds. The rest of memory_size is zero.
    //
    file_size: u64,

    //
    // The address of the segment's first byte.
    //
    address: u64,

    //
    // How many bytes the segment takes in memory.
    //
    memory_size: u64,

    //
    // Whether the program writes to the segment.
    //
    is_writable: bool,

    //
    // Whether the segment holds machine code.
    //
    is_executable: bool,

    //
    // The alignment of the segment's pages, a power of two of at least page_size_min.
    //
    alignment: u64,
};

//
// One slot an R_X86_64_RELATIVE or R_AARCH64_RELATIVE relocation names: 8 bytes that hold the
// image's base address plus the addend once the image is placed.
//
pub const Relocation = struct {
    //
    // The address of the slot.
    //
    address: u64,

    //
    // The address the slot points at when the image's base address is 0.
    //
    addend: u64,
};

//
// A runtime image read by read_runtime_image. It borrows `bytes`; free_runtime_image frees the
// rest.
//
pub const RuntimeImage = struct {
    //
    // The ELF file, borrowed: the image built into the compiler.
    //
    bytes: []const u8,

    //
    // The processor the image's code runs on.
    //
    processor: Processor,

    //
    // The loadable segments, in address order, none overlapping. Owned.
    //
    segments: []Segment,

    //
    // The largest alignment of any segment: segments of different memory protection never share
    // a page of this size, so the linker keeps segments apart in the executable at this size.
    //
    page_size: u64,

    //
    // The end of the last segment in memory, rounded up to page_size, so the linker knows where
    // the image's address range ends.
    //
    end_address: u64,

    //
    // The slots that hold absolute addresses, in address order. Owned.
    //
    relocations: []Relocation,

    //
    // The address of each defined global symbol, by name. The names borrow `bytes`.
    //
    symbols: std.StringHashMapUnmanaged(u64),

    //
    // The runtime package the image is made from, when it is one: before the linker shakes it,
    // an image from_pack makes, which holds only the package, and after it, the image
    // runtime-shake.zig makes, which holds the nodes the program reaches. Null for an image read
    // from an ELF executable.
    //
    pack: ?*const runtime_pack.RuntimePack = null,

    //
    // For a shaken image, the address of each node of the package, counted from the image's base
    // address, or not_kept for a node the program does not reach. Owned.
    //
    node_addresses: []u32 = &.{},

    //
    // For a shaken image, the nodes it keeps, in address order. Owned.
    //
    live_nodes: []u32 = &.{},

    //
    // For a shaken image, the runs of kept nodes that sit side by side as they do in the package,
    // each written as one part of the executable. Owned.
    //
    runs: []Run = &.{},

    //
    // For a shaken image, how many relocations its kept nodes have together, so the linker
    // allocates their patches at once.
    //
    relocation_total: u64 = 0,
};

//
// A run of kept nodes of a shaken image that are next to each other in the package and in the
// image, so their bytes are one slice of the package.
//
pub const Run = struct {
    //
    // The index in live_nodes of its first node.
    //
    first: u32,

    //
    // How many nodes it holds.
    //
    node_count: u32,

    //
    // Its address, counted from the image's base address.
    //
    address: u32,

    //
    // Where its bytes start in the package's content.
    //
    content_offset: u32,

    //
    // How many bytes it takes.
    //
    size: u32,
};

//
// The node_addresses entry of a node a shaken image leaves out.
//
pub const not_kept: u32 = std.math.maxInt(u32);

//
// Returns an image that holds only `pack`, which the workers find runtime functions in and the
// linker shakes into the image it places (runtime-shake.zig).
//
pub fn from_pack(pack: *const runtime_pack.RuntimePack) RuntimeImage {
    return .{
        .bytes = pack.bytes,
        .processor = pack.processor,
        .segments = &.{},
        .page_size = pack.page_size,
        .end_address = 0,
        .relocations = &.{},
        .symbols = .empty,
        .pack = pack,
    };
}

//
// Whether `image` holds only a package, not yet shaken.
//
pub fn is_unshaken_pack(image: *const RuntimeImage) bool {
    return image.pack != null and image.live_nodes.len == 0 and image.segments.len == 0;
}

//
// Reads the ELF file `bytes` into `image`, so the linker can place its segments and find its
// symbols. It borrows `bytes`, which must stay unchanged until free_runtime_image. Returns
// error.InvalidRuntimeImage when the file is not a 64-bit little-endian ELF executable for x86_64
// or aarch64, when a header points outside the file, when segments overlap or are not page
// aligned, when it has no symbol table, or when it has a relocation other than a RELATIVE one in
// a writable segment.
//
pub fn read_runtime_image(
    gpa: Allocator,
    bytes: []const u8,
    image: *RuntimeImage,
) (Allocator.Error || ImageError)!void {
    const file_header = try __read_runtime_image_struct(elf.Elf64.Ehdr, bytes, 0);
    const processor = try __read_runtime_image_processor(&file_header);

    const segments = try __read_runtime_image_segments(gpa, bytes, &file_header);
    errdefer gpa.free(segments);

    var page_size: u64 = page_size_min;
    for (segments) |segment| {
        page_size = @max(page_size, segment.alignment);
    }
    const last = segments[segments.len - 1];
    const end_address = std.mem.alignForward(u64, last.address + last.memory_size, page_size);

    var symbols: std.StringHashMapUnmanaged(u64) = .empty;
    errdefer symbols.deinit(gpa);
    try __read_runtime_image_symbols(gpa, bytes, &file_header, &symbols);

    const relocations = try __read_runtime_image_relocations(
        gpa,
        bytes,
        &file_header,
        processor,
        segments,
    );
    image.* = .{
        .bytes = bytes,
        .processor = processor,
        .segments = segments,
        .page_size = page_size,
        .end_address = end_address,
        .relocations = relocations,
        .symbols = symbols,
    };
    assert(image.segments.len > 0);
    assert(image.end_address % image.page_size == 0);
}

//
// Frees what read_runtime_image allocated for `image`. The bytes stay the caller's.
//
pub fn free_runtime_image(gpa: Allocator, image: *RuntimeImage) void {
    assert(image.segments.len > 0 or is_unshaken_pack(image));

    gpa.free(image.segments);
    gpa.free(image.relocations);
    image.symbols.deinit(gpa);
    image.* = undefined;
}

//
// Returns the address of the global symbol `name` in `image`, counted from the image's base
// address, or null when the image defines no such symbol, so the linker can point a call at a
// runtime function or report one that is missing.
//
pub fn find_symbol(image: *const RuntimeImage, name: []const u8) ?u64 {
    assert(name.len > 0);

    const address = image.symbols.get(name) orelse return null;
    assert(address < image.end_address);
    return address;
}

//
// Returns the bytes `segment` holds in the file, borrowed from the image, so a writer can copy or
// stream a segment that needs no relocation.
//
pub fn segment_file_bytes(image: *const RuntimeImage, segment: *const Segment) []const u8 {
    assert(segment.file_offset + segment.file_size <= image.bytes.len);

    return image.bytes[segment.file_offset..][0..segment.file_size];
}

//
// Returns the relocations whose slots are in `segment`, a slice of image.relocations, so the
// linker can tell which segments need a patched copy and patch only those slots.
//
pub fn segment_relocations(
    image: *const RuntimeImage,
    segment: *const Segment,
) []const Relocation {
    assert(segment.file_size <= segment.memory_size);

    const start = __segment_relocations_lower_bound(image.relocations, segment.address);
    const end = __segment_relocations_lower_bound(
        image.relocations,
        segment.address + segment.file_size,
    );
    assert(start <= end);
    return image.relocations[start..end];
}

//
// Returns the index of the first relocation in `relocations`, which is in address order, whose
// slot is at `address` or after it.
//
pub fn __segment_relocations_lower_bound(relocations: []const Relocation, address: u64) usize {
    var low: usize = 0;
    var high: usize = relocations.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (relocations[middle].address < address) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    assert(low <= relocations.len);
    return low;
}

//
// Returns a copy of the file bytes of `segment` with each relocated slot in it set to
// `base_address` plus its addend, for an image placed at `base_address`. The caller owns the copy.
//
pub fn relocate_segment(
    gpa: Allocator,
    image: *const RuntimeImage,
    segment: *const Segment,
    base_address: u64,
) Allocator.Error![]u8 {
    assert(base_address % image.page_size == 0);

    const copy = try gpa.dupe(u8, segment_file_bytes(image, segment));
    for (segment_relocations(image, segment)) |relocation| {
        const offset = relocation.address - segment.address;
        std.mem.writeInt(u64, copy[offset..][0..8], base_address + relocation.addend, .little);
    }
    assert(copy.len == segment.file_size);
    return copy;
}

//
// Returns the struct of type T at `offset` in `bytes`, copied out because the bytes may not be
// aligned for it, or error.InvalidRuntimeImage when it does not fit in the bytes.
//
pub fn __read_runtime_image_struct(
    comptime T: type,
    bytes: []const u8,
    offset: u64,
) ImageError!T {
    if (offset > bytes.len) {
        return error.InvalidRuntimeImage;
    }
    if (bytes.len - offset < @sizeOf(T)) {
        return error.InvalidRuntimeImage;
    }
    const value = std.mem.bytesToValue(T, bytes[offset..][0..@sizeOf(T)]);
    assert(offset + @sizeOf(T) <= bytes.len);
    return value;
}

//
// Checks that `file_header` is that of a 64-bit little-endian ELF executable and returns the
// processor it is for.
//
pub fn __read_runtime_image_processor(file_header: *const elf.Elf64.Ehdr) ImageError!Processor {
    if (!std.mem.eql(u8, file_header.ident[0..elf.MAGIC.len], elf.MAGIC)) {
        return error.InvalidRuntimeImage;
    }
    if (file_header.ident[elf.EI.CLASS] != @intFromEnum(elf.CLASS.@"64")) {
        return error.InvalidRuntimeImage;
    }
    if (file_header.ident[elf.EI.DATA] != @intFromEnum(elf.DATA.@"2LSB")) {
        return error.InvalidRuntimeImage;
    }
    if (file_header.type != .DYN) {
        return error.InvalidRuntimeImage;
    }
    switch (file_header.machine) {
        .X86_64 => return .x86_64,
        .AARCH64 => return .aarch64,
        else => return error.InvalidRuntimeImage,
    }
}

//
// Reads the PT_LOAD program headers of the file `bytes` whose header is `file_header` into a list
// of segments in address order, owned by the caller. Each must lie inside the file, be aligned to
// a page of at least page_size_min and start where its file offset allows, and none may overlap
// the next one's pages.
//
pub fn __read_runtime_image_segments(
    gpa: Allocator,
    bytes: []const u8,
    file_header: *const elf.Elf64.Ehdr,
) (Allocator.Error || ImageError)![]Segment {
    if (file_header.phentsize != @sizeOf(elf.Elf64.Phdr)) {
        return error.InvalidRuntimeImage;
    }
    var segments: std.ArrayList(Segment) = .empty;
    errdefer segments.deinit(gpa);

    var index: u64 = 0;
    while (index < file_header.phnum) {
        const offset = file_header.phoff + index * @sizeOf(elf.Elf64.Phdr);
        const header = try __read_runtime_image_struct(elf.Elf64.Phdr, bytes, offset);
        index += 1;
        if (header.type != .LOAD) {
            continue;
        }
        try __read_runtime_image_check_segment(bytes, &header);
        const segment: Segment = .{
            .file_offset = header.offset,
            .file_size = header.filesz,
            .address = header.vaddr,
            .memory_size = header.memsz,
            .is_writable = header.flags.W,
            .is_executable = header.flags.X,
            .alignment = header.@"align",
        };
        if (segments.items.len > 0) {
            const previous = segments.items[segments.items.len - 1];
            const previous_end = previous.address + previous.memory_size;
            const page_start = std.mem.alignBackward(u64, segment.address, header.@"align");
            if (std.mem.alignForward(u64, previous_end, header.@"align") > page_start) {
                return error.InvalidRuntimeImage;
            }
        }
        try segments.append(gpa, segment);
    }
    if (segments.items.len == 0) {
        return error.InvalidRuntimeImage;
    }
    return segments.toOwnedSlice(gpa);
}

//
// Checks one PT_LOAD program header: its bytes lie inside the file, it holds no more bytes in the
// file than in memory, and its alignment is a power of two of at least page_size_min that its
// address and file offset agree modulo.
//
pub fn __read_runtime_image_check_segment(
    bytes: []const u8,
    header: *const elf.Elf64.Phdr,
) ImageError!void {
    if (header.offset > bytes.len or bytes.len - header.offset < header.filesz) {
        return error.InvalidRuntimeImage;
    }
    if (header.filesz > header.memsz) {
        return error.InvalidRuntimeImage;
    }
    if (header.@"align" < page_size_min or !std.math.isPowerOfTwo(header.@"align")) {
        return error.InvalidRuntimeImage;
    }
    if (header.vaddr % header.@"align" != header.offset % header.@"align") {
        return error.InvalidRuntimeImage;
    }
    if (header.vaddr > std.math.maxInt(u32) or header.memsz > std.math.maxInt(u32)) {
        return error.InvalidRuntimeImage;
    }
    assert(header.offset + header.filesz <= bytes.len);
}

//
// Returns the section header at `index` of the file `bytes` whose header is `file_header`.
//
pub fn __read_runtime_image_section(
    bytes: []const u8,
    file_header: *const elf.Elf64.Ehdr,
    index: u64,
) ImageError!elf.Elf64.Shdr {
    if (index >= file_header.shnum) {
        return error.InvalidRuntimeImage;
    }
    if (file_header.shentsize != @sizeOf(elf.Elf64.Shdr)) {
        return error.InvalidRuntimeImage;
    }
    const offset = file_header.shoff + index * @sizeOf(elf.Elf64.Shdr);
    const section = try __read_runtime_image_struct(elf.Elf64.Shdr, bytes, offset);
    if (section.type != .NOBITS) {
        if (section.offset > bytes.len or bytes.len - section.offset < section.size) {
            return error.InvalidRuntimeImage;
        }
    }
    return section;
}

//
// Adds every defined global symbol of the symbol table of the file `bytes` to `symbols`, by
// name, with its address, so find_symbol can look up a runtime function in constant time. The
// names borrow `bytes`.
//
pub fn __read_runtime_image_symbols(
    gpa: Allocator,
    bytes: []const u8,
    file_header: *const elf.Elf64.Ehdr,
    symbols: *std.StringHashMapUnmanaged(u64),
) (Allocator.Error || ImageError)!void {
    assert(symbols.count() == 0);

    // A stripped image keeps only its dynamic symbol table, which holds every exported jsn_
    // function; an unstripped one is read through .symtab.
    var table_type: elf.SHT = .SYMTAB;
    var scan_index: u64 = 0;
    while (scan_index < file_header.shnum) : (scan_index += 1) {
        const section = try __read_runtime_image_section(bytes, file_header, scan_index);
        if (section.type == .DYNSYM) {
            table_type = .DYNSYM;
        }
    }
    var section_index: u64 = 0;
    var symbol_table_count: u32 = 0;
    while (section_index < file_header.shnum) : (section_index += 1) {
        const section = try __read_runtime_image_section(bytes, file_header, section_index);
        if (section.type != table_type) {
            continue;
        }
        symbol_table_count += 1;
        const strings = try __read_runtime_image_section(bytes, file_header, section.link);
        if (strings.type != .STRTAB) {
            return error.InvalidRuntimeImage;
        }
        const string_bytes = bytes[strings.offset..][0..strings.size];
        const count = section.size / @sizeOf(elf.Elf64.Sym);
        try symbols.ensureUnusedCapacity(gpa, @intCast(count));
        var symbol_index: u64 = 0;
        while (symbol_index < count) : (symbol_index += 1) {
            const offset = section.offset + symbol_index * @sizeOf(elf.Elf64.Sym);
            const symbol = try __read_runtime_image_struct(elf.Elf64.Sym, bytes, offset);
            if (symbol.info.bind != .GLOBAL or symbol.shndx == elf.SHN_UNDEF) {
                continue;
            }
            const name = try __read_runtime_image_symbols_name(string_bytes, symbol.name);
            symbols.putAssumeCapacity(name, symbol.value);
        }
    }
    if (symbol_table_count != 1) {
        return error.InvalidRuntimeImage;
    }
}

//
// Returns the zero-terminated name at `offset` in the string table `string_bytes`, without its
// zero byte, or error.InvalidRuntimeImage when it is empty or runs past the table.
//
pub fn __read_runtime_image_symbols_name(
    string_bytes: []const u8,
    offset: u64,
) ImageError![]const u8 {
    if (offset >= string_bytes.len) {
        return error.InvalidRuntimeImage;
    }
    const rest = string_bytes[offset..];
    const length = std.mem.indexOfScalar(u8, rest, 0) orelse return error.InvalidRuntimeImage;
    if (length == 0) {
        return error.InvalidRuntimeImage;
    }
    assert(rest[length] == 0);
    return rest[0..length];
}

//
// Reads every relocation of the allocated SHT_RELA sections of the file `bytes` into a list in
// address order, owned by the caller. Each must be the RELATIVE relocation of `processor` and
// name an 8-byte slot inside the file bytes of a writable segment of `segments`, because only
// those can be applied without a dynamic linker.
//
pub fn __read_runtime_image_relocations(
    gpa: Allocator,
    bytes: []const u8,
    file_header: *const elf.Elf64.Ehdr,
    processor: Processor,
    segments: []const Segment,
) (Allocator.Error || ImageError)![]Relocation {
    assert(segments.len > 0);

    var relative_type: u32 = 0;
    switch (processor) {
        .x86_64 => {
            relative_type = @intFromEnum(elf.R_X86_64.RELATIVE);
        },
        .aarch64 => {
            relative_type = @intFromEnum(elf.R_AARCH64.RELATIVE);
        },
    }

    var relocations: std.ArrayList(Relocation) = .empty;
    errdefer relocations.deinit(gpa);

    var section_index: u64 = 0;
    while (section_index < file_header.shnum) : (section_index += 1) {
        const section = try __read_runtime_image_section(bytes, file_header, section_index);
        if (section.type == .REL) {
            return error.InvalidRuntimeImage;
        }
        if (section.type != .RELA or !section.flags.shf.ALLOC) {
            continue;
        }
        const count = section.size / @sizeOf(elf.Elf64.Rela);
        try relocations.ensureUnusedCapacity(gpa, count);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const offset = section.offset + index * @sizeOf(elf.Elf64.Rela);
            const rela = try __read_runtime_image_struct(elf.Elf64.Rela, bytes, offset);
            if (rela.info.type != relative_type) {
                return error.InvalidRuntimeImage;
            }
            if (!__is_writable_slot(segments, rela.offset)) {
                return error.InvalidRuntimeImage;
            }
            relocations.appendAssumeCapacity(.{
                .address = rela.offset,
                .addend = @bitCast(rela.addend),
            });
        }
    }
    std.mem.sortUnstable(Relocation, relocations.items, {}, __relocation_is_before);
    return relocations.toOwnedSlice(gpa);
}

//
// Returns whether the 8 bytes at `address` lie inside the file bytes of one writable segment of
// `segments`.
//
pub fn __is_writable_slot(segments: []const Segment, address: u64) bool {
    for (segments) |segment| {
        if (address >= segment.address and address - segment.address < segment.file_size) {
            if (!segment.is_writable) {
                return false;
            }
            if (address % 8 != 0) {
                return false;
            }
            return segment.file_size - (address - segment.address) >= 8;
        }
    }
    return false;
}

//
// Returns whether relocation `a` comes before `b` in address order, for sorting.
//
pub fn __relocation_is_before(context: void, a: Relocation, b: Relocation) bool {
    _ = context;
    return a.address < b.address;
}

test {
    _ = @import("runtime-image.test.zig");
}
