//
// Tests runtime-image.zig on ELF files the tests build in memory, laid out the way the linker
// lays out a static position-independent executable: a header page, then one page or more per
// segment, then the symbol table, its strings, the relocations and the section headers. Each test
// changes one field to check that the reader refuses it.
//

const std = @import("std");
const runtime_image = @import("runtime-image.zig");

const elf = std.elf;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const RuntimeImage = runtime_image.RuntimeImage;

//
// One segment of a test image. Its file offset is its address, so the two agree modulo any
// alignment.
//
const TestSegment = struct {
    address: u64,
    file_size: u64,
    memory_size: u64,
    is_writable: bool = false,
    is_executable: bool = false,
    alignment: u64 = 0x1000,
    fill: u8 = 0xAA,
};

//
// One symbol of a test image.
//
const TestSymbol = struct {
    name: []const u8,
    value: u64,
    bind: elf.STB = .GLOBAL,
    section: u16 = 1,
};

//
// One relocation of a test image.
//
const TestRelocation = struct {
    address: u64,
    addend: u64,
    type: u32 = @intFromEnum(elf.R_X86_64.RELATIVE),
};

//
// What build_image writes.
//
const TestImage = struct {
    machine: elf.EM = .X86_64,
    file_type: elf.ET = .DYN,
    segments: []const TestSegment,
    symbols: []const TestSymbol = &.{},
    relocations: []const TestRelocation = &.{},

    //
    // Whether the image has its symbol table, and a second one when twice.
    //
    symbol_table_count: u32 = 1,

    //
    // The section type of the relocation section.
    //
    relocation_section_type: elf.SHT = .RELA,

    //
    // Whether the relocation section is allocated, as a dynamic relocation section is.
    //
    relocation_section_is_allocated: bool = true,

    //
    // The section type the symbol table links to for its names.
    //
    string_table_type: elf.SHT = .STRTAB,

    //
    // A program header that is not PT_LOAD, before the segments, as real images have.
    //
    has_note_header: bool = true,
};

//
// The usual three segments of a runtime image: read-only data with the headers, code, and
// writable data whose memory is larger than its file bytes.
//
const usual_segments = [_]TestSegment{
    .{
        .address = 0x1000,
        .file_size = 0x80,
        .memory_size = 0x80,
        .fill = 0x11,
    },
    .{
        .address = 0x2000,
        .file_size = 0x100,
        .memory_size = 0x100,
        .is_executable = true,
        .fill = 0x22,
    },
    .{
        .address = 0x3000,
        .file_size = 0x40,
        .memory_size = 0x1000,
        .is_writable = true,
        .fill = 0x33,
    },
};

//
// The usual symbols: two functions, a local symbol and an undefined one, which the reader skips.
//
const usual_symbols = [_]TestSymbol{
    .{
        .name = "jsn_runtime_start",
        .value = 0x2000,
    },
    .{
        .name = "jsn_add",
        .value = 0x2040,
    },
    .{
        .name = "local_helper",
        .value = 0x2080,
        .bind = .LOCAL,
    },
    .{
        .name = "undefined_symbol",
        .value = 0,
        .section = elf.SHN_UNDEF,
    },
};

//
// The usual relocations, out of address order.
//
const usual_relocations = [_]TestRelocation{
    .{
        .address = 0x3010,
        .addend = 0x2040,
    },
    .{
        .address = 0x3000,
        .addend = 0x1008,
    },
};

//
// Appends `value` to `bytes` as its native bytes.
//
fn append_struct(gpa: Allocator, bytes: *std.ArrayList(u8), value: anytype) !void {
    try bytes.appendSlice(gpa, std.mem.asBytes(&value));
}

//
// Pads `bytes` with zeros to `length`.
//
fn pad_to(gpa: Allocator, bytes: *std.ArrayList(u8), length: u64) !void {
    std.debug.assert(bytes.items.len <= length);
    try bytes.appendNTimes(gpa, 0, length - bytes.items.len);
}

