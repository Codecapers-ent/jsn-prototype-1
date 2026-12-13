//
// Tests encode_headers by reading its bytes back with std.elf's own reader, which checks the magic
// bytes, class, byte order and version, and then checking every field the kernel uses to load the
// executable.
//

const std = @import("std");
const elf_header = @import("elf-header.zig");
const target = @import("target.zig");

const elf = std.elf;
const expectEqual = std.testing.expectEqual;

//
// Checks the file header names a static executable for each processor with one program header,
// and the program header maps the whole file readable and executable at base_address, aligned to
// 64 KiB.
//
test "encode_headers gives headers std.elf reads back" {
    try expect_headers(.x86_64, elf.EM.X86_64);
    try expect_headers(.aarch64, elf.EM.AARCH64);
}

//
// Encodes the headers for `processor` and checks every field the kernel reads, with `machine` the
// machine the file header must name.
//
fn expect_headers(processor: target.Processor, machine: elf.EM) !void {
    const file_size = 300;
    const entry_address = elf_header.base_address + elf_header.headers_size + 12;
    const bytes = elf_header.encode_headers(processor, file_size, entry_address);

    var reader: std.Io.Reader = .fixed(&bytes);
    const header = try elf.Header.read(&reader);
    try expectEqual(true, header.is_64);
    try expectEqual(std.builtin.Endian.little, header.endian);
    try expectEqual(elf.ET.EXEC, header.type);
    try expectEqual(machine, header.machine);
    try expectEqual(entry_address, header.entry);
    try expectEqual(64, header.phoff);
    try expectEqual(56, header.phentsize);
    try expectEqual(1, header.phnum);
    try expectEqual(0, header.shnum);

    var program_headers = header.iterateProgramHeadersBuffer(&bytes);
    const program_header = (try program_headers.next()).?;
    try expectEqual(elf.PT_LOAD, program_header.p_type);
    try expectEqual(elf.PF_R | elf.PF_X, program_header.p_flags);
    try expectEqual(0, program_header.p_offset);
    try expectEqual(elf_header.base_address, program_header.p_vaddr);
    try expectEqual(file_size, program_header.p_filesz);
    try expectEqual(file_size, program_header.p_memsz);
    try expectEqual(0x10000, program_header.p_align);
    try expectEqual(null, try program_headers.next());
}
