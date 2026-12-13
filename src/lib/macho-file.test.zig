//
// Tests the Mach-O writer by reading its file back the way the kernel and dyld read it: the header,
// then each load command with std.macho's own iterator, checking that the segments line up with
// the layout and the pages, that the bind opcodes bind each __got entry to its libSystem function,
// that the symbol, indirect symbol and string tables agree, and that every page hash in the code
// signature matches the page.
//

const std = @import("std");
const code_signature = @import("macho-code-signature.zig");
const macho_file = @import("macho-file.zig");
const target = @import("target.zig");

const macho = std.macho;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const MachoLayout = macho_file.MachoLayout;
const Processor = target.Processor;
const Sha256 = std.crypto.hash.sha2.Sha256;

//
// One binding the bind opcodes make, which dyld carries out by writing the address of a library
// symbol into a pointer of the program.
//
const Binding = struct {
    //
    // The index of the segment that holds the pointer, among the LC_SEGMENT_64 commands.
    //
    segment_index: u8,

    //
    // The offset of the pointer from the start of its segment.
    //
    segment_offset: u64,

    //
    // The ordinal of the library that defines the symbol, among the LC_LOAD_DYLIB commands.
    //
    library_ordinal: u8,

    //
    // The kind of value written, BIND_TYPE_POINTER for a __got entry.
    //
    bind_type: u8,

    //
    // The name of the symbol whose address is written.
    //
    symbol_name: []const u8,
};

//
// Runs the bind opcodes in `bind_info` the way dyld runs them and writes each binding they make
// into `bindings`, returning the number written. It knows only the opcodes write_macho_file
// writes, and fails the test on any other.
//
fn decode_bind_info(bind_info: []const u8, bindings: []Binding) !u32 {
    var binding_count: u32 = 0;
    var current: Binding = .{
        .segment_index = 0,
        .segment_offset = 0,
        .library_ordinal = 0,
        .bind_type = 0,
        .symbol_name = "",
    };
    var reader: std.Io.Reader = .fixed(bind_info);
    while (true) {
        const byte = try reader.takeByte();
        const immediate = byte & macho.BIND_IMMEDIATE_MASK;
        switch (byte & macho.BIND_OPCODE_MASK) {
            macho.BIND_OPCODE_DONE => {
                return binding_count;
            },
            macho.BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB => {
                current.segment_index = immediate;
                current.segment_offset = try reader.takeLeb128(u64);
            },
            macho.BIND_OPCODE_SET_TYPE_IMM => {
                current.bind_type = immediate;
            },
            macho.BIND_OPCODE_SET_DYLIB_ORDINAL_IMM => {
                current.library_ordinal = immediate;
            },
            macho.BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM => {
                try expectEqual(0, immediate);
                current.symbol_name = try reader.takeSentinel(0);
            },
            macho.BIND_OPCODE_DO_BIND => {
                bindings[binding_count] = current;
                binding_count += 1;
                current.segment_offset += 8;
            },
            else => {
                return error.UnknownBindOpcode;
            },
        }
    }
}

//
// Reads the big-endian u32 at `offset` of `bytes`, the way the kernel reads a signature field.
//
fn read_big_u32(bytes: []const u8, offset: u64) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .big);
}

//
// Checks one LC_SEGMENT_64 command against the name, range and protection it should have, and
// that its file offset and address are on a page boundary, as the kernel needs to map it.
//
fn expect_segment(
    segment: macho.segment_command_64,
    name: []const u8,
    page_size: u64,
    address: u64,
    file_offset: u64,
) !void {
    try expectEqualStrings(name, segment.segName());
    try expectEqual(address, segment.vmaddr);
    try expectEqual(file_offset, segment.fileoff);
    try expectEqual(0, segment.vmaddr % page_size);
    try expectEqual(0, segment.fileoff % page_size);
    try expectEqual(0, segment.vmsize % page_size);
    try expect(segment.filesize <= segment.vmsize);
}

