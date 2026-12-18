//
// Writes the parts of a Windows executable the linker does not lay out itself: the DOS, PE and
// section headers at the start of the file, and the import data in the writable data, which names
// the kernel32.dll and bcryptprimitives.dll functions the runtime calls. It fills in std.coff's
// types the way Zig's own COFF linker (src/link/Coff.zig) does for a console program.
//
// The headers take the first page of the image. Each segment the linker lays out becomes one
// section, the first one starting on the page after the headers. The sections follow each other
// in memory with no gaps, as the Windows loader needs: each section's memory runs on to the next
// one, and the zeros past its bytes in the file fill the rest.
//
// The image loads at its preferred base and nowhere else: it has no base relocations, and
// DYNAMIC_BASE is off, so the runtime's absolute addresses hold as the linker wrote them.
//

const std = @import("std");
const builtin = @import("builtin");
const executable_module = @import("executable.zig");
const os_imports = @import("os-imports.zig");

const assert = std.debug.assert;
const coff = std.coff;
const Segment = executable_module.Segment;

//
// The address the loader maps the start of the file to. Zig's linker and Microsoft's linker put
// a 64-bit executable here, above 4 GiB, so a truncated 32-bit pointer faults.
//
pub const base_address: u64 = 0x140000000;

//
// The alignment of each section in memory: the 4 KiB page size of Windows, so the loader can give
// each section its own page protection. The first section starts one page after the base.
//
pub const page_size: u64 = 0x1000;

//
// The alignment of each section in the file. 512 bytes is the smallest the PE format allows and
// the one Zig's linker uses.
//
pub const file_alignment: u64 = 0x200;

//
// How many bytes of the file the headers take: the first file alignment unit. The first section
// starts on the next page.
//
pub const headers_size: u32 = 0x200;

//
// The stack the loader reserves for the main thread: 16 MiB. The stack budget in
// stack-limit.zig stays 7 MiB, so a program recurses as deep on Windows as on Linux and
// macOS, and the reserve past the budget covers the loader frames above the runtime's entry
// and the runtime's larger Windows frames, such as its wide path buffers, while it builds
// and throws an error. Only one page is committed at first, and the guard page below the
// committed part grows the stack as it is touched, so the larger reserve costs address
// space and no memory, and a stack that grows past it raises STATUS_STACK_OVERFLOW.
//
pub const stack_reserve: u64 = 16 * 1024 * 1024;

//
// The file offset of the PE signature, right after the 64-byte DOS header.
//
const pe_signature_offset: u32 = 0x40;

//
// The magic number at the start of the PE header that the loader checks.
//
const pe_signature = "PE\x00\x00";

//
// The size of the PE32+ optional header with its data directories.
//
const optional_header_size: u16 = @sizeOf(coff.OptionalHeader.@"PE32+") +
    coff.IMAGE_NUMBEROF_DIRECTORY_ENTRIES * @sizeOf(coff.ImageDataDirectory);

//
// The most sections the headers have room for.
//
pub const section_max: u32 = 4;

//
// The size of one import lookup table and import address table entry.
//
const import_entry_size: u32 = 8;

//
// The libraries the executable imports from, in the order of the imports table.
//
const libraries = os_imports.windows_libraries;

//
// The offset of the first import lookup table from the start of the import data: after the
// import directory, one entry per library and the zero entry that ends it, aligned to 8.
//
const lookup_tables_offset: u32 = std.mem.alignForward(
    u32,
    (libraries.len + 1) * @sizeOf(coff.ImportDirectoryEntry),
    import_entry_size,
);

//
// The size of the lookup tables, and of the address tables: one entry per function and a zero
// entry for each library.
//
const tables_size: u32 = (os_imports.windows_imports.len + libraries.len) * import_entry_size;

//
// The offset of the first import address table from the start of the import data. The address
// tables follow each other, so the IAT data directory covers them all.
//
pub const address_tables_offset: u32 = lookup_tables_offset + tables_size;

//
// The offset of each function's hint/name entry from the start of the import data: a 2-byte
// hint, the name and its zero byte, padded to an even size.
//
const hint_name_offsets = offsets: {
    // One turn of the loop below for each of the imports, which number
    // past the default branch limit now that node:net's socket functions
    // are in the table.
    @setEvalBranchQuota(10000);
    var offsets: [os_imports.windows_imports.len]u32 = undefined;
    var offset: u32 = address_tables_offset + tables_size;
    for (os_imports.windows_imports, 0..) |function, index| {
        offsets[index] = offset;
        offset += std.mem.alignForward(u32, 2 + function.name.len + 1, 2);
    }
    break :offsets offsets;
};

//
// The offset of each library's name from the start of the import data.
//
const library_name_offsets = offsets: {
    const last = os_imports.windows_imports.len - 1;
    var offset: u32 = hint_name_offsets[last] +
        std.mem.alignForward(u32, 2 + os_imports.windows_imports[last].name.len + 1, 2);
    var offsets: [libraries.len]u32 = undefined;
    for (libraries, 0..) |library, index| {
        offsets[index] = offset;
        offset += library.name.len + 1;
    }
    break :offsets offsets;
};

