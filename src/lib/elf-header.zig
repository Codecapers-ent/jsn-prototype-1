//
// Encodes the headers of a static Linux ELF executable for x86_64 or aarch64 with one loadable
// segment, using the header types of std.elf the way Zig's own ELF linker (src/link/Elf2.zig)
// fills them in.
//

const std = @import("std");
const builtin = @import("builtin");
const target = @import("target.zig");

const assert = std.debug.assert;
const elf = std.elf;
const Processor = target.Processor;

//
// The address the kernel maps the start of the file to. 0x400000 is where x86_64 and aarch64
// Linux linkers put the first segment of an executable that is not position independent, well
// above the low pages the kernel refuses to map.
//
pub const base_address: u64 = 0x400000;

//
// The size of the file header plus the one program header, which come first in the file. The
// code starts right after them.
//
pub const headers_size: u32 = @sizeOf(elf.Elf64.Ehdr) + @sizeOf(elf.Elf64.Phdr);

//
// The headers are written by copying the native structs, so the compiler must run on a
// little-endian machine, as the target is, and the structs must have the sizes the ELF
// specification gives.
//
comptime {
    assert(builtin.cpu.arch.endian() == .little);
    assert(@sizeOf(elf.Elf64.Ehdr) == 64);
    assert(@sizeOf(elf.Elf64.Phdr) == 56);
    assert(base_address % segment_alignment == 0);
}

//
// The alignment of the loadable segment: 64 KiB, the largest page size aarch64 Linux uses, so the
// same file loads whatever page size the kernel has. The segment's file offset and address must
// agree modulo the page size, and they do modulo this larger size too.
//
const segment_alignment = 0x10000;

//
// Encodes the ELF file header and the program header for an executable for `processor` of
// `file_size` bytes whose first instruction is at `entry_address`. The one program header maps
// the whole file, readable and executable, at base_address, so the code and the strings it writes
// are all in memory.
//
pub fn encode_headers(processor: Processor, file_size: u64, entry_address: u64) [headers_size]u8 {
    assert(file_size > headers_size);
    assert(entry_address >= base_address + headers_size);
    assert(entry_address < base_address + file_size);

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
        .phnum = 1,
        .shentsize = @sizeOf(elf.Elf64.Shdr),
        .shnum = 0,
        .shstrndx = elf.SHN_UNDEF,
    };
    const program_header: elf.Elf64.Phdr = .{
        .type = .LOAD,
        .flags = .{
            .R = true,
            .X = true,
        },
        .offset = 0,
        .vaddr = base_address,
        .paddr = base_address,
        .filesz = file_size,
        .memsz = file_size,
        .@"align" = segment_alignment,
    };

    var bytes: [headers_size]u8 = undefined;
    @memcpy(bytes[0..@sizeOf(elf.Elf64.Ehdr)], std.mem.asBytes(&file_header));
    @memcpy(bytes[@sizeOf(elf.Elf64.Ehdr)..], std.mem.asBytes(&program_header));
    assert(std.mem.eql(u8, bytes[0..elf.MAGIC.len], elf.MAGIC));
    return bytes;
}

test {
    _ = @import("elf-header.test.zig");
}