//
// Builds an executable for `processor` whose code region ends at `region_end`, with the entry
// code and the strings where `options` puts them, then reads every part back and checks it
// against the layout. The code region is filled with a pattern first, so the test also checks
// write_macho_file leaves it as it is.
//
fn expect_valid_macho_file(
    processor: Processor,
    region_end: u64,
    options: macho_file.MachoWriteOptions,
) !void {
    const entry_offset = options.entry_offset;
    const strings_offset = options.strings_offset;
    const gpa = std.testing.allocator;
    const layout = macho_file.macho_layout(processor, region_end);

    const buffer = try gpa.alloc(u8, layout.file_size);
    defer gpa.free(buffer);

    @memset(buffer, 0xaa);
    const region = buffer[macho_file.macho_headers_size..region_end];
    for (region, 0..) |*byte, index| {
        byte.* = @truncate(index * 13 + 5);
    }
    const region_copy = try gpa.dupe(u8, region);
    defer gpa.free(region_copy);

    macho_file.write_macho_file(std.testing.io, buffer, &layout, options);
    try expectEqualSlices(u8, region_copy, region);

    var header_reader: std.Io.Reader = .fixed(buffer);
    const header = try header_reader.takeStruct(macho.mach_header_64, .little);
    try expectEqual(macho.MH_MAGIC_64, header.magic);
    try expectEqual(macho.MH_EXECUTE, header.filetype);
    try expectEqual(
        macho.MH_NOUNDEFS | macho.MH_DYLDLINK | macho.MH_TWOLEVEL | macho.MH_PIE |
            macho.MH_NO_REEXPORTED_DYLIBS,
        header.flags,
    );
    switch (processor) {
        .x86_64 => {
            try expectEqual(macho.CPU_TYPE_X86_64, header.cputype);
            try expectEqual(macho.CPU_SUBTYPE_X86_64_ALL, header.cpusubtype);
        },
        .aarch64 => {
            try expectEqual(macho.CPU_TYPE_ARM64, header.cputype);
            try expectEqual(macho.CPU_SUBTYPE_ARM_ALL, header.cpusubtype);
        },
    }
    try expectEqual(13, header.ncmds);
    try expect(@sizeOf(macho.mach_header_64) + header.sizeofcmds <= macho_file.macho_headers_size);
    const commands_end = @sizeOf(macho.mach_header_64) + header.sizeofcmds;
    for (buffer[commands_end..macho_file.macho_headers_size]) |byte| {
        try expectEqual(0, byte);
    }

    var commands = try macho.LoadCommandIterator.init(
        &header,
        buffer[@sizeOf(macho.mach_header_64)..],
    );

    //
    // A protection is the sum of 1 for read, 2 for write and 4 for execute, the values of
    // Apple's mach/vm_prot.h.
    //
    const page_zero = (try commands.next()).?.cast(macho.segment_command_64).?;
    try expectEqualStrings("__PAGEZERO", page_zero.segName());
    try expectEqual(0, page_zero.vmaddr);
    try expectEqual(macho_file.macho_text_address, page_zero.vmsize);
    try expectEqual(0, page_zero.filesize);
    try expectEqual(@as(u32, 0), @as(u32, @bitCast(page_zero.maxprot)));
    try expectEqual(@as(u32, 0), @as(u32, @bitCast(page_zero.initprot)));

    const text_command = (try commands.next()).?;
    const text_segment = text_command.cast(macho.segment_command_64).?;
    try expect_segment(text_segment, "__TEXT", layout.page_size, macho_file.macho_text_address, 0);
    try expectEqual(layout.text_size, text_segment.filesize);
    try expectEqual(layout.text_size, text_segment.vmsize);
    try expect(region_end <= text_segment.filesize);
    try expectEqual(@as(u32, 5), @as(u32, @bitCast(text_segment.initprot)));
    try expectEqual(@as(u32, 5), @as(u32, @bitCast(text_segment.maxprot)));
    const text_sections = text_command.getSections();
    try expectEqual(2, text_sections.len);
    const text_section = text_sections[0];
    const const_section = text_sections[1];
    try expectEqualStrings("__text", text_section.sectName());
    try expectEqualStrings("__TEXT", text_section.segName());
    try expectEqual(
        macho_file.macho_text_address + macho_file.macho_headers_size,
        text_section.addr,
    );
    try expectEqual(macho_file.macho_headers_size, text_section.offset);
    try expectEqual(strings_offset - macho_file.macho_headers_size, text_section.size);
    try expectEqual(2, text_section.@"align");
    try expectEqual(0, text_section.addr % 4);
    try expect(text_section.isCode());
    try expectEqual(macho.S_REGULAR, text_section.type());
    try expectEqualStrings("__const", const_section.sectName());
    try expectEqualStrings("__TEXT", const_section.segName());
    try expectEqual(macho_file.macho_text_address + strings_offset, const_section.addr);
    try expectEqual(strings_offset, const_section.offset);
    try expectEqual(region_end - strings_offset, const_section.size);
    try expectEqual(macho.S_REGULAR, const_section.flags);
    for (buffer[region_end..layout.text_size]) |byte| {
        try expectEqual(0, byte);
    }

    const data_command = (try commands.next()).?;
    const data_segment = data_command.cast(macho.segment_command_64).?;
    try expect_segment(
        data_segment,
        "__DATA",
        layout.page_size,
        layout.data_address,
        layout.data_offset,
    );
    try expectEqual(text_segment.vmaddr + text_segment.vmsize, data_segment.vmaddr);
    try expectEqual(text_segment.fileoff + text_segment.filesize, data_segment.fileoff);
    try expectEqual(16, data_segment.filesize);
    try expectEqual(@as(u32, 3), @as(u32, @bitCast(data_segment.initprot)));
    const data_sections = data_command.getSections();
    try expectEqual(1, data_sections.len);
    const got_section = data_sections[0];
    try expectEqualStrings("__got", got_section.sectName());
    try expectEqualStrings("__DATA", got_section.segName());
    try expectEqual(layout.data_address, got_section.addr);
    try expectEqual(layout.data_offset, got_section.offset);
    try expectEqual(16, got_section.size);
    try expectEqual(3, got_section.@"align");
    try expectEqual(macho.S_NON_LAZY_SYMBOL_POINTERS, got_section.flags);
    try expectEqual(0, got_section.reserved1);
    for (buffer[layout.data_offset..layout.linkedit_offset]) |byte| {
        try expectEqual(0, byte);
    }

    const linkedit_segment = (try commands.next()).?.cast(macho.segment_command_64).?;
    try expect_segment(
        linkedit_segment,
        "__LINKEDIT",
        layout.page_size,
        layout.linkedit_address,
        layout.linkedit_offset,
    );
    try expectEqual(data_segment.vmaddr + data_segment.vmsize, linkedit_segment.vmaddr);
    try expectEqual(layout.file_size, linkedit_segment.fileoff + linkedit_segment.filesize);
    try expectEqual(@as(u32, 1), @as(u32, @bitCast(linkedit_segment.initprot)));

    const dyld_info = (try commands.next()).?.cast(macho.dyld_info_command).?;
    try expectEqual(macho.LC.DYLD_INFO_ONLY, dyld_info.cmd);
    try expectEqual(0, dyld_info.rebase_size);
    try expectEqual(0, dyld_info.weak_bind_size);
    try expectEqual(0, dyld_info.lazy_bind_size);
    try expectEqual(0, dyld_info.export_size);
    try expectEqual(layout.bind_info_offset, dyld_info.bind_off);
    try expectEqual(0, dyld_info.bind_size % 8);
    var bindings: [4]Binding = undefined;
    const binding_count = try decode_bind_info(
        buffer[dyld_info.bind_off..][0..dyld_info.bind_size],
        &bindings,
    );
    try expectEqual(2, binding_count);
    const expected_names = [2][]const u8{ "_exit", "_write" };
    const expected_imports = [2]macho_file.MachoImport{ .exit, .write };
    for (bindings[0..binding_count], expected_names, expected_imports) |binding, name, import| {
        try expectEqual(2, binding.segment_index);
        try expectEqual(
            macho_file.macho_import_address(&layout, import),
            data_segment.vmaddr + binding.segment_offset,
        );
        try expectEqual(1, binding.library_ordinal);
        try expectEqual(macho.BIND_TYPE_POINTER, binding.bind_type);
        try expectEqualStrings(name, binding.symbol_name);
    }

    const symbol_table_command = (try commands.next()).?.cast(macho.symtab_command).?;
    try expectEqual(layout.symbol_table_offset, symbol_table_command.symoff);
    try expectEqual(layout.string_table_offset, symbol_table_command.stroff);
    try expectEqual(2, symbol_table_command.nsyms);
    try expectEqual(0, symbol_table_command.symoff % 8);
    const string_table = buffer[symbol_table_command.stroff..][0..symbol_table_command.strsize];
    try expectEqual(0, string_table[0]);
    var symbol_reader: std.Io.Reader = .fixed(buffer[symbol_table_command.symoff..]);
    for (expected_names) |name| {
        const symbol = try symbol_reader.takeStruct(macho.nlist_64, .little);
        try expectEqualStrings(name, std.mem.sliceTo(string_table[symbol.n_strx..], 0));
        try expectEqual(true, symbol.n_type.bits.ext);
        try expectEqual(.undf, symbol.n_type.bits.type);
        try expectEqual(0, symbol.n_type.bits.is_stab);
        try expectEqual(0, symbol.n_sect);
        try expectEqual(0, symbol.n_value);
        try expectEqual(0x0100, @as(u16, @bitCast(symbol.n_desc)));
    }

    const dynamic_symbol_table = (try commands.next()).?.cast(macho.dysymtab_command).?;
    try expectEqual(0, dynamic_symbol_table.nlocalsym);
    try expectEqual(0, dynamic_symbol_table.nextdefsym);
    try expectEqual(0, dynamic_symbol_table.iundefsym);
    try expectEqual(2, dynamic_symbol_table.nundefsym);
    try expectEqual(layout.indirect_symbol_table_offset, dynamic_symbol_table.indirectsymoff);
    try expectEqual(2, dynamic_symbol_table.nindirectsyms);
    try expectEqual(0, dynamic_symbol_table.indirectsymoff % 4);
    const indirect_symbols = buffer[dynamic_symbol_table.indirectsymoff..][0..8];
    try expectEqual(0, std.mem.readInt(u32, indirect_symbols[0..4], .little));
    try expectEqual(1, std.mem.readInt(u32, indirect_symbols[4..8], .little));

    const dylinker_command = (try commands.next()).?;
    const dylinker = dylinker_command.cast(macho.dylinker_command).?;
    try expectEqual(macho.LC.LOAD_DYLINKER, dylinker.cmd);
    try expectEqualStrings(
        "/usr/lib/dyld",
        std.mem.sliceTo(dylinker_command.data[dylinker.name..], 0),
    );

    const entry_point = (try commands.next()).?.cast(macho.entry_point_command).?;
    try expectEqual(macho.LC.MAIN, entry_point.cmd);
    try expectEqual(entry_offset, entry_point.entryoff);
    try expectEqual(0, entry_point.stacksize);

    const build_version = (try commands.next()).?.cast(macho.build_version_command).?;
    try expectEqual(macho.LC.BUILD_VERSION, build_version.cmd);
    try expectEqual(macho.PLATFORM.MACOS, build_version.platform);
    try expectEqual(0x000b0000, build_version.minos);
    try expectEqual(0x000b0000, build_version.sdk);
    try expectEqual(0, build_version.ntools);

    const uuid_command = (try commands.next()).?.cast(macho.uuid_command).?;
    try expectEqual(macho.LC.UUID, uuid_command.cmd);
    try expectEqualSlices(u8, &macho_file.__write_macho_file_uuid(region), &uuid_command.uuid);

    const dylib_command = (try commands.next()).?;
    const dylib = dylib_command.cast(macho.dylib_command).?;
    try expectEqual(macho.LC.LOAD_DYLIB, dylib.cmd);
    try expectEqualStrings("/usr/lib/libSystem.B.dylib", dylib_command.getDylibPathName());
    try expectEqual(2, dylib.dylib.timestamp);
    try expectEqual(0x10000, dylib.dylib.compatibility_version);

    const signature_command = (try commands.next()).?.cast(macho.linkedit_data_command).?;
    try expectEqual(macho.LC.CODE_SIGNATURE, signature_command.cmd);
    try expectEqual(layout.signature_offset, signature_command.dataoff);
    try expectEqual(layout.signature_size, signature_command.datasize);
    try expectEqual(0, signature_command.dataoff % 16);
    try expectEqual(layout.file_size, signature_command.dataoff + signature_command.datasize);
    try expectEqual(null, try commands.next());

    //
    // Every part of __LINKEDIT lies inside it, one after another, the signature last.
    //
    try expect(linkedit_segment.fileoff <= dyld_info.bind_off);
    try expect(dyld_info.bind_off + dyld_info.bind_size <= symbol_table_command.symoff);
    try expect(symbol_table_command.symoff + 2 * 16 <= dynamic_symbol_table.indirectsymoff);
    try expect(dynamic_symbol_table.indirectsymoff + 8 <= symbol_table_command.stroff);
    try expect(
        symbol_table_command.stroff + symbol_table_command.strsize <= signature_command.dataoff,
    );

    //
    // The code directory hashes every page before the signature, and names __TEXT as the
    // executable segment.
    //
    const signature = buffer[signature_command.dataoff..];
    try expectEqual(macho.CSMAGIC_EMBEDDED_SIGNATURE, read_big_u32(signature, 0));
    const directory = signature[read_big_u32(signature, 16)..];
    try expectEqual(macho.CSMAGIC_CODEDIRECTORY, read_big_u32(directory, 0));
    try expectEqual(signature_command.dataoff, read_big_u32(directory, 32));
    try expectEqual(layout.text_size, std.mem.readInt(u64, directory[72..80], .big));
    const page_count = read_big_u32(directory, 28);
    try expectEqual(
        std.math.divCeil(u64, signature_command.dataoff, 4096) catch unreachable,
        page_count,
    );
    const hash_offset = read_big_u32(directory, 16);
    var page_index: u64 = 0;
    while (page_index < page_count) : (page_index += 1) {
        const page_start = page_index * 4096;
        const page_end = @min(page_start + 4096, signature_command.dataoff);
        var expected_hash: [32]u8 = undefined;
        Sha256.hash(buffer[page_start..page_end], &expected_hash, .{});
        try expectEqualSlices(
            u8,
            &expected_hash,
            directory[hash_offset + page_index * 32 ..][0..32],
        );
    }
}