//
// Builds the ELF file `test_image` describes. The caller owns the bytes.
//
fn build_image(gpa: Allocator, test_image: TestImage) ![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);

    var identification = [_]u8{0} ** elf.EI.NIDENT;
    @memcpy(identification[0..elf.MAGIC.len], elf.MAGIC);
    identification[elf.EI.CLASS] = @intFromEnum(elf.CLASS.@"64");
    identification[elf.EI.DATA] = @intFromEnum(elf.DATA.@"2LSB");
    identification[elf.EI.VERSION] = 1;
    var header_count: u16 = @intCast(test_image.segments.len);
    if (test_image.has_note_header) {
        header_count += 1;
    }
    const section_count: u16 = 4 + @as(u16, @intCast(test_image.symbol_table_count));

    var end: u64 = 0x1000;
    for (test_image.segments) |segment| {
        end = @max(end, segment.address + segment.file_size);
    }
    const tables_offset = std.mem.alignForward(u64, end, 8);
    var strings: std.ArrayList(u8) = .empty;
    defer strings.deinit(gpa);
    try strings.append(gpa, 0);
    var name_offsets: std.ArrayList(u32) = .empty;
    defer name_offsets.deinit(gpa);
    for (test_image.symbols) |symbol| {
        try name_offsets.append(gpa, @intCast(strings.items.len));
        try strings.appendSlice(gpa, symbol.name);
        try strings.append(gpa, 0);
    }
    const symbol_table_size = (test_image.symbols.len + 1) * @sizeOf(elf.Elf64.Sym);
    const strings_offset = tables_offset + symbol_table_size;
    const relocations_offset = std.mem.alignForward(u64, strings_offset + strings.items.len, 8);
    const relocations_size = test_image.relocations.len * @sizeOf(elf.Elf64.Rela);
    const sections_offset = relocations_offset + relocations_size;

    try append_struct(gpa, &bytes, elf.Elf64.Ehdr{
        .ident = identification,
        .type = test_image.file_type,
        .machine = test_image.machine,
        .version = 1,
        .entry = 0,
        .phoff = @sizeOf(elf.Elf64.Ehdr),
        .shoff = sections_offset,
        .flags = 0,
        .ehsize = @sizeOf(elf.Elf64.Ehdr),
        .phentsize = @sizeOf(elf.Elf64.Phdr),
        .phnum = header_count,
        .shentsize = @sizeOf(elf.Elf64.Shdr),
        .shnum = section_count,
        .shstrndx = 0,
    });
    if (test_image.has_note_header) {
        try append_struct(gpa, &bytes, elf.Elf64.Phdr{
            .type = .NOTE,
            .flags = .{
                .R = true,
            },
            .offset = 0,
            .vaddr = 0,
            .paddr = 0,
            .filesz = 0,
            .memsz = 0,
            .@"align" = 4,
        });
    }
    for (test_image.segments) |segment| {
        try append_struct(gpa, &bytes, elf.Elf64.Phdr{
            .type = .LOAD,
            .flags = .{
                .R = true,
                .W = segment.is_writable,
                .X = segment.is_executable,
            },
            .offset = segment.address,
            .vaddr = segment.address,
            .paddr = segment.address,
            .filesz = segment.file_size,
            .memsz = segment.memory_size,
            .@"align" = segment.alignment,
        });
    }
    for (test_image.segments) |segment| {
        try pad_to(gpa, &bytes, segment.address);
        try bytes.appendNTimes(gpa, segment.fill, segment.file_size);
    }
    try pad_to(gpa, &bytes, tables_offset);
    try append_struct(gpa, &bytes, std.mem.zeroes(elf.Elf64.Sym));
    for (test_image.symbols, name_offsets.items) |symbol, name_offset| {
        try append_struct(gpa, &bytes, elf.Elf64.Sym{
            .name = name_offset,
            .info = .{
                .type = .FUNC,
                .bind = symbol.bind,
            },
            .other = .{
                .visibility = .DEFAULT,
            },
            .shndx = symbol.section,
            .value = symbol.value,
            .size = 4,
        });
    }
    try bytes.appendSlice(gpa, strings.items);
    try pad_to(gpa, &bytes, relocations_offset);
    for (test_image.relocations) |relocation| {
        try append_struct(gpa, &bytes, elf.Elf64.Rela{
            .offset = relocation.address,
            .info = .{
                .type = relocation.type,
                .sym = 0,
            },
            .addend = @bitCast(relocation.addend),
        });
    }

    try append_struct(gpa, &bytes, std.mem.zeroes(elf.Elf64.Shdr));
    try append_struct(gpa, &bytes, section_header(.STRTAB, strings_offset, strings.items.len, 0));
    var relocation_section = section_header(
        test_image.relocation_section_type,
        relocations_offset,
        relocations_size,
        0,
    );
    relocation_section.flags.shf.ALLOC = test_image.relocation_section_is_allocated;
    try append_struct(gpa, &bytes, relocation_section);
    try append_struct(gpa, &bytes, section_header(.NOBITS, 0x100000, 0x100000, 0));
    var table_index: u32 = 0;
    while (table_index < test_image.symbol_table_count) : (table_index += 1) {
        var symbol_table = section_header(.SYMTAB, tables_offset, symbol_table_size, 1);
        if (test_image.string_table_type != .STRTAB) {
            symbol_table.link = 2;
        }
        try append_struct(gpa, &bytes, symbol_table);
    }
    return bytes.toOwnedSlice(gpa);
}

