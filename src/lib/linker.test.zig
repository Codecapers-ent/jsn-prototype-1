//
// Tests the linker: compiling a module's IR into machine code with its relocations, laying the
// executable out and patching every reference.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const elf_header = @import("elf-header.zig");
const executable_module = @import("executable.zig");
const ir = @import("ir.zig");
const linker = @import("linker.zig");
const lower_module = @import("lower-module.zig");
const macho_file = @import("macho-file.zig");
const module_linker = @import("module-linker.zig");
const os_imports = @import("os-imports.zig");
const pe_file = @import("pe-file.zig");
const runtime_image = @import("runtime-image.zig");
const startup_stub = @import("startup-stub.zig");
const target_module = @import("target.zig");

const testing = std.testing;
const BlobPlace = linker.BlobPlace;
const Layout = linker.Layout;
const LinkModule = linker.LinkModule;
const LinkWriter = linker.LinkWriter;
const ModuleCode = linker.ModuleCode;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const ModuleLink = module_linker.ModuleLink;

//
// Checks that an x86_64 32-bit PC-relative field gets the target minus the end of the field, for
// a target after the place and one before it.
//
test "patch_relocation writes x86_64 displacements from the end of the field" {
    var code = [_]u8{ 0xE8, 0, 0, 0, 0 };
    linker.patch_relocation(&code, 1, .x86_64_pc_relative_32, 0x1001, 0x1100);
    const forward = std.mem.readInt(i32, code[1..5], .little);
    try testing.expectEqual(@as(i32, 0x1100 - 0x1005), forward);

    linker.patch_relocation(&code, 1, .x86_64_pc_relative_32, 0x2001, 0x1000);
    const backward = std.mem.readInt(i32, code[1..5], .little);
    try testing.expectEqual(@as(i32, 0x1000 - 0x2005), backward);
    try testing.expectEqual(@as(u8, 0xE8), code[0]);
}

//
// Checks that an aarch64 `bl` keeps its opcode and gets the word distance in its low 26 bits,
// for a forward and a backward branch.
//
test "patch_relocation writes aarch64 branch distances in words" {
    var code: [4]u8 = undefined;
    std.mem.writeInt(u32, &code, 0x9400_0000, .little);
    linker.patch_relocation(&code, 0, .aarch64_branch_26, 0x1000, 0x1010);
    try testing.expectEqual(@as(u32, 0x9400_0004), std.mem.readInt(u32, &code, .little));

    std.mem.writeInt(u32, &code, 0x9400_0000, .little);
    linker.patch_relocation(&code, 0, .aarch64_branch_26, 0x1010, 0x1000);
    try testing.expectEqual(@as(u32, 0x97FF_FFFC), std.mem.readInt(u32, &code, .little));
}

//
// Checks that an aarch64 `adrp` keeps its register and gets the page distance split into its
// low two bits at 29 and high bits at 5, with the old immediate cleared first.
//
test "patch_relocation writes aarch64 page distances into adrp" {
    var code: [4]u8 = undefined;
    std.mem.writeInt(u32, &code, 0xF000_0001 | (0x7FFFF << 5), .little);
    linker.patch_relocation(&code, 0, .aarch64_page_21, 0x1234, 0x6000);
    const pages: u32 = 5;
    const expected: u32 = 0x9000_0001 | ((pages & 0x3) << 29) | ((pages >> 2) << 5);
    try testing.expectEqual(expected, std.mem.readInt(u32, &code, .little));

    std.mem.writeInt(u32, &code, 0x9000_0001, .little);
    linker.patch_relocation(&code, 0, .aarch64_page_21, 0x3000, 0x2000);
    const minus_one: u32 = 0x1F_FFFF;
    const wrapped: u32 = 0x9000_0001 | ((minus_one & 0x3) << 29) | ((minus_one >> 2) << 5);
    try testing.expectEqual(wrapped, std.mem.readInt(u32, &code, .little));
}

//
// Checks that an aarch64 `add` keeps its registers and gets the low 12 bits of the target at
// bit 10, replacing the immediate it had.
//
test "patch_relocation writes aarch64 page offsets into add" {
    var code: [4]u8 = undefined;
    std.mem.writeInt(u32, &code, 0x9100_0021 | (0xFFF << 10), .little);
    linker.patch_relocation(&code, 0, .aarch64_page_offset_12, 0, 0x4567);
    try testing.expectEqual(
        @as(u32, 0x9100_0021 | (0x567 << 10)),
        std.mem.readInt(u32, &code, .little),
    );
}

