//
// Lays out and writes the parts of a Windows executable around the code region the code generator
// fills in: the DOS, PE and section headers before it, and the import data after it. It fills in
// std.coff's types the way Zig's own COFF linker (src/link/Coff.zig) does for a console program.
//
// The file is laid out like this, each section starting on a file alignment boundary in the file
// and on a page boundary in memory:
//
//   Headers  The DOS header, the PE signature, the COFF file header, the PE32+ optional header
//            with its data directories, and the two section headers.
//   .text    The code region: the machine code and the strings it writes, padded with zeros to
//            the file alignment.
//   .idata   The import directory, the import lookup table, the import address table that the
//            loader fills in, the hint/name entry of each kernel32.dll function and the name of
//            kernel32.dll.
//
// The headers and the import data have the same size for every program, so pe_layout works out
// every offset, and the address of every import address table entry, before any code is written.
//

const std = @import("std");
const builtin = @import("builtin");
const target = @import("target.zig");

const assert = std.debug.assert;
const coff = std.coff;
const Processor = target.Processor;

//
// The address the loader maps the start of the file to when it keeps the preferred address. Zig's
// linker and Microsoft's linker put a 64-bit executable here, above 4 GiB, so a truncated 32-bit
// pointer faults. The code is position independent, so it also runs wherever the loader moves it.
//
pub const pe_image_base: u64 = 0x140000000;

//
// The relative virtual address of .text, the first page after the page that holds the headers.
//
pub const pe_text_rva: u32 = 0x1000;

//
// The alignment of each section in the file. 512 bytes is the smallest the PE format allows for
// a file whose sections are smaller than a page apart, and the one Zig's linker uses.
//
const file_alignment: u32 = 0x200;

//
// The alignment of each section in memory: the 4 KiB page size of Windows on both processors, so
// the loader can give each section its own page protection.
//
const section_alignment: u32 = 0x1000;

//
// The file offset of the PE signature, right after the 64-byte DOS header, so the PE header
// follows the DOS header directly. The DOS header's e_lfanew field holds it.
//
const pe_signature_offset: u32 = 0x40;

//
// The magic number at the start of the PE header that the loader checks.
//
const pe_signature = "PE\x00\x00";

//
// The number of section headers: .text and .idata.
//
const section_count: u16 = 2;

//
// The size of the PE32+ optional header with its data directories, which the COFF file header
// gives so the loader can find the section headers after it.
//
const optional_header_size: u16 = @sizeOf(coff.OptionalHeader.@"PE32+") +
    coff.IMAGE_NUMBEROF_DIRECTORY_ENTRIES * @sizeOf(coff.ImageDataDirectory);

//
// The end of the last section header, where the headers end before their padding.
//
const headers_end: u32 = pe_signature_offset + pe_signature.len + @sizeOf(coff.Header) +
    optional_header_size + section_count * @sizeOf(coff.SectionHeader);

//
// The size of the headers padded to the file alignment, which is the file offset of the code
// region, the raw data of .text. The optional header's SizeOfHeaders gives it to the loader. A
// code region file offset X maps to the address pe_code_address returns.
//
pub const pe_headers_size: u32 = std.mem.alignForward(u32, headers_end, file_alignment);

//
// A kernel32.dll function the program calls through its import address table entry. The value is
// the index of the entry in the import address table and in the import lookup table, which list
// the functions in this order.
//
pub const PeImport = enum(u32) {
    exit_process = 0,
    get_std_handle = 1,
    write_file = 2,
};

//
// The number of import address table entries that name a function, one per PeImport.
//
const import_count: u32 = std.enums.values(PeImport).len;

//
// The size of one import lookup table and import address table entry: a 64-bit value in PE32+.
//
const import_entry_size: u32 = 8;

//
// The name of each kernel32.dll function, in PeImport order, as kernel32.dll exports it.
//
const import_names = [import_count][]const u8{
    "ExitProcess",
    "GetStdHandle",
    "WriteFile",
};

//
// The name of the one library the program imports from. kernel32.dll is loaded into every Windows
// process, and its GetStdHandle, WriteFile and ExitProcess are the documented Windows API.
//
const library_name = "KERNEL32.dll";

//
// The offset of the import lookup table from the start of .idata, after the import directory
// table: one entry for kernel32.dll and the zero entry that ends the table. It is 8-byte aligned
// because each of its entries is 64 bits.
//
const import_lookup_table_relative_offset: u32 = std.mem.alignForward(
    u32,
    2 * @sizeOf(coff.ImportDirectoryEntry),
    import_entry_size,
);

