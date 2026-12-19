//
// Writes the parts of a macOS executable the linker does not lay out itself: the Mach-O header
// and load commands at the start of the file, and the __LINKEDIT data after the segments, which
// binds the __got entries to the libSystem functions the runtime calls. It fills in std.macho's
// types the way Zig's own Mach-O linker (src/link/MachO.zig) does for an executable that links
// libSystem.
//
// The segments come in this order:
//
//   __PAGEZERO  The low 4 GiB, left unmapped so that a null or truncated pointer faults.
//   __TEXT      The headers, the generated code and read-only data and the runtime image's code
//               and read-only data, as the linker lays them out.
//   ...         The linker's writable segments, the last one holding the __got at its start.
//   __LINKEDIT  The bind opcodes dyld runs to fill in each __got entry, the symbol table, the
//               indirect symbol table, the string table and the code signature.
//
// The executable is position independent: the kernel may load it anywhere, and the runtime adds
// the slide to the absolute addresses the linker lists in ProgramInfo's relocation table.
//

const std = @import("std");
const builtin = @import("builtin");
const executable_module = @import("executable.zig");
const os_imports = @import("os-imports.zig");
const target = @import("target.zig");

const assert = std.debug.assert;
const macho = std.macho;
const Executable = executable_module.Executable;
const Processor = target.Processor;
const Segment = executable_module.Segment;

//
// The address the start of the file maps to, which is also the size of __PAGEZERO. Every macOS
// linker puts __TEXT here.
//
pub const base_address: u64 = 0x100000000;

//
// The functions the __got binds, in imports table order.
//
const imports = os_imports.macos_imports;

//
// How many functions the __got binds.
//
const import_count: u32 = imports.len;

//
// The size of the __got: one 8-byte address per import.
//
pub const got_size: u64 = import_count * 8;

//
// The path of the dynamic linker the kernel starts to load the program.
//
const dyld_path = "/usr/lib/dyld";

//
// The ordinal of libSystem among the LC_LOAD_DYLIB commands, counting from 1.
//
const libsystem_ordinal: u8 = 1;

//
// The macOS version 11.0.0, encoded as xxxx.yy.zz in nibbles: the first version that runs on Apple
// silicon, so both executables name it as their minimum and their SDK.
//
const macos_version: u32 = 11 << 16;

//
// The size of the LC_LOAD_DYLINKER command: the command, the path and its zero byte, rounded up
// to 8 bytes.
//
const dylinker_command_size: u32 =
    std.mem.alignForward(u32, @sizeOf(macho.dylinker_command) + dyld_path.len + 1, 8);

//
// The size of the LC_LOAD_DYLIB command: the command, the path and its zero byte, rounded up to
// 8 bytes.
//
const dylib_command_size: u32 =
    std.mem.alignForward(u32, @sizeOf(macho.dylib_command) + os_imports.libsystem_path.len + 1, 8);

//
// The size of the load commands other than the linker's segments: __PAGEZERO, the __text and
// __got sections, __LINKEDIT, LC_DYLD_INFO_ONLY, LC_SYMTAB, LC_DYSYMTAB, LC_LOAD_DYLINKER,
// LC_MAIN, LC_BUILD_VERSION, LC_UUID, LC_LOAD_DYLIB and LC_CODE_SIGNATURE.
//
const fixed_commands_size: u32 = 2 * @sizeOf(macho.segment_command_64) +
    2 * @sizeOf(macho.section_64) + @sizeOf(macho.dyld_info_command) +
    @sizeOf(macho.symtab_command) + @sizeOf(macho.dysymtab_command) + dylinker_command_size +
    @sizeOf(macho.entry_point_command) + @sizeOf(macho.build_version_command) +
    @sizeOf(macho.uuid_command) + dylib_command_size + @sizeOf(macho.linkedit_data_command);

//
// How many load commands there are other than the linker's segments.
//
const fixed_command_count: u32 = 11;

//
// The size of the bind opcodes: select the segment of the __got at its offset 0, pointers and
// libSystem, then a weak import and a bind of each function, which moves on to the next entry,
// and BIND_OPCODE_DONE, padded with more BIND_OPCODE_DONE to 8 bytes.
//
const bind_info_size: u32 = bind_size: {
    var size: u32 = 2 + 1 + 1;
    for (imports) |function| {
        size += 1 + 1 + function.name.len + 1 + 1;
    }
    break :bind_size std.mem.alignForward(u32, size + 1, 8);
};