//
// Returns a section header of `section_type` for `size` bytes at `offset`, linked to section
// `link`.
//
fn section_header(section_type: elf.SHT, offset: u64, size: u64, link: u32) elf.Elf64.Shdr {
    return .{
        .name = 0,
        .type = section_type,
        .flags = .{
            .shf = .{},
        },
        .addr = 0,
        .offset = offset,
        .size = size,
        .link = link,
        .info = 0,
        .addralign = 8,
        .entsize = 0,
    };
}

//
// The usual image.
//
const usual_image: TestImage = .{
    .segments = &usual_segments,
    .symbols = &usual_symbols,
    .relocations = &usual_relocations,
};

//
// Builds `test_image` and reads it, expecting it to be refused.
//
fn expect_refused(test_image: TestImage) !void {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, test_image);
    defer gpa.free(bytes);
    var image: RuntimeImage = undefined;
    try expectError(error.InvalidRuntimeImage, runtime_image.read_runtime_image(gpa, bytes, &image));
}

//
// Checks read_runtime_image reads the segments, page size, end, relocations in address order
// and global symbols of a usual image, and the processor of an x86_64 and an aarch64 image.
//
test "read_runtime_image reads every part of an image" {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    var image: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, bytes, &image);
    defer runtime_image.free_runtime_image(gpa, &image);

    try expectEqual(.x86_64, image.processor);
    try expectEqual(bytes.ptr, image.bytes.ptr);
    try expectEqual(3, image.segments.len);
    try expectEqual(0x2000, image.segments[1].address);
    try expectEqual(0x2000, image.segments[1].file_offset);
    try expectEqual(0x100, image.segments[1].file_size);
    try expect(image.segments[1].is_executable);
    try expect(!image.segments[1].is_writable);
    try expect(image.segments[2].is_writable);
    try expectEqual(0x1000, image.segments[2].memory_size);
    try expectEqual(0x1000, image.page_size);
    try expectEqual(0x4000, image.end_address);
    try expectEqual(2, image.relocations.len);
    try expectEqual(0x3000, image.relocations[0].address);
    try expectEqual(0x1008, image.relocations[0].addend);
    try expectEqual(0x3010, image.relocations[1].address);
    try expectEqual(2, image.symbols.count());

    var aarch64_image = usual_image;
    aarch64_image.machine = .AARCH64;
    aarch64_image.relocations = &.{
        .{
            .address = 0x3008,
            .addend = 0x10,
            .type = @intFromEnum(elf.R_AARCH64.RELATIVE),
        },
    };
    const aarch64_bytes = try build_image(gpa, aarch64_image);
    defer gpa.free(aarch64_bytes);
    var aarch64_read: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, aarch64_bytes, &aarch64_read);
    defer runtime_image.free_runtime_image(gpa, &aarch64_read);
    try expectEqual(.aarch64, aarch64_read.processor);
    try expectEqual(1, aarch64_read.relocations.len);
}

//
// Checks read_runtime_image takes the page size from the largest segment alignment and rounds
// the end up to it.
//
test "read_runtime_image uses the largest segment alignment as the page size" {
    const gpa = std.testing.allocator;
    const segments = [_]TestSegment{
        .{
            .address = 0x10000,
            .file_size = 0x10,
            .memory_size = 0x10,
            .alignment = 0x10000,
        },
        .{
            .address = 0x20000,
            .file_size = 0x10,
            .memory_size = 0x10,
            .is_executable = true,
            .alignment = 0x10000,
        },
    };
    const bytes = try build_image(gpa, .{
        .segments = &segments,
    });
    defer gpa.free(bytes);
    var image: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, bytes, &image);
    defer runtime_image.free_runtime_image(gpa, &image);
    try expectEqual(0x10000, image.page_size);
    try expectEqual(0x30000, image.end_address);
    try expectEqual(0, image.relocations.len);
}