//
// Two compiled modules, how they link and where a layout puts them, for the tests that call the
// size checks and the address helpers directly. Module 0 imports one cell, which maps to program
// cell 3, and requests one module statically and one dynamically; module 1 has no imports.
//
const TestProgram = struct {
    code_0: [0x100]u8 = [_]u8{0} ** 0x100,
    code_1: [0x80]u8 = [_]u8{0} ** 0x80,
    rodata_0: [0x20]u8 = [_]u8{0} ** 0x20,
    rodata_1: [0x10]u8 = [_]u8{0} ** 0x10,
    data_0: [0x10]u8 = [_]u8{0} ** 0x10,
    data_1: [0x8]u8 = [_]u8{0} ** 0x8,
    function_offsets_0: [2]u32 = .{ 0, 0x40 },
    function_offsets_1: [1]u32 = .{0x10},
    blob_places_0: [2]BlobPlace = .{
        .{ .is_writable = false, .offset = 8 },
        .{ .is_writable = true, .offset = 4 },
    },
    blob_places_1: [1]BlobPlace = .{.{ .is_writable = true, .offset = 0 }},
    specifier: [6]u8 = "./b.js".*,
    requests: [2]lower_module.ModuleRequest = undefined,
    module_codes: [2]ModuleCode = undefined,
    modules: [2]LinkModule = undefined,
    function_bases: [3]u32 = .{ 0, 2, 3 },
    data_bases: [3]u32 = .{ 0, 2, 3 },
    global_bases: [3]u32 = .{ 0, 2, 5 },
    import_starts: [3]u32 = .{ 0, 1, 1 },
    import_globals: [1]ir.GlobalId = .{3},
    export_starts: [3]u32 = .{ 0, 0, 1 },
    exports: [1]module_linker.ResolvedExport = .{.{
        .name = "abc",
        .kind = .binding,
        .module = 1,
        .global = 4,
    }},
    link: ModuleLink = undefined,
    code_offsets: [2]u64 = .{ 0x1000, 0x1100 },
    module_rodata_offsets: [2]u64 = .{ 0x2000, 0x2020 },
    module_data_offsets: [2]u64 = .{ 0x5000, 0x5010 },
    layout: Layout = undefined,
};

//
// Returns a lowered module with only the requests filled in, which is all the linker's size and
// address helpers read of it.
//
fn lowered_with_requests(requests: []lower_module.ModuleRequest) lower_module.LoweredModule {
    return .{
        .functions = &.{},
        .data_blobs = &.{},
        .global_count = 0,
        .import_bindings = &.{},
        .data_patches = &.{},
        .instantiate_info = 0,
        .body_info = 0,
        .has_top_level_await = false,
        .namespace_global = 0,
        .requested_modules = requests,
        .local_exports = &.{},
        .indirect_exports = &.{},
        .star_exports = &.{},
    };
}