//
// The string table: an empty name first, so that index 0 names no symbol, then the name of each
// import with the leading underscore of a C symbol.
//
const string_table = strings: {
    var strings: []const u8 = "\x00";
    for (imports) |function| {
        strings = strings ++ "_" ++ function.name ++ "\x00";
    }
    break :strings strings;
};

//
// The offset of the symbol table from the start of __LINKEDIT, after the bind opcodes.
//
const symbol_table_offset: u32 = bind_info_size;

//
// The offset of the indirect symbol table, after the symbol table.
//
const indirect_symbol_table_offset: u32 =
    symbol_table_offset + import_count * @sizeOf(macho.nlist_64);

//
// The offset of the string table, after the indirect symbol table, aligned to 8.
//
const string_table_offset: u32 =
    std.mem.alignForward(u32, indirect_symbol_table_offset + import_count * 4, 8);

//
// The size of the link-edit data before the code signature.
//
pub const linkedit_size: u32 =
    std.mem.alignForward(u32, string_table_offset + string_table.len, 16);

//
// The header and the load commands are written by copying the native structs, so the compiler
// must run on a little-endian machine, and the structs must have the sizes Apple's
// mach-o/loader.h gives.
//
comptime {
    assert(builtin.cpu.arch.endian() == .little);
    assert(@sizeOf(macho.mach_header_64) == 32);
    assert(@sizeOf(macho.segment_command_64) == 72);
    assert(@sizeOf(macho.section_64) == 80);
    assert(@sizeOf(macho.nlist_64) == 16);
    assert(dylinker_command_size == 32);
    assert(dylib_command_size == 56);
    assert(base_address % 0x4000 == 0);
}

//
// Returns the page size every segment starts on: 16 KiB on aarch64 and 4 KiB on x86_64.
//
pub fn page_size(processor: Processor) u64 {
    switch (processor) {
        .x86_64 => {
            return 0x1000;
        },
        .aarch64 => {
            return 0x4000;
        },
    }
}

//
// Returns the size of the header and the load commands for `segment_count` linker segments,
// rounded up to 16 so the code after them is aligned for a function on both processors.
//
pub fn headers_size(segment_count: u32) u32 {
    assert(segment_count >= 2);
    const size = @sizeOf(macho.mach_header_64) + fixed_commands_size +
        segment_count * @sizeOf(macho.segment_command_64);
    return std.mem.alignForward(u32, size, 16);
}

//
// Writes the link-edit data before the code signature into `buffer`, linkedit_size bytes: the
// bind opcodes that bind each __got entry in the segment at `got_segment_index` among the load
// commands, the symbol table, the indirect symbol table and the string table. Each import is
// weak, so dyld starts the program even on a macOS whose libSystem lacks one of the functions,
// and the runtime finds its address zero.
//
pub fn write_linkedit(buffer: []u8, got_segment_index: u8) void {
    assert(buffer.len == linkedit_size);
    assert(got_segment_index < 16);

    @memset(buffer, 0);
    var offset: usize = 0;
    const opening = [_]u8{
        macho.BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB | got_segment_index,
        0,
        macho.BIND_OPCODE_SET_TYPE_IMM | macho.BIND_TYPE_POINTER,
        macho.BIND_OPCODE_SET_DYLIB_ORDINAL_IMM | libsystem_ordinal,
    };
    @memcpy(buffer[0..opening.len], &opening);
    offset += opening.len;
    var string_offset: u32 = 1;
    for (imports, 0..) |function, index| {
        buffer[offset] = macho.BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM |
            macho.BIND_SYMBOL_FLAGS_WEAK_IMPORT;
        offset += 1;
        buffer[offset] = '_';
        @memcpy(buffer[offset + 1 ..][0..function.name.len], function.name);
        offset += 1 + function.name.len + 1;
        buffer[offset] = macho.BIND_OPCODE_DO_BIND;
        offset += 1;

        const symbol: macho.nlist_64 = .{
            .n_strx = string_offset,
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
                macho.REFERENCE_FLAG_UNDEFINED_NON_LAZY | macho.N_WEAK_REF),
            .n_value = 0,
        };
        const symbol_offset = symbol_table_offset + index * @sizeOf(macho.nlist_64);
        @memcpy(buffer[symbol_offset..][0..@sizeOf(macho.nlist_64)], std.mem.asBytes(&symbol));
        const indirect_offset = indirect_symbol_table_offset + index * 4;
        std.mem.writeInt(u32, buffer[indirect_offset..][0..4], @intCast(index), .little);
        string_offset += @intCast(1 + function.name.len + 1);
    }
    @memset(buffer[offset..bind_info_size], macho.BIND_OPCODE_DONE);
    @memcpy(buffer[string_table_offset..][0..string_table.len], string_table);
    assert(string_offset == string_table.len);
}

