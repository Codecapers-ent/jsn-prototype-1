//
// Tests the Mach-O writer by reading its output back the way the kernel and dyld read it: the
// header, then each load command with std.macho's own iterator, and the bind opcodes, symbol
// table, indirect symbol table and string table of __LINKEDIT.
//

const std = @import("std");
const executable_module = @import("executable.zig");
const macho_file = @import("macho-file.zig");
const os_imports = @import("os-imports.zig");

const macho = std.macho;
const testing = std.testing;
const Segment = executable_module.Segment;

//
// __TEXT, a writable runtime segment and __DATA with the __got at its start.
//
const segments = [_]Segment{
    .{
        .name = "__TEXT",
        .file_offset = 0,
        .file_size = 0x8000,
        .address = macho_file.base_address,
        .memory_size = 0x8000,
        .is_writable = false,
        .is_executable = true,
    },
    .{
        .name = "__RTDATA",
        .file_offset = 0x8000,
        .file_size = 0x100,
        .address = macho_file.base_address + 0x8000,
        .memory_size = 0x4000,
        .is_writable = true,
        .is_executable = false,
    },
    .{
        .name = "__DATA",
        .file_offset = 0xC000,
        .file_size = 0x200,
        .address = macho_file.base_address + 0xC000,
        .memory_size = 0x8000,
        .is_writable = true,
        .is_executable = false,
    },
};

test "page_size and headers_size follow the processor and the segments" {
    try testing.expectEqual(@as(u64, 0x1000), macho_file.page_size(.x86_64));
    try testing.expectEqual(@as(u64, 0x4000), macho_file.page_size(.aarch64));
    const two = macho_file.headers_size(2);
    try testing.expectEqual(two % 16, 0);
    try testing.expect(macho_file.headers_size(3) >= two + 64);
}

test "write_headers describes every segment, the imports and the signature" {
    const size = macho_file.headers_size(segments.len);
    var buffer: [4096]u8 = undefined;
    const uuid = [_]u8{0x42} ** 16;
    macho_file.write_headers(buffer[0..size], &segments, .{
        .processor = .aarch64,
        .entry_offset = size,
        .code_end = 0x7000,
        .got_segment = 2,
        .linkedit_offset = 0x10000,
        .linkedit_address = macho_file.base_address + 0x14000,
        .signature_offset = 0x10400,
        .signature_size = 0x100,
        .uuid = uuid,
    });
    const header = std.mem.bytesToValue(macho.mach_header_64, buffer[0..32]);
    try testing.expectEqual(macho.MH_MAGIC_64, header.magic);
    try testing.expectEqual(macho.CPU_TYPE_ARM64, header.cputype);
    try testing.expect(header.flags & macho.MH_PIE != 0);
    try testing.expectEqual(@as(u32, 11 + 3), header.ncmds);

    var commands = try macho.LoadCommandIterator.init(&header, buffer[32..size]);
    const page_zero = (try commands.next()).?.cast(macho.segment_command_64).?;
    try testing.expectEqualStrings("__PAGEZERO", page_zero.segName());
    try testing.expectEqual(macho_file.base_address, page_zero.vmsize);
    const text_command = (try commands.next()).?;
    const text = text_command.cast(macho.segment_command_64).?;
    try testing.expectEqualStrings("__TEXT", text.segName());
    try testing.expect(text.initprot.EXEC);
    const text_sections = text_command.getSections();
    const text_section = text_sections[0];
    try testing.expectEqualStrings("__text", text_section.sectName());
    try testing.expectEqual(@as(u64, 0x7000 - size), text_sections[0].size);
    const runtime_data = (try commands.next()).?.cast(macho.segment_command_64).?;
    try testing.expectEqualStrings("__RTDATA", runtime_data.segName());
    try testing.expect(runtime_data.initprot.WRITE);
    try testing.expectEqual(@as(u32, 0), runtime_data.nsects);
    const data_command = (try commands.next()).?;
    const data_sections = data_command.getSections();
    const got_section = data_sections[0];
    try testing.expectEqualStrings("__got", got_section.sectName());
    try testing.expectEqual(macho.S_NON_LAZY_SYMBOL_POINTERS, data_sections[0].flags);
    try testing.expectEqual(macho_file.got_size, data_sections[0].size);
    const linkedit = (try commands.next()).?.cast(macho.segment_command_64).?;
    try testing.expectEqualStrings("__LINKEDIT", linkedit.segName());
    try testing.expectEqual(@as(u64, 0x500), linkedit.filesize);
    try testing.expectEqual(@as(u64, 0x4000), linkedit.vmsize);
    const dyld_info = (try commands.next()).?.cast(macho.dyld_info_command).?;
    try testing.expectEqual(@as(u32, 0x10000), dyld_info.bind_off);
    const symbol_table = (try commands.next()).?.cast(macho.symtab_command).?;
    try testing.expectEqual(@as(u32, os_imports.macos_imports.len), symbol_table.nsyms);
    const dynamic_symbol_table = (try commands.next()).?.cast(macho.dysymtab_command).?;
    try testing.expectEqual(symbol_table.nsyms, dynamic_symbol_table.nindirectsyms);
    const dylinker = (try commands.next()).?;
    try testing.expectEqualStrings("/usr/lib/dyld", std.mem.sliceTo(dylinker.data[12..], 0));
    const entry = (try commands.next()).?.cast(macho.entry_point_command).?;
    try testing.expectEqual(@as(u64, size), entry.entryoff);
    _ = (try commands.next()).?.cast(macho.build_version_command).?;
    const uuid_command = (try commands.next()).?.cast(macho.uuid_command).?;
    try testing.expectEqualSlices(u8, &uuid, &uuid_command.uuid);
    const dylib = (try commands.next()).?;
    try testing.expectEqualStrings(os_imports.libsystem_path, dylib.getDylibPathName());
    const signature = (try commands.next()).?.cast(macho.linkedit_data_command).?;
    try testing.expectEqual(@as(u32, 0x10400), signature.dataoff);
    try testing.expectEqual(@as(?macho.LoadCommandIterator.LoadCommand, null), try commands.next());

    macho_file.write_headers(buffer[0..size], &segments, .{
        .processor = .x86_64,
        .entry_offset = size,
        .code_end = 0x7000,
        .got_segment = 2,
        .linkedit_offset = 0x10000,
        .linkedit_address = macho_file.base_address + 0x14000,
        .signature_offset = 0x10400,
        .signature_size = 0x100,
        .uuid = uuid,
    });
    const x86_64_header = std.mem.bytesToValue(macho.mach_header_64, buffer[0..32]);
    try testing.expectEqual(macho.CPU_TYPE_X86_64, x86_64_header.cputype);
}

