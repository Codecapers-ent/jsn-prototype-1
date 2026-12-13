//
// Lays out and writes the parts of a macOS executable around the code region the code generator
// fills in: the Mach-O header and load commands before it, and the __DATA segment, the link-edit
// data and the code signature after it. It fills in std.macho's types the way Zig's own Mach-O
// linker (src/link/MachO.zig) does for an executable that links libSystem.
//
// The file is laid out like this, each segment starting on a page boundary:
//
//   __TEXT      The header, the load commands, then the code region: the __text section with
//               the machine code and the __const section with the strings it writes. It is
//               padded with zeros to a whole number of pages.
//   __DATA      The __got section: one 8-byte pointer per MachoImport, which dyld fills in with
//               the address of the libSystem function when it loads the program.
//   __LINKEDIT  The bind opcodes dyld runs to fill in each __got entry, the symbol table, the
//               indirect symbol table, the string table and the code signature.
//
// The header, the load commands and the link-edit tables have the same size for every program,
// and the code signature's size follows from the size of the file before it, so macho_layout
// works out every offset, and the address of every __got entry, before any code is written.
//

const std = @import("std");
const builtin = @import("builtin");
const code_signature = @import("macho-code-signature.zig");
const target = @import("target.zig");

const assert = std.debug.assert;
const macho = std.macho;
const Processor = target.Processor;

//
// The address the start of the file maps to, which is also the size of __PAGEZERO: the low 4 GiB
// are left unmapped so that a null pointer or a truncated 32-bit pointer faults. Every macOS
// linker puts __TEXT here. A code region offset X maps to macho_text_address + X.
//
pub const macho_text_address: u64 = 0x100000000;

//
// A libSystem function the program calls through its __got entry. The value is the index of the
// entry in __got, of the symbol in the symbol table and of the entry in the indirect symbol
// table, which all list the functions in this order.
//
pub const MachoImport = enum(u32) {
    exit = 0,
    write = 1,
};

//
// The number of __got entries, one per MachoImport.
//
const import_count: u32 = std.enums.values(MachoImport).len;

//
// The size of one __got entry: a 64-bit address.
//
const got_entry_size: u32 = 8;

//
// The symbol name of MachoImport.exit, with the leading underscore the C compiler adds on macOS,
// as libSystem exports it.
//
const exit_symbol_name = "_exit";

//
// The symbol name of MachoImport.write, with the leading underscore the C compiler adds on
// macOS, as libSystem exports it.
//
const write_symbol_name = "_write";

//
// The path of the dynamic linker the kernel starts to load the program, as every macOS
// executable names it.
//
const dyld_path = "/usr/lib/dyld";

//
// The path of libSystem, the one library the program links. Its exit and write are the system
// interface macOS keeps stable.
//
const libsystem_path = "/usr/lib/libSystem.B.dylib";

//
// The ordinal of libSystem among the LC_LOAD_DYLIB commands, counting from 1. The bind opcodes
// and the symbol table both name the library of each import by it.
//
const libsystem_ordinal: u8 = 1;

//
// The index of __DATA among the LC_SEGMENT_64 commands, which the bind opcodes name: __PAGEZERO
// is segment 0 and __TEXT is segment 1.
//
const data_segment_index: u8 = 2;

//
// The macOS version 11.0.0, encoded as xxxx.yy.zz in nibbles. It is the first version that runs
// on Apple silicon, so it is the oldest version both executables can name as their minimum and
// their SDK.
//
const macos_version: u32 = 11 << 16;

//
// The size of the LC_LOAD_DYLINKER command: the command, the path and its zero byte, rounded up
// to 8 bytes as Zig's linker rounds every command that holds a string.
//
const dylinker_command_size: u32 =
    std.mem.alignForward(u32, @sizeOf(macho.dylinker_command) + dyld_path.len + 1, 8);