//
// What write_headers needs beyond the segments.
//
pub const HeaderOptions = struct {
    //
    // The processor, which decides the CPU type and the page size.
    //
    processor: Processor,

    //
    // The file offset of the entry code.
    //
    entry_offset: u64,

    //
    // The file offset where the code after the headers ends, the end of the __text section.
    //
    code_end: u64,

    //
    // The index of the segment that holds the __got at its start.
    //
    got_segment: u32,

    //
    // The file offset of __LINKEDIT.
    //
    linkedit_offset: u64,

    //
    // The address of __LINKEDIT.
    //
    linkedit_address: u64,

    //
    // The file offset of the code signature, the last part of __LINKEDIT.
    //
    signature_offset: u64,

    //
    // The size of the code signature.
    //
    signature_size: u64,

    //
    // The executable's UUID.
    //
    uuid: [16]u8,
};

//
// Writes the Mach-O header and every load command into `buffer`, headers_size(segments.len)
// bytes, so the kernel and dyld can map the segments, bind the imports and start the program at
// its entry code. The first segment is __TEXT, which starts at the start of the file.
//
pub fn write_headers(buffer: []u8, segments: []const Segment, options: HeaderOptions) void {
    assert(buffer.len == headers_size(@intCast(segments.len)));
    assert(segments[0].file_offset == 0);
    assert(options.got_segment < segments.len);

    @memset(buffer, 0);
    var header: macho.mach_header_64 = .{
        .magic = macho.MH_MAGIC_64,
        .cputype = macho.CPU_TYPE_X86_64,
        .cpusubtype = macho.CPU_SUBTYPE_X86_64_ALL,
        .filetype = macho.MH_EXECUTE,
        .ncmds = fixed_command_count + @as(u32, @intCast(segments.len)),
        .sizeofcmds = fixed_commands_size +
            @as(u32, @intCast(segments.len)) * @sizeOf(macho.segment_command_64),
        .flags = macho.MH_NOUNDEFS | macho.MH_DYLDLINK | macho.MH_TWOLEVEL | macho.MH_PIE |
            macho.MH_NO_REEXPORTED_DYLIBS,
        .reserved = 0,
    };
    if (options.processor == .aarch64) {
        header.cputype = macho.CPU_TYPE_ARM64;
        header.cpusubtype = macho.CPU_SUBTYPE_ARM_ALL;
    }
    var offset: u32 = 0;
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&header));

    const page_zero: macho.segment_command_64 = .{
        .cmd = .SEGMENT_64,
        .cmdsize = @sizeOf(macho.segment_command_64),
        .segname = __write_headers_name("__PAGEZERO"),
        .vmaddr = 0,
        .vmsize = base_address,
        .fileoff = 0,
        .filesize = 0,
        .maxprot = .{},
        .initprot = .{},
        .nsects = 0,
        .flags = 0,
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&page_zero));
    for (segments, 0..) |segment, index| {
        offset = __write_headers_segment(buffer, offset, segment, index, options);
    }

    const linkedit_file_size = options.signature_offset + options.signature_size -
        options.linkedit_offset;
    const linkedit_segment: macho.segment_command_64 = .{
        .cmd = .SEGMENT_64,
        .cmdsize = @sizeOf(macho.segment_command_64),
        .segname = __write_headers_name("__LINKEDIT"),
        .vmaddr = options.linkedit_address,
        .vmsize = std.mem.alignForward(u64, linkedit_file_size, page_size(options.processor)),
        .fileoff = options.linkedit_offset,
        .filesize = linkedit_file_size,
        .maxprot = .{
            .READ = true,
        },
        .initprot = .{
            .READ = true,
        },
        .nsects = 0,
        .flags = 0,
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&linkedit_segment));
    offset = __write_headers_linkedit_commands(buffer, offset, options);

    //
    // The path follows the command, and the bytes after it are already zero.
    //
    const dylinker_offset = offset;
    const dylinker: macho.dylinker_command = .{
        .cmd = .LOAD_DYLINKER,
        .cmdsize = dylinker_command_size,
        .name = @sizeOf(macho.dylinker_command),
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&dylinker));
    offset = __write_headers_append(buffer, offset, dyld_path);
    offset = dylinker_offset + dylinker_command_size;

    //
    // A stack size of 0 gives the program the default stack of 8 MiB.
    //
    const entry_point: macho.entry_point_command = .{
        .cmd = .MAIN,
        .cmdsize = @sizeOf(macho.entry_point_command),
        .entryoff = options.entry_offset,
        .stacksize = 0,
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&entry_point));
    const build_version: macho.build_version_command = .{
        .cmd = .BUILD_VERSION,
        .cmdsize = @sizeOf(macho.build_version_command),
        .platform = .MACOS,
        .minos = macos_version,
        .sdk = macos_version,
        .ntools = 0,
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&build_version));
    const uuid_command: macho.uuid_command = .{
        .cmd = .UUID,
        .cmdsize = @sizeOf(macho.uuid_command),
        .uuid = options.uuid,
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&uuid_command));

    //
    // The timestamp 2 and the versions are the ones Zig's linker writes for libSystem.
    //
    const dylib_offset = offset;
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
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&dylib));
    offset = __write_headers_append(buffer, offset, os_imports.libsystem_path);
    offset = dylib_offset + dylib_command_size;

    const signature_command: macho.linkedit_data_command = .{
        .cmd = .CODE_SIGNATURE,
        .cmdsize = @sizeOf(macho.linkedit_data_command),
        .dataoff = @intCast(options.signature_offset),
        .datasize = @intCast(options.signature_size),
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&signature_command));
    assert(offset == @sizeOf(macho.mach_header_64) + header.sizeofcmds);
}