//
// Checks read_runtime_image refuses each kind of file it cannot place.
//
test "read_runtime_image refuses an image it cannot place" {
    var wrong_machine = usual_image;
    wrong_machine.machine = .RISCV;
    try expect_refused(wrong_machine);

    var no_symbols = usual_image;
    no_symbols.symbol_table_count = 0;
    try expect_refused(no_symbols);

    var wrong_relocation = usual_image;
    wrong_relocation.relocations = &.{
        .{
            .address = 0x3000,
            .addend = 0,
            .type = @intFromEnum(elf.R_X86_64.@"64"),
        },
    };
    try expect_refused(wrong_relocation);

    const gpa = std.testing.allocator;
    var image: RuntimeImage = undefined;
    try expectError(error.InvalidRuntimeImage, runtime_image.read_runtime_image(gpa, "", &image));
}

//
// Reads the usual image with the allocator checkAllAllocationFailures gives.
//
fn read_example(gpa: Allocator, bytes: []const u8) !void {
    var image: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, bytes, &image);
    runtime_image.free_runtime_image(gpa, &image);
}

//
// Checks read_runtime_image leaks nothing when an allocation fails.
//
test "read_runtime_image frees everything when an allocation fails" {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    try std.testing.checkAllAllocationFailures(gpa, read_example, .{bytes});
}

//
// Checks free_runtime_image frees the lists and the symbol map, which the testing allocator
// would report as leaks otherwise.
//
test "free_runtime_image frees what read_runtime_image allocated" {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    var image: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, bytes, &image);
    runtime_image.free_runtime_image(gpa, &image);
}

//
// Checks find_symbol finds the global symbols and none of the local, undefined or unknown ones.
//
test "find_symbol finds defined global symbols by name" {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    var image: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, bytes, &image);
    defer runtime_image.free_runtime_image(gpa, &image);

    try expectEqual(0x2000, runtime_image.find_symbol(&image, "jsn_runtime_start"));
    try expectEqual(0x2040, runtime_image.find_symbol(&image, "jsn_add"));
    try expectEqual(null, runtime_image.find_symbol(&image, "local_helper"));
    try expectEqual(null, runtime_image.find_symbol(&image, "undefined_symbol"));
    try expectEqual(null, runtime_image.find_symbol(&image, "jsn_missing"));
}

//
// Checks segment_file_bytes returns the segment's bytes in the image, borrowed.
//
test "segment_file_bytes borrows the segment's bytes" {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    var image: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, bytes, &image);
    defer runtime_image.free_runtime_image(gpa, &image);

    const code = runtime_image.segment_file_bytes(&image, &image.segments[1]);
    try expectEqual(bytes.ptr + 0x2000, code.ptr);
    try expectEqual(0x100, code.len);
    try expectEqual(0x22, code[0]);
}

//
// Checks segment_relocations returns the relocations of the writable segment and none for the
// others.
//
test "segment_relocations returns the relocations inside a segment" {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    var image: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, bytes, &image);
    defer runtime_image.free_runtime_image(gpa, &image);

    try expectEqual(0, runtime_image.segment_relocations(&image, &image.segments[0]).len);
    try expectEqual(0, runtime_image.segment_relocations(&image, &image.segments[1]).len);
    const data_relocations = runtime_image.segment_relocations(&image, &image.segments[2]);
    try expectEqual(2, data_relocations.len);
    try expectEqual(0x3000, data_relocations[0].address);
}

//
// Checks __segment_relocations_lower_bound finds the first relocation at or after an address.
//
test "__segment_relocations_lower_bound finds the first slot at or after an address" {
    const relocations = [_]runtime_image.Relocation{
        .{
            .address = 0x10,
            .addend = 0,
        },
        .{
            .address = 0x20,
            .addend = 0,
        },
        .{
            .address = 0x30,
            .addend = 0,
        },
    };
    try expectEqual(0, runtime_image.__segment_relocations_lower_bound(&relocations, 0));
    try expectEqual(0, runtime_image.__segment_relocations_lower_bound(&relocations, 0x10));
    try expectEqual(1, runtime_image.__segment_relocations_lower_bound(&relocations, 0x11));
    try expectEqual(2, runtime_image.__segment_relocations_lower_bound(&relocations, 0x30));
    try expectEqual(3, runtime_image.__segment_relocations_lower_bound(&relocations, 0x31));
    try expectEqual(0, runtime_image.__segment_relocations_lower_bound(&.{}, 0x31));
}