//
// The size of the LC_LOAD_DYLIB command: the command, the path and its zero byte, rounded up to 8
// bytes as Zig's linker rounds it.
//
const dylib_command_size: u32 =
    std.mem.alignForward(u32, @sizeOf(macho.dylib_command) + libsystem_path.len + 1, 8);

//
// The size of the __TEXT segment command with its __text and __const sections.
//
const text_segment_command_size: u32 =
    @sizeOf(macho.segment_command_64) + 2 * @sizeOf(macho.section_64);

//
// The size of the __DATA segment command with its __got section.
//
const data_segment_command_size: u32 =
    @sizeOf(macho.segment_command_64) + @sizeOf(macho.section_64);

//
// The number of load commands __write_macho_file_load_commands writes: four segments,
// LC_DYLD_INFO_ONLY, LC_SYMTAB, LC_DYSYMTAB, LC_LOAD_DYLINKER, LC_MAIN, LC_BUILD_VERSION,
// LC_UUID, LC_LOAD_DYLIB and LC_CODE_SIGNATURE.
//
const load_command_count: u32 = 13;

//
// The size of every load command __write_macho_file_load_commands writes, in the order it writes
// them.
//
const load_commands_size: u32 = @sizeOf(macho.segment_command_64) + text_segment_command_size +
    data_segment_command_size + @sizeOf(macho.segment_command_64) +
    @sizeOf(macho.dyld_info_command) + @sizeOf(macho.symtab_command) +
    @sizeOf(macho.dysymtab_command) + dylinker_command_size + @sizeOf(macho.entry_point_command) +
    @sizeOf(macho.build_version_command) + @sizeOf(macho.uuid_command) + dylib_command_size +
    @sizeOf(macho.linkedit_data_command);

//
// The size of the Mach-O header and the load commands, where the code region starts. It is
// rounded up to 16 bytes so the code starts at an address aligned for a function on both
// processors: 16 bytes on x86_64 and 4 on aarch64.
//
pub const macho_headers_size: u32 =
    std.mem.alignForward(u32, @sizeOf(macho.mach_header_64) + load_commands_size, 16);

//
// The bind opcodes dyld runs to fill in __got, without the padding bind_info adds: select the
// __DATA segment at offset 0, pointers and libSystem, then bind each import in MachoImport
// order. Each BIND_OPCODE_DO_BIND moves on by one pointer, to the next __got entry. Zig's
// src/link/MachO/dyld_info/bind.zig writes the same opcodes.
//
const bind_info_unpadded = [_]u8{
    macho.BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB | data_segment_index,
    0,
    macho.BIND_OPCODE_SET_TYPE_IMM | macho.BIND_TYPE_POINTER,
    macho.BIND_OPCODE_SET_DYLIB_ORDINAL_IMM | libsystem_ordinal,
    macho.BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM,
} ++ exit_symbol_name ++ [_]u8{
    0,
    macho.BIND_OPCODE_DO_BIND,
    macho.BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM,
} ++ write_symbol_name ++ [_]u8{
    0,
    macho.BIND_OPCODE_DO_BIND,
    macho.BIND_OPCODE_DONE,
};
//
// The bind opcodes padded with BIND_OPCODE_DONE to a multiple of 8 bytes, as Apple's ld pads
// them, so the symbol table after them is aligned.
//
const bind_info = bind_info_unpadded ++
    [_]u8{macho.BIND_OPCODE_DONE} ** (std.mem.alignForward(u32, bind_info_unpadded.len, 8) -
        bind_info_unpadded.len);

//
// The string table: an empty name first, as Zig's linker starts it, so that index 0 names no
// symbol, then the name of each import.
//
const string_table = "\x00" ++ exit_symbol_name ++ "\x00" ++ write_symbol_name ++ "\x00";