//
// Checks the header size: the 32-byte header and every load command fit, and the code region
// that follows starts 16-byte aligned.
//
test "macho_headers_size fits the header and load commands" {
    try expectEqual(896, macho_file.macho_headers_size);
    try expectEqual(0, macho_file.macho_headers_size % 16);
}

//
// Works out the layout for a small aarch64 code region and checks every offset against the sum
// done here: 16 KiB pages, __DATA and __LINKEDIT one page apart, the link-edit parts 24, 32 and 8
// bytes long, and a signature over 9 pages.
//
test "macho_layout places every part on aarch64" {
    const layout = macho_file.macho_layout(.aarch64, 1000);
    try expectEqual(.aarch64, layout.processor);
    try expectEqual(0x4000, layout.page_size);
    try expectEqual(1000, layout.region_end);
    try expectEqual(0x4000, layout.text_size);
    try expectEqual(0x4000, layout.data_offset);
    try expectEqual(0x100004000, layout.data_address);
    try expectEqual(0x8000, layout.linkedit_offset);
    try expectEqual(0x100008000, layout.linkedit_address);
    try expectEqual(0x8000, layout.bind_info_offset);
    try expectEqual(0x8018, layout.symbol_table_offset);
    try expectEqual(0x8038, layout.indirect_symbol_table_offset);
    try expectEqual(0x8040, layout.string_table_offset);
    try expectEqual(0x8050, layout.signature_offset);
    try expectEqual(code_signature.code_signature_size(0x8050), layout.signature_size);
    try expectEqual(416, layout.signature_size);
    try expectEqual(0x8050 + 416, layout.file_size);
}