//
// Appends the load command of the linker segment `segment` at `index`, with its section: __text
// in __TEXT from the end of the headers to the end of the code, and __got at the start of the
// segment that holds it.
//
pub fn __write_headers_segment(
    buffer: []u8,
    start: u32,
    segment: Segment,
    index: usize,
    options: HeaderOptions,
) u32 {
    assert(segment.name.len <= 16);
    assert(segment.address % page_size(options.processor) == 0);

    var section_count: u32 = 0;
    if (index == 0 or index == options.got_segment) {
        section_count = 1;
    }
    var protection: macho.vm_prot_t = .{
        .READ = true,
        .WRITE = true,
    };
    if (segment.is_executable) {
        protection = .{
            .READ = true,
            .EXEC = true,
        };
    }
    const command: macho.segment_command_64 = .{
        .cmd = .SEGMENT_64,
        .cmdsize = @sizeOf(macho.segment_command_64) + section_count * @sizeOf(macho.section_64),
        .segname = __write_headers_name(segment.name),
        .vmaddr = segment.address,
        .vmsize = segment.memory_size,
        .fileoff = segment.file_offset,
        .filesize = segment.file_size,
        .maxprot = protection,
        .initprot = protection,
        .nsects = section_count,
        .flags = 0,
    };
    var offset = __write_headers_append(buffer, start, std.mem.asBytes(&command));
    if (index == 0) {
        const code_start = options.entry_offset;
        const text_section: macho.section_64 = .{
            .sectname = __write_headers_name("__text"),
            .segname = __write_headers_name(segment.name),
            .addr = segment.address + code_start,
            .size = options.code_end - code_start,
            .offset = @intCast(code_start),
            .@"align" = 2,
            .reloff = 0,
            .nreloc = 0,
            .flags = macho.S_REGULAR | macho.S_ATTR_PURE_INSTRUCTIONS |
                macho.S_ATTR_SOME_INSTRUCTIONS,
            .reserved1 = 0,
            .reserved2 = 0,
            .reserved3 = 0,
        };
        offset = __write_headers_append(buffer, offset, std.mem.asBytes(&text_section));
    } else if (index == options.got_segment) {
        const got_section: macho.section_64 = .{
            .sectname = __write_headers_name("__got"),
            .segname = __write_headers_name(segment.name),
            .addr = segment.address,
            .size = got_size,
            .offset = @intCast(segment.file_offset),
            .@"align" = 3,
            .reloff = 0,
            .nreloc = 0,
            .flags = macho.S_NON_LAZY_SYMBOL_POINTERS,
            .reserved1 = 0,
            .reserved2 = 0,
            .reserved3 = 0,
        };
        offset = __write_headers_append(buffer, offset, std.mem.asBytes(&got_section));
    }
    assert(offset == start + command.cmdsize);
    return offset;
}