//
// The size of the import data, up to the zero byte after the last library name, rounded up to 8
// so what follows it is aligned.
//
pub const imports_size: u32 = std.mem.alignForward(
    u32,
    library_name_offsets[libraries.len - 1] + libraries[libraries.len - 1].name.len + 1,
    8,
);

//
// The headers are written by copying the native structs, so the compiler must run on a
// little-endian machine, and the structs must have the sizes Microsoft's PE format specification
// gives.
//
comptime {
    assert(builtin.cpu.arch.endian() == .little);
    assert(@sizeOf(coff.Header) == 20);
    assert(@sizeOf(coff.OptionalHeader.@"PE32+") == 112);
    assert(@sizeOf(coff.SectionHeader) == 40);
    assert(@sizeOf(coff.ImportDirectoryEntry) == 20);
    assert(optional_header_size == 240);
    assert(pe_signature_offset + pe_signature.len + @sizeOf(coff.Header) + optional_header_size +
        section_max * @sizeOf(coff.SectionHeader) <= headers_size);
    assert(base_address % 0x10000 == 0);
}

//
// Returns the offset of the import address table of the library at `library_index` in
// os_imports.windows_libraries from the start of the import data.
//
pub fn library_address_table_offset(library_index: u32) u32 {
    assert(library_index < libraries.len);

    var offset: u32 = address_tables_offset;
    for (libraries[0..library_index]) |library| {
        offset += (library.count + 1) * import_entry_size;
    }
    assert(offset < address_tables_offset + tables_size);
    return offset;
}

//
// Returns the size a section of `size` bytes takes in the file: rounded up to the file alignment.
//
pub fn raw_size(size: u64) u64 {
    const rounded = std.mem.alignForward(u64, size, file_alignment);
    assert(rounded >= size);
    return rounded;
}

//
// Writes the import data into `area`, imports_size bytes that the image maps at the relative
// address `area_rva`: the import directory with its zero entry, then each library's import lookup
// table, then the import address tables, which name the same functions until the loader
// overwrites them with the functions' addresses, then the hint/name entries and the library
// names. The hint of each function is 0, so the loader looks the name up in the library's export
// table.
//
pub fn write_imports(area: []u8, area_rva: u32) void {
    assert(area.len == imports_size);
    assert(area_rva % 8 == 0);

    @memset(area, 0);
    var lookup_offset: u32 = lookup_tables_offset;
    for (libraries, 0..) |library, library_index| {
        const address_offset = library_address_table_offset(@intCast(library_index));
        const entry: coff.ImportDirectoryEntry = .{
            .import_lookup_table_rva = area_rva + lookup_offset,
            .time_date_stamp = 0,
            .forwarder_chain = 0,
            .name_rva = area_rva + library_name_offsets[library_index],
            .import_address_table_rva = area_rva + address_offset,
        };
        const entry_offset = library_index * @sizeOf(coff.ImportDirectoryEntry);
        const entry_bytes = std.mem.asBytes(&entry);
        @memcpy(area[entry_offset..][0..entry_bytes.len], entry_bytes);
        for (0..library.count) |index| {
            const function_index = library.first + index;
            const hint_name_offset = hint_name_offsets[function_index];
            const lookup_entry: u64 = area_rva + hint_name_offset;
            const slot: u32 = @intCast(index * import_entry_size);
            std.mem.writeInt(u64, area[lookup_offset + slot ..][0..8], lookup_entry, .little);
            std.mem.writeInt(u64, area[address_offset + slot ..][0..8], lookup_entry, .little);
            const name = os_imports.windows_imports[function_index].name;
            @memcpy(area[hint_name_offset + 2 ..][0..name.len], name);
        }
        lookup_offset += (library.count + 1) * import_entry_size;
        @memcpy(area[library_name_offsets[library_index]..][0..library.name.len], library.name);
    }
    assert(lookup_offset == address_tables_offset);
}

//
// What write_headers needs beyond the segments.
//
pub const HeaderOptions = struct {
    //
    // The relative address of the entry code.
    //
    entry_rva: u32,

    //
    // The relative address of the import data write_imports wrote.
    //
    imports_rva: u32,
};