//
// Builds the test program in place, for `processor` on `operating_system`, so its slices point
// into it.
//
fn init_test_program(
    program: *TestProgram,
    operating_system: target_module.OperatingSystem,
    processor: target_module.Processor,
) void {
    program.* = .{};
    const location: diagnostic_module.SourceLocation = .{ .line = 1, .column = 1 };
    program.requests = .{
        .{ .specifier = &program.specifier, .location = location, .is_static = true },
        .{ .specifier = &program.specifier, .location = location, .is_static = false },
    };
    program.module_codes = .{
        .{
            .lowered = lowered_with_requests(&program.requests),
            .code = &program.code_0,
            .function_offsets = &program.function_offsets_0,
            .code_relocations = &.{},
            .rodata = &program.rodata_0,
            .data = &program.data_0,
            .blob_places = &program.blob_places_0,
            .data_relocations = &.{},
        },
        .{
            .lowered = lowered_with_requests(&.{}),
            .code = &program.code_1,
            .function_offsets = &program.function_offsets_1,
            .code_relocations = &.{},
            .rodata = &program.rodata_1,
            .data = &program.data_1,
            .blob_places = &program.blob_places_1,
            .data_relocations = &.{},
        },
    };
    program.modules = .{
        .{ .path = "a.js", .module_code = &program.module_codes[0], .request_modules = &.{1} },
        .{
            .path = "lib/b.js",
            .module_code = &program.module_codes[1],
            .request_modules = &.{},
        },
    };
    program.link = .{
        .function_bases = &program.function_bases,
        .data_bases = &program.data_bases,
        .global_bases = &program.global_bases,
        .import_starts = &program.import_starts,
        .import_globals = &program.import_globals,
        .export_starts = &program.export_starts,
        .exports = &program.exports,
    };
    program.layout = .{
        .operating_system = operating_system,
        .processor = processor,
        .base = 0x400000,
        .page_size = 0x1000,
        .headers_size = 0x200,
        .segment_count = 3,
        .stub_offset = 0x800,
        .code_offsets = &program.code_offsets,
        .rodata_offset = 0x1800,
        .module_rodata_offsets = &program.module_rodata_offsets,
        .generated_end = 0x2030,
        .runtime_offset = 0x3000,
        .runtime_code_end = 0x1000,
        .text_end = 0x4000,
        .runtime_data_offset = 0x4000,
        .runtime_data_file_end = 0x4100,
        .data_offset = 0x4000,
        .linker_data_size = 0x18,
        .imports_table_offset = 0,
        .program_info_offset = 0,
        .relocation_table_offset = 8,
        .relocation_count = 2,
        .module_data_offsets = &program.module_data_offsets,
        .data_file_end = 0x5018,
        .globals_offset = 0x6000,
        .image_end = 0x6028,
    };
}

//
// Returns a writer over the test program that writes into `linker_data`. The runtime image and
// the I/O are never read by the helpers these tests call.
//
fn test_writer(
    program: *TestProgram,
    executable: *executable_module.Executable,
    linker_data: []u8,
) LinkWriter {
    return .{
        .gpa = testing.allocator,
        .modules = &program.modules,
        .link = &program.link,
        .options = .{
            .target = .x86_64_linux,
            .runtime = undefined,
            .io = undefined,
        },
        .layout = &program.layout,
        .executable = executable,
        .runtime_start = 0,
        .linker_data = linker_data,
    };
}

//
// Checks that the linker's read-only data counts eight bytes per static request, then each
// module's path and each export's name, and nothing for a dynamic import.
//
test "linker_rodata_size counts static requests, paths and export names" {
    var program: TestProgram = undefined;
    init_test_program(&program, .linux, .x86_64);
    try testing.expectEqual(@as(u64, 8 + 4 + 8 + 3), linker.linker_rodata_size(
        &program.modules,
        &program.link,
    ));
}

//
// Checks that a program inside the limits passes, and that each limit it goes past gives its own
// message at the start of the module that goes past it: the x86_64 image size, the aarch64 code
// size and the aarch64 image size.
//
test "check_size_limits passes small programs and reports each limit" {
    var program: TestProgram = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;

    init_test_program(&program, .linux, .x86_64);
    try linker.check_size_limits(
        &program.modules,
        &program.link,
        &program.layout,
        &module_diagnostic,
    );

    program.layout.image_end = linker.x86_64_size_limit + 1;
    try testing.expectError(error.InvalidProgram, linker.check_size_limits(
        &program.modules,
        &program.link,
        &program.layout,
        &module_diagnostic,
    ));
    try testing.expectEqualStrings(
        linker.x86_64_size_message,
        module_diagnostic.diagnostic.message,
    );
    try testing.expectEqual(@as(u32, 0), module_diagnostic.module_index);
    try testing.expectEqual(@as(u64, 1), module_diagnostic.diagnostic.location.line);

    init_test_program(&program, .macos, .aarch64);
    try linker.check_size_limits(
        &program.modules,
        &program.link,
        &program.layout,
        &module_diagnostic,
    );
    program.layout.runtime_code_end = linker.aarch64_code_size_limit;
    try testing.expectError(error.InvalidProgram, linker.check_size_limits(
        &program.modules,
        &program.link,
        &program.layout,
        &module_diagnostic,
    ));
    try testing.expectEqualStrings(
        linker.aarch64_code_size_message,
        module_diagnostic.diagnostic.message,
    );

    init_test_program(&program, .linux, .aarch64);
    program.layout.image_end = linker.aarch64_size_limit + 1;
    try testing.expectError(error.InvalidProgram, linker.check_size_limits(
        &program.modules,
        &program.link,
        &program.layout,
        &module_diagnostic,
    ));
    try testing.expectEqualStrings(
        linker.aarch64_size_message,
        module_diagnostic.diagnostic.message,
    );
}