//
// Checks relocate_segment copies the segment and writes the base address plus the addend into
// each slot, leaving the other bytes and the image alone.
//
test "relocate_segment writes each slot for the base address" {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    var image: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, bytes, &image);
    defer runtime_image.free_runtime_image(gpa, &image);

    const copy = try runtime_image.relocate_segment(gpa, &image, &image.segments[2], 0x400000);
    defer gpa.free(copy);
    try expectEqual(0x40, copy.len);
    try expectEqual(0x401008, std.mem.readInt(u64, copy[0..8], .little));
    try expectEqual(0x33, copy[8]);
    try expectEqual(0x402040, std.mem.readInt(u64, copy[0x10..0x18], .little));
    try expectEqual(0x33, bytes[0x3000]);
}

//
// Calls relocate_segment with the allocator checkAllAllocationFailures gives.
//
fn relocate_example(gpa: Allocator, image: *const RuntimeImage) !void {
    const copy = try runtime_image.relocate_segment(gpa, image, &image.segments[2], 0);
    gpa.free(copy);
}

//
// Checks relocate_segment returns OutOfMemory when its copy fails.
//
test "relocate_segment returns an allocation that fails" {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    var image: RuntimeImage = undefined;
    try runtime_image.read_runtime_image(gpa, bytes, &image);
    defer runtime_image.free_runtime_image(gpa, &image);
    try std.testing.checkAllAllocationFailures(gpa, relocate_example, .{&image});
}

//
// Checks __read_runtime_image_struct reads a struct at any offset and refuses one past the end.
//
test "__read_runtime_image_struct reads inside the bytes only" {
    const bytes = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    try expectEqual(0x0908070605040302, try runtime_image.__read_runtime_image_struct(
        u64,
        &bytes,
        1,
    ));
    try expectError(error.InvalidRuntimeImage, runtime_image.__read_runtime_image_struct(
        u64,
        &bytes,
        2,
    ));
    try expectError(error.InvalidRuntimeImage, runtime_image.__read_runtime_image_struct(
        u64,
        &bytes,
        20,
    ));
}

//
// Returns the file header of the usual image with `change` applied.
//
fn changed_header(change: *const fn (header: *elf.Elf64.Ehdr) void) !elf.Elf64.Ehdr {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    var header = try runtime_image.__read_runtime_image_struct(elf.Elf64.Ehdr, bytes, 0);
    change(&header);
    return header;
}

fn change_nothing(header: *elf.Elf64.Ehdr) void {
    _ = header;
}

fn change_magic(header: *elf.Elf64.Ehdr) void {
    header.ident[0] = 'X';
}

fn change_class(header: *elf.Elf64.Ehdr) void {
    header.ident[elf.EI.CLASS] = @intFromEnum(elf.CLASS.@"32");
}

fn change_byte_order(header: *elf.Elf64.Ehdr) void {
    header.ident[elf.EI.DATA] = @intFromEnum(elf.DATA.@"2MSB");
}

fn change_type(header: *elf.Elf64.Ehdr) void {
    header.type = .EXEC;
}

fn change_machine(header: *elf.Elf64.Ehdr) void {
    header.machine = .AARCH64;
}

//
// Checks __read_runtime_image_processor reads the processor and refuses a wrong magic, class,
// byte order, file type or machine.
//
test "__read_runtime_image_processor checks the file header" {
    const read = runtime_image.__read_runtime_image_processor;
    try expectEqual(.x86_64, try read(&try changed_header(change_nothing)));
    try expectEqual(.aarch64, try read(&try changed_header(change_machine)));
    try expectError(error.InvalidRuntimeImage, read(&try changed_header(change_magic)));
    try expectError(error.InvalidRuntimeImage, read(&try changed_header(change_class)));
    try expectError(error.InvalidRuntimeImage, read(&try changed_header(change_byte_order)));
    try expectError(error.InvalidRuntimeImage, read(&try changed_header(change_type)));
}

//
// Reads the segments of `test_image` with __read_runtime_image_segments, after `change` is
// applied to its file header, and returns how many there are.
//
fn read_segments(
    gpa: Allocator,
    test_image: TestImage,
    change: *const fn (header: *elf.Elf64.Ehdr) void,
) !usize {
    const bytes = try build_image(gpa, test_image);
    defer gpa.free(bytes);
    var header = try runtime_image.__read_runtime_image_struct(elf.Elf64.Ehdr, bytes, 0);
    change(&header);
    const segments = try runtime_image.__read_runtime_image_segments(gpa, bytes, &header);
    defer gpa.free(segments);
    return segments.len;
}