//
// Works out the layout for an x86_64 code region longer than one page and checks it uses 4 KiB
// pages, so __TEXT takes two pages.
//
test "macho_layout places every part on x86_64" {
    const layout = macho_file.macho_layout(.x86_64, 5000);
    try expectEqual(.x86_64, layout.processor);
    try expectEqual(0x1000, layout.page_size);
    try expectEqual(0x2000, layout.text_size);
    try expectEqual(0x2000, layout.data_offset);
    try expectEqual(0x100002000, layout.data_address);
    try expectEqual(0x3000, layout.linkedit_offset);
    try expectEqual(0x100003000, layout.linkedit_address);
    try expectEqual(0x3000, layout.bind_info_offset);
    try expectEqual(0x3018, layout.symbol_table_offset);
    try expectEqual(0x3038, layout.indirect_symbol_table_offset);
    try expectEqual(0x3040, layout.string_table_offset);
    try expectEqual(0x3050, layout.signature_offset);
    try expectEqual(256, layout.signature_size);
    try expectEqual(0x3050 + 256, layout.file_size);
}

//
// Checks a code region that ends exactly on a page boundary makes __TEXT end at the same place.
//
test "macho_layout keeps a code region that fills its pages" {
    const layout = macho_file.macho_layout(.x86_64, 0x1000);
    try expectEqual(0x1000, layout.text_size);
    try expectEqual(0x1000, layout.data_offset);
}