//
// The size of the import lookup table and of the import address table: one entry per import and
// the zero entry that ends the table.
//
const import_table_size: u32 = (import_count + 1) * import_entry_size;

//
// The offset of the import address table from the start of .idata, right after the import lookup
// table, which it mirrors until the loader writes the function addresses into it.
//
const import_address_table_relative_offset: u32 =
    import_lookup_table_relative_offset + import_table_size;

//
// The offset of each import's hint/name entry from the start of .idata, in PeImport order, after
// the import address table. Each entry is a 2-byte hint, the name and its zero byte, padded to an
// even size as the PE format needs.
//
const hint_name_relative_offsets: [import_count]u32 = offsets: {
    var offsets: [import_count]u32 = undefined;
    var offset: u32 = import_address_table_relative_offset + import_table_size;
    for (import_names, 0..) |name, index| {
        offsets[index] = offset;
        offset += std.mem.alignForward(u32, 2 + name.len + 1, 2);
    }
    break :offsets offsets;
};

//
// The offset of the library name from the start of .idata, after the last hint/name entry.
//
const library_name_relative_offset: u32 = hint_name_relative_offsets[import_count - 1] +
    std.mem.alignForward(u32, 2 + import_names[import_count - 1].len + 1, 2);

//
// The size of the import data in memory, the VirtualSize of .idata: everything up to the zero
// byte that ends the library name.
//
const idata_size: u32 = library_name_relative_offset + library_name.len + 1;

//
// The size of .idata in the file: the import data padded with zeros to the file alignment.
//
const idata_raw_size: u32 = std.mem.alignForward(u32, idata_size, file_alignment);

//
// The headers and the import data are written by copying the native structs, so the compiler must
// run on a little-endian machine, as both targets are, and the structs must have the sizes
// Microsoft's PE format specification gives. The import data must fit in one page so that .idata
// takes one page of the image.
//
comptime {
    assert(builtin.cpu.arch.endian() == .little);
    assert(@sizeOf(coff.Header) == 20);
    assert(@sizeOf(coff.OptionalHeader.@"PE32+") == 112);
    assert(@sizeOf(coff.ImageDataDirectory) == 8);
    assert(@sizeOf(coff.SectionHeader) == 40);
    assert(@sizeOf(coff.ImportDirectoryEntry) == 20);
    assert(optional_header_size == 240);
    assert(headers_end <= pe_headers_size);
    assert(pe_headers_size == 0x200);
    assert(pe_headers_size <= pe_text_rva);
    assert(pe_image_base % 0x10000 == 0);
    assert(pe_text_rva % section_alignment == 0);
    assert(section_alignment % file_alignment == 0);
    assert(import_names.len == import_count);
    assert(import_address_table_relative_offset % import_entry_size == 0);
    assert(hint_name_relative_offsets[0] % 2 == 0);
    assert(idata_size <= section_alignment);
}

//
// Where every part of the executable goes, worked out by pe_layout from the end of the code region
// before anything is written, so the code generator can size its buffer and address the import
// address table entries, and write_pe_file can fill in the rest. An offset is a file offset and an
// RVA is an address relative to pe_image_base.
//
pub const PeLayout = struct {
    //
    // The end of the code region the code generator writes, which starts at pe_headers_size.
    //
    region_end: u64,

    //
    // The size of .text in memory, its VirtualSize: the size of the code region.
    //
    text_size: u64,

    //
    // The size of .text in the file, its SizeOfRawData: the code region padded with zeros to the
    // file alignment.
    //
    text_raw_size: u64,

    //
    // The file offset of .idata, right after the raw data of .text.
    //
    idata_offset: u64,

    //
    // The RVA of .idata, on the first page after .text, which is also the RVA of the import
    // directory table at its start.
    //
    idata_rva: u64,

    //
    // The RVA of the import lookup table, which names each function the loader binds.
    //
    import_lookup_table_rva: u64,

    //
    // The RVA of the import address table, whose entries the loader overwrites with the address of
    // each kernel32.dll function.
    //
    iat_rva: u64,

    //
    // The size of the image in memory, SizeOfImage: from the image base to the end of the page
    // that holds .idata.
    //
    image_size: u64,

    //
    // The size of the whole file: .idata is last.
    //
    file_size: u64,
};