fn change_program_header_size(header: *elf.Elf64.Ehdr) void {
    header.phentsize = 32;
}

fn change_program_header_offset(header: *elf.Elf64.Ehdr) void {
    header.phoff = 0x7FFF_FFFF;
}

//
// Checks __read_runtime_image_segments skips headers that are not PT_LOAD and refuses a wrong
// header size, headers past the end of the file, segments that share a page and an image with no
// segment.
//
test "__read_runtime_image_segments reads the loadable segments" {
    const gpa = std.testing.allocator;
    try expectEqual(3, try read_segments(gpa, usual_image, change_nothing));
    var without_note = usual_image;
    without_note.has_note_header = false;
    try expectEqual(3, try read_segments(gpa, without_note, change_nothing));

    try expectError(
        error.InvalidRuntimeImage,
        read_segments(gpa, usual_image, change_program_header_size),
    );
    try expectError(
        error.InvalidRuntimeImage,
        read_segments(gpa, usual_image, change_program_header_offset),
    );
    const sharing = [_]TestSegment{
        .{
            .address = 0x1000,
            .file_size = 0x80,
            .memory_size = 0x80,
        },
        .{
            .address = 0x1800,
            .file_size = 0x80,
            .memory_size = 0x80,
            .is_executable = true,
        },
    };
    try expectError(error.InvalidRuntimeImage, read_segments(gpa, .{
        .segments = &sharing,
    }, change_nothing));
    try expectError(error.InvalidRuntimeImage, read_segments(gpa, .{
        .segments = &.{},
    }, change_nothing));
}

//
// Calls __read_runtime_image_segments with the allocator checkAllAllocationFailures gives.
//
fn segments_example(gpa: Allocator) !void {
    _ = try read_segments(gpa, usual_image, change_nothing);
}

//
// Checks __read_runtime_image_segments leaks nothing when an allocation fails.
//
test "__read_runtime_image_segments frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, segments_example, .{});
}

//
// Returns a PT_LOAD program header for 0x100 bytes at offset and address 0x1000.
//
fn load_header() elf.Elf64.Phdr {
    return .{
        .type = .LOAD,
        .flags = .{
            .R = true,
        },
        .offset = 0x1000,
        .vaddr = 0x1000,
        .paddr = 0x1000,
        .filesz = 0x100,
        .memsz = 0x100,
        .@"align" = 0x1000,
    };
}

//
// Checks __read_runtime_image_check_segment accepts a segment inside the file and refuses one
// past it, one with more file bytes than memory, a wrong alignment, an address and offset that
// disagree, and an address or size past 4 GiB.
//
test "__read_runtime_image_check_segment checks one program header" {
    const bytes = [_]u8{0} ** 0x1100;
    const check = runtime_image.__read_runtime_image_check_segment;
    try check(&bytes, &load_header());

    var past_end = load_header();
    past_end.filesz = 0x101;
    try expectError(error.InvalidRuntimeImage, check(&bytes, &past_end));
    var offset_past_end = load_header();
    offset_past_end.offset = 0x2000;
    offset_past_end.vaddr = 0x2000;
    try expectError(error.InvalidRuntimeImage, check(&bytes, &offset_past_end));
    var too_much_file = load_header();
    too_much_file.memsz = 0x80;
    try expectError(error.InvalidRuntimeImage, check(&bytes, &too_much_file));
    var small_alignment = load_header();
    small_alignment.@"align" = 0x800;
    try expectError(error.InvalidRuntimeImage, check(&bytes, &small_alignment));
    var odd_alignment = load_header();
    odd_alignment.@"align" = 0x3000;
    try expectError(error.InvalidRuntimeImage, check(&bytes, &odd_alignment));
    var disagreeing = load_header();
    disagreeing.vaddr = 0x1800;
    try expectError(error.InvalidRuntimeImage, check(&bytes, &disagreeing));
    var far = load_header();
    far.vaddr = 0x1_0000_1000;
    try expectError(error.InvalidRuntimeImage, check(&bytes, &far));
    var huge = load_header();
    huge.memsz = 0x1_0000_0000;
    try expectError(error.InvalidRuntimeImage, check(&bytes, &huge));
}

fn change_section_header_size(header: *elf.Elf64.Ehdr) void {
    header.shentsize = 40;
}

