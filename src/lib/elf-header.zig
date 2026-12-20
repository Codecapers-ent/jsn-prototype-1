//
// Encodes the headers of a Linux ELF executable for x86_64 or aarch64: the file header, one
// PT_LOAD program header per segment the linker lays out and a PT_GNU_STACK header that keeps the
// stack from being executable, and for a program that loads native libraries with node:ffi the
// PT_PHDR, PT_INTERP and PT_DYNAMIC headers of a dynamically linked executable. It fills in the
// header types of std.elf the way Zig's own ELF linker (src/link/Elf2.zig) does for an
// executable that is not position independent.
//

const std = @import("std");
const builtin = @import("builtin");
const executable_module = @import("executable.zig");
const target = @import("target.zig");

const assert = std.debug.assert;
const elf = std.elf;
const Processor = target.Processor;
const Segment = executable_module.Segment;

//
// The address the kernel maps the start of the file to. 0x400000 is where x86_64 and aarch64
// Linux linkers put the first segment of an executable that is not position independent, well
// above the low pages the kernel refuses to map.
//
pub const base_address: u64 = 0x400000;

//
// Returns the page size the segments are laid out on: 4 KiB on x86_64, and on aarch64 64 KiB, the
// largest page size aarch64 Linux uses, so the same file loads whatever page size the kernel has.
//
pub fn page_size(processor: Processor) u64 {
    switch (processor) {
        .x86_64 => {
            return 0x1000;
        },
        .aarch64 => {
            return 0x10000;
        },
    }
}

//
// The headers are written by copying the native structs, so the compiler must run on a
// little-endian machine, as the target is, and the structs must have the sizes the ELF
// specification gives.
//
comptime {
    assert(builtin.cpu.arch.endian() == .little);
    assert(@sizeOf(elf.Elf64.Ehdr) == 64);
    assert(@sizeOf(elf.Elf64.Phdr) == 56);
    assert(base_address % 0x10000 == 0);
}

//
// Returns the size of the headers for `segment_count` segments: the file header, then a program
// header for each segment and the PT_GNU_STACK header.
//
pub fn headers_size(segment_count: u32) u32 {
    assert(segment_count >= 1);
    const size: u32 = @sizeOf(elf.Elf64.Ehdr) + (segment_count + 1) * @sizeOf(elf.Elf64.Phdr);
    assert(size > @sizeOf(elf.Elf64.Ehdr));
    return size;
}

//
// What a dynamically linked executable adds to its program headers, as elf-dynamic.zig lays
// them out: the interpreter's path and the dynamic section, as distances from the base
// address, which are also file offsets.
//
pub const DynamicProgram = struct {
    //
    // The interpreter's path, zero-terminated, in the first segment.
    //
    interpreter_offset: u64,
    interpreter_size: u64,

    //
    // The dynamic section, in the data segment.
    //
    dynamic_offset: u64,
    dynamic_size: u64,
};

//
// Returns the size of the program headers of a dynamically linked executable with
// `segment_count` segments, before the tables elf-dynamic.zig puts after them: the file
// header, then PT_PHDR, PT_INTERP, a PT_LOAD for each segment, PT_DYNAMIC and PT_GNU_STACK.
//
pub fn dynamic_headers_size(segment_count: u32) u32 {
    assert(segment_count >= 1);
    return @sizeOf(elf.Elf64.Ehdr) + (segment_count + 4) * @sizeOf(elf.Elf64.Phdr);
}

//
// Writes into `buffer`, exactly headers_size(segments.len) bytes, the headers of an executable
// for `processor` with `segments`, whose first instruction is at `entry_address`. The first
// segment must start at the start of the file, so the headers are in memory too.
//
pub fn write_headers(
    buffer: []u8,
    processor: Processor,
    segments: []const Segment,
    entry_address: u64,
) void {
    assert(buffer.len == headers_size(@intCast(segments.len)));
    __write_headers(buffer, processor, segments, entry_address, null);
}

//
// Writes the headers of a dynamically linked executable, as write_headers does with the
// program headers dynamic_headers_size counts, into the first dynamic_headers_size bytes of
// `buffer`. The interpreter's path and the dynamic tables are elf-dynamic.zig's to write.
//
pub fn write_dynamic_headers(
    buffer: []u8,
    processor: Processor,
    segments: []const Segment,
    entry_address: u64,
    dynamic: DynamicProgram,
) void {
    assert(buffer.len >= dynamic_headers_size(@intCast(segments.len)));
    __write_headers(buffer, processor, segments, entry_address, dynamic);
}

