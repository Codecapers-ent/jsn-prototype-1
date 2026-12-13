//
// Tests the PE writer by reading its file back the way the Windows loader reads it: the DOS header
// to the PE signature, the COFF file header and the PE32+ optional header with std.coff's own
// reader, then each section header, checking that the sections line up with the layout, the file
// alignment and the pages, and walking the import directory to kernel32.dll and the hint/name
// entry of each function, in import lookup table order.
//

const std = @import("std");
const pe_file = @import("pe-file.zig");
const target = @import("target.zig");

const coff = std.coff;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const PeLayout = pe_file.PeLayout;
const Processor = target.Processor;

//
// The name of each kernel32.dll function in PeImport order, written out here rather than taken
// from pe-file.zig, so a wrong name or order there fails the test.
//
const expected_import_names = [_][]const u8{
    "ExitProcess",
    "GetStdHandle",
    "WriteFile",
};

//
// Returns the file offset that `rva` maps to, found through the section that holds it the way a
// tool that reads the file without loading it finds it, or fails the test when no section holds
// it.
//
fn rva_to_file_offset(sections: []align(1) const coff.SectionHeader, rva: u64) !u64 {
    for (sections) |section| {
        if (rva >= section.virtual_address) {
            if (rva < section.virtual_address + section.virtual_size) {
                return section.pointer_to_raw_data + (rva - section.virtual_address);
            }
        }
    }
    return error.RvaOutsideSections;
}

//
// Reads the zero-terminated string at the file offset `rva` maps to.
//
fn read_string_at_rva(
    buffer: []const u8,
    sections: []align(1) const coff.SectionHeader,
    rva: u64,
) ![]const u8 {
    const offset = try rva_to_file_offset(sections, rva);
    return std.mem.sliceTo(buffer[offset..], 0);
}

