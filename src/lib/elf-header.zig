//
// Encodes the headers of a static Linux ELF executable for x86_64 or aarch64: the file header,
// one PT_LOAD program header per segment the linker lays out and a PT_GNU_STACK header that keeps
// the stack from being executable. It fills in the header types of std.elf the way Zig's own ELF
// linker (src/link/Elf2.zig) does for an executable that is not position independent.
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
    assert(segments[0].file_offset == 0);
    assert(entry_address >= base_address + buffer.len);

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
        .phnum = @intCast(segments.len + 1),
        .shentsize = @sizeOf(elf.Elf64.Shdr),
        .shnum = 0,
        .shstrndx = elf.SHN_UNDEF,
    };
    @memcpy(buffer[0..@sizeOf(elf.Elf64.Ehdr)], std.mem.asBytes(&file_header));
    var offset: usize = @sizeOf(elf.Elf64.Ehdr);
    const alignment = page_size(processor);
    for (segments) |segment| {
        assert(segment.address % alignment == segment.file_offset % alignment);
        const program_header: elf.Elf64.Phdr = .{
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
        };
        @memcpy(buffer[offset..][0..@sizeOf(elf.Elf64.Phdr)], std.mem.asBytes(&program_header));
        offset += @sizeOf(elf.Elf64.Phdr);
    }
    const stack_header: elf.Elf64.Phdr = .{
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
    };
    @memcpy(buffer[offset..][0..@sizeOf(elf.Elf64.Phdr)], std.mem.asBytes(&stack_header));
    assert(offset + @sizeOf(elf.Elf64.Phdr) == buffer.len);
}

test {
    _ = @import("elf-header.test.zig");
}