//
// Works out where every part of the executable goes when the code region the code generator writes
// ends at file offset `region_end`, so the code generator can allocate a buffer of layout.file_size
// bytes and compute the address of each import address table entry before writing code. The
// layout is the same on both processors, which share the page size and the file alignment.
//
pub fn pe_layout(region_end: u64) PeLayout {
    assert(region_end > pe_headers_size);
    assert(region_end < std.math.maxInt(u32));

    const text_size = region_end - pe_headers_size;
    const text_raw_size = std.mem.alignForward(u64, text_size, file_alignment);
    const idata_offset = pe_headers_size + text_raw_size;
    const idata_rva = pe_text_rva + std.mem.alignForward(u64, text_size, section_alignment);
    const layout: PeLayout = .{
        .region_end = region_end,
        .text_size = text_size,
        .text_raw_size = text_raw_size,
        .idata_offset = idata_offset,
        .idata_rva = idata_rva,
        .import_lookup_table_rva = idata_rva + import_lookup_table_relative_offset,
        .iat_rva = idata_rva + import_address_table_relative_offset,
        .image_size = idata_rva + section_alignment,
        .file_size = idata_offset + idata_raw_size,
    };
    assert(layout.image_size <= std.math.maxInt(u32));
    assert(layout.idata_offset % file_alignment == 0);
    return layout;
}

//
// Returns the address the code region file offset `file_offset` maps to when the loader keeps the
// preferred image base, so the code generator can work out the distance from an instruction to a
// string or to an import address table entry. The code reaches both relative to its own address,
// so the distance holds wherever the loader puts the image.
//
pub fn pe_code_address(layout: *const PeLayout, file_offset: u64) u64 {
    assert(file_offset >= pe_headers_size);
    assert(file_offset <= layout.region_end);

    const address = pe_image_base + pe_text_rva + (file_offset - pe_headers_size);
    assert(address <= pe_image_base + layout.idata_rva);
    return address;
}

//
// Returns the address of the import address table entry for `import` when the loader keeps the
// preferred image base. The entry holds the address of the kernel32.dll function once the loader
// has loaded the program, so the code generator can call the function through it.
//
pub fn pe_import_address(layout: *const PeLayout, import: PeImport) u64 {
    assert(layout.iat_rva == layout.idata_rva + import_address_table_relative_offset);

    const address = pe_image_base + layout.iat_rva +
        @as(u64, @intFromEnum(import)) * import_entry_size;
    assert(address < pe_image_base + layout.image_size);
    return address;
}

//
// The parts of the program write_pe_file needs to know to fill in the headers.
//
pub const PeWriteOptions = struct {
    //
    // The processor the executable runs on, which decides the machine type in the COFF file
    // header.
    //
    processor: Processor,

    //
    // The file offset of the entry code, where the program starts. It is inside the code region.
    //
    entry_offset: u64,
};

//
// Writes every part of the executable around the code region in `buffer`, the whole file, whose
// code region the code generator has already filled in: the headers before it, then the zero
// padding of .text and the import data after it. Only buffer[0..pe_headers_size] and the bytes
// from layout.region_end on are written, so the code region is left as it is.
//
pub fn write_pe_file(buffer: []u8, layout: *const PeLayout, options: PeWriteOptions) void {
    assert(buffer.len == layout.file_size);
    assert(options.entry_offset >= pe_headers_size);
    assert(options.entry_offset < layout.region_end);
    if (options.processor == .aarch64) assert(options.entry_offset % 4 == 0);

    __write_pe_file_headers(buffer[0..pe_headers_size], layout, options);

    //
    // Everything after the code region is zero but the import data: the padding of .text, the
    // padding of .idata and the gaps between the import tables.
    //
    @memset(buffer[layout.region_end..], 0);
    __write_pe_file_imports(buffer[layout.idata_offset..][0..idata_raw_size], layout);
    assert(layout.idata_offset + idata_raw_size == buffer.len);
}

