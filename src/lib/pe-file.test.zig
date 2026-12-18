//
// Tests the PE writer by reading its headers back the way the Windows loader reads them: the DOS
// header to the PE signature, the COFF file header, the PE32+ optional header and each section
// header, and by walking the import directory to each library and the hint/name entry of each
// function, in import lookup table order.
//

const std = @import("std");
const executable_module = @import("executable.zig");
const os_imports = @import("os-imports.zig");
const pe_file = @import("pe-file.zig");

const coff = std.coff;
const testing = std.testing;
const Segment = executable_module.Segment;

//
// The text segment with the headers, a writable segment and the data segment with its zeros.
//
const segments = [_]Segment{
    .{
        .name = ".text",
        .file_offset = 0,
        .file_size = 0x3000,
        .address = pe_file.base_address,
        .memory_size = 0x3000,
        .is_writable = false,
        .is_executable = true,
    },
    .{
        .name = ".rtdata",
        .file_offset = 0x4000,
        .file_size = 0x10,
        .address = pe_file.base_address + 0x4000,
        .memory_size = 0x1000,
        .is_writable = true,
        .is_executable = false,
    },
    .{
        .name = ".data",
        .file_offset = 0x5000,
        .file_size = 0x234,
        .address = pe_file.base_address + 0x5000,
        .memory_size = 0x3000,
        .is_writable = true,
        .is_executable = false,
    },
};

test "write_headers describes a fixed-base console program with a section per segment" {
    var buffer: [pe_file.headers_size]u8 = undefined;
    pe_file.write_headers(&buffer, &segments, .{
        .entry_rva = 0x1000,
        .imports_rva = 0x5040,
    });
    try testing.expectEqualSlices(u8, "MZ", buffer[0..2]);
    const pe_offset = std.mem.readInt(u32, buffer[0x3c..0x40], .little);
    try testing.expectEqualSlices(u8, "PE\x00\x00", buffer[pe_offset..][0..4]);
    const header = std.mem.bytesToValue(coff.Header, buffer[pe_offset + 4 ..][0..20]);
    try testing.expectEqual(coff.IMAGE.FILE.MACHINE.AMD64, header.machine);
    try testing.expectEqual(@as(u16, 3), header.number_of_sections);
    try testing.expect(header.flags.RELOCS_STRIPPED);
    const optional_offset = pe_offset + 24;
    const optional = std.mem.bytesToValue(
        coff.OptionalHeader.@"PE32+",
        buffer[optional_offset..][0..112],
    );
    try testing.expectEqual(@as(u32, 0x1000), optional.standard.address_of_entry_point);
    try testing.expectEqual(pe_file.base_address, optional.image_base);
    try testing.expectEqual(@as(u32, 0x8000), optional.size_of_image);
    try testing.expect(!optional.dll_flags.DYNAMIC_BASE);
    try testing.expect(optional.dll_flags.NX_COMPAT);
    try testing.expectEqual(@as(u64, 16 * 1024 * 1024), pe_file.stack_reserve);
    try testing.expectEqual(pe_file.stack_reserve, optional.size_of_stack_reserve);
    try testing.expectEqual(@as(u32, 0x2000), optional.standard.size_of_code);
    try testing.expectEqual(@as(u32, 0x600), optional.standard.size_of_initialized_data);
    const directories_offset = optional_offset + 112;
    const import_directory = std.mem.bytesToValue(
        coff.ImageDataDirectory,
        buffer[directories_offset + 8 ..][0..8],
    );
    try testing.expectEqual(@as(u32, 0x5040), import_directory.virtual_address);
    const directory_size: u32 = @intCast((os_imports.windows_libraries.len + 1) * 20);
    try testing.expectEqual(directory_size, import_directory.size);

    const sections_offset = directories_offset + 16 * 8;
    const text = std.mem.bytesToValue(coff.SectionHeader, buffer[sections_offset..][0..40]);
    try testing.expectEqualSlices(u8, ".text\x00\x00\x00", &text.name);
    try testing.expectEqual(@as(u32, 0x1000), text.virtual_address);
    try testing.expectEqual(@as(u32, 0x3000), text.virtual_size);
    try testing.expectEqual(@as(u32, 0x2000), text.size_of_raw_data);
    try testing.expectEqual(@as(u32, 0x1000), text.pointer_to_raw_data);
    try testing.expect(text.flags.MEM_EXECUTE);
    const runtime_data = std.mem.bytesToValue(
        coff.SectionHeader,
        buffer[sections_offset + 40 ..][0..40],
    );
    try testing.expectEqual(@as(u32, 0x1000), runtime_data.virtual_size);
    try testing.expectEqual(@as(u32, 0x200), runtime_data.size_of_raw_data);
    try testing.expect(runtime_data.flags.MEM_WRITE);
    const data = std.mem.bytesToValue(coff.SectionHeader, buffer[sections_offset + 80 ..][0..40]);
    try testing.expectEqual(@as(u32, 0x3000), data.virtual_size);
    try testing.expectEqual(@as(u32, 0x5000), data.pointer_to_raw_data);
}