//
// Builds an executable for `processor` whose code region ends at `region_end` and whose entry code
// starts at `entry_offset`, then reads every part back and checks it against the layout. The code
// region is filled with a pattern first, so the test also checks write_pe_file leaves it as it is.
//
fn expect_valid_pe_file(processor: Processor, region_end: u64, entry_offset: u64) !void {
    const gpa = std.testing.allocator;
    const layout = pe_file.pe_layout(region_end);

    const buffer = try gpa.alloc(u8, layout.file_size);
    defer gpa.free(buffer);

    @memset(buffer, 0xaa);
    const region = buffer[pe_file.pe_headers_size..region_end];
    for (region, 0..) |*byte, index| {
        byte.* = @truncate(index *% 7 + 1);
    }
    pe_file.write_pe_file(buffer, &layout, .{
        .processor = processor,
        .entry_offset = entry_offset,
    });

    for (region, 0..) |byte, index| {
        try expectEqual(@as(u8, @truncate(index *% 7 + 1)), byte);
    }

    //
    // The DOS header points at the PE signature.
    //
    try expectEqualSlices(u8, "MZ", buffer[0..2]);
    try expectEqual(0x40, std.mem.readInt(u32, buffer[0x3c..][0..4], .little));
    try expectEqualSlices(u8, "PE\x00\x00", buffer[0x40..][0..4]);

    const image = try coff.Coff.init(buffer, false);
    try expect(image.is_image);
    const header = image.getHeader();
    switch (processor) {
        .x86_64 => {
            try expectEqual(coff.IMAGE.FILE.MACHINE.AMD64, header.machine);
        },
        .aarch64 => {
            try expectEqual(coff.IMAGE.FILE.MACHINE.ARM64, header.machine);
        },
    }
    try expectEqual(2, header.number_of_sections);
    try expectEqual(0, header.time_date_stamp);
    try expectEqual(0, header.pointer_to_symbol_table);
    try expectEqual(0, header.number_of_symbols);
    try expectEqual(240, header.size_of_optional_header);
    try expectEqual(0x22, @as(u16, @bitCast(header.flags)));
    try expect(!header.flags.RELOCS_STRIPPED);

    const optional_header = image.getOptionalHeader64();
    try expectEqual(coff.OptionalHeader.Magic.@"PE32+", optional_header.standard.magic);
    try expectEqual(
        pe_file.pe_text_rva + entry_offset - pe_file.pe_headers_size,
        optional_header.standard.address_of_entry_point,
    );
    try expectEqual(0x1000, optional_header.standard.base_of_code);
    try expectEqual(layout.text_raw_size, optional_header.standard.size_of_code);
    try expectEqual(0x200, optional_header.standard.size_of_initialized_data);
    try expectEqual(0, optional_header.standard.size_of_uninitialized_data);
    try expectEqual(0x140000000, optional_header.image_base);
    try expectEqual(0x140000000, image.getImageBase());
    try expectEqual(0x1000, optional_header.section_alignment);
    try expectEqual(0x200, optional_header.file_alignment);
    try expectEqual(6, optional_header.major_operating_system_version);
    try expectEqual(0, optional_header.minor_operating_system_version);
    try expectEqual(6, optional_header.major_subsystem_version);
    try expectEqual(0, optional_header.minor_subsystem_version);
    try expectEqual(layout.image_size, optional_header.size_of_image);
    try expectEqual(0x200, optional_header.size_of_headers);
    try expectEqual(0, optional_header.checksum);
    try expectEqual(coff.Subsystem.WINDOWS_CUI, optional_header.subsystem);
    try expectEqual(0x8160, @as(u16, @bitCast(optional_header.dll_flags)));
    try expectEqual(0x100000, optional_header.size_of_stack_reserve);
    try expectEqual(0x1000, optional_header.size_of_stack_commit);
    try expectEqual(0x100000, optional_header.size_of_heap_reserve);
    try expectEqual(0x1000, optional_header.size_of_heap_commit);
    try expectEqual(0, optional_header.loader_flags);
    try expectEqual(16, image.getNumberOfDataDirectories());

    //
    // Only the import directory and the import address table are filled in, so the loader looks
    // for no base relocations, exception data or anything else.
    //
    const import_index = @intFromEnum(coff.IMAGE.DIRECTORY_ENTRY.IMPORT);
    const iat_index = @intFromEnum(coff.IMAGE.DIRECTORY_ENTRY.IAT);
    const data_directories = image.getDataDirectories();
    try expectEqual(16, data_directories.len);
    for (data_directories, 0..) |directory, index| {
        if (index == import_index) {
            try expectEqual(layout.idata_rva, directory.virtual_address);
            try expectEqual(40, directory.size);
        } else {
            if (index == iat_index) {
                try expectEqual(layout.iat_rva, directory.virtual_address);
                try expectEqual(32, directory.size);
            } else {
                try expectEqual(0, directory.virtual_address);
                try expectEqual(0, directory.size);
            }
        }
    }

    //
    // .text holds the code region, .idata starts on the next page and file alignment boundary,
    // and the image ends on the page after the import data.
    //
    const sections = image.getSectionHeaders();
    try expectEqual(2, sections.len);
    const text = image.getSectionByName(".text").?;
    const idata = image.getSectionByName(".idata").?;
    try expectEqual(&sections[0], text);
    try expectEqual(&sections[1], idata);
    try expectEqual(0x1000, text.virtual_address);
    try expectEqual(region_end - 0x200, text.virtual_size);
    try expectEqual(0x200, text.pointer_to_raw_data);
    try expectEqual(layout.text_raw_size, text.size_of_raw_data);
    try expectEqual(0x60000020, @as(u32, @bitCast(text.flags)));
    try expect(text.isCode());
    try expectEqualSlices(u8, region, image.getSectionData(text));
    try expectEqual(layout.idata_rva, idata.virtual_address);
    try expectEqual(layout.idata_offset, idata.pointer_to_raw_data);
    try expectEqual(0x200, idata.size_of_raw_data);
    try expectEqual(0xC0000040, @as(u32, @bitCast(idata.flags)));
    for (sections) |section| {
        try expectEqual(0, section.virtual_address % 0x1000);
        try expectEqual(0, section.pointer_to_raw_data % 0x200);
        try expectEqual(0, section.size_of_raw_data % 0x200);
        try expect(section.virtual_size <= section.size_of_raw_data);
        try expectEqual(0, section.pointer_to_relocations);
        try expectEqual(0, section.number_of_relocations);
    }
    try expect(text.virtual_address + text.virtual_size <= idata.virtual_address);
    try expectEqual(text.pointer_to_raw_data + text.size_of_raw_data, idata.pointer_to_raw_data);
    try expectEqual(
        std.mem.alignForward(u64, idata.virtual_address + idata.virtual_size, 0x1000),
        optional_header.size_of_image,
    );
    try expectEqual(buffer.len, idata.pointer_to_raw_data + idata.size_of_raw_data);
    for (buffer[region_end..idata.pointer_to_raw_data]) |byte| {
        try expectEqual(0, byte);
    }
    for (buffer[idata.pointer_to_raw_data + idata.virtual_size ..]) |byte| {
        try expectEqual(0, byte);
    }

    //
    // The import directory names kernel32.dll and ends with a zero entry.
    //
    const directory_offset = try rva_to_file_offset(sections, layout.idata_rva);
    var directory_reader: std.Io.Reader = .fixed(buffer[directory_offset..]);
    const directory_entry = try directory_reader.takeStruct(coff.ImportDirectoryEntry, .little);
    const end_entry = try directory_reader.takeStruct(coff.ImportDirectoryEntry, .little);
    try expectEqual(layout.import_lookup_table_rva, directory_entry.import_lookup_table_rva);
    try expectEqual(0, directory_entry.time_date_stamp);
    try expectEqual(0, directory_entry.forwarder_chain);
    try expectEqual(layout.iat_rva, directory_entry.import_address_table_rva);
    try expectEqualStrings(
        "KERNEL32.dll",
        try read_string_at_rva(buffer, sections, directory_entry.name_rva),
    );
    try expectEqualSlices(u8, &([_]u8{0} ** 20), std.mem.asBytes(&end_entry));

    //
    // The import lookup table names each function by its hint/name entry in PeImport order, the
    // import address table holds the same values until the loader binds it, and
    // pe_import_address gives the address of each import address table entry.
    //
    const lookup_offset = try rva_to_file_offset(sections, directory_entry.import_lookup_table_rva);
    const address_offset =
        try rva_to_file_offset(sections, directory_entry.import_address_table_rva);
    const imports = std.enums.values(pe_file.PeImport);
    for (expected_import_names, imports, 0..) |expected_name, import, index| {
        try expectEqual(index, @intFromEnum(import));
        const lookup_raw =
            std.mem.readInt(u64, buffer[lookup_offset + 8 * index ..][0..8], .little);
        const address_raw =
            std.mem.readInt(u64, buffer[address_offset + 8 * index ..][0..8], .little);
        try expectEqual(lookup_raw, address_raw);
        try expectEqual(null, coff.ImportLookupEntry64.getImportByOrdinal(lookup_raw));
        const by_name = coff.ImportLookupEntry64.getImportByName(lookup_raw).?;
        const hint_name_offset = try rva_to_file_offset(sections, by_name.name_table_rva);
        try expectEqual(0, hint_name_offset % 2);
        try expectEqual(0, std.mem.readInt(u16, buffer[hint_name_offset..][0..2], .little));
        try expectEqualStrings(expected_name, std.mem.sliceTo(buffer[hint_name_offset + 2 ..], 0));
        try expectEqual(
            pe_file.pe_image_base + directory_entry.import_address_table_rva + 8 * index,
            pe_file.pe_import_address(&layout, import),
        );
    }
    try expectEqual(
        0,
        std.mem.readInt(u64, buffer[lookup_offset + 8 * imports.len ..][0..8], .little),
    );
    try expectEqual(
        0,
        std.mem.readInt(u64, buffer[address_offset + 8 * imports.len ..][0..8], .little),
    );

    //
    // The entry code's address is where the loader starts the program.
    //
    try expectEqual(
        optional_header.image_base + optional_header.standard.address_of_entry_point,
        pe_file.pe_code_address(&layout, entry_offset),
    );
}