//
// Writes the DOS header, the PE signature, the COFF file header, the PE32+ optional header with
// its data directories and the section headers into `headers`, the first pe_headers_size bytes of
// the file, so the loader can map the sections, bind the imports and start the program at its
// entry code. The bytes after the last section header are zero.
//
pub fn __write_pe_file_headers(
    headers: []u8,
    layout: *const PeLayout,
    options: PeWriteOptions,
) void {
    assert(headers.len == pe_headers_size);
    assert(options.entry_offset >= pe_headers_size);

    @memset(headers, 0);

    //
    // The loader reads only two fields of the DOS header: the "MZ" magic number and e_lfanew, the
    // file offset of the PE signature, in its last four bytes.
    //
    @memcpy(headers[0..2], "MZ");
    std.mem.writeInt(u32, headers[pe_signature_offset - 4 ..][0..4], pe_signature_offset, .little);
    var offset: u32 = pe_signature_offset;
    offset = __write_pe_file_headers_append(headers, offset, pe_signature);

    var machine: coff.IMAGE.FILE.MACHINE = .UNKNOWN;
    switch (options.processor) {
        .x86_64 => {
            machine = .AMD64;
        },
        .aarch64 => {
            machine = .ARM64;
        },
    }

    //
    // The code reaches every address relative to itself, so the loader can put the image
    // anywhere without changing it, as the DYNAMIC_BASE flag lets it. The base relocation
    // directory is empty and RELOCS_STRIPPED is clear, which keeps the image movable.
    //
    const file_header: coff.Header = .{
        .machine = machine,
        .number_of_sections = section_count,
        .time_date_stamp = 0,
        .pointer_to_symbol_table = 0,
        .number_of_symbols = 0,
        .size_of_optional_header = optional_header_size,
        .flags = .{
            .EXECUTABLE_IMAGE = true,
            .LARGE_ADDRESS_AWARE = true,
        },
    };
    offset = __write_pe_file_headers_append(headers, offset, std.mem.asBytes(&file_header));

    //
    // The operating system and subsystem versions are 6.0, Windows Vista, as Zig's linker writes
    // them for both processors. The stack reserve is 1 MiB, the size Microsoft's linker reserves.
    // The dll_flags are the ones Zig's linker sets: address space layout randomization over the
    // whole 64-bit address space, data execution prevention and no compatibility shims for
    // Terminal Server.
    //
    const optional_header: coff.OptionalHeader.@"PE32+" = .{
        .standard = .{
            .magic = .@"PE32+",
            .major_linker_version = 0,
            .minor_linker_version = 0,
            .size_of_code = @intCast(layout.text_raw_size),
            .size_of_initialized_data = idata_raw_size,
            .size_of_uninitialized_data = 0,
            .address_of_entry_point = @intCast(pe_text_rva + options.entry_offset -
                pe_headers_size),
            .base_of_code = pe_text_rva,
        },
        .image_base = pe_image_base,
        .section_alignment = section_alignment,
        .file_alignment = file_alignment,
        .major_operating_system_version = 6,
        .minor_operating_system_version = 0,
        .major_image_version = 0,
        .minor_image_version = 0,
        .major_subsystem_version = 6,
        .minor_subsystem_version = 0,
        .win32_version_value = 0,
        .size_of_image = @intCast(layout.image_size),
        .size_of_headers = pe_headers_size,
        .checksum = 0,
        .subsystem = .WINDOWS_CUI,
        .dll_flags = .{
            .HIGH_ENTROPY_VA = true,
            .DYNAMIC_BASE = true,
            .NX_COMPAT = true,
            .TERMINAL_SERVER_AWARE = true,
        },
        .size_of_stack_reserve = 0x100000,
        .size_of_stack_commit = 0x1000,
        .size_of_heap_reserve = 0x100000,
        .size_of_heap_commit = 0x1000,
        .loader_flags = 0,
        .number_of_rva_and_sizes = coff.IMAGE_NUMBEROF_DIRECTORY_ENTRIES,
    };
    offset = __write_pe_file_headers_append(headers, offset, std.mem.asBytes(&optional_header));

    //
    // Only the import directory and the import address table are filled in. The IAT directory
    // lets the loader make the import address table writable while it binds the imports.
    //
    var data_directories = [_]coff.ImageDataDirectory{
        .{
            .virtual_address = 0,
            .size = 0,
        },
    } ** coff.IMAGE_NUMBEROF_DIRECTORY_ENTRIES;
    data_directories[@intFromEnum(coff.IMAGE.DIRECTORY_ENTRY.IMPORT)] = .{
        .virtual_address = @intCast(layout.idata_rva),
        .size = 2 * @sizeOf(coff.ImportDirectoryEntry),
    };
    data_directories[@intFromEnum(coff.IMAGE.DIRECTORY_ENTRY.IAT)] = .{
        .virtual_address = @intCast(layout.iat_rva),
        .size = import_table_size,
    };
    offset = __write_pe_file_headers_append(headers, offset, std.mem.asBytes(&data_directories));

    const text_section: coff.SectionHeader = .{
        .name = __write_pe_file_headers_name(".text"),
        .virtual_size = @intCast(layout.text_size),
        .virtual_address = pe_text_rva,
        .size_of_raw_data = @intCast(layout.text_raw_size),
        .pointer_to_raw_data = pe_headers_size,
        .pointer_to_relocations = 0,
        .pointer_to_linenumbers = 0,
        .number_of_relocations = 0,
        .number_of_linenumbers = 0,
        .flags = .{
            .CNT_CODE = true,
            .MEM_EXECUTE = true,
            .MEM_READ = true,
        },
    };
    offset = __write_pe_file_headers_append(headers, offset, std.mem.asBytes(&text_section));

    //
    // .idata is writable because the loader writes the function addresses into the import
    // address table.
    //
    const idata_section: coff.SectionHeader = .{
        .name = __write_pe_file_headers_name(".idata"),
        .virtual_size = idata_size,
        .virtual_address = @intCast(layout.idata_rva),
        .size_of_raw_data = idata_raw_size,
        .pointer_to_raw_data = @intCast(layout.idata_offset),
        .pointer_to_relocations = 0,
        .pointer_to_linenumbers = 0,
        .number_of_relocations = 0,
        .number_of_linenumbers = 0,
        .flags = .{
            .CNT_INITIALIZED_DATA = true,
            .MEM_READ = true,
            .MEM_WRITE = true,
        },
    };
    offset = __write_pe_file_headers_append(headers, offset, std.mem.asBytes(&idata_section));
    assert(offset == headers_end);
}