//
// The symbol table: one undefined external symbol per import, in MachoImport order. The high byte
// of n_desc is the ordinal of the library that defines the symbol, as two-level namespace lookup
// needs, and its low bits are REFERENCE_FLAG_UNDEFINED_NON_LAZY because the program reaches each
// one through a __got pointer. n_sect is 0, NO_SECT, the section number of a symbol another file
// defines.
//
const symbol_table = [import_count]macho.nlist_64{
    .{
        .n_strx = 1,
        .n_type = .{
            .bits = .{
                .ext = true,
                .type = .undf,
                .pext = false,
                .is_stab = 0,
            },
        },
        .n_sect = 0,
        .n_desc = @bitCast(@as(u16, libsystem_ordinal) << 8 |
            macho.REFERENCE_FLAG_UNDEFINED_NON_LAZY),
        .n_value = 0,
    },
    .{
        .n_strx = 1 + exit_symbol_name.len + 1,
        .n_type = .{
            .bits = .{
                .ext = true,
                .type = .undf,
                .pext = false,
                .is_stab = 0,
            },
        },
        .n_sect = 0,
        .n_desc = @bitCast(@as(u16, libsystem_ordinal) << 8 |
            macho.REFERENCE_FLAG_UNDEFINED_NON_LAZY),
        .n_value = 0,
    },
};

//
// The indirect symbol table: the symbol table index of each __got entry's symbol, which the
// __got section's reserved1 field points into from its first entry.
//
const indirect_symbol_table = [import_count]u32{
    @intFromEnum(MachoImport.exit),
    @intFromEnum(MachoImport.write),
};

//
// The offset of the symbol table from the start of __LINKEDIT. The link-edit parts come in the
// order Zig's linker puts them: the bind opcodes first, then the symbol table, the indirect
// symbol table and the string table.
//
const symbol_table_relative_offset: u64 = bind_info.len;

//
// The offset of the indirect symbol table from the start of __LINKEDIT, right after the symbol
// table.
//
const indirect_symbol_table_relative_offset: u64 =
    symbol_table_relative_offset + @sizeOf(@TypeOf(symbol_table));

//
// The offset of the string table from the start of __LINKEDIT, after the indirect symbol table
// and aligned to 8 bytes, as Zig's linker aligns it.
//
const string_table_relative_offset: u64 = std.mem.alignForward(
    u64,
    indirect_symbol_table_relative_offset + @sizeOf(@TypeOf(indirect_symbol_table)),
    8,
);

//
// The header and the load commands are written by copying the native structs, so the compiler
// must run on a little-endian machine, as both targets are, and the structs must have the sizes
// Apple's mach-o/loader.h gives. Each import has its symbol and the symbols are in MachoImport
// order, so a __got entry, a symbol and an indirect symbol table entry share one index.
//
comptime {
    assert(builtin.cpu.arch.endian() == .little);
    assert(@sizeOf(macho.mach_header_64) == 32);
    assert(@sizeOf(macho.segment_command_64) == 72);
    assert(@sizeOf(macho.section_64) == 80);
    assert(@sizeOf(macho.nlist_64) == 16);
    assert(@sizeOf(macho.dyld_info_command) == 48);
    assert(@sizeOf(macho.dysymtab_command) == 80);
    assert(dylinker_command_size == 32);
    assert(dylib_command_size == 56);
    assert(macho_headers_size >= @sizeOf(macho.mach_header_64) + load_commands_size);
    assert(macho_text_address % 0x4000 == 0);
    assert(import_count == symbol_table.len);
    assert(bind_info.len % 8 == 0);
    assert(symbol_table_relative_offset % 8 == 0);
    assert(indirect_symbol_table_relative_offset % 4 == 0);
    assert(std.mem.eql(u8, exit_symbol_name, string_table[symbol_table[0].n_strx..][0..5]));
    assert(std.mem.eql(u8, write_symbol_name, string_table[symbol_table[1].n_strx..][0..6]));
}