//
// Appends LC_DYLD_INFO_ONLY, LC_SYMTAB and LC_DYSYMTAB, which point into __LINKEDIT.
//
pub fn __write_headers_linkedit_commands(buffer: []u8, start: u32, options: HeaderOptions) u32 {
    assert(options.linkedit_offset > 0);

    const linkedit: u32 = @intCast(options.linkedit_offset);
    const dyld_info: macho.dyld_info_command = .{
        .cmd = .DYLD_INFO_ONLY,
        .cmdsize = @sizeOf(macho.dyld_info_command),
        .rebase_off = 0,
        .rebase_size = 0,
        .bind_off = linkedit,
        .bind_size = bind_info_size,
        .weak_bind_off = 0,
        .weak_bind_size = 0,
        .lazy_bind_off = 0,
        .lazy_bind_size = 0,
        .export_off = 0,
        .export_size = 0,
    };
    var offset = __write_headers_append(buffer, start, std.mem.asBytes(&dyld_info));
    const symbol_table: macho.symtab_command = .{
        .cmd = .SYMTAB,
        .cmdsize = @sizeOf(macho.symtab_command),
        .symoff = linkedit + symbol_table_offset,
        .nsyms = import_count,
        .stroff = linkedit + string_table_offset,
        .strsize = string_table.len,
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&symbol_table));

    //
    // Every symbol is undefined, so the undefined symbols are the whole symbol table.
    //
    const dynamic_symbol_table: macho.dysymtab_command = .{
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
        .indirectsymoff = linkedit + indirect_symbol_table_offset,
        .nindirectsyms = import_count,
        .extreloff = 0,
        .nextrel = 0,
        .locreloff = 0,
        .nlocrel = 0,
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&dynamic_symbol_table));
    assert(offset > start);
    return offset;
}

//
// Returns the executable's UUID: two 64-bit XxHash3 hashes of every part's bytes, with seeds 0
// and 1, with the RFC 4122 version 4 and variant bits set, as LC_UUID needs a conforming UUID.
// The same program always gets the same UUID.
//
pub fn compute_uuid(executable: *const Executable) [16]u8 {
    assert(executable.parts.items.len > 0);

    var first: std.hash.XxHash3 = .init(0);
    var second: std.hash.XxHash3 = .init(1);
    var buffer: [executable_module.source_chunk_length]u8 = undefined;
    for (executable.parts.items) |*part| {
        var done: usize = 0;
        while (done < part.bytes.len) {
            const length = @min(buffer.len, part.bytes.len - done);
            const bytes = executable_module.part_bytes(part, done, buffer[0..length]);
            first.update(bytes);
            second.update(bytes);
            done += length;
        }
    }
    var uuid: [16]u8 = undefined;
    std.mem.writeInt(u64, uuid[0..8], first.final(), .little);
    std.mem.writeInt(u64, uuid[8..16], second.final(), .little);
    uuid[6] = (uuid[6] & 0x0f) | 0x40;
    uuid[8] = (uuid[8] & 0x3f) | 0x80;
    assert(uuid[6] >> 4 == 4);
    return uuid;
}

//
// Copies `bytes` into `buffer` at `offset` and returns the offset after them.
//
pub fn __write_headers_append(buffer: []u8, offset: u32, bytes: []const u8) u32 {
    assert(bytes.len > 0);
    assert(offset + bytes.len <= buffer.len);

    @memcpy(buffer[offset..][0..bytes.len], bytes);
    return offset + @as(u32, @intCast(bytes.len));
}

//
// Returns `name` as the 16-byte field a segment or section name fills, padded with zero bytes.
//
pub fn __write_headers_name(name: []const u8) [16]u8 {
    assert(name.len > 0);
    assert(name.len <= 16);

    var field = [_]u8{0} ** 16;
    @memcpy(field[0..name.len], name);
    return field;
}

test {
    _ = @import("macho-file.test.zig");
}