//
// Copies `bytes` into `headers` at `offset` and returns the offset after them, so
// __write_pe_file_headers can write the headers one after another.
//
pub fn __write_pe_file_headers_append(headers: []u8, offset: u32, bytes: []const u8) u32 {
    assert(bytes.len > 0);
    assert(offset + bytes.len <= headers.len);

    @memcpy(headers[offset..][0..bytes.len], bytes);
    const end: u32 = @intCast(offset + bytes.len);
    assert(end > offset);
    return end;
}

//
// Returns `name` as the 8-byte field a section name fills in a section header, padded with zero
// bytes, so __write_pe_file_headers can name each section.
//
pub fn __write_pe_file_headers_name(name: []const u8) [8]u8 {
    assert(name.len > 0);
    assert(name.len <= 8);

    var field = [_]u8{0} ** 8;
    @memcpy(field[0..name.len], name);
    return field;
}

//
// Writes the import data into `idata`, the raw data of .idata, so the loader can find
// kernel32.dll and bind each PeImport: the import directory table with its zero entry, the import
// lookup table, the import address table, which names the same functions as the import lookup
// table until the loader overwrites it, the hint/name entries and the library name. Every other
// byte is zero. The hint of each function is 0, so the loader looks the name up in kernel32.dll's
// export table, whose order differs between versions of Windows.
//
pub fn __write_pe_file_imports(idata: []u8, layout: *const PeLayout) void {
    assert(idata.len == idata_raw_size);
    assert(layout.iat_rva == layout.idata_rva + import_address_table_relative_offset);

    @memset(idata, 0);

    const directory_entry: coff.ImportDirectoryEntry = .{
        .import_lookup_table_rva = @intCast(layout.import_lookup_table_rva),
        .time_date_stamp = 0,
        .forwarder_chain = 0,
        .name_rva = @intCast(layout.idata_rva + library_name_relative_offset),
        .import_address_table_rva = @intCast(layout.iat_rva),
    };
    @memcpy(
        idata[0..@sizeOf(coff.ImportDirectoryEntry)],
        std.mem.asBytes(&directory_entry),
    );

    //
    // A lookup entry with its top bit clear names its function by the RVA of its hint/name entry.
    //
    for (import_names, hint_name_relative_offsets, 0..) |name, hint_name_offset, index| {
        const lookup_entry: u64 = layout.idata_rva + hint_name_offset;
        const entry_offset: u32 = @intCast(index * import_entry_size);
        std.mem.writeInt(
            u64,
            idata[import_lookup_table_relative_offset + entry_offset ..][0..8],
            lookup_entry,
            .little,
        );
        std.mem.writeInt(
            u64,
            idata[import_address_table_relative_offset + entry_offset ..][0..8],
            lookup_entry,
            .little,
        );
        @memcpy(idata[hint_name_offset + 2 ..][0..name.len], name);
    }
    @memcpy(idata[library_name_relative_offset..][0..library_name.len], library_name);
    assert(idata[idata_size - 1] == 0);
    assert(layout.idata_rva + idata_size <= layout.image_size);
}

test {
    _ = @import("pe-file.test.zig");
}