fn __write_headers(
    buffer: []u8,
    processor: Processor,
    segments: []const Segment,
    entry_address: u64,
    dynamic: ?DynamicProgram,
) void {
    assert(segments[0].file_offset == 0);
    assert(entry_address >= base_address + @sizeOf(elf.Elf64.Ehdr));

    var identification = [_]u8{0} ** elf.EI.NIDENT;
    @memcpy(identification[0..elf.MAGIC.len], elf.MAGIC);
    identification[elf.EI.CLASS] = @intFromEnum(elf.CLASS.@"64");
    identification[elf.EI.DATA] = @intFromEnum(elf.DATA.@"2LSB");
    identification[elf.EI.VERSION] = 1;
    identification[elf.EI.OSABI] = @intFromEnum(elf.OSABI.NONE);
    var machine: elf.EM = undefined;
    switch (processor) {
        .x86_64 => {
            machine = .X86_64;
        },
        .aarch64 => {
            machine = .AARCH64;
        },
    }
    var header_count: usize = segments.len + 1;
    if (dynamic != null) {
        header_count = segments.len + 4;
    }

    const file_header: elf.Elf64.Ehdr = .{
        .ident = identification,
        .type = .EXEC,
        .machine = machine,
        .version = 1,
        .entry = entry_address,
        .phoff = @sizeOf(elf.Elf64.Ehdr),
        .shoff = 0,
        .flags = 0,
        .ehsize = @sizeOf(elf.Elf64.Ehdr),
        .phentsize = @sizeOf(elf.Elf64.Phdr),
        .phnum = @intCast(header_count),
        .shentsize = @sizeOf(elf.Elf64.Shdr),
        .shnum = 0,
        .shstrndx = elf.SHN_UNDEF,
    };
    @memcpy(buffer[0..@sizeOf(elf.Elf64.Ehdr)], std.mem.asBytes(&file_header));
    var offset: usize = @sizeOf(elf.Elf64.Ehdr);
    const alignment = page_size(processor);
    if (dynamic) |program| {
        //
        // PT_PHDR and PT_INTERP come before every PT_LOAD, as the ELF specification asks, so
        // the dynamic loader finds them first.
        //
        const table_size = header_count * @sizeOf(elf.Elf64.Phdr);
        __write_program_header(buffer, &offset, .{
            .type = .PHDR,
            .flags = .{ .R = true },
            .offset = @sizeOf(elf.Elf64.Ehdr),
            .vaddr = base_address + @sizeOf(elf.Elf64.Ehdr),
            .paddr = base_address + @sizeOf(elf.Elf64.Ehdr),
            .filesz = table_size,
            .memsz = table_size,
            .@"align" = 8,
        });
        __write_program_header(buffer, &offset, .{
            .type = .INTERP,
            .flags = .{ .R = true },
            .offset = program.interpreter_offset,
            .vaddr = base_address + program.interpreter_offset,
            .paddr = base_address + program.interpreter_offset,
            .filesz = program.interpreter_size,
            .memsz = program.interpreter_size,
            .@"align" = 1,
        });
    }
    for (segments) |segment| {
        assert(segment.address % alignment == segment.file_offset % alignment);
        __write_program_header(buffer, &offset, .{
            .type = .LOAD,
            .flags = .{
                .R = true,
                .W = segment.is_writable,
                .X = segment.is_executable,
            },
            .offset = segment.file_offset,
            .vaddr = segment.address,
            .paddr = segment.address,
            .filesz = segment.file_size,
            .memsz = segment.memory_size,
            .@"align" = alignment,
        });
    }
    if (dynamic) |program| {
        __write_program_header(buffer, &offset, .{
            .type = .DYNAMIC,
            .flags = .{ .R = true, .W = true },
            .offset = program.dynamic_offset,
            .vaddr = base_address + program.dynamic_offset,
            .paddr = base_address + program.dynamic_offset,
            .filesz = program.dynamic_size,
            .memsz = program.dynamic_size,
            .@"align" = 8,
        });
    }
    __write_program_header(buffer, &offset, .{
        .type = .GNU_STACK,
        .flags = .{
            .R = true,
            .W = true,
        },
        .offset = 0,
        .vaddr = 0,
        .paddr = 0,
        .filesz = 0,
        .memsz = 0,
        .@"align" = 16,
    });
    assert(offset == @sizeOf(elf.Elf64.Ehdr) + header_count * @sizeOf(elf.Elf64.Phdr));
}

fn __write_program_header(buffer: []u8, offset: *usize, header: elf.Elf64.Phdr) void {
    @memcpy(buffer[offset.*..][0..@sizeOf(elf.Elf64.Phdr)], std.mem.asBytes(&header));
    offset.* += @sizeOf(elf.Elf64.Phdr);
}

test {
    _ = @import("elf-header.test.zig");
}