//
// Checks __read_runtime_image_section reads a section header, allows a NOBITS section past the
// end of the file, and refuses an index past the table, a wrong header size and a section whose
// bytes run past the file.
//
test "__read_runtime_image_section reads one section header" {
    const gpa = std.testing.allocator;
    const bytes = try build_image(gpa, usual_image);
    defer gpa.free(bytes);
    const header = try runtime_image.__read_runtime_image_struct(elf.Elf64.Ehdr, bytes, 0);
    const read = runtime_image.__read_runtime_image_section;

    try expectEqual(.STRTAB, (try read(bytes, &header, 1)).type);
    try expectEqual(.NOBITS, (try read(bytes, &header, 3)).type);
    try expectEqual(.SYMTAB, (try read(bytes, &header, 4)).type);
    try expectError(error.InvalidRuntimeImage, read(bytes, &header, 5));

    var wrong_size = header;
    change_section_header_size(&wrong_size);
    try expectError(error.InvalidRuntimeImage, read(bytes, &wrong_size, 1));

    const sections_offset: usize = @intCast(header.shoff);
    const strings_size_offset = sections_offset + @sizeOf(elf.Elf64.Shdr) + 32;
    const changed = try gpa.dupe(u8, bytes);
    defer gpa.free(changed);
    std.mem.writeInt(u64, changed[strings_size_offset..][0..8], 0x7FFF_FFFF, .little);
    try expectError(error.InvalidRuntimeImage, read(changed, &header, 1));
    std.mem.writeInt(u64, changed[strings_size_offset - 8 ..][0..8], 0x7FFF_FFFF, .little);
    try expectError(error.InvalidRuntimeImage, read(changed, &header, 1));
}

//
// Reads the symbols of `test_image` with __read_runtime_image_symbols and returns how many there
// are.
//
fn read_symbols(gpa: Allocator, test_image: TestImage) !u32 {
    const bytes = try build_image(gpa, test_image);
    defer gpa.free(bytes);
    const header = try runtime_image.__read_runtime_image_struct(elf.Elf64.Ehdr, bytes, 0);
    var symbols: std.StringHashMapUnmanaged(u64) = .empty;
    defer symbols.deinit(gpa);
    try runtime_image.__read_runtime_image_symbols(gpa, bytes, &header, &symbols);
    return symbols.count();
}

//
// Checks __read_runtime_image_symbols adds the defined global symbols and refuses an image with
// no symbol table, two of them, a table linked to a section that is not a string table, and a
// symbol whose name is empty.
//
test "__read_runtime_image_symbols reads the defined global symbols" {
    const gpa = std.testing.allocator;
    try expectEqual(2, try read_symbols(gpa, usual_image));

    var none = usual_image;
    none.symbol_table_count = 0;
    try expectError(error.InvalidRuntimeImage, read_symbols(gpa, none));
    var two = usual_image;
    two.symbol_table_count = 2;
    try expectError(error.InvalidRuntimeImage, read_symbols(gpa, two));
    var wrong_link = usual_image;
    wrong_link.string_table_type = .RELA;
    try expectError(error.InvalidRuntimeImage, read_symbols(gpa, wrong_link));
    var empty_name = usual_image;
    empty_name.symbols = &.{
        .{
            .name = "",
            .value = 0x2000,
        },
    };
    try expectError(error.InvalidRuntimeImage, read_symbols(gpa, empty_name));
}

//
// Calls __read_runtime_image_symbols with the allocator checkAllAllocationFailures gives.
//
fn symbols_example(gpa: Allocator) !void {
    _ = try read_symbols(gpa, usual_image);
}

//
// Checks __read_runtime_image_symbols leaks nothing when an allocation fails.
//
test "__read_runtime_image_symbols frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, symbols_example, .{});
}

//
// Checks __read_runtime_image_symbols_name reads a zero-terminated name and refuses an empty
// one, an offset past the table and a name with no zero byte.
//
test "__read_runtime_image_symbols_name reads one name" {
    const strings = "\x00jsn_add\x00jsn_sub";
    const read = runtime_image.__read_runtime_image_symbols_name;
    try expectEqualStrings("jsn_add", try read(strings, 1));
    try expectEqualStrings("add", try read(strings, 5));
    try expectError(error.InvalidRuntimeImage, read(strings, 0));
    try expectError(error.InvalidRuntimeImage, read(strings, 9));
    try expectError(error.InvalidRuntimeImage, read(strings, 100));
}

