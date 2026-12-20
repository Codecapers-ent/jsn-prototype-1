//
// Tests elf-dynamic.zig: the read-only tables of a dynamically linked Linux executable and the
// dynamic section that points at them, read back as the dynamic loader reads them.
//

const std = @import("std");
const elf_dynamic = @import("elf-dynamic.zig");
const os_imports = @import("os-imports.zig");

const testing = std.testing;

fn read64(bytes: []const u8, offset: u64) u64 {
    return std.mem.readInt(u64, bytes[offset..][0..8], .little);
}

fn read32(bytes: []const u8, offset: u64) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

test "the tables name each import with a relocation into the imports table" {
    const tables = elf_dynamic.plan_tables(.x86_64, 64 + 7 * 56);
    try testing.expectEqual(@as(u64, 64 + 7 * 56), tables.interpreter_offset);
    try testing.expectEqual(@as(u64, "/lib64/ld-linux-x86-64.so.2".len + 1), tables.interpreter_size);
    try testing.expect(tables.symbols_offset % 8 == 0);
    try testing.expect(tables.hash_offset % 8 == 0);
    try testing.expect(tables.relocations_offset % 8 == 0);
    var headers: [2048]u8 = undefined;
    @memset(&headers, 0xAA);
    const imports_address: u64 = 0x800000;
    elf_dynamic.write_tables(&headers, .x86_64, tables, imports_address);
    try testing.expectEqualStrings(
        "/lib64/ld-linux-x86-64.so.2",
        std.mem.sliceTo(headers[tables.interpreter_offset..], 0),
    );
    for (os_imports.linux_imports, 0..) |name, index| {
        const symbol = tables.symbols_offset + (index + 1) * 24;
        const name_offset = read32(&headers, symbol);
        try testing.expectEqualStrings(name, std.mem.sliceTo(headers[tables.strings_offset + name_offset ..], 0));
        try testing.expectEqual(@as(u8, 0x12), headers[symbol + 4]);
        try testing.expectEqual(@as(u64, 0), read64(&headers, symbol + 8));
        const relocation = tables.relocations_offset + index * 24;
        try testing.expectEqual(imports_address + index * 8, read64(&headers, relocation));
        try testing.expectEqual(((index + 1) << 32) | 6, read64(&headers, relocation + 8));
    }
    try testing.expectEqual(@as(u32, 1), read32(&headers, tables.hash_offset));
    try testing.expectEqual(@as(u32, 5), read32(&headers, tables.hash_offset + 4));
    try testing.expectEqual(@as(u32, 4), read32(&headers, tables.hash_offset + 8));
    try testing.expectEqual(@as(u32, 0), read32(&headers, tables.hash_offset + 12));
    try testing.expectEqual(@as(u32, 3), read32(&headers, tables.hash_offset + 12 + 4 * 4));
    try testing.expectEqual(@as(u32, 0), read32(&headers, tables.symbols_offset));

    const aarch64 = elf_dynamic.plan_tables(.aarch64, 100);
    try testing.expectEqual(@as(u64, 104), aarch64.interpreter_offset);
    elf_dynamic.write_tables(&headers, .aarch64, aarch64, imports_address);
    try testing.expectEqualStrings("/lib/ld-linux-aarch64.so.1", std.mem.sliceTo(headers[aarch64.interpreter_offset..], 0));
    try testing.expectEqual((@as(u64, 1) << 32) | 1025, read64(&headers, aarch64.relocations_offset + 8));
}

test "the dynamic section needs the C library and points at the tables" {
    const tables = elf_dynamic.plan_tables(.x86_64, 456);
    var data: [elf_dynamic.data_size]u8 = undefined;
    @memset(&data, 0xAA);
    const base: u64 = 0x400000;
    elf_dynamic.write_data(&data, base, tables);
    for (0..os_imports.linux_imports.len) |index| {
        try testing.expectEqual(@as(u64, 0), read64(&data, index * 8));
    }
    const entries = data[elf_dynamic.imports_size..];
    try testing.expectEqual(@as(u64, 1), read64(entries, 0));
    try testing.expectEqual(@as(u64, 1), read64(entries, 8));
    try testing.expectEqual(@as(u64, 1), read64(entries, 16));
    try testing.expectEqual(@as(u64, 1 + "libc.so.6".len + 1), read64(entries, 24));
    var found_hash = false;
    var found_rela = false;
    var offset: u64 = 0;
    while (offset < elf_dynamic.dynamic_size) : (offset += 16) {
        const kind = read64(entries, offset);
        const value = read64(entries, offset + 8);
        if (kind == 4) {
            found_hash = true;
            try testing.expectEqual(base + tables.hash_offset, value);
        }
        if (kind == 7) {
            found_rela = true;
            try testing.expectEqual(base + tables.relocations_offset, value);
        }
        if (kind == 30) {
            try testing.expectEqual(@as(u64, 8), value);
        }
    }
    try testing.expect(found_hash and found_rela);
    try testing.expectEqual(@as(u64, 0), read64(entries, elf_dynamic.dynamic_size - 16));
}
