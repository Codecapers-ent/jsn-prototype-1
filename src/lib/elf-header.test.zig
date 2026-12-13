//
// Tests write_headers by reading its bytes back with std.elf's own structs and checking every
// field the kernel uses to load the executable.
//

const std = @import("std");
const elf_header = @import("elf-header.zig");
const executable_module = @import("executable.zig");

const elf = std.elf;
const testing = std.testing;
const Segment = executable_module.Segment;

//
// A text segment and a writable segment with zeros after its file bytes.
//
const segments = [_]Segment{
    .{
        .name = "text",
        .file_offset = 0,
        .file_size = 0x10000,
        .address = elf_header.base_address,
        .memory_size = 0x10000,
        .is_writable = false,
        .is_executable = true,
    },
    .{
        .name = "data",
        .file_offset = 0x10000,
        .file_size = 0x20,
        .address = elf_header.base_address + 0x10000,
        .memory_size = 0x10000,
        .is_writable = true,
        .is_executable = false,
    },
};

test "page_size is 4 KiB on x86_64 and 64 KiB on aarch64" {
    try testing.expectEqual(@as(u64, 0x1000), elf_header.page_size(.x86_64));
    try testing.expectEqual(@as(u64, 0x10000), elf_header.page_size(.aarch64));
}

test "headers_size counts a program header per segment and the stack header" {
    try testing.expectEqual(@as(u32, 64 + 3 * 56), elf_header.headers_size(2));
}

test "write_headers maps each segment and starts at the entry address" {
    var buffer: [64 + 3 * 56]u8 = undefined;
    inline for (.{ .x86_64, .aarch64 }, .{ elf.EM.X86_64, elf.EM.AARCH64 }) |processor, machine| {
        elf_header.write_headers(&buffer, processor, &segments, elf_header.base_address + 0x100);
        const file_header = std.mem.bytesToValue(elf.Elf64.Ehdr, buffer[0..64]);
        try testing.expectEqualSlices(u8, elf.MAGIC, file_header.ident[0..4]);
        try testing.expectEqual(elf.ET.EXEC, file_header.type);
        try testing.expectEqual(machine, file_header.machine);
        try testing.expectEqual(elf_header.base_address + 0x100, file_header.entry);
        try testing.expectEqual(@as(u16, 3), file_header.phnum);
        const text = std.mem.bytesToValue(elf.Elf64.Phdr, buffer[64..][0..56]);
        try testing.expectEqual(elf.PT.LOAD, text.type);
        try testing.expect(text.flags.X);
        try testing.expect(!text.flags.W);
        try testing.expectEqual(elf_header.page_size(processor), text.@"align");
        const data = std.mem.bytesToValue(elf.Elf64.Phdr, buffer[120..][0..56]);
        try testing.expect(data.flags.W);
        try testing.expect(!data.flags.X);
        try testing.expectEqual(@as(u64, 0x20), data.filesz);
        try testing.expectEqual(@as(u64, 0x10000), data.memsz);
        try testing.expectEqual(elf_header.base_address + 0x10000, data.vaddr);
        const stack = std.mem.bytesToValue(elf.Elf64.Phdr, buffer[176..][0..56]);
        try testing.expectEqual(elf.PT.GNU_STACK, stack.type);
        try testing.expect(!stack.flags.X);
    }
}