//
// Checks that the module blamed for a limit is the first whose code, read-only data, writable
// data or global cells end past it, in that order, and the entry module when none does.
//
test "__check_size_limits_module finds the first module past the limit" {
    var program: TestProgram = undefined;
    init_test_program(&program, .linux, .x86_64);
    const modules = &program.modules;
    const link = &program.link;
    const layout = &program.layout;
    const blamed = linker.__check_size_limits_module;
    try testing.expectEqual(@as(u32, 1), blamed(modules, link, layout, 0x1150));
    try testing.expectEqual(@as(u32, 0), blamed(modules, link, layout, 0x10FF));
    try testing.expectEqual(@as(u32, 1), blamed(modules, link, layout, 0x2028));
    try testing.expectEqual(@as(u32, 0), blamed(modules, link, layout, 0x5008));
    try testing.expectEqual(@as(u32, 1), blamed(modules, link, layout, 0x5012));
    try testing.expectEqual(@as(u32, 1), blamed(modules, link, layout, 0x6020));
    try testing.expectEqual(@as(u32, 0), blamed(modules, link, layout, 0x7000));
}

//
// Checks the address of a function, of a read-only and a writable blob, and of an imported and
// an own global cell, each from the layout's base and the module's offsets.
//
test "function_address, data_address and global_address add the module's offsets" {
    var program: TestProgram = undefined;
    init_test_program(&program, .linux, .x86_64);
    var executable: executable_module.Executable = .{};
    const writer = test_writer(&program, &executable, &.{});
    const base: u64 = 0x400000;

    try testing.expectEqual(base + 0x1000 + 0x40, linker.function_address(&writer, 0, 1));
    try testing.expectEqual(base + 0x1100 + 0x10, linker.function_address(&writer, 1, 0));
    try testing.expectEqual(base + 0x2000 + 8, linker.data_address(&writer, 0, 0));
    try testing.expectEqual(base + 0x5000 + 4, linker.data_address(&writer, 0, 1));
    try testing.expectEqual(base + 0x5010, linker.data_address(&writer, 1, 0));
    try testing.expectEqual(base + 0x6000 + 3 * 8, linker.global_address(&writer, 0, 0));
    try testing.expectEqual(base + 0x6000, linker.global_address(&writer, 0, 1));
    try testing.expectEqual(base + 0x6000 + 4 * 8, linker.global_address(&writer, 1, 2));
}

//
// Checks that a relocation table entry is written after the ones before it on macOS, and that
// nothing is written on Linux, where no table is kept.
//
test "__write_program_table_entry lists addresses on macOS only" {
    var program: TestProgram = undefined;
    var executable: executable_module.Executable = .{};
    var linker_data = [_]u8{0} ** 0x18;

    init_test_program(&program, .macos, .aarch64);
    var writer = test_writer(&program, &executable, &linker_data);
    linker.__write_program_table_entry(&writer, 0x400010);
    linker.__write_program_table_entry(&writer, 0x400020);
    try testing.expectEqual(@as(u64, 2), writer.relocation_cursor);
    const first = std.mem.readInt(u64, linker_data[8..16], .little);
    const second = std.mem.readInt(u64, linker_data[16..24], .little);
    try testing.expectEqual(@as(u64, 0x400010), first);
    try testing.expectEqual(@as(u64, 0x400020), second);

    @memset(&linker_data, 0);
    init_test_program(&program, .linux, .x86_64);
    writer = test_writer(&program, &executable, &linker_data);
    linker.__write_program_table_entry(&writer, 0x400010);
    try testing.expectEqual(@as(u64, 0), writer.relocation_cursor);
    try testing.expectEqualSlices(u8, &([_]u8{0} ** 0x18), &linker_data);
}