//
// Reads the relocations of `test_image` with __read_runtime_image_relocations and returns how
// many there are.
//
fn read_relocations(gpa: Allocator, test_image: TestImage) !usize {
    const bytes = try build_image(gpa, test_image);
    defer gpa.free(bytes);
    const header = try runtime_image.__read_runtime_image_struct(elf.Elf64.Ehdr, bytes, 0);
    const segments = try runtime_image.__read_runtime_image_segments(gpa, bytes, &header);
    defer gpa.free(segments);
    var processor: @import("target.zig").Processor = .x86_64;
    if (test_image.machine == .AARCH64) {
        processor = .aarch64;
    }
    const relocations = try runtime_image.__read_runtime_image_relocations(
        gpa,
        bytes,
        &header,
        processor,
        segments,
    );
    defer gpa.free(relocations);
    var index: usize = 1;
    while (index < relocations.len) : (index += 1) {
        try expect(relocations[index - 1].address < relocations[index].address);
    }
    return relocations.len;
}

//
// Checks __read_runtime_image_relocations reads RELATIVE relocations in address order, skips a
// relocation section that is not allocated, and refuses a REL section, another relocation type
// and a slot outside a writable segment.
//
test "__read_runtime_image_relocations reads the RELATIVE relocations" {
    const gpa = std.testing.allocator;
    try expectEqual(2, try read_relocations(gpa, usual_image));

    var not_allocated = usual_image;
    not_allocated.relocation_section_is_allocated = false;
    try expectEqual(0, try read_relocations(gpa, not_allocated));

    var rel = usual_image;
    rel.relocation_section_type = .REL;
    try expectError(error.InvalidRuntimeImage, read_relocations(gpa, rel));

    var aarch64_type_on_x86_64 = usual_image;
    aarch64_type_on_x86_64.relocations = &.{
        .{
            .address = 0x3000,
            .addend = 0,
            .type = @intFromEnum(elf.R_AARCH64.RELATIVE),
        },
    };
    try expectError(error.InvalidRuntimeImage, read_relocations(gpa, aarch64_type_on_x86_64));

    var in_code = usual_image;
    in_code.relocations = &.{
        .{
            .address = 0x2000,
            .addend = 0,
        },
    };
    try expectError(error.InvalidRuntimeImage, read_relocations(gpa, in_code));
}

//
// Calls __read_runtime_image_relocations with the allocator checkAllAllocationFailures gives.
//
fn relocations_example(gpa: Allocator) !void {
    _ = try read_relocations(gpa, usual_image);
}

//
// Checks __read_runtime_image_relocations leaks nothing when an allocation fails.
//
test "__read_runtime_image_relocations frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, relocations_example, .{});
}

//
// Checks __is_writable_slot accepts an aligned slot inside the file bytes of a writable segment
// and refuses one in a read-only segment, one past the file bytes, one that runs past them, a
// misaligned one and one in no segment.
//
test "__is_writable_slot accepts only slots inside writable file bytes" {
    const segments = [_]runtime_image.Segment{
        .{
            .file_offset = 0x1000,
            .file_size = 0x100,
            .address = 0x1000,
            .memory_size = 0x100,
            .is_writable = false,
            .is_executable = true,
            .alignment = 0x1000,
        },
        .{
            .file_offset = 0x2000,
            .file_size = 0x14,
            .address = 0x2000,
            .memory_size = 0x1000,
            .is_writable = true,
            .is_executable = false,
            .alignment = 0x1000,
        },
    };
    try expect(runtime_image.__is_writable_slot(&segments, 0x2000));
    try expect(runtime_image.__is_writable_slot(&segments, 0x2008));
    try expect(!runtime_image.__is_writable_slot(&segments, 0x2010));
    try expect(!runtime_image.__is_writable_slot(&segments, 0x2004));
    try expect(!runtime_image.__is_writable_slot(&segments, 0x2018));
    try expect(!runtime_image.__is_writable_slot(&segments, 0x1000));
    try expect(!runtime_image.__is_writable_slot(&segments, 0x5000));
}

//
// Checks __relocation_is_before orders relocations by address.
//
test "__relocation_is_before orders by address" {
    const low: runtime_image.Relocation = .{
        .address = 0x10,
        .addend = 5,
    };
    const high: runtime_image.Relocation = .{
        .address = 0x20,
        .addend = 1,
    };
    try expect(runtime_image.__relocation_is_before({}, low, high));
    try expect(!runtime_image.__relocation_is_before({}, high, low));
    try expect(!runtime_image.__relocation_is_before({}, low, low));
}
