//
// Encodes the headers of a static Linux x86_64 ELF executable with one loadable segment, using
// the header types of std.elf the way Zig's own ELF linker (src/link/Elf2.zig) fills them in.
//

const std = @import("std");
const builtin = @import("builtin");

const assert = std.debug.assert;
const elf = std.elf;

//
// The address the kernel maps the start of the file to. 0x400000 is where x86_64 Linux linkers
// put the first segment of an executable that is not position independent, well above the low
// pages the kernel refuses to map.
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
    assert(base_address % page_size == 0);
}

//
// The page size of x86_64 Linux. A loadable segment's file offset and address must agree modulo
// this size.
//
const page_size = 0x1000;

//
// Encodes the ELF file header and the program header for an executable of `file_size` bytes whose
// first instruction is at `entry_address`. The one program header maps the whole file, readable
// and executable, at base_address, so the code and the strings it writes are all in memory.
//
pub fn encode_headers(file_size: u64, entry_address: u64) [headers_size]u8 {
    assert(file_size > headers_size);
    assert(entry_address >= base_address + headers_size);
    assert(entry_address < base_address + file_size);

    var identification = [_]u8{0} ** elf.EI.NIDENT;
    @memcpy(identification[0..elf.MAGIC.len], elf.MAGIC);
    identification[elf.EI.CLASS] = @intFromEnum(elf.CLASS.@"64");
    identification[elf.EI.DATA] = @intFromEnum(elf.DATA.@"2LSB");
    identification[elf.EI.VERSION] = 1;
    identification[elf.EI.OSABI] = @intFromEnum(elf.OSABI.NONE);

    const file_header: elf.Elf64.Ehdr = .{
        .ident = identification,
        .type = .EXEC,
        .machine = .X86_64,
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
        .@"align" = page_size,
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