//
// Writes the DOS header, the PE signature, the COFF file header, the PE32+ optional header and a
// section header per segment into `buffer`, the first headers_size bytes of the file. The first
// segment starts at the start of the file and holds the headers, so its section starts one page
// in.
//
pub fn write_headers(buffer: []u8, segments: []const Segment, options: HeaderOptions) void {
    assert(buffer.len == headers_size);
    assert(segments.len >= 1 and segments.len <= section_max);
    assert(segments[0].file_offset == 0);

    @memset(buffer, 0);
    @memcpy(buffer[0..2], "MZ");
    std.mem.writeInt(u32, buffer[pe_signature_offset - 4 ..][0..4], pe_signature_offset, .little);
    var offset: u32 = pe_signature_offset;
    offset = __write_headers_append(buffer, offset, pe_signature);

    const file_header: coff.Header = .{
        .machine = .AMD64,
        .number_of_sections = @intCast(segments.len),
        .time_date_stamp = 0,
        .pointer_to_symbol_table = 0,
        .number_of_symbols = 0,
        .size_of_optional_header = optional_header_size,
        .flags = .{
            .RELOCS_STRIPPED = true,
            .EXECUTABLE_IMAGE = true,
            .LARGE_ADDRESS_AWARE = true,
        },
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&file_header));

    var sections: [section_max]coff.SectionHeader = undefined;
    var code_size: u64 = 0;
    var data_size: u64 = 0;
    for (segments, 0..) |segment, index| {
        sections[index] = __write_headers_section(segments, index);
        if (segment.is_executable) {
            code_size += sections[index].size_of_raw_data;
        } else {
            data_size += sections[index].size_of_raw_data;
        }
    }
    const last = segments[segments.len - 1];
    const image_size = std.mem.alignForward(
        u64,
        last.address + last.memory_size - base_address,
        page_size,
    );

    //
    // The operating system and subsystem versions are 6.0, Windows Vista, as Zig's linker writes
    // them. Data execution prevention is on and the compatibility shims for Terminal Server are
    // off.
    //
    const optional_header: coff.OptionalHeader.@"PE32+" = .{
        .standard = .{
            .magic = .@"PE32+",
            .major_linker_version = 0,
            .minor_linker_version = 0,
            .size_of_code = @intCast(code_size),
            .size_of_initialized_data = @intCast(data_size),
            .size_of_uninitialized_data = 0,
            .address_of_entry_point = options.entry_rva,
            .base_of_code = sections[0].virtual_address,
        },
        .image_base = base_address,
        .section_alignment = page_size,
        .file_alignment = file_alignment,
        .major_operating_system_version = 6,
        .minor_operating_system_version = 0,
        .major_image_version = 0,
        .minor_image_version = 0,
        .major_subsystem_version = 6,
        .minor_subsystem_version = 0,
        .win32_version_value = 0,
        .size_of_image = @intCast(image_size),
        .size_of_headers = headers_size,
        .checksum = 0,
        .subsystem = .WINDOWS_CUI,
        .dll_flags = .{
            .NX_COMPAT = true,
            .TERMINAL_SERVER_AWARE = true,
        },
        .size_of_stack_reserve = stack_reserve,
        .size_of_stack_commit = page_size,
        .size_of_heap_reserve = 0x100000,
        .size_of_heap_commit = page_size,
        .loader_flags = 0,
        .number_of_rva_and_sizes = coff.IMAGE_NUMBEROF_DIRECTORY_ENTRIES,
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&optional_header));

    var data_directories = [_]coff.ImageDataDirectory{
        .{
            .virtual_address = 0,
            .size = 0,
        },
    } ** coff.IMAGE_NUMBEROF_DIRECTORY_ENTRIES;
    data_directories[@intFromEnum(coff.IMAGE.DIRECTORY_ENTRY.IMPORT)] = .{
        .virtual_address = options.imports_rva,
        .size = (libraries.len + 1) * @sizeOf(coff.ImportDirectoryEntry),
    };
    data_directories[@intFromEnum(coff.IMAGE.DIRECTORY_ENTRY.IAT)] = .{
        .virtual_address = options.imports_rva + address_tables_offset,
        .size = tables_size,
    };
    offset = __write_headers_append(buffer, offset, std.mem.asBytes(&data_directories));
    for (sections[0..segments.len]) |section| {
        offset = __write_headers_append(buffer, offset, std.mem.asBytes(&section));
    }
    assert(offset <= headers_size);
}

//
// Returns the section header of the segment at `index`: its memory runs on to the next segment's
// address, and the first one starts after the page of the headers.
//
pub fn __write_headers_section(segments: []const Segment, index: usize) coff.SectionHeader {
    const segment = segments[index];
    assert(segment.address % page_size == 0);

    var start_offset: u64 = 0;
    if (index == 0) {
        start_offset = page_size;
    }
    var memory_end = segment.address + segment.memory_size;
    if (index + 1 < segments.len) {
        memory_end = segments[index + 1].address;
    }
    const rva = segment.address + start_offset - base_address;
    var name = [_]u8{0} ** 8;
    @memcpy(name[0..segment.name.len], segment.name);
    var flags: coff.SectionHeader.Flags = .{
        .CNT_INITIALIZED_DATA = true,
        .MEM_READ = true,
        .MEM_WRITE = true,
    };
    if (segment.is_executable) {
        flags = .{
            .CNT_CODE = true,
            .MEM_EXECUTE = true,
            .MEM_READ = true,
        };
    }
    assert(segment.file_size >= start_offset);
    return .{
        .name = name,
        .virtual_size = @intCast(memory_end - segment.address - start_offset),
        .virtual_address = @intCast(rva),
        .size_of_raw_data = @intCast(raw_size(segment.file_size - start_offset)),
        .pointer_to_raw_data = @intCast(segment.file_offset + start_offset),
        .pointer_to_relocations = 0,
        .pointer_to_linenumbers = 0,
        .number_of_relocations = 0,
        .number_of_linenumbers = 0,
        .flags = flags,
    };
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

test {
    _ = @import("pe-file.test.zig");
}