//
// Where every part of the executable goes, worked out by macho_layout from the processor and the
// end of the code region before anything is written, so the code generator can size its buffer
// and address the __got entries, and write_macho_file can fill in the rest. Every offset is a
// file offset and every address is the address the offset maps to.
//
pub const MachoLayout = struct {
    //
    // The processor the executable runs on, which decides the page size and the CPU type in the
    // header.
    //
    processor: Processor,

    //
    // The page size every segment starts on: 16 KiB on aarch64 and 4 KiB on x86_64, as Zig's
    // linker uses.
    //
    page_size: u64,

    //
    // The end of the code region the code generator writes, which starts at macho_headers_size.
    //
    region_end: u64,

    //
    // The size of __TEXT in the file and in memory: the headers and the code region rounded up to
    // a whole number of pages. __TEXT starts at offset 0.
    //
    text_size: u64,

    //
    // The offset of __DATA, whose one section is __got, so it is also the offset of __got.
    //
    data_offset: u64,

    //
    // The address of __DATA, which is also the address of the first __got entry.
    //
    data_address: u64,

    //
    // The offset of __LINKEDIT, one page after __DATA.
    //
    linkedit_offset: u64,

    //
    // The address of __LINKEDIT.
    //
    linkedit_address: u64,

    //
    // The offset of the bind opcodes, at the start of __LINKEDIT.
    //
    bind_info_offset: u64,

    //
    // The offset of the symbol table.
    //
    symbol_table_offset: u64,

    //
    // The offset of the indirect symbol table.
    //
    indirect_symbol_table_offset: u64,

    //
    // The offset of the string table.
    //
    string_table_offset: u64,

    //
    // The offset of the code signature, 16-byte aligned as Apple's tools need it. The signature
    // covers every byte before it.
    //
    signature_offset: u64,

    //
    // The number of bytes kept for the code signature, from code_signature_size.
    //
    signature_size: u64,

    //
    // The size of the whole file: the code signature is last.
    //
    file_size: u64,
};

//
// Works out where every part of the executable for `processor` goes when the code region the code
// generator writes ends at file offset `region_end`, so the code generator can allocate a buffer
// of layout.file_size bytes and compute the address of each __got entry before writing code.
//
pub fn macho_layout(processor: Processor, region_end: u64) MachoLayout {
    assert(region_end > macho_headers_size);
    assert(region_end < std.math.maxInt(u32));

    var page_size: u64 = 0;
    switch (processor) {
        .x86_64 => {
            page_size = 0x1000;
        },
        .aarch64 => {
            page_size = 0x4000;
        },
    }
    const text_size = std.mem.alignForward(u64, region_end, page_size);
    const data_offset = text_size;
    const linkedit_offset = data_offset + page_size;
    const signature_offset = std.mem.alignForward(
        u64,
        linkedit_offset + string_table_relative_offset + string_table.len,
        16,
    );
    const signature_size = code_signature.code_signature_size(signature_offset);
    const layout: MachoLayout = .{
        .processor = processor,
        .page_size = page_size,
        .region_end = region_end,
        .text_size = text_size,
        .data_offset = data_offset,
        .data_address = macho_text_address + data_offset,
        .linkedit_offset = linkedit_offset,
        .linkedit_address = macho_text_address + linkedit_offset,
        .bind_info_offset = linkedit_offset,
        .symbol_table_offset = linkedit_offset + symbol_table_relative_offset,
        .indirect_symbol_table_offset = linkedit_offset + indirect_symbol_table_relative_offset,
        .string_table_offset = linkedit_offset + string_table_relative_offset,
        .signature_offset = signature_offset,
        .signature_size = signature_size,
        .file_size = signature_offset + signature_size,
    };
    assert(layout.file_size <= std.math.maxInt(u32));
    assert(import_count * got_entry_size <= page_size);
    return layout;
}

//
// Returns the address of the __got entry for `import`, which holds the address of the libSystem
// function once dyld has loaded the program, so the code generator can call the function through
// it.
//
pub fn macho_import_address(layout: *const MachoLayout, import: MachoImport) u64 {
    assert(layout.data_address == macho_text_address + layout.data_offset);

    const address = layout.data_address + @as(u64, @intFromEnum(import)) * got_entry_size;
    assert(address < layout.linkedit_address);
    return address;
}