//
// Checks that each operating system gets its format's base address and header size.
//
test "__plan_layout_format fills in the base and headers of each format" {
    var program: TestProgram = undefined;

    init_test_program(&program, .linux, .x86_64);
    linker.__plan_layout_format(&program.layout);
    try testing.expectEqual(elf_header.base_address, program.layout.base);
    try testing.expectEqual(elf_header.headers_size(3), program.layout.headers_size);

    init_test_program(&program, .macos, .aarch64);
    program.layout.page_size = 0x4000;
    linker.__plan_layout_format(&program.layout);
    try testing.expectEqual(macho_file.base_address, program.layout.base);
    try testing.expectEqual(macho_file.headers_size(3), program.layout.headers_size);

    init_test_program(&program, .windows, .x86_64);
    linker.__plan_layout_format(&program.layout);
    try testing.expectEqual(pe_file.base_address, program.layout.base);
    try testing.expectEqual(pe_file.page_size, program.layout.headers_size);
}

//
// Checks the data segment on each operating system: Linux puts ProgramInfo first, macOS after
// the __got with a relocation table entry per slot it lists, and Windows after the import
// tables; then each module's writable data on a block boundary and the global cells after it.
//
test "__plan_layout_data lays out the linker data, module data and globals" {
    var program: TestProgram = undefined;
    const records = linker.program_info_size + 2 * linker.module_info_size +
        linker.export_info_size;

    init_test_program(&program, .linux, .x86_64);
    program.layout.relocation_count = 0;
    linker.__plan_layout_data(&program.modules, &program.link, 7, &program.layout);
    try testing.expectEqual(@as(u64, 0), program.layout.program_info_offset);
    try testing.expectEqual(@as(u64, records), program.layout.relocation_table_offset);
    try testing.expectEqual(@as(u64, records), program.layout.linker_data_size);
    const module_0 = std.mem.alignForward(u64, 0x4000 + records, linker.block_alignment);
    try testing.expectEqual(module_0, program.layout.module_data_offsets[0]);
    try testing.expectEqual(module_0 + 0x10, program.layout.module_data_offsets[1]);
    try testing.expectEqual(module_0 + 0x18, program.layout.data_file_end);
    try testing.expectEqual(module_0 + 0x18, program.layout.globals_offset);
    try testing.expectEqual(module_0 + 0x18 + 5 * 8, program.layout.image_end);

    init_test_program(&program, .macos, .aarch64);
    program.layout.relocation_count = 0;
    linker.__plan_layout_data(&program.modules, &program.link, 7, &program.layout);
    try testing.expectEqual(macho_file.got_size, program.layout.program_info_offset);
    try testing.expectEqual(@as(u64, 2 + 5 * 2 + 1 + 7), program.layout.relocation_count);
    try testing.expectEqual(
        macho_file.got_size + records + program.layout.relocation_count * 8,
        program.layout.linker_data_size,
    );

    init_test_program(&program, .windows, .x86_64);
    program.layout.relocation_count = 0;
    linker.__plan_layout_data(&program.modules, &program.link, 7, &program.layout);
    try testing.expectEqual(pe_file.imports_size, program.layout.imports_table_offset);
    const imports_end = pe_file.imports_size + os_imports.windows_imports.len * 8;
    try testing.expectEqual(
        std.mem.alignForward(u64, imports_end, 8),
        program.layout.program_info_offset,
    );
    try testing.expectEqual(@as(u64, 0), program.layout.relocation_count);
}

//
// Checks that free_layout frees all three offset lists, so the testing allocator reports no
// leak.
//
test "free_layout frees the offset lists" {
    var program: TestProgram = undefined;
    init_test_program(&program, .linux, .x86_64);
    var layout = program.layout;
    layout.code_offsets = try testing.allocator.alloc(u64, 2);
    layout.module_rodata_offsets = try testing.allocator.alloc(u64, 2);
    layout.module_data_offsets = try testing.allocator.alloc(u64, 2);
    linker.free_layout(testing.allocator, &layout);
}

//
// Checks that words are written little-endian, one after another, from the offset.
//
test "__write_program_words writes little-endian words from an offset" {
    var bytes = [_]u8{0xFF} ** 20;
    linker.__write_program_words(&bytes, 2, &.{ 0x0102030405060708, 0x1122 });
    try testing.expectEqualSlices(u8, &.{ 0xFF, 0xFF }, bytes[0..2]);
    const first = std.mem.readInt(u64, bytes[2..10], .little);
    try testing.expectEqual(@as(u64, 0x0102030405060708), first);
    try testing.expectEqual(@as(u64, 0x1122), std.mem.readInt(u64, bytes[10..18], .little));
    try testing.expectEqualSlices(u8, &.{ 0xFF, 0xFF }, bytes[18..20]);
}