//
// Checks each import's __got entry is 8 bytes after the one before it, in MachoImport order,
// starting at the start of __DATA.
//
test "macho_import_address gives each import its __got entry" {
    const layout = macho_file.macho_layout(.aarch64, 1000);
    try expectEqual(0x100004000, macho_file.macho_import_address(&layout, .exit));
    try expectEqual(0x100004008, macho_file.macho_import_address(&layout, .write));
}

//
// Writes and reads back an aarch64 executable whose code region has code and strings.
//
test "write_macho_file writes an aarch64 executable dyld can load" {
    try expect_valid_macho_file(.aarch64, 1000, .{
        .entry_offset = 904,
        .strings_offset = 960,
    });
}

//
// Writes and reads back an x86_64 executable whose code region spans several pages and whose
// strings start at an odd offset, as x86_64 code can end anywhere.
//
test "write_macho_file writes an x86_64 executable dyld can load" {
    try expect_valid_macho_file(.x86_64, 9001, .{
        .entry_offset = 911,
        .strings_offset = 8000,
    });
}

//
// Writes an executable whose code region is all code, so __const is empty, and fills its last
// page, so __TEXT ends where the code region ends.
//
test "write_macho_file writes an executable with no strings" {
    try expect_valid_macho_file(.aarch64, 0x4000, .{
        .entry_offset = 896,
        .strings_offset = 0x4000,
    });
}