test "write_imports names every library and function the runtime imports" {
    var area: [pe_file.imports_size]u8 = undefined;
    const area_rva: u32 = 0x5040;
    pe_file.write_imports(&area, area_rva);
    for (os_imports.windows_libraries, 0..) |library, library_index| {
        const entry = std.mem.bytesToValue(
            coff.ImportDirectoryEntry,
            area[library_index * 20 ..][0..20],
        );
        const name = std.mem.sliceTo(area[entry.name_rva - area_rva ..], 0);
        try testing.expectEqualStrings(library.name, name);
        const address_offset = pe_file.library_address_table_offset(@intCast(library_index));
        try testing.expectEqual(area_rva + address_offset, entry.import_address_table_rva);
        for (0..library.count + 1) |index| {
            const lookup = std.mem.readInt(
                u64,
                area[entry.import_lookup_table_rva - area_rva + index * 8 ..][0..8],
                .little,
            );
            const address = std.mem.readInt(u64, area[address_offset + index * 8 ..][0..8], .little);
            try testing.expectEqual(lookup, address);
            if (index == library.count) {
                try testing.expectEqual(@as(u64, 0), lookup);
            } else {
                const function_name = std.mem.sliceTo(area[lookup - area_rva + 2 ..], 0);
                const function = os_imports.windows_imports[library.first + index];
                try testing.expectEqualStrings(function.name, function_name);
            }
        }
    }
    const end = std.mem.bytesToValue(
        coff.ImportDirectoryEntry,
        area[os_imports.windows_libraries.len * 20 ..][0..20],
    );
    try testing.expectEqual(@as(u32, 0), end.name_rva);
    try testing.expectEqual(@as(u64, 0x400), pe_file.raw_size(0x234));
}

//
// Checks the section header of each kind of segment: the first, executable one skips the page
// of headers and runs to the next segment's address, and the last, writable one keeps its own
// memory size with its file size rounded up to the file alignment.
//
test "__write_headers_section skips the headers and ends at the next segment" {
    const text = pe_file.__write_headers_section(&segments, 0);
    try testing.expectEqualSlices(u8, ".text\x00\x00\x00", &text.name);
    try testing.expectEqual(@as(u32, 0x1000), text.virtual_address);
    try testing.expectEqual(@as(u32, 0x3000), text.virtual_size);
    try testing.expectEqual(@as(u32, 0x1000), text.pointer_to_raw_data);
    try testing.expectEqual(@as(u32, 0x2000), text.size_of_raw_data);
    try testing.expect(text.flags.CNT_CODE);
    try testing.expect(text.flags.MEM_EXECUTE);
    try testing.expect(!text.flags.MEM_WRITE);

    const rtdata = pe_file.__write_headers_section(&segments, 1);
    try testing.expectEqual(@as(u32, 0x4000), rtdata.virtual_address);
    try testing.expectEqual(@as(u32, 0x1000), rtdata.virtual_size);
    try testing.expectEqual(@as(u32, 0x4000), rtdata.pointer_to_raw_data);
    try testing.expectEqual(@as(u32, 0x200), rtdata.size_of_raw_data);

    const data = pe_file.__write_headers_section(&segments, 2);
    try testing.expectEqualSlices(u8, ".data\x00\x00\x00", &data.name);
    try testing.expectEqual(@as(u32, 0x5000), data.virtual_address);
    try testing.expectEqual(@as(u32, 0x3000), data.virtual_size);
    try testing.expectEqual(@as(u32, 0x5000), data.pointer_to_raw_data);
    try testing.expectEqual(@as(u32, 0x400), data.size_of_raw_data);
    try testing.expect(data.flags.CNT_INITIALIZED_DATA);
    try testing.expect(data.flags.MEM_WRITE);
    try testing.expect(!data.flags.MEM_EXECUTE);
}

//
// Checks that appending copies the bytes at the offset, leaves the rest alone and returns the
// offset after them.
//
test "__write_headers_append copies bytes and returns the next offset" {
    var buffer = [_]u8{0} ** 8;
    const next = pe_file.__write_headers_append(&buffer, 2, "abc");
    try testing.expectEqual(@as(u32, 5), next);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 'a', 'b', 'c', 0, 0, 0 }, &buffer);
}