//
// Returns the address the 32-bit PC-relative field at `offset` of the stub code points at, for
// a stub at `stub_address`.
//
fn stub_target(stub_code: []const u8, offset: u32, stub_address: u64) u64 {
    const displacement = std.mem.readInt(i32, stub_code[offset..][0..4], .little);
    const end: i64 = @intCast(stub_address + offset + 4);
    return @intCast(end + displacement);
}

//
// Checks that each fixup of the Linux x86_64 stub points at its target: the runtime's base, the
// ProgramInfo record and jsn_runtime_start; and that the Windows stub's fixups point at the
// import table and each library's import address table.
//
test "__write_program_stub points every fixup at its target" {
    var program: TestProgram = undefined;
    var executable: executable_module.Executable = .{};

    init_test_program(&program, .linux, .x86_64);
    program.layout.program_info_offset = 0x30;
    var writer = test_writer(&program, &executable, &.{});
    writer.runtime_start = 0x40;
    const linux = startup_stub.encode_stub(.x86_64_linux);
    var linux_code: [startup_stub.stub_size_max]u8 = undefined;
    @memcpy(linux_code[0..linux.length], linux.code[0..linux.length]);
    linker.__write_program_stub(&writer, &linux, linux_code[0..linux.length]);
    const stub_address: u64 = 0x400000 + 0x800;
    try testing.expectEqual(@as(u64, 0x403000), stub_target(&linux_code, 16, stub_address));
    try testing.expectEqual(@as(u64, 0x404030), stub_target(&linux_code, 23, stub_address));
    try testing.expectEqual(@as(u64, 0x403040), stub_target(&linux_code, 28, stub_address));

    init_test_program(&program, .windows, .x86_64);
    program.layout.imports_table_offset = 0x10;
    writer = test_writer(&program, &executable, &.{});
    const windows = startup_stub.encode_stub(.x86_64_windows);
    var windows_code: [startup_stub.stub_size_max]u8 = undefined;
    @memcpy(windows_code[0..windows.length], windows.code[0..windows.length]);
    linker.__write_program_stub(&writer, &windows, windows_code[0..windows.length]);
    const imports = windows.fixups[0];
    try testing.expectEqual(
        @as(u64, 0x404010),
        stub_target(&windows_code, imports.offset, stub_address),
    );
    const library = windows.fixups[2];
    try testing.expectEqual(
        0x404000 + pe_file.library_address_table_offset(1),
        stub_target(&windows_code, library.offset, stub_address),
    );
}

//
// Checks that on macOS each relocated slot of the runtime image is listed at its address in the
// executable, after the runtime's offset, and that Linux lists none.
//
test "__write_program_runtime_table lists the runtime's relocated slots on macOS" {
    var program: TestProgram = undefined;
    var executable: executable_module.Executable = .{};
    var linker_data = [_]u8{0} ** 0x18;
    var relocations = [_]runtime_image.Relocation{
        .{ .address = 0x100, .addend = 0 },
        .{ .address = 0x208, .addend = 8 },
    };
    const runtime: runtime_image.RuntimeImage = .{
        .bytes = &.{},
        .processor = .aarch64,
        .segments = &.{},
        .page_size = 0x4000,
        .end_address = 0,
        .relocations = &relocations,
        .symbols = .empty,
    };

    init_test_program(&program, .macos, .aarch64);
    var writer = test_writer(&program, &executable, &linker_data);
    writer.options.runtime = &runtime;
    linker.__write_program_runtime_table(&writer);
    try testing.expectEqual(@as(u64, 2), writer.relocation_cursor);
    const first = std.mem.readInt(u64, linker_data[8..16], .little);
    const second = std.mem.readInt(u64, linker_data[16..24], .little);
    try testing.expectEqual(@as(u64, 0x400000 + 0x3000 + 0x100), first);
    try testing.expectEqual(@as(u64, 0x400000 + 0x3000 + 0x208), second);

    init_test_program(&program, .linux, .x86_64);
    writer = test_writer(&program, &executable, &linker_data);
    writer.options.runtime = &runtime;
    linker.__write_program_runtime_table(&writer);
    try testing.expectEqual(@as(u64, 0), writer.relocation_cursor);
}