//
// Checks the UUID is the two XxHash3 hashes of the code, with seeds 0 and 1, with only the version
// and variant bits changed, that the same code gives the same UUID and that other code gives
// another one.
//
test "__write_macho_file_uuid makes a version 4 UUID from the code" {
    const code = "some machine code";
    const uuid = macho_file.__write_macho_file_uuid(code);
    var digest: [16]u8 = undefined;
    std.mem.writeInt(u64, digest[0..8], std.hash.XxHash3.hash(0, code), .little);
    std.mem.writeInt(u64, digest[8..16], std.hash.XxHash3.hash(1, code), .little);

    try expectEqual(4, uuid[6] >> 4);
    try expectEqual(2, uuid[8] >> 6);
    try expectEqual(digest[6] & 0x0f, uuid[6] & 0x0f);
    try expectEqual(digest[8] & 0x3f, uuid[8] & 0x3f);
    try expectEqualSlices(u8, digest[0..6], uuid[0..6]);
    try expectEqual(digest[7], uuid[7]);
    try expectEqualSlices(u8, digest[9..16], uuid[9..16]);
    try expectEqualSlices(u8, &uuid, &macho_file.__write_macho_file_uuid(code));
    try expect(!std.mem.eql(u8, &uuid, &macho_file.__write_macho_file_uuid("other code")));
}