//
// Checks the headers size: the DOS header, the PE signature, the COFF file header, the optional
// header and both section headers fit, and the code region after them starts on the file
// alignment and 16-byte aligned for a function on both processors.
//
test "pe_headers_size fits the headers" {
    try expectEqual(0x200, pe_file.pe_headers_size);
    try expect(pe_file.pe_headers_size >= 64 + 4 + 20 + 240 + 2 * 40);
    try expectEqual(0, pe_file.pe_headers_size % 16);
    try expectEqual(0x140000000, pe_file.pe_image_base);
    try expectEqual(0x1000, pe_file.pe_text_rva);
}

//
// Works out the layout for a code region smaller than the file alignment and checks every offset
// against the sum done here: .text one 512-byte block in the file and one page in memory, .idata
// right after it in both, and the import tables 40 and 72 bytes into .idata.
//
test "pe_layout places every part for a small code region" {
    const layout = pe_file.pe_layout(1000);
    try expectEqual(1000, layout.region_end);
    try expectEqual(488, layout.text_size);
    try expectEqual(0x200, layout.text_raw_size);
    try expectEqual(0x400, layout.idata_offset);
    try expectEqual(0x2000, layout.idata_rva);
    try expectEqual(0x2028, layout.import_lookup_table_rva);
    try expectEqual(0x2048, layout.iat_rva);
    try expectEqual(0x3000, layout.image_size);
    try expectEqual(0x600, layout.file_size);
}