test "write_linkedit binds every __got entry to its weak libSystem symbol" {
    var buffer: [macho_file.linkedit_size]u8 = undefined;
    macho_file.write_linkedit(&buffer, 3);
    try testing.expectEqual(macho.BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB | 3, buffer[0]);
    try testing.expectEqual(@as(u8, 0), buffer[1]);
    var offset: usize = 4;
    for (os_imports.macos_imports) |function| {
        try testing.expectEqual(
            macho.BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM | macho.BIND_SYMBOL_FLAGS_WEAK_IMPORT,
            buffer[offset],
        );
        const name = std.mem.sliceTo(buffer[offset + 1 ..], 0);
        try testing.expectEqual(@as(u8, '_'), name[0]);
        try testing.expectEqualStrings(function.name, name[1..]);
        offset += 1 + name.len + 1;
        try testing.expectEqual(macho.BIND_OPCODE_DO_BIND, buffer[offset]);
        offset += 1;
    }
    try testing.expectEqual(macho.BIND_OPCODE_DONE, buffer[offset]);

    const symbol_offset = std.mem.alignForward(usize, offset + 1, 8);
    const string_offset = std.mem.alignForward(
        usize,
        symbol_offset + os_imports.macos_imports.len * 20,
        8,
    );
    for (os_imports.macos_imports, 0..) |function, index| {
        const symbol = std.mem.bytesToValue(
            macho.nlist_64,
            buffer[symbol_offset + index * 16 ..][0..16],
        );
        const description: u16 = @bitCast(symbol.n_desc);
        try testing.expect(description & macho.N_WEAK_REF != 0);
        try testing.expectEqual(@as(u16, 1), description >> 8);
        const name = std.mem.sliceTo(buffer[string_offset + symbol.n_strx ..], 0);
        try testing.expectEqualStrings(function.name, name[1..]);
        const indirect_offset = symbol_offset + os_imports.macos_imports.len * 16 + index * 4;
        try testing.expectEqual(
            @as(u32, @intCast(index)),
            std.mem.readInt(u32, buffer[indirect_offset..][0..4], .little),
        );
    }
}

test "compute_uuid hashes every part and sets the version 4 bits" {
    var parts = [_]executable_module.Part{
        .{
            .offset = 0,
            .bytes = "abc",
        },
    };
    var executable: executable_module.Executable = .{
        .parts = .{
            .items = &parts,
            .capacity = 1,
        },
        .size = 3,
    };
    const first = macho_file.compute_uuid(&executable);
    try testing.expectEqual(@as(u8, 4), first[6] >> 4);
    try testing.expectEqual(@as(u8, 2), first[8] >> 6);
    parts[0].bytes = "abd";
    executable.parts.items = &parts;
    const second = macho_file.compute_uuid(&executable);
    try testing.expect(!std.mem.eql(u8, &first, &second));
}