//
// Writes only the header and the load commands over bytes of 0xaa, and checks the
// header counts the commands, the UUID given is the one written and the bytes after the last
// command are zero.
//
test "__write_macho_file_load_commands fills every header byte" {
    const layout = macho_file.macho_layout(.x86_64, 2000);
    var headers = [_]u8{0xaa} ** macho_file.macho_headers_size;
    const uuid = [_]u8{0x42} ** 16;
    macho_file.__write_macho_file_load_commands(&headers, &layout, .{
        .entry_offset = 1000,
        .strings_offset = 1500,
    }, &uuid);

    var header_reader: std.Io.Reader = .fixed(&headers);
    const header = try header_reader.takeStruct(macho.mach_header_64, .little);
    try expectEqual(13, header.ncmds);
    try expectEqual(856, header.sizeofcmds);
    for (headers[32 + 856 ..]) |byte| {
        try expectEqual(0, byte);
    }
    var commands = try macho.LoadCommandIterator.init(&header, headers[32..]);
    var command_count: u32 = 0;
    var uuid_count: u32 = 0;
    while (try commands.next()) |command| {
        command_count += 1;
        try expectEqual(0, command.hdr.cmdsize % 8);
        if (command.hdr.cmd == .UUID) {
            try expectEqualSlices(u8, &uuid, &command.cast(macho.uuid_command).?.uuid);
            uuid_count += 1;
        }
    }
    try expectEqual(13, command_count);
    try expectEqual(1, uuid_count);
}

//
// Appends two pieces one after the other and checks each lands at the offset returned for it.
//
test "__write_macho_file_load_commands_append copies bytes and moves on" {
    var headers = [_]u8{0} ** 8;
    const middle = macho_file.__write_macho_file_load_commands_append(&headers, 1, "abc");
    try expectEqual(4, middle);
    const end = macho_file.__write_macho_file_load_commands_append(&headers, middle, "de");
    try expectEqual(6, end);
    try expectEqualSlices(u8, &.{ 0, 'a', 'b', 'c', 'd', 'e', 0, 0 }, &headers);
}

//
// Checks a short name is padded with zero bytes and a 16-byte name fills the whole field, as
// Mach-O allows.
//
test "__write_macho_file_load_commands_name pads the name with zeros" {
    try expectEqualSlices(
        u8,
        "__TEXT" ++ [_]u8{0} ** 10,
        &macho_file.__write_macho_file_load_commands_name("__TEXT"),
    );
    try expectEqualSlices(
        u8,
        "0123456789abcdef",
        &macho_file.__write_macho_file_load_commands_name("0123456789abcdef"),
    );
}