//
// Works out the layout for a code region longer than one page and checks .text takes two pages in
// memory and ten 512-byte blocks in the file.
//
test "pe_layout places every part for a code region over one page" {
    const layout = pe_file.pe_layout(0x200 + 5000);
    try expectEqual(5000, layout.text_size);
    try expectEqual(0x1400, layout.text_raw_size);
    try expectEqual(0x1600, layout.idata_offset);
    try expectEqual(0x3000, layout.idata_rva);
    try expectEqual(0x3028, layout.import_lookup_table_rva);
    try expectEqual(0x3048, layout.iat_rva);
    try expectEqual(0x4000, layout.image_size);
    try expectEqual(0x1800, layout.file_size);
}

//
// Checks a code region that fills its page exactly makes .idata start on the next page, with no
// padding in the file.
//
test "pe_layout keeps a code region that fills its page" {
    const layout = pe_file.pe_layout(0x200 + 0x1000);
    try expectEqual(0x1000, layout.text_size);
    try expectEqual(0x1000, layout.text_raw_size);
    try expectEqual(0x1200, layout.idata_offset);
    try expectEqual(0x2000, layout.idata_rva);
    try expectEqual(0x1400, layout.file_size);
}

//
// Checks the first byte of the code region maps to the start of .text and its end maps to the end
// of .text, and that the end of a region that fills its page maps to the start of .idata.
//
test "pe_code_address maps the code region into .text" {
    const layout = pe_file.pe_layout(1000);
    try expectEqual(0x140001000, pe_file.pe_code_address(&layout, 0x200));
    try expectEqual(0x140001001, pe_file.pe_code_address(&layout, 0x201));
    try expectEqual(0x140001000 + 488, pe_file.pe_code_address(&layout, 1000));
    const full_layout = pe_file.pe_layout(0x200 + 0x1000);
    try expectEqual(0x140002000, pe_file.pe_code_address(&full_layout, 0x1200));
}

//
// Checks each import's import address table entry is 8 bytes after the one before it, in PeImport
// order, starting at the start of the import address table.
//
test "pe_import_address gives each import its import address table entry" {
    const layout = pe_file.pe_layout(1000);
    try expectEqual(0x140002048, pe_file.pe_import_address(&layout, .exit_process));
    try expectEqual(0x140002050, pe_file.pe_import_address(&layout, .get_std_handle));
    try expectEqual(0x140002058, pe_file.pe_import_address(&layout, .write_file));
}

//
// Writes and reads back an x86_64 executable whose code region spans several pages and whose
// entry code starts at an odd offset, as x86_64 code can start anywhere.
//
test "write_pe_file writes an x86_64 executable the loader can run" {
    try expect_valid_pe_file(.x86_64, 0x200 + 9001, 0x200 + 4321);
}

//
// Writes and reads back an aarch64 executable with a small code region whose entry code is not at
// its start.
//
test "write_pe_file writes an aarch64 executable the loader can run" {
    try expect_valid_pe_file(.aarch64, 1000, 0x200 + 128);
}

//
// Writes an executable whose code region fills its page, so .text has no padding in the file and
// .idata starts right after the code region.
//
test "write_pe_file writes an executable whose code fills its page" {
    try expect_valid_pe_file(.x86_64, 0x200 + 0x1000, 0x200);
}