//
// The parts of the code region write_macho_file needs to know to describe it in the load
// commands.
//
pub const MachoWriteOptions = struct {
    //
    // The file offset of the entry code, where the program starts. It is inside the __text
    // section.
    //
    entry_offset: u64,

    //
    // The file offset where the machine code ends and the strings start, which splits the code
    // region into the __text and __const sections.
    //
    strings_offset: u64,
};

//
// Writes every part of the executable around the code region in `buffer`, the whole file, whose
// code region the code generator has already filled in: the header and the load commands before
// it, then the zero padding, __DATA and the link-edit data after it, and last the code signature
// over every byte before the signature. Only buffer[0..macho_headers_size] and the bytes from
// layout.region_end on are written, so the code region is left as it is. Tasks of `io` hash the
// pages of the code signature.
//
pub fn write_macho_file(
    io: std.Io,
    buffer: []u8,
    layout: *const MachoLayout,
    options: MachoWriteOptions,
) void {
    assert(buffer.len == layout.file_size);
    assert(options.entry_offset >= macho_headers_size);
    assert(options.entry_offset < options.strings_offset);
    assert(options.strings_offset <= layout.region_end);
    if (layout.processor == .aarch64) assert(options.entry_offset % 4 == 0);
    if (layout.processor == .aarch64) assert(options.strings_offset % 4 == 0);

    const region = buffer[macho_headers_size..layout.region_end];
    const uuid = __write_macho_file_uuid(region);
    __write_macho_file_load_commands(buffer[0..macho_headers_size], layout, options, &uuid);

    //
    // Everything after the code region is zero but the link-edit parts: the rest of the last
    // __TEXT page, the __got entries that dyld fills in, the rest of the __DATA page and the
    // padding between the link-edit parts.
    //
    const after_region = buffer[layout.region_end..];
    @memset(after_region, 0);
    @memcpy(buffer[layout.bind_info_offset..][0..bind_info.len], bind_info);
    @memcpy(
        buffer[layout.symbol_table_offset..][0..@sizeOf(@TypeOf(symbol_table))],
        std.mem.asBytes(&symbol_table),
    );
    @memcpy(
        buffer[layout.indirect_symbol_table_offset..][0..@sizeOf(@TypeOf(indirect_symbol_table))],
        std.mem.asBytes(&indirect_symbol_table),
    );
    @memcpy(buffer[layout.string_table_offset..][0..string_table.len], string_table);

    code_signature.write_code_signature(
        io,
        buffer[layout.signature_offset..],
        buffer[0..layout.signature_offset],
        layout.text_size,
    );
    assert(region.len == layout.region_end - macho_headers_size);
}

//
// Returns the UUID of the executable: two 64-bit XxHash3 hashes of the code `region`, with seeds
// 0 and 1, little-endian one after the other, with the RFC 4122 version 4 and variant bits set,
// as LC_UUID needs a conforming UUID. A UUID made from the code is the same on every compile of
// the same program, as Zig's linker makes it the same by hashing the file. The UUID only has to
// tell executables apart, so it uses XxHash3, which reads the code many times faster than SHA-256.
//
pub fn __write_macho_file_uuid(region: []const u8) [16]u8 {
    assert(region.len > 0);

    var uuid: [16]u8 = undefined;
    std.mem.writeInt(u64, uuid[0..8], std.hash.XxHash3.hash(0, region), .little);
    std.mem.writeInt(u64, uuid[8..16], std.hash.XxHash3.hash(1, region), .little);
    uuid[6] = (uuid[6] & 0x0f) | 0x40;
    uuid[8] = (uuid[8] & 0x3f) | 0x80;
    assert(uuid[6] >> 4 == 4);
    assert(uuid[8] >> 6 == 2);
    return uuid;
}