//
// Writes only the headers over bytes of 0xaa, and checks the DOS header points at the PE
// signature, the machine type and entry point follow the options, and the bytes after the last
// section header are zero.
//
test "__write_pe_file_headers fills every header byte" {
    const layout = pe_file.pe_layout(2000);
    var headers = [_]u8{0xaa} ** pe_file.pe_headers_size;
    pe_file.__write_pe_file_headers(&headers, &layout, .{
        .processor = .aarch64,
        .entry_offset = 0x300,
    });

    try expectEqualSlices(u8, "MZ", headers[0..2]);
    for (headers[2..0x3c]) |byte| {
        try expectEqual(0, byte);
    }
    try expectEqual(0x40, std.mem.readInt(u32, headers[0x3c..][0..4], .little));
    try expectEqualSlices(u8, "PE\x00\x00", headers[0x40..0x44]);
    var reader: std.Io.Reader = .fixed(headers[0x44..]);
    const file_header = try reader.takeStruct(coff.Header, .little);
    try expectEqual(coff.IMAGE.FILE.MACHINE.ARM64, file_header.machine);
    const optional_header = try reader.takeStruct(coff.OptionalHeader.@"PE32+", .little);
    try expectEqual(0x1100, optional_header.standard.address_of_entry_point);
    try expectEqual(layout.image_size, optional_header.size_of_image);
    const headers_end = 0x44 + 20 + 240 + 2 * 40;
    try expectEqualSlices(u8, ".idata\x00\x00", headers[headers_end - 40 ..][0..8]);
    for (headers[headers_end..]) |byte| {
        try expectEqual(0, byte);
    }
}

//
// Appends two pieces one after the other and checks each lands at the offset returned for it.
//
test "__write_pe_file_headers_append copies bytes and moves on" {
    var headers = [_]u8{0} ** 8;
    const middle = pe_file.__write_pe_file_headers_append(&headers, 1, "abc");
    try expectEqual(4, middle);
    const end = pe_file.__write_pe_file_headers_append(&headers, middle, "de");
    try expectEqual(6, end);
    try expectEqualSlices(u8, &.{ 0, 'a', 'b', 'c', 'd', 'e', 0, 0 }, &headers);
}

//
// Checks a short name is padded with zero bytes and an 8-byte name fills the whole field without
// a zero byte, as the PE format allows.
//
test "__write_pe_file_headers_name pads the name with zeros" {
    try expectEqualSlices(
        u8,
        ".text\x00\x00\x00",
        &pe_file.__write_pe_file_headers_name(".text"),
    );
    try expectEqualSlices(u8, "01234567", &pe_file.__write_pe_file_headers_name("01234567"));
}

//
// Writes only the import data over bytes of 0xaa for an .idata at RVA 0x2000, and checks each
// table at the offset worked out here: the directory at 0, the import lookup table at 40, the
// import address table at 72, the hint/name entries from 104, each padded to an even size, and
// the library name at 146, with zeros everywhere else.
//
test "__write_pe_file_imports lays out the import tables" {
    const layout = pe_file.pe_layout(1000);
    var idata = [_]u8{0xaa} ** 0x200;
    pe_file.__write_pe_file_imports(&idata, &layout);

    var reader: std.Io.Reader = .fixed(&idata);
    const directory_entry = try reader.takeStruct(coff.ImportDirectoryEntry, .little);
    try expectEqual(0x2028, directory_entry.import_lookup_table_rva);
    try expectEqual(0x2048, directory_entry.import_address_table_rva);
    try expectEqual(0x2000 + 146, directory_entry.name_rva);
    for (idata[20..40]) |byte| {
        try expectEqual(0, byte);
    }
    const hint_name_rvas = [_]u64{ 0x2000 + 104, 0x2000 + 118, 0x2000 + 134 };
    for (hint_name_rvas, 0..) |rva, index| {
        try expectEqual(rva, std.mem.readInt(u64, idata[40 + 8 * index ..][0..8], .little));
        try expectEqual(rva, std.mem.readInt(u64, idata[72 + 8 * index ..][0..8], .little));
    }
    try expectEqual(0, std.mem.readInt(u64, idata[64..72], .little));
    try expectEqual(0, std.mem.readInt(u64, idata[96..104], .little));
    try expectEqualSlices(u8, "\x00\x00ExitProcess\x00", idata[104..118]);
    try expectEqualSlices(u8, "\x00\x00GetStdHandle\x00\x00", idata[118..134]);
    try expectEqualSlices(u8, "\x00\x00WriteFile\x00", idata[134..146]);
    try expectEqualSlices(u8, "KERNEL32.dll\x00", idata[146..159]);
    for (idata[159..]) |byte| {
        try expectEqual(0, byte);
    }
}