//
// Writes the Mach-O header and every load command into `headers`, the first macho_headers_size
// bytes of the file, so the kernel and dyld can map the segments, bind the imports and start the
// program at its entry code. The commands come in the order Zig's linker writes them.
//
pub fn __write_macho_file_load_commands(
    headers: []u8,
    layout: *const MachoLayout,
    options: MachoWriteOptions,
    uuid: *const [16]u8,
) void {
    assert(headers.len == macho_headers_size);
    assert(layout.region_end > macho_headers_size);

    @memset(headers, 0);

    //
    // ld64 and Zig's linker set MH_NOUNDEFS on an executable whose undefined symbols all come
    // from a library with two-level namespace lookup, as these do.
    //
    var header: macho.mach_header_64 = .{
        .magic = macho.MH_MAGIC_64,
        .cputype = 0,
        .cpusubtype = 0,
        .filetype = macho.MH_EXECUTE,
        .ncmds = load_command_count,
        .sizeofcmds = load_commands_size,
        .flags = macho.MH_NOUNDEFS | macho.MH_DYLDLINK | macho.MH_TWOLEVEL | macho.MH_PIE |
            macho.MH_NO_REEXPORTED_DYLIBS,
        .reserved = 0,
    };
    switch (layout.processor) {
        .x86_64 => {
            header.cputype = macho.CPU_TYPE_X86_64;
            header.cpusubtype = macho.CPU_SUBTYPE_X86_64_ALL;
        },
        .aarch64 => {
            header.cputype = macho.CPU_TYPE_ARM64;
            header.cpusubtype = macho.CPU_SUBTYPE_ARM_ALL;
        },
    }
    var offset: u32 = 0;
    offset = __write_macho_file_load_commands_append(headers, offset, std.mem.asBytes(&header));

    const page_zero: macho.segment_command_64 = .{
        .cmd = .SEGMENT_64,
        .cmdsize = @sizeOf(macho.segment_command_64),
        .segname = __write_macho_file_load_commands_name("__PAGEZERO"),
        .vmaddr = 0,
        .vmsize = macho_text_address,
        .fileoff = 0,
        .filesize = 0,
        .maxprot = .{},
        .initprot = .{},
        .nsects = 0,
        .flags = 0,
    };
    offset = __write_macho_file_load_commands_append(headers, offset, std.mem.asBytes(&page_zero));

    const text_segment: macho.segment_command_64 = .{
        .cmd = .SEGMENT_64,
        .cmdsize = text_segment_command_size,
        .segname = __write_macho_file_load_commands_name("__TEXT"),
        .vmaddr = macho_text_address,
        .vmsize = layout.text_size,
        .fileoff = 0,
        .filesize = layout.text_size,
        .maxprot = .{
            .READ = true,
            .EXEC = true,
        },
        .initprot = .{
            .READ = true,
            .EXEC = true,
        },
        .nsects = 2,
        .flags = 0,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&text_segment),
    );

    //
    // __text is 4-byte aligned, the size of an aarch64 instruction, and starts at the 16-byte
    // aligned macho_headers_size. The strings are bytes, so __const has an alignment of 1. Each
    // string ends in a line feed, so __const is a regular section, as S_CSTRING_LITERALS is for
    // strings that end in a zero byte.
    //
    const text_section: macho.section_64 = .{
        .sectname = __write_macho_file_load_commands_name("__text"),
        .segname = __write_macho_file_load_commands_name("__TEXT"),
        .addr = macho_text_address + macho_headers_size,
        .size = options.strings_offset - macho_headers_size,
        .offset = macho_headers_size,
        .@"align" = 2,
        .reloff = 0,
        .nreloc = 0,
        .flags = macho.S_REGULAR | macho.S_ATTR_PURE_INSTRUCTIONS |
            macho.S_ATTR_SOME_INSTRUCTIONS,
        .reserved1 = 0,
        .reserved2 = 0,
        .reserved3 = 0,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&text_section),
    );
    const const_section: macho.section_64 = .{
        .sectname = __write_macho_file_load_commands_name("__const"),
        .segname = __write_macho_file_load_commands_name("__TEXT"),
        .addr = macho_text_address + options.strings_offset,
        .size = layout.region_end - options.strings_offset,
        .offset = @intCast(options.strings_offset),
        .@"align" = 0,
        .reloff = 0,
        .nreloc = 0,
        .flags = macho.S_REGULAR,
        .reserved1 = 0,
        .reserved2 = 0,
        .reserved3 = 0,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&const_section),
    );

    //
    // __DATA keeps a whole page in memory but only the __got entries in the file.
    //
    const data_segment: macho.segment_command_64 = .{
        .cmd = .SEGMENT_64,
        .cmdsize = data_segment_command_size,
        .segname = __write_macho_file_load_commands_name("__DATA"),
        .vmaddr = layout.data_address,
        .vmsize = layout.page_size,
        .fileoff = layout.data_offset,
        .filesize = import_count * got_entry_size,
        .maxprot = .{
            .READ = true,
            .WRITE = true,
        },
        .initprot = .{
            .READ = true,
            .WRITE = true,
        },
        .nsects = 1,
        .flags = 0,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&data_segment),
    );
    const got_section: macho.section_64 = .{
        .sectname = __write_macho_file_load_commands_name("__got"),
        .segname = __write_macho_file_load_commands_name("__DATA"),
        .addr = layout.data_address,
        .size = import_count * got_entry_size,
        .offset = @intCast(layout.data_offset),
        .@"align" = 3,
        .reloff = 0,
        .nreloc = 0,
        .flags = macho.S_NON_LAZY_SYMBOL_POINTERS,
        .reserved1 = 0,
        .reserved2 = 0,
        .reserved3 = 0,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&got_section),
    );

    const linkedit_size = layout.file_size - layout.linkedit_offset;
    const linkedit_segment: macho.segment_command_64 = .{
        .cmd = .SEGMENT_64,
        .cmdsize = @sizeOf(macho.segment_command_64),
        .segname = __write_macho_file_load_commands_name("__LINKEDIT"),
        .vmaddr = layout.linkedit_address,
        .vmsize = std.mem.alignForward(u64, linkedit_size, layout.page_size),
        .fileoff = layout.linkedit_offset,
        .filesize = linkedit_size,
        .maxprot = .{
            .READ = true,
        },
        .initprot = .{
            .READ = true,
        },
        .nsects = 0,
        .flags = 0,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&linkedit_segment),
    );

    const dyld_info: macho.dyld_info_command = .{
        .cmd = .DYLD_INFO_ONLY,
        .cmdsize = @sizeOf(macho.dyld_info_command),
        .rebase_off = 0,
        .rebase_size = 0,
        .bind_off = @intCast(layout.bind_info_offset),
        .bind_size = bind_info.len,
        .weak_bind_off = 0,
        .weak_bind_size = 0,
        .lazy_bind_off = 0,
        .lazy_bind_size = 0,
        .export_off = 0,
        .export_size = 0,
    };
    offset = __write_macho_file_load_commands_append(headers, offset, std.mem.asBytes(&dyld_info));

    const symbol_table_command: macho.symtab_command = .{
        .cmd = .SYMTAB,
        .cmdsize = @sizeOf(macho.symtab_command),
        .symoff = @intCast(layout.symbol_table_offset),
        .nsyms = import_count,
        .stroff = @intCast(layout.string_table_offset),
        .strsize = string_table.len,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&symbol_table_command),
    );

    //
    // Every symbol is undefined, so the undefined symbols are the whole symbol table.
    //
    const dynamic_symbol_table_command: macho.dysymtab_command = .{
        .cmd = .DYSYMTAB,
        .cmdsize = @sizeOf(macho.dysymtab_command),
        .ilocalsym = 0,
        .nlocalsym = 0,
        .iextdefsym = 0,
        .nextdefsym = 0,
        .iundefsym = 0,
        .nundefsym = import_count,
        .tocoff = 0,
        .ntoc = 0,
        .modtaboff = 0,
        .nmodtab = 0,
        .extrefsymoff = 0,
        .nextrefsyms = 0,
        .indirectsymoff = @intCast(layout.indirect_symbol_table_offset),
        .nindirectsyms = import_count,
        .extreloff = 0,
        .nextrel = 0,
        .locreloff = 0,
        .nlocrel = 0,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&dynamic_symbol_table_command),
    );

    //
    // The path follows the command, and the bytes after it are already zero.
    //
    const dylinker_command_offset = offset;
    const dylinker: macho.dylinker_command = .{
        .cmd = .LOAD_DYLINKER,
        .cmdsize = dylinker_command_size,
        .name = @sizeOf(macho.dylinker_command),
    };
    offset = __write_macho_file_load_commands_append(headers, offset, std.mem.asBytes(&dylinker));
    offset = __write_macho_file_load_commands_append(headers, offset, dyld_path);
    offset = dylinker_command_offset + dylinker_command_size;

    //
    // A stack size of 0 gives the program the default stack.
    //
    const entry_point: macho.entry_point_command = .{
        .cmd = .MAIN,
        .cmdsize = @sizeOf(macho.entry_point_command),
        .entryoff = options.entry_offset,
        .stacksize = 0,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&entry_point),
    );

    const build_version: macho.build_version_command = .{
        .cmd = .BUILD_VERSION,
        .cmdsize = @sizeOf(macho.build_version_command),
        .platform = .MACOS,
        .minos = macos_version,
        .sdk = macos_version,
        .ntools = 0,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&build_version),
    );

    const uuid_command: macho.uuid_command = .{
        .cmd = .UUID,
        .cmdsize = @sizeOf(macho.uuid_command),
        .uuid = uuid.*,
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&uuid_command),
    );

    //
    // The timestamp 2 and the versions are the ones Zig's linker writes for libSystem: dyld
    // loads any libSystem whose compatibility version is at least 1.0.0. The path follows the
    // command, and the bytes after it are already zero.
    //
    const dylib_command_offset = offset;
    const dylib: macho.dylib_command = .{
        .cmd = .LOAD_DYLIB,
        .cmdsize = dylib_command_size,
        .dylib = .{
            .name = @sizeOf(macho.dylib_command),
            .timestamp = 2,
            .current_version = 1356 << 16,
            .compatibility_version = 1 << 16,
        },
    };
    offset = __write_macho_file_load_commands_append(headers, offset, std.mem.asBytes(&dylib));
    offset = __write_macho_file_load_commands_append(headers, offset, libsystem_path);
    offset = dylib_command_offset + dylib_command_size;

    const signature_command: macho.linkedit_data_command = .{
        .cmd = .CODE_SIGNATURE,
        .cmdsize = @sizeOf(macho.linkedit_data_command),
        .dataoff = @intCast(layout.signature_offset),
        .datasize = @intCast(layout.signature_size),
    };
    offset = __write_macho_file_load_commands_append(
        headers,
        offset,
        std.mem.asBytes(&signature_command),
    );
    assert(offset == @sizeOf(macho.mach_header_64) + load_commands_size);
}

//
// Copies `bytes` into `headers` at `offset` and returns the offset after them, so
// __write_macho_file_load_commands can write the header and the load commands one after another.
//
pub fn __write_macho_file_load_commands_append(
    headers: []u8,
    offset: u32,
    bytes: []const u8,
) u32 {
    assert(bytes.len > 0);
    assert(offset + bytes.len <= headers.len);

    @memcpy(headers[offset..][0..bytes.len], bytes);
    const end: u32 = @intCast(offset + bytes.len);
    assert(end > offset);
    return end;
}

//
// Returns `name` as the 16-byte field a segment or section name fills in a load command, padded
// with zero bytes, so __write_macho_file_load_commands can name each segment and section.
//
pub fn __write_macho_file_load_commands_name(name: []const u8) [16]u8 {
    assert(name.len > 0);
    assert(name.len <= 16);

    var field = [_]u8{0} ** 16;
    @memcpy(field[0..name.len], name);
    return field;
}

test {
    _ = @import("macho-file.test.zig");
}
