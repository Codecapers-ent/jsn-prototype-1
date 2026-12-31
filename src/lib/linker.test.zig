//
// Tests the linker: compiling a module's IR into machine code with its relocations, laying the
// executable out and patching every reference.
//

const std = @import("std");
const aarch64_backend = @import("aarch64-backend.zig");
const diagnostic_module = @import("diagnostic.zig");
const elf_header = @import("elf-header.zig");
const executable_module = @import("executable.zig");
const ir = @import("ir.zig");
const linker = @import("linker.zig");
const lower_fixture = @import("lower-fixture.test.zig");
const lower_module = @import("lower-module.zig");
const machine_code = @import("machine-code.zig");
const macho_code_signature = @import("macho-code-signature.zig");
const macho_file = @import("macho-file.zig");
const module_linker = @import("module-linker.zig");
const os_imports = @import("os-imports.zig");
const pe_file = @import("pe-file.zig");
const runtime_image = @import("runtime-image.zig");
const runtime_shake = @import("runtime-shake.zig");
const startup_stub = @import("startup-stub.zig");
const target_module = @import("target.zig");
const x86_64_backend = @import("x86-64-backend.zig");

const testing = std.testing;
const BlobPlace = linker.BlobPlace;
const Layout = linker.Layout;
const LinkModule = linker.LinkModule;
const LinkWriter = linker.LinkWriter;
const ModuleCode = linker.ModuleCode;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const ModuleLink = module_linker.ModuleLink;
const LoweredModule = lower_module.LoweredModule;
const RuntimeImage = runtime_image.RuntimeImage;
const Target = target_module.Target;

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
    module_rodata_offsets: [2]u64 = .{ 0x400, 0x420 },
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
            .frame_sizes = &.{},
            .positions = &.{},
            .function_infos = &.{},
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
            .frame_sizes = &.{},
            .positions = &.{},
            .function_infos = &.{},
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
        .rodata_offset = 0x300,
        .module_rodata_offsets = &program.module_rodata_offsets,
        .generated_end = 0x1180,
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
// size, counted from the startup stub so the read-only data before it takes none of it, and the
// aarch64 image size.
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
    program.layout.runtime_code_end = linker.aarch64_code_size_limit -
        (program.layout.runtime_offset - program.layout.stub_offset);
    try linker.check_size_limits(
        &program.modules,
        &program.link,
        &program.layout,
        &module_diagnostic,
    );
    program.layout.runtime_code_end += 1;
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
// Checks that the module blamed for a limit is the first whose read-only data, code, writable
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
    try testing.expectEqual(@as(u32, 1), blamed(modules, link, layout, 0x428));
    try testing.expectEqual(@as(u32, 0), blamed(modules, link, layout, 0x41F));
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
    try testing.expectEqual(base + 0x400 + 8, linker.data_address(&writer, 0, 0));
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
    try testing.expectEqual(@as(u64, 0x403000), stub_target(&linux_code, 19, stub_address));
    try testing.expectEqual(@as(u64, 0x404030), stub_target(&linux_code, 26, stub_address));
    try testing.expectEqual(@as(u64, 0x403040), stub_target(&linux_code, 34, stub_address));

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

//
// A runtime image built in memory: a code segment at 0 holding jsn_runtime_start at 0x40 and,
// when it has one, a writable segment a page later whose one relocated slot is 8 bytes in. Every
// symbol a module's code calls is added as compile_with_runtime finds it, at its own address.
//
const TestRuntime = struct {
    bytes: [0x1010]u8 = [_]u8{0} ** 0x1010,
    segments: [2]runtime_image.Segment = undefined,
    relocations: [1]runtime_image.Relocation = .{.{ .address = test_page + 8, .addend = 0x30 }},
    image: RuntimeImage = undefined,
    names: std.ArrayList([]u8) = .empty,
};

//
// The page size of the test runtime: aarch64 Linux's, the largest any format asks for.
//
const test_page: u64 = 0x10000;

//
// The address of jsn_runtime_start in the test runtime.
//
const test_runtime_start: u64 = 0x40;

//
// Builds the test runtime in place for `processor`, with a writable segment when
// `has_writable_segment` is true. deinit_test_runtime frees its symbols.
//
fn init_test_runtime(
    runtime: *TestRuntime,
    processor: target_module.Processor,
    has_writable_segment: bool,
) !void {
    runtime.* = .{};
    @memset(runtime.bytes[0x1000..], 0xAB);
    runtime.segments = .{
        .{
            .file_offset = 0,
            .file_size = 0x1000,
            .address = 0,
            .memory_size = 0x1000,
            .is_writable = false,
            .is_executable = true,
            .alignment = test_page,
        },
        .{
            .file_offset = 0x1000,
            .file_size = 0x10,
            .address = test_page,
            .memory_size = 0x20,
            .is_writable = true,
            .is_executable = false,
            .alignment = test_page,
        },
    };
    var segment_count: usize = 1;
    var relocation_count: usize = 0;
    var end_address: u64 = test_page;
    if (has_writable_segment) {
        segment_count = 2;
        relocation_count = 1;
        end_address = 2 * test_page;
    }
    runtime.image = .{
        .bytes = &runtime.bytes,
        .processor = processor,
        .segments = runtime.segments[0..segment_count],
        .page_size = test_page,
        .end_address = end_address,
        .relocations = runtime.relocations[0..relocation_count],
        .symbols = .empty,
    };
    try runtime.image.symbols.put(
        testing.allocator,
        linker.runtime_start_symbol,
        test_runtime_start,
    );
}

//
// Frees the test runtime's symbols and their names.
//
fn deinit_test_runtime(runtime: *TestRuntime) void {
    runtime.image.symbols.deinit(testing.allocator);
    for (runtime.names.items) |name| {
        testing.allocator.free(name);
    }
    runtime.names.deinit(testing.allocator);
}

//
// Runs compile_module_code on `lowered`, adding each runtime symbol it reports missing to
// `runtime` at its own address and trying again, so the code compiles against a runtime that
// exports exactly what it calls.
//
fn compile_with_runtime(
    runtime: *TestRuntime,
    lowered: *LoweredModule,
    module_code: *ModuleCode,
) !void {
    const gpa = testing.allocator;
    while (true) {
        var missing: []const u8 = &.{};
        linker.compile_module_code(
            gpa,
            runtime.image.processor,
            &runtime.image,
            lowered,
            module_code,
            &missing,
        ) catch |err| switch (err) {
            error.MissingRuntimeSymbol => {
                try testing.expect(missing.len > 0);
                try testing.expect(runtime_image.find_symbol(&runtime.image, missing) == null);
                const name = try gpa.dupe(u8, missing);
                errdefer gpa.free(name);
                try runtime.names.append(gpa, name);
                const address = 0x100 + 8 * @as(u64, runtime.names.items.len);
                try runtime.image.symbols.put(gpa, name, address);
                continue;
            },
            else => return err,
        };
        return;
    }
}

//
// The source of the module the end-to-end tests compile and link: a function, a string, an
// exported binding and an exported function.
//
const test_source =
    \\export function twice(value) { return value + value; }
    \\export const greeting = "hello";
    \\const result = twice(21);
;

//
// One module lowered, compiled, linked and laid out for a target, for the tests that call
// link_program, plan_layout and write_program and its helpers.
//
const LinkedProgram = struct {
    runtime: TestRuntime,
    lowered: LoweredModule,
    module_code: ModuleCode,
    modules: [1]LinkModule,
    link: ModuleLink,
    layout: Layout,
    diagnostic: ModuleDiagnostic,
};

//
// Lowers and compiles test_source for `target`, links it and plans its layout, in place.
// deinit_linked_program frees it all.
//
fn init_linked_program(program: *LinkedProgram, target: Target, has_writable_segment: bool) !void {
    const gpa = testing.allocator;
    const processor = target_module.target_processor(target);
    try init_test_runtime(&program.runtime, processor, has_writable_segment);
    errdefer deinit_test_runtime(&program.runtime);

    try lower_fixture.lower_source(gpa, test_source, &program.lowered);
    try compile_with_runtime(&program.runtime, &program.lowered, &program.module_code);
    errdefer linker.free_module_code(gpa, &program.module_code);

    program.modules = .{.{
        .path = "main.js",
        .module_code = &program.module_code,
        .request_modules = &.{},
    }};
    const inputs = [_]module_linker.ModuleInput{.{
        .lowered = &program.module_code.lowered,
        .request_modules = &.{},
    }};
    try module_linker.link_modules(gpa, &inputs, &program.link, &program.diagnostic);
    errdefer module_linker.free_module_link(gpa, &program.link);

    try linker.plan_layout(
        gpa,
        &program.modules,
        &program.link,
        link_options(program, target),
        &program.layout,
    );
}

//
// Frees what init_linked_program made.
//
fn deinit_linked_program(program: *LinkedProgram) void {
    const gpa = testing.allocator;
    linker.free_layout(gpa, &program.layout);
    module_linker.free_module_link(gpa, &program.link);
    linker.free_module_code(gpa, &program.module_code);
    deinit_test_runtime(&program.runtime);
}

//
// Returns the link options of `program` for `target`.
//
fn link_options(program: *const LinkedProgram, target: Target) linker.LinkOptions {
    return .{
        .target = target,
        .runtime = &program.runtime.image,
        .io = testing.io,
    };
}

//
// Checks that a module whose code calls a function the runtime does not export fails with
// error.MissingRuntimeSymbol, names the symbol and leaves the lowered module with the caller, and
// that once the runtime exports every symbol it compiles for each processor: one offset per
// function, x86_64 functions on 16 bytes, relocations inside the code, and every blob placed
// inside the read-only or writable data with its bytes copied there.
//
test "compile_module_code reports missing symbols and compiles for each processor" {
    const gpa = testing.allocator;
    for ([_]target_module.Processor{ .x86_64, .aarch64 }) |processor| {
        var runtime: TestRuntime = undefined;
        try init_test_runtime(&runtime, processor, true);
        defer deinit_test_runtime(&runtime);

        var lowered: LoweredModule = undefined;
        try lower_fixture.lower_source(gpa, test_source, &lowered);
        const function_count = lowered.functions.len;
        const blob_count = lowered.data_blobs.len;
        try testing.expect(function_count >= 2);
        try testing.expect(blob_count >= 1);

        var module_code: ModuleCode = undefined;
        var missing: []const u8 = &.{};
        try testing.expectError(error.MissingRuntimeSymbol, linker.compile_module_code(
            gpa,
            processor,
            &runtime.image,
            &lowered,
            &module_code,
            &missing,
        ));
        try testing.expect(missing.len > 0);
        try testing.expectEqual(function_count, lowered.functions.len);

        try compile_with_runtime(&runtime, &lowered, &module_code);
        defer linker.free_module_code(gpa, &module_code);

        try testing.expect(runtime.names.items.len > 0);
        try testing.expectEqual(function_count, module_code.function_offsets.len);
        try testing.expectEqual(@as(usize, 0), module_code.lowered.functions.len);
        try testing.expectEqual(@as(usize, 0), module_code.lowered.data_blobs.len);
        try testing.expectEqual(blob_count, module_code.blob_places.len);
        try testing.expectEqual(@as(u32, 0), module_code.function_offsets[0]);
        for (module_code.function_offsets) |offset| {
            try testing.expect(offset < module_code.code.len);
            if (processor == .x86_64) {
                try testing.expectEqual(@as(u32, 0), offset % 16);
            } else {
                try testing.expectEqual(@as(u32, 0), offset % 4);
            }
        }
        try testing.expect(module_code.code_relocations.len > 0);
        var runtime_calls: u32 = 0;
        for (module_code.code_relocations) |relocation| {
            try testing.expect(relocation.offset + 4 <= module_code.code.len);
            if (relocation.target_kind == .runtime) {
                runtime_calls += 1;
                try testing.expect(relocation.target > 0x100);
            }
            if (relocation.target_kind == .function) {
                try testing.expect(relocation.target < function_count);
            }
        }
        try testing.expect(runtime_calls > 0);
        for (module_code.blob_places) |place| {
            if (place.is_writable) {
                try testing.expect(place.offset < module_code.data.len);
            } else {
                try testing.expect(place.offset < module_code.rodata.len);
            }
        }
        try testing.expect(std.mem.indexOf(u8, module_code.rodata, "hello") != null or
            std.mem.indexOf(u8, module_code.data, "hello") != null);
        for (module_code.data_relocations) |relocation| {
            try testing.expectEqual(@as(u32, 0), relocation.offset % 8);
            try testing.expect(relocation.offset + 8 <= module_code.data.len);
        }
    }
}

//
// Checks that free_module_code frees the buffers and the lowered module that compile_module_code
// made, which the testing allocator would report as leaks otherwise, for an aarch64 module.
//
test "free_module_code frees the code buffers and the lowered module" {
    const gpa = testing.allocator;
    var runtime: TestRuntime = undefined;
    try init_test_runtime(&runtime, .aarch64, false);
    defer deinit_test_runtime(&runtime);

    var lowered: LoweredModule = undefined;
    try lower_fixture.lower_source(gpa, "const value = 1;", &lowered);
    var module_code: ModuleCode = undefined;
    try compile_with_runtime(&runtime, &lowered, &module_code);
    try testing.expect(module_code.code.len > 0);
    linker.free_module_code(gpa, &module_code);
}

//
// Checks that __compile_module_code_free_buffers frees every buffer of a module's code but not
// its lowered module, by freeing buffers this test allocated, the empty ones included.
//
test "__compile_module_code_free_buffers frees each buffer" {
    const gpa = testing.allocator;
    var module_code: ModuleCode = .{
        .lowered = undefined,
        .code = try gpa.alloc(u8, 16),
        .function_offsets = try gpa.alloc(u32, 2),
        .frame_sizes = &.{},
        .positions = &.{},
        .function_infos = &.{},
        .code_relocations = &.{},
        .rodata = try gpa.alloc(u8, 4),
        .data = &.{},
        .blob_places = try gpa.alloc(BlobPlace, 1),
        .data_relocations = try gpa.alloc(linker.DataRelocation, 3),
    };
    linker.__compile_module_code_free_buffers(gpa, &module_code);
}

//
// Checks that __compile_module_code_functions encodes each function of a lowered module one
// after another with each backend, padding x86_64 functions to 16 bytes with int3, and stops at
// the first runtime symbol the runtime does not export.
//
test "__compile_module_code_functions encodes functions with each backend" {
    const gpa = testing.allocator;
    var runtime: TestRuntime = undefined;
    try init_test_runtime(&runtime, .x86_64, true);
    defer deinit_test_runtime(&runtime);

    var lowered: LoweredModule = undefined;
    try lower_fixture.lower_source(gpa, test_source, &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);

    var module_code: ModuleCode = empty_module_code();
    var missing: []const u8 = &.{};
    try testing.expectError(error.MissingRuntimeSymbol, linker.__compile_module_code_functions(
        x86_64_backend,
        gpa,
        &runtime.image,
        &lowered,
        &module_code,
        &missing,
    ));
    try testing.expect(missing.len > 0);
    try testing.expectEqual(lowered.functions.len, module_code.function_offsets.len);
    linker.__compile_module_code_free_buffers(gpa, &module_code);

    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    while (true) {
        module_code = empty_module_code();
        linker.__compile_module_code_functions(
            x86_64_backend,
            gpa,
            &runtime.image,
            &lowered,
            &module_code,
            &missing,
        ) catch |err| switch (err) {
            error.MissingRuntimeSymbol => {
                linker.__compile_module_code_free_buffers(gpa, &module_code);
                try names.append(gpa, missing);
                try runtime.image.symbols.put(gpa, missing, 0x100 + 8 * names.items.len);
                continue;
            },
            else => return err,
        };
        break;
    }
    const x86_code = module_code.code;
    for (module_code.function_offsets[1..], 1..) |offset, index| {
        try testing.expectEqual(@as(u32, 0), offset % 16);
        try testing.expect(offset > module_code.function_offsets[index - 1]);
    }
    try testing.expect(module_code.code_relocations.len > 0);
    const x86_length = x86_code.len;
    linker.__compile_module_code_free_buffers(gpa, &module_code);

    runtime.image.processor = .aarch64;
    module_code = empty_module_code();
    try linker.__compile_module_code_functions(
        aarch64_backend,
        gpa,
        &runtime.image,
        &lowered,
        &module_code,
        &missing,
    );
    defer linker.__compile_module_code_free_buffers(gpa, &module_code);
    try testing.expectEqual(@as(usize, 0), module_code.code.len % 4);
    try testing.expect(module_code.code.len != x86_length);
    for (module_code.code_relocations) |relocation| {
        try testing.expectEqual(@as(u32, 0), relocation.offset % 4);
    }
}

//
// Checks that __compile_module_code_blobs puts a blob with no reference in the read-only data and
// one with references in the writable data, each aligned as it asks, copies their bytes, and
// lists one relocation per reference at the blob's place plus the reference's offset.
//
test "__compile_module_code_blobs splits blobs by whether they hold addresses" {
    const gpa = testing.allocator;
    const function_references = [_]ir.FunctionReference{.{ .offset = 8, .function = 2 }};
    const data_references = [_]ir.DataReference{.{ .offset = 0, .data = 0 }};
    var blobs = [_]ir.DataBlob{
        .{
            .id = 0,
            .bytes = "abc",
            .alignment = 1,
            .function_references = &.{},
            .data_references = &.{},
        },
        .{
            .id = 1,
            .bytes = "defg",
            .alignment = 8,
            .function_references = &.{},
            .data_references = &.{},
        },
        .{
            .id = 2,
            .bytes = &([_]u8{0x11} ** 16),
            .alignment = 16,
            .function_references = &function_references,
            .data_references = &data_references,
        },
    };
    var lowered = lowered_with_requests(&.{});
    lowered.data_blobs = &blobs;
    var module_code: ModuleCode = empty_module_code();
    try linker.__compile_module_code_blobs(gpa, &lowered, &module_code);
    defer linker.__compile_module_code_free_buffers(gpa, &module_code);

    const places = module_code.blob_places;
    try testing.expectEqual(BlobPlace{ .is_writable = false, .offset = 0 }, places[0]);
    try testing.expectEqual(BlobPlace{ .is_writable = false, .offset = 8 }, places[1]);
    try testing.expectEqual(BlobPlace{ .is_writable = true, .offset = 0 }, places[2]);
    try testing.expectEqualSlices(u8, "abc\x00\x00\x00\x00\x00defg", module_code.rodata);
    try testing.expectEqualSlices(u8, &([_]u8{0x11} ** 16), module_code.data);
    try testing.expectEqual(@as(usize, 2), module_code.data_relocations.len);
    try testing.expectEqual(@as(u32, 8), module_code.data_relocations[0].offset);
    try testing.expectEqual(@as(ir.FunctionId, 2), module_code.data_relocations[0].target.function);
    try testing.expectEqual(@as(u32, 0), module_code.data_relocations[1].offset);
    try testing.expectEqual(@as(ir.DataId, 0), module_code.data_relocations[1].target.data);
}

//
// Checks that __compile_module_code_blobs frees what it allocated when an allocation fails.
//
test "__compile_module_code_blobs survives every allocation failure" {
    const blobs = [_]ir.DataBlob{.{
        .id = 0,
        .bytes = "xyz",
        .alignment = 1,
        .function_references = &.{},
        .data_references = &.{},
    }};
    try testing.checkAllAllocationFailures(testing.allocator, compile_blobs_checked, .{&blobs});
}

//
// Runs __compile_module_code_blobs on `blobs` and frees the result, for the allocation failure
// check.
//
fn compile_blobs_checked(gpa: std.mem.Allocator, blobs: []const ir.DataBlob) !void {
    var lowered = lowered_with_requests(&.{});
    lowered.data_blobs = @constCast(blobs);
    var module_code: ModuleCode = empty_module_code();
    defer linker.__compile_module_code_free_buffers(gpa, &module_code);
    try linker.__compile_module_code_blobs(gpa, &lowered, &module_code);
}

//
// Returns a module's code with every buffer empty, as compile_module_code starts it.
//
fn empty_module_code() ModuleCode {
    return .{
        .lowered = lowered_with_requests(&.{}),
        .code = &.{},
        .function_offsets = &.{},
        .frame_sizes = &.{},
        .positions = &.{},
        .function_infos = &.{},
        .code_relocations = &.{},
        .rodata = &.{},
        .data = &.{},
        .blob_places = &.{},
        .data_relocations = &.{},
    };
}

//
// Every target, for the tests that link once per target.
//
const all_targets = [_]Target{
    .x86_64_linux,
    .aarch64_linux,
    .x86_64_macos,
    .aarch64_macos,
    .x86_64_windows,
};

//
// Checks the first bytes of `bytes` as the headers of `target`'s format: the ELF magic and
// machine and entry, the Mach-O magic, processor and file type, or the DOS and PE signatures and
// the AMD64 machine.
//
fn expect_format_headers(bytes: []const u8, target: Target, entry_address: u64) !void {
    switch (target_module.target_operating_system(target)) {
        .linux => {
            try testing.expectEqualSlices(u8, "\x7fELF", bytes[0..4]);
            var machine: u16 = @intFromEnum(std.elf.EM.X86_64);
            if (target == .aarch64_linux) {
                machine = @intFromEnum(std.elf.EM.AARCH64);
            }
            try testing.expectEqual(machine, std.mem.readInt(u16, bytes[18..20], .little));
            try testing.expectEqual(entry_address, std.mem.readInt(u64, bytes[24..32], .little));
        },
        .macos => {
            const magic = std.mem.readInt(u32, bytes[0..4], .little);
            try testing.expectEqual(std.macho.MH_MAGIC_64, magic);
            var cpu_type: i32 = std.macho.CPU_TYPE_X86_64;
            if (target == .aarch64_macos) {
                cpu_type = std.macho.CPU_TYPE_ARM64;
            }
            try testing.expectEqual(cpu_type, std.mem.readInt(i32, bytes[4..8], .little));
            const file_type = std.mem.readInt(u32, bytes[12..16], .little);
            try testing.expectEqual(std.macho.MH_EXECUTE, file_type);
        },
        .windows => {
            try testing.expectEqualSlices(u8, "MZ", bytes[0..2]);
            const pe_offset = std.mem.readInt(u32, bytes[0x3C..0x40], .little);
            try testing.expectEqualSlices(u8, "PE\x00\x00", bytes[pe_offset..][0..4]);
            const machine = std.mem.readInt(u16, bytes[pe_offset + 4 ..][0..2], .little);
            try testing.expectEqual(@as(u16, 0x8664), machine);
        },
    }
}

//
// Returns the size the executable of `layout` has: the end of the data segment's file bytes on
// Linux, rounded to the file alignment on Windows, and the end of the code signature on macOS.
//
fn expected_executable_size(layout: *const Layout) u64 {
    switch (layout.operating_system) {
        .linux => {
            return layout.data_file_end;
        },
        .windows => {
            return layout.data_offset + pe_file.raw_size(layout.data_file_end - layout.data_offset);
        },
        .macos => {
            const linkedit = std.mem.alignForward(u64, layout.data_file_end, layout.page_size);
            const signature_offset = linkedit + macho_file.linkedit_size;
            return signature_offset +
                macho_code_signature.code_signature_size(signature_offset);
        },
    }
}

//
// Checks that plan_layout puts the stub after each format's headers, the module's code and data
// after it, the runtime on a page with its writable segment a page after its code, and the data
// segment after the runtime's end, with three segments when the runtime has a writable one and
// two when not, and relocations listed on macOS only.
//
test "plan_layout places each part for every target" {
    for (all_targets) |target| {
        for ([_]bool{ true, false }) |has_writable_segment| {
            var program: LinkedProgram = undefined;
            try init_linked_program(&program, target, has_writable_segment);
            defer deinit_linked_program(&program);

            const layout = &program.layout;
            try testing.expectEqual(target_module.target_processor(target), layout.processor);
            try testing.expectEqual(test_page, layout.page_size);
            var segment_count: u32 = 2;
            if (has_writable_segment) {
                segment_count = 3;
            }
            try testing.expectEqual(segment_count, layout.segment_count);
            switch (layout.operating_system) {
                .linux => {
                    try testing.expectEqual(elf_header.base_address, layout.base);
                    const size = elf_header.headers_size(segment_count);
                    try testing.expectEqual(@as(u64, size), layout.headers_size);
                    try testing.expectEqual(@as(u64, 0), layout.relocation_count);
                },
                .macos => {
                    try testing.expectEqual(macho_file.base_address, layout.base);
                    const size = macho_file.headers_size(segment_count);
                    try testing.expectEqual(@as(u64, size), layout.headers_size);
                    try testing.expect(layout.relocation_count >= 2 + 5);
                },
                .windows => {
                    try testing.expectEqual(pe_file.base_address, layout.base);
                    try testing.expectEqual(@as(u64, pe_file.page_size), layout.headers_size);
                    const imports_size: u64 = pe_file.imports_size;
                    try testing.expectEqual(imports_size, layout.imports_table_offset);
                    try testing.expectEqual(@as(u64, 0), layout.relocation_count);
                },
            }
            try testing.expect(layout.rodata_offset >= layout.headers_size);
            try testing.expectEqual(@as(u64, 0), layout.rodata_offset % 16);
            try testing.expect(layout.module_rodata_offsets[0] >= layout.rodata_offset);
            const rodata_end = layout.module_rodata_offsets[0] +
                program.module_code.rodata.len;
            try testing.expect(layout.stub_offset >= rodata_end);
            try testing.expectEqual(@as(u64, 0), layout.stub_offset % 16);
            try testing.expect(layout.code_offsets[0] > layout.stub_offset);
            try testing.expectEqual(@as(u64, 0), layout.code_offsets[0] % 16);
            const code_end = layout.code_offsets[0] + program.module_code.code.len;
            try testing.expectEqual(code_end, layout.generated_end);
            try testing.expectEqual(@as(u64, 0), layout.runtime_offset % test_page);
            try testing.expect(layout.runtime_offset >= layout.generated_end);
            try testing.expectEqual(@as(u64, 0x1000), layout.runtime_code_end);
            try testing.expectEqual(layout.runtime_offset + test_page, layout.text_end);
            if (has_writable_segment) {
                const data_start = layout.runtime_offset + test_page;
                try testing.expectEqual(data_start, layout.runtime_data_offset);
                const file_end = layout.runtime_offset + test_page + 0x10;
                try testing.expectEqual(file_end, layout.runtime_data_file_end);
                try testing.expectEqual(layout.runtime_offset + 2 * test_page, layout.data_offset);
            } else {
                try testing.expectEqual(layout.text_end, layout.runtime_data_offset);
                try testing.expectEqual(layout.text_end, layout.runtime_data_file_end);
                try testing.expectEqual(layout.runtime_offset + test_page, layout.data_offset);
            }
            try testing.expect(layout.module_data_offsets[0] >= layout.data_offset +
                layout.linker_data_size);
            try testing.expect(layout.image_end >= layout.data_file_end);
        }
    }
}

//
// Checks that link_program makes an executable for every target whose headers are the target's
// format, whose entry is the stub, whose size ends where the format ends, and whose runtime
// segments sit at the runtime's offset, the writable one with its slot relocated.
//
test "link_program links one module for every target" {
    const gpa = testing.allocator;
    for (all_targets) |target| {
        var program: LinkedProgram = undefined;
        try init_linked_program(&program, target, true);
        defer deinit_linked_program(&program);

        var executable: executable_module.Executable = .{};
        defer executable_module.free_executable(gpa, &executable);
        var diagnostic: ModuleDiagnostic = undefined;
        try linker.link_program(
            gpa,
            &program.modules,
            link_options(&program, target),
            &executable,
            &diagnostic,
        );
        const layout = &program.layout;
        try testing.expectEqual(expected_executable_size(layout), executable.size);
        const bytes = try executable_module.executable_bytes(gpa, &executable);
        defer gpa.free(bytes);

        try expect_format_headers(bytes, target, layout.base + layout.stub_offset);
        const stub = startup_stub.encode_stub(target);
        try testing.expectEqual(stub.code[0], bytes[layout.stub_offset]);
        const code_offset = layout.code_offsets[0];
        try testing.expectEqualSlices(
            u8,
            program.module_code.code,
            bytes[code_offset..][0..program.module_code.code.len],
        );
        const runtime_data = layout.runtime_offset + test_page;
        try testing.expectEqual(@as(u8, 0xAB), bytes[runtime_data]);
        const slot = std.mem.readInt(u64, bytes[runtime_data + 8 ..][0..8], .little);
        try testing.expectEqual(layout.base + layout.runtime_offset + 0x30, slot);
        const info = bytes[layout.data_offset + layout.program_info_offset ..];
        try testing.expectEqual(@as(u64, 1), std.mem.readInt(u64, info[0..8], .little));
        const runtime_base = std.mem.readInt(u64, info[40..48], .little);
        try testing.expectEqual(layout.base + layout.runtime_offset, runtime_base);
    }
}

//
// Checks that link_program reports a runtime image with no jsn_runtime_start as an invalid
// program at the start of the entry module, and frees what it made.
//
test "link_program reports a runtime with no start function" {
    const gpa = testing.allocator;
    var program: LinkedProgram = undefined;
    try init_linked_program(&program, .x86_64_linux, true);
    defer deinit_linked_program(&program);

    _ = program.runtime.image.symbols.remove(linker.runtime_start_symbol);
    var executable: executable_module.Executable = .{};
    var diagnostic: ModuleDiagnostic = undefined;
    try testing.expectError(error.InvalidProgram, linker.link_program(
        gpa,
        &program.modules,
        link_options(&program, .x86_64_linux),
        &executable,
        &diagnostic,
    ));
    try testing.expectEqual(@as(u32, 0), diagnostic.module_index);
    try testing.expectEqualStrings(linker.missing_start_message, diagnostic.diagnostic.message);
}

//
// Returns a writer over `program` for `target` that writes into `executable`.
//
fn linked_writer(
    program: *LinkedProgram,
    target: Target,
    executable: *executable_module.Executable,
) LinkWriter {
    return .{
        .gpa = testing.allocator,
        .modules = &program.modules,
        .link = &program.link,
        .options = link_options(program, target),
        .layout = &program.layout,
        .executable = executable,
        .runtime_start = test_runtime_start,
    };
}

//
// Checks that write_program, called directly, makes every part for each target and fills the
// whole relocation table on macOS, with the format's headers at the start.
//
test "write_program writes every part for every target" {
    const gpa = testing.allocator;
    for (all_targets) |target| {
        var program: LinkedProgram = undefined;
        try init_linked_program(&program, target, false);
        defer deinit_linked_program(&program);

        var executable: executable_module.Executable = .{};
        defer executable_module.free_executable(gpa, &executable);
        var writer = linked_writer(&program, target, &executable);
        try linker.write_program(&writer);
        try testing.expectEqual(program.layout.relocation_count, writer.relocation_cursor);
        try testing.expectEqual(program.layout.linker_data_size, writer.linker_data.len);
        try testing.expectEqual(expected_executable_size(&program.layout), executable.size);
        const bytes = try executable_module.executable_bytes(gpa, &executable);
        defer gpa.free(bytes);

        const layout = &program.layout;
        try expect_format_headers(bytes, target, layout.base + layout.stub_offset);
    }
}

//
// Checks that __write_program_runtime borrows a segment with no relocated slot from the image and
// adds a patched copy of one with a slot, each at the runtime's offset plus its address.
//
test "__write_program_runtime borrows plain segments and copies relocated ones" {
    const gpa = testing.allocator;
    var program: LinkedProgram = undefined;
    try init_linked_program(&program, .aarch64_linux, true);
    defer deinit_linked_program(&program);

    var executable: executable_module.Executable = .{};
    defer executable_module.free_executable(gpa, &executable);
    var writer = linked_writer(&program, .aarch64_linux, &executable);
    try linker.__write_program_runtime(&writer);

    const layout = &program.layout;
    try testing.expectEqual(@as(usize, 2), executable.parts.items.len);
    try testing.expectEqual(@as(usize, 1), executable.owned.items.len);
    const code_part = executable.parts.items[0];
    try testing.expectEqual(layout.runtime_offset, code_part.offset);
    try testing.expectEqual(@as(usize, 0x1000), code_part.bytes.len);
    try testing.expectEqual(@intFromPtr(&program.runtime.bytes), @intFromPtr(code_part.bytes.ptr));
    const data_part = executable.parts.items[1];
    try testing.expectEqual(layout.runtime_offset + test_page, data_part.offset);
    try testing.expectEqual(@as(usize, 0x10), data_part.bytes.len);
    try testing.expectEqual(@as(u8, 0xAB), data_part.bytes[0]);
    const slot = std.mem.readInt(u64, data_part.bytes[8..16], .little);
    try testing.expectEqual(layout.base + layout.runtime_offset + 0x30, slot);
    try testing.expectEqual(@as(u8, 0xAB), program.runtime.bytes[0x1008]);
}

//
// Checks that __write_program_module points every x86_64 PC-relative field at its function,
// blob, global cell or runtime symbol, and writes each address slot of the writable data, listing
// it in the relocation table on macOS.
//
test "__write_program_module patches the code and data of a module" {
    const gpa = testing.allocator;
    for ([_]Target{ .x86_64_linux, .x86_64_macos }) |target| {
        var program: LinkedProgram = undefined;
        try init_linked_program(&program, target, false);
        defer deinit_linked_program(&program);

        var executable: executable_module.Executable = .{};
        var writer = linked_writer(&program, target, &executable);
        const linker_data = try gpa.alloc(u8, program.layout.linker_data_size);
        defer gpa.free(linker_data);
        @memset(linker_data, 0);
        writer.linker_data = linker_data;
        const start_cursor: u64 = 2;
        if (target == .x86_64_macos) {
            writer.relocation_cursor = start_cursor;
        }
        const module_code = &program.module_code;
        linker.__write_program_module(&writer, 0, module_code);

        const layout = &program.layout;
        const code_address = layout.base + layout.code_offsets[0];
        for (module_code.code_relocations) |relocation| {
            var target_address: u64 = 0;
            switch (relocation.target_kind) {
                .function => {
                    target_address = linker.function_address(&writer, 0, relocation.target);
                },
                .data => {
                    target_address = linker.data_address(&writer, 0, relocation.target);
                },
                .global => {
                    target_address = linker.global_address(&writer, 0, relocation.target);
                },
                .runtime => {
                    target_address = layout.base + layout.runtime_offset + relocation.target;
                },
            }
            const kind: machine_code.RelocationKind = @enumFromInt(relocation.kind);
            try testing.expectEqual(machine_code.RelocationKind.x86_64_pc_relative_32, kind);
            const field = module_code.code[relocation.offset..][0..4];
            const displacement = std.mem.readInt(i32, field, .little);
            const place = code_address + relocation.offset + 4;
            const reached: u64 = @bitCast(@as(i64, @bitCast(place)) + displacement);
            try testing.expectEqual(target_address, reached);
        }
        for (module_code.data_relocations, 0..) |relocation, index| {
            const slot = std.mem.readInt(u64, module_code.data[relocation.offset..][0..8], .little);
            const expected = switch (relocation.target) {
                .function => |local| linker.function_address(&writer, 0, local),
                .data => |local| linker.data_address(&writer, 0, local),
            };
            try testing.expectEqual(expected, slot);
            if (target == .x86_64_macos) {
                const entry_offset = layout.relocation_table_offset + (start_cursor + index) * 8;
                const entry = std.mem.readInt(u64, linker_data[entry_offset..][0..8], .little);
                const slot_address = layout.base + layout.module_data_offsets[0] +
                    relocation.offset;
                try testing.expectEqual(slot_address, entry);
            }
        }
        var expected_cursor: u64 = 0;
        if (target == .x86_64_macos) {
            expected_cursor = start_cursor + module_code.data_relocations.len;
        }
        try testing.expectEqual(expected_cursor, writer.relocation_cursor);
    }
}

//
// Checks that a data patch writes the module's own index, the index of the module a request
// names, or the missing module word for a request that names no module.
//
test "__write_program_patch_module names the module itself, a request or none" {
    var program: TestProgram = undefined;
    var executable: executable_module.Executable = .{};
    init_test_program(&program, .linux, .x86_64);
    var writer = test_writer(&program, &executable, &.{});
    try testing.expectEqual(@as(u64, 0), linker.__write_program_patch_module(&writer, 0, .own));
    try testing.expectEqual(@as(u64, 1), linker.__write_program_patch_module(&writer, 1, .own));
    try testing.expectEqual(
        @as(u64, 1),
        linker.__write_program_patch_module(&writer, 0, .{ .request = 0 }),
    );

    const missing = [_]u32{linker.missing_module};
    program.modules[0].request_modules = &missing;
    try testing.expectEqual(
        linker.missing_module_word,
        linker.__write_program_patch_module(&writer, 0, .{ .request = 0 }),
    );
}

//
// Checks that __write_program_program_info writes the ProgramInfo words, the module record with
// its path and export list, each export's name in the linker's read-only data, and on macOS
// lists every address field in the relocation table.
//
test "__write_program_program_info writes the program, module and export records" {
    const gpa = testing.allocator;
    for ([_]Target{ .aarch64_linux, .aarch64_macos }) |target| {
        var program: LinkedProgram = undefined;
        try init_linked_program(&program, target, true);
        defer deinit_linked_program(&program);

        var executable: executable_module.Executable = .{};
        var writer = linked_writer(&program, target, &executable);
        const layout = &program.layout;
        const linker_data = try gpa.alloc(u8, layout.linker_data_size);
        defer gpa.free(linker_data);
        @memset(linker_data, 0);
        writer.linker_data = linker_data;
        const rodata_size = linker.linker_rodata_size(&program.modules, &program.link);
        const linker_rodata = try gpa.alloc(u8, rodata_size);
        defer gpa.free(linker_rodata);
        linker.__write_program_program_info(&writer, linker_rodata);

        const info = linker_data[layout.program_info_offset..];
        const base = layout.base;
        const export_count = program.link.exports.len;
        try testing.expectEqual(@as(usize, 2), export_count);
        const words = [_]u64{
            1,
            base + layout.globals_offset,
            program.link.global_bases[1],
            base + layout.data_offset + layout.relocation_table_offset,
            layout.relocation_count,
            base + layout.runtime_offset,
        };
        for (words, 0..) |word, index| {
            try testing.expectEqual(word, std.mem.readInt(u64, info[index * 8 ..][0..8], .little));
        }
        const record = info[linker.program_info_size..];
        const path_address = std.mem.readInt(u64, record[24..32], .little);
        try testing.expectEqual(@as(u64, 7), std.mem.readInt(u64, record[32..40], .little));
        const path_offset = path_address - base - layout.rodata_offset;
        try testing.expectEqualStrings("main.js", linker_rodata[path_offset..][0..7]);
        try testing.expectEqual(@as(u64, 0), std.mem.readInt(u64, record[48..56], .little));
        try testing.expectEqual(
            @as(u64, export_count),
            std.mem.readInt(u64, record[72..80], .little),
        );
        const exports = record[linker.module_info_size..];
        for (program.link.exports, 0..) |entry, index| {
            const export_record = exports[index * linker.export_info_size ..];
            const name_address = std.mem.readInt(u64, export_record[0..8], .little);
            const name_offset = name_address - base - layout.rodata_offset;
            try testing.expectEqualStrings(
                entry.name,
                linker_rodata[name_offset..][0..entry.name.len],
            );
            const length = std.mem.readInt(u64, export_record[8..16], .little);
            try testing.expectEqual(@as(u64, entry.name.len), length);
            const kind = std.mem.readInt(u64, export_record[16..24], .little);
            try testing.expectEqual(linker.export_kind_global, kind);
        }
        var expected_cursor: u64 = 0;
        if (target == .aarch64_macos) {
            expected_cursor = 2 + 5 + export_count;
            const table = linker_data[layout.relocation_table_offset..];
            const info_address = base + layout.data_offset + layout.program_info_offset;
            try testing.expectEqual(info_address + 8, std.mem.readInt(u64, table[0..8], .little));
            try testing.expectEqual(info_address + 24, std.mem.readInt(u64, table[8..16], .little));
        }
        try testing.expectEqual(expected_cursor, writer.relocation_cursor);
    }
}

//
// Checks that __write_program_format_segments names the segments as each format does and gives
// the text, runtime data and data segments their offsets and sizes, leaving out the runtime data
// segment when the layout has two.
//
test "__write_program_format_segments describes two or three segments per format" {
    var program: TestProgram = undefined;
    const cases = [_]struct {
        operating_system: target_module.OperatingSystem,
        names: [3][]const u8,
    }{
        .{ .operating_system = .linux, .names = .{ "text", "rtdata", "data" } },
        .{ .operating_system = .macos, .names = .{ "__TEXT", "__RTDATA", "__DATA" } },
        .{ .operating_system = .windows, .names = .{ ".text", ".rtdata", ".data" } },
    };
    for (cases) |case| {
        init_test_program(&program, case.operating_system, .x86_64);
        program.layout.data_offset = 0x5000;
        var segments: [3]executable_module.Segment = undefined;
        const three = linker.__write_program_format_segments(&program.layout, &segments);
        try testing.expectEqual(@as(usize, 3), three.len);
        for (three, case.names) |segment, name| {
            try testing.expectEqualStrings(name, segment.name);
        }
        try testing.expectEqual(@as(u64, 0), three[0].file_offset);
        try testing.expectEqual(@as(u64, 0x4000), three[0].file_size);
        try testing.expectEqual(@as(u64, 0x400000), three[0].address);
        try testing.expect(three[0].is_executable and !three[0].is_writable);
        try testing.expectEqual(@as(u64, 0x4000), three[1].file_offset);
        try testing.expectEqual(@as(u64, 0x100), three[1].file_size);
        try testing.expectEqual(@as(u64, 0x404000), three[1].address);
        try testing.expect(three[1].is_writable and !three[1].is_executable);
        try testing.expectEqual(@as(u64, 0x1000), three[1].memory_size);
        try testing.expectEqual(@as(u64, 0x5000), three[2].file_offset);
        try testing.expectEqual(@as(u64, 0x18), three[2].file_size);
        try testing.expectEqual(@as(u64, 0x405000), three[2].address);
        try testing.expectEqual(@as(u64, 0x2000), three[2].memory_size);

        program.layout.segment_count = 2;
        const two = linker.__write_program_format_segments(&program.layout, &segments);
        try testing.expectEqual(@as(usize, 2), two.len);
        try testing.expectEqualStrings(case.names[0], two[0].name);
        try testing.expectEqualStrings(case.names[2], two[1].name);
    }
}

//
// Builds in `executable` the parts __write_program_format reads for `program`: zeroed headers
// at the start and the linker's zeroed data at the data segment, which `writer` then writes.
// Returns the headers.
//
fn add_format_parts(
    program: *LinkedProgram,
    writer: *LinkWriter,
    executable: *executable_module.Executable,
) ![]u8 {
    const gpa = testing.allocator;
    const layout = &program.layout;
    var headers_size = layout.headers_size;
    if (layout.operating_system == .windows) {
        headers_size = pe_file.headers_size;
    }
    const headers = try gpa.alloc(u8, headers_size);
    @memset(headers, 0);
    try executable_module.add_owned_part(gpa, executable, 0, headers);
    const linker_data = try gpa.alloc(u8, layout.linker_data_size);
    @memset(linker_data, 0);
    try executable_module.add_owned_part(gpa, executable, layout.data_offset, linker_data);
    executable_module.extend_executable(executable, layout.data_file_end);
    writer.linker_data = linker_data;
    return headers;
}

//
// Checks that __write_program_format writes each format's headers with the stub as the entry,
// the PE import directory and file alignment on Windows, and the link-edit data and code
// signature after the data on macOS, ending the file where each format ends it.
//
test "__write_program_format writes the headers of each format" {
    const gpa = testing.allocator;
    for (all_targets) |target| {
        var program: LinkedProgram = undefined;
        try init_linked_program(&program, target, true);
        defer deinit_linked_program(&program);

        var executable: executable_module.Executable = .{};
        defer executable_module.free_executable(gpa, &executable);
        var writer = linked_writer(&program, target, &executable);
        const headers = try add_format_parts(&program, &writer, &executable);
        try linker.__write_program_format(&writer, headers);

        const layout = &program.layout;
        try expect_format_headers(headers, target, layout.base + layout.stub_offset);
        try testing.expectEqual(expected_executable_size(layout), executable.size);
        if (target == .x86_64_windows) {
            const imports = writer.linker_data[0..pe_file.imports_size];
            try testing.expect(std.mem.indexOfNone(u8, imports, &.{0}) != null);
        }
    }
}

//
// Checks that __write_program_macho adds the link-edit data on the page after the data and the
// code signature right after it, starting with the embedded signature magic, and writes a
// Mach-O header for each processor.
//
test "__write_program_macho adds the link-edit data and the code signature" {
    const gpa = testing.allocator;
    for ([_]Target{ .x86_64_macos, .aarch64_macos }) |target| {
        for ([_]bool{ true, false }) |has_writable_segment| {
            var program: LinkedProgram = undefined;
            try init_linked_program(&program, target, has_writable_segment);
            defer deinit_linked_program(&program);

            var executable: executable_module.Executable = .{};
            defer executable_module.free_executable(gpa, &executable);
            var writer = linked_writer(&program, target, &executable);
            const headers = try add_format_parts(&program, &writer, &executable);
            var segments: [3]executable_module.Segment = undefined;
            const segment_list = linker.__write_program_format_segments(
                &program.layout,
                &segments,
            );
            try linker.__write_program_macho(&writer, headers, segment_list);

            const layout = &program.layout;
            try expect_format_headers(headers, target, 0);
            const parts = executable.parts.items;
            try testing.expectEqual(@as(usize, 4), parts.len);
            const linkedit_offset = std.mem.alignForward(u64, layout.data_file_end, test_page);
            try testing.expectEqual(linkedit_offset, parts[2].offset);
            try testing.expectEqual(@as(usize, macho_file.linkedit_size), parts[2].bytes.len);
            const signature_offset = linkedit_offset + macho_file.linkedit_size;
            try testing.expectEqual(signature_offset, parts[3].offset);
            const signature_size = macho_code_signature.code_signature_size(signature_offset);
            try testing.expectEqual(@as(usize, signature_size), parts[3].bytes.len);
            const magic = std.mem.readInt(u32, parts[3].bytes[0..4], .big);
            try testing.expectEqual(@as(u32, 0xFADE0CC0), magic);
            try testing.expectEqual(signature_offset + signature_size, executable.size);
        }
    }
}

//
// The source of the entry module of the two-module tests: a static import and a namespace export
// of the second module, and a top-level await, so the module is async.
//
const entry_source =
    \\import { x } from "./b.js";
    \\export * as ns from "./b.js";
    \\await null;
    \\export const y = x + 1;
;

//
// The source of the second module of the two-module tests: an exported binding and an exported
// function that reads it.
//
const dependency_source =
    \\export const x = 41;
    \\export function read() { return x; }
;

//
// The entry module and the module it imports, lowered, compiled, linked and laid out for a
// target, for the tests of the request lists, the async flag, namespace exports and aarch64 code
// relocations.
//
const TwoModuleProgram = struct {
    runtime: TestRuntime,
    lowered: [2]LoweredModule,
    module_code: [2]ModuleCode,
    request_modules: [8]u32,
    modules: [2]LinkModule,
    link: ModuleLink,
    layout: Layout,
    diagnostic: ModuleDiagnostic,
};

//
// Lowers and compiles entry_source and dependency_source for `target`, points every request of
// the entry module at the second module, links them and plans their layout, in place.
// deinit_two_module_program frees it all.
//
fn init_two_module_program(program: *TwoModuleProgram, target: Target) !void {
    const gpa = testing.allocator;
    const processor = target_module.target_processor(target);
    try init_test_runtime(&program.runtime, processor, true);
    errdefer deinit_test_runtime(&program.runtime);

    try lower_fixture.lower_source(gpa, entry_source, &program.lowered[0]);
    try compile_with_runtime(&program.runtime, &program.lowered[0], &program.module_code[0]);
    errdefer linker.free_module_code(gpa, &program.module_code[0]);

    try lower_fixture.lower_source(gpa, dependency_source, &program.lowered[1]);
    try compile_with_runtime(&program.runtime, &program.lowered[1], &program.module_code[1]);
    errdefer linker.free_module_code(gpa, &program.module_code[1]);

    const request_count = program.module_code[0].lowered.requested_modules.len;
    try testing.expect(request_count >= 1);
    try testing.expect(request_count <= program.request_modules.len);
    @memset(&program.request_modules, 1);
    const entry_requests = program.request_modules[0..request_count];
    program.modules = .{
        .{
            .path = "main.js",
            .module_code = &program.module_code[0],
            .request_modules = entry_requests,
        },
        .{ .path = "b.js", .module_code = &program.module_code[1], .request_modules = &.{} },
    };
    const inputs = [_]module_linker.ModuleInput{
        .{ .lowered = &program.module_code[0].lowered, .request_modules = entry_requests },
        .{ .lowered = &program.module_code[1].lowered, .request_modules = &.{} },
    };
    try module_linker.link_modules(gpa, &inputs, &program.link, &program.diagnostic);
    errdefer module_linker.free_module_link(gpa, &program.link);

    try linker.plan_layout(
        gpa,
        &program.modules,
        &program.link,
        .{ .target = target, .runtime = &program.runtime.image, .io = testing.io },
        &program.layout,
    );
}

//
// Frees what init_two_module_program made.
//
fn deinit_two_module_program(program: *TwoModuleProgram) void {
    const gpa = testing.allocator;
    linker.free_layout(gpa, &program.layout);
    module_linker.free_module_link(gpa, &program.link);
    linker.free_module_code(gpa, &program.module_code[1]);
    linker.free_module_code(gpa, &program.module_code[0]);
    deinit_test_runtime(&program.runtime);
}

//
// Returns a writer over `program` for `target` that writes into `executable`.
//
fn two_module_writer(
    program: *TwoModuleProgram,
    target: Target,
    executable: *executable_module.Executable,
) LinkWriter {
    return .{
        .gpa = testing.allocator,
        .modules = &program.modules,
        .link = &program.link,
        .options = .{ .target = target, .runtime = &program.runtime.image, .io = testing.io },
        .layout = &program.layout,
        .executable = executable,
        .runtime_start = test_runtime_start,
    };
}

//
// Checks that __write_program_program_info marks the entry module async and the other not, lists
// each static request of the entry module, with the load order index of the module it names, in
// the linker's read-only data and none for the second module, and writes the namespace export
// kind for `export * as ns` and the global kind for every other export. Runs on one target of
// each processor and on macOS, whose relocation table lists the address fields too.
//
test "__write_program_program_info writes async flags, request lists and namespace exports" {
    const gpa = testing.allocator;
    for ([_]Target{ .x86_64_linux, .aarch64_linux, .aarch64_macos }) |target| {
        var program: TwoModuleProgram = undefined;
        try init_two_module_program(&program, target);
        defer deinit_two_module_program(&program);

        var executable: executable_module.Executable = .{};
        var writer = two_module_writer(&program, target, &executable);
        const layout = &program.layout;
        const linker_data = try gpa.alloc(u8, layout.linker_data_size);
        defer gpa.free(linker_data);
        @memset(linker_data, 0);
        writer.linker_data = linker_data;
        const rodata_size = linker.linker_rodata_size(&program.modules, &program.link);
        const linker_rodata = try gpa.alloc(u8, rodata_size);
        defer gpa.free(linker_rodata);
        linker.__write_program_program_info(&writer, linker_rodata);

        const info = linker_data[layout.program_info_offset..];
        const base = layout.base;
        try testing.expectEqual(@as(u64, 2), std.mem.readInt(u64, info[0..8], .little));

        var static_count: u64 = 0;
        for (program.module_code[0].lowered.requested_modules) |request| {
            if (request.is_static) {
                static_count += 1;
            }
        }
        try testing.expect(static_count >= 1);
        const entry_record = info[linker.program_info_size..];
        const entry_flags = std.mem.readInt(u64, entry_record[16..24], .little);
        try testing.expectEqual(linker.module_flag_async, entry_flags);
        const requests_address = std.mem.readInt(u64, entry_record[40..48], .little);
        const request_count = std.mem.readInt(u64, entry_record[48..56], .little);
        try testing.expectEqual(static_count, request_count);
        try testing.expectEqual(base + layout.rodata_offset, requests_address);
        for (0..request_count) |index| {
            const word = std.mem.readInt(u64, linker_rodata[index * 8 ..][0..8], .little);
            try testing.expectEqual(@as(u64, 1), word);
        }

        const dependency_record = entry_record[linker.module_info_size..];
        try testing.expectEqual(
            @as(u64, 0),
            std.mem.readInt(u64, dependency_record[16..24], .little),
        );
        try testing.expectEqual(
            @as(u64, 0),
            std.mem.readInt(u64, dependency_record[48..56], .little),
        );
        const dependency_requests = std.mem.readInt(u64, dependency_record[40..48], .little);
        try testing.expectEqual(requests_address + 8 * request_count, dependency_requests);
        const path_address = std.mem.readInt(u64, dependency_record[24..32], .little);
        const path_offset = path_address - base - layout.rodata_offset;
        try testing.expectEqualStrings("b.js", linker_rodata[path_offset..][0..4]);

        const exports = info[linker.program_info_size + 2 * linker.module_info_size ..];
        var namespace_count: u32 = 0;
        for (program.link.exports, 0..) |entry, index| {
            const export_record = exports[index * linker.export_info_size ..];
            const kind = std.mem.readInt(u64, export_record[16..24], .little);
            if (std.mem.eql(u8, entry.name, "ns")) {
                try testing.expectEqual(module_linker.ExportKind.namespace, entry.kind);
                try testing.expectEqual(linker.export_kind_namespace, kind);
                namespace_count += 1;
            } else {
                try testing.expectEqual(linker.export_kind_global, kind);
            }
            const module = std.mem.readInt(u64, export_record[24..32], .little);
            try testing.expectEqual(@as(u64, entry.module), module);
        }
        try testing.expectEqual(@as(u32, 1), namespace_count);

        var expected_cursor: u64 = 0;
        if (target == .aarch64_macos) {
            expected_cursor = 2 + 2 * 5 + program.link.exports.len;
        }
        try testing.expectEqual(expected_cursor, writer.relocation_cursor);
    }
}

//
// Returns the address a relocation of `writer`'s module `module_index` points at, as
// __write_program_module works it out.
//
fn relocation_target(
    writer: *const LinkWriter,
    module_index: u32,
    relocation: linker.CodeRelocation,
) u64 {
    const layout = writer.layout;
    return switch (relocation.target_kind) {
        .function => linker.function_address(writer, module_index, relocation.target),
        .data => linker.data_address(writer, module_index, relocation.target),
        .global => linker.global_address(writer, module_index, relocation.target),
        .runtime => layout.base + layout.runtime_offset + relocation.target,
    };
}

//
// Returns the 21-bit page count of an adrp instruction, sign-extended.
//
fn adrp_pages(word: u32) i64 {
    const low = (word >> 29) & 0x3;
    const high = (word >> 5) & 0x7FFFF;
    const immediate: u21 = @intCast((high << 2) | low);
    return @as(i21, @bitCast(immediate));
}

//
// Checks that __write_program_module patches each aarch64 code relocation of both modules, on
// Linux and macOS: a `bl` reaches its target in words, an `adrp` names the target's page counted
// from the instruction's page, and an `add` holds the low 12 bits of the target; the bits of each
// instruction outside its immediate are left as the backend wrote them. Each of the three kinds
// must appear at least once.
//
test "__write_program_module patches aarch64 branches, pages and page offsets" {
    const gpa = testing.allocator;
    for ([_]Target{ .aarch64_linux, .aarch64_macos }) |target| {
        var program: TwoModuleProgram = undefined;
        try init_two_module_program(&program, target);
        defer deinit_two_module_program(&program);

        var executable: executable_module.Executable = .{};
        var writer = two_module_writer(&program, target, &executable);
        const linker_data = try gpa.alloc(u8, program.layout.linker_data_size);
        defer gpa.free(linker_data);
        @memset(linker_data, 0);
        writer.linker_data = linker_data;

        var kind_counts = [_]u32{0} ** 4;
        for (&program.module_code, 0..) |*module_code, index| {
            const module_index: u32 = @intCast(index);
            const original = try gpa.dupe(u8, module_code.code);
            defer gpa.free(original);

            linker.__write_program_module(&writer, module_index, module_code);
            const layout = &program.layout;
            const code_address = layout.base + layout.code_offsets[module_index];
            for (module_code.code_relocations) |relocation| {
                const target_address = relocation_target(&writer, module_index, relocation);
                const place = code_address + relocation.offset;
                const before = std.mem.readInt(u32, original[relocation.offset..][0..4], .little);
                const field = module_code.code[relocation.offset..][0..4];
                const word = std.mem.readInt(u32, field, .little);
                const kind: machine_code.RelocationKind = @enumFromInt(relocation.kind);
                kind_counts[@intFromEnum(kind)] += 1;
                switch (kind) {
                    .x86_64_pc_relative_32 => {
                        return error.TestUnexpectedResult;
                    },
                    .aarch64_branch_26 => {
                        try testing.expectEqual(before & 0xFC00_0000, word & 0xFC00_0000);
                        const words: i64 = @as(i26, @bitCast(@as(u26, @truncate(word))));
                        const reached: u64 = @bitCast(@as(i64, @bitCast(place)) + words * 4);
                        try testing.expectEqual(target_address, reached);
                    },
                    .aarch64_page_21 => {
                        const mask: u32 = (0x3 << 29) | (0x7FFFF << 5);
                        try testing.expectEqual(before & ~mask, word & ~mask);
                        const page: i64 = @as(i64, @bitCast(place >> 12)) + adrp_pages(word);
                        try testing.expectEqual(target_address >> 12, @as(u64, @bitCast(page)));
                    },
                    .aarch64_page_offset_12 => {
                        const mask: u32 = 0xFFF << 10;
                        try testing.expectEqual(before & ~mask, word & ~mask);
                        try testing.expectEqual(target_address & 0xFFF, (word >> 10) & 0xFFF);
                    },
                }
            }
        }
        const required = [_]machine_code.RelocationKind{
            .aarch64_branch_26,
            .aarch64_page_21,
            .aarch64_page_offset_12,
        };
        for (required) |kind| {
            try testing.expect(kind_counts[@intFromEnum(kind)] > 0);
        }
    }
}

//
// Checks module_flags marks a module with top-level await and a module that defines globals,
// each with its own bit, and gives 0 for any other module.
//
test "module_flags marks async modules and modules that define globals" {
    try testing.expectEqual(@as(u64, 0), linker.module_flags(false, false, "/work/main.js"));
    try testing.expectEqual(linker.module_flag_async, linker.module_flags(true, false, "/work/main.js"));
    try testing.expectEqual(linker.module_flag_globals, linker.module_flags(false, false, "node:internal/globals/abort"));
    try testing.expectEqual(
        linker.module_flag_async | linker.module_flag_globals,
        linker.module_flags(true, false, "node:internal/globals/abort"),
    );
    try testing.expectEqual(@as(u64, 0), linker.module_flags(false, false, "node:events"));
}

//
// Checks module_flags marks a module compiled from a CommonJS file with its own bit, beside the
// bit of top-level await.
//
test "module_flags marks CommonJS modules" {
    try testing.expectEqual(linker.module_flag_commonjs, linker.module_flags(false, true, "/work/main.cjs"));
    try testing.expectEqual(
        linker.module_flag_async | linker.module_flag_commonjs,
        linker.module_flags(true, true, "/work/main.cjs"),
    );
}

//
// The modules that cannot run that the failure tests link after the one module.
//
const test_failures = [_]linker.LinkFailure{
    .{
        .path = "lib/broken.js",
        .kind = .syntax,
        .message = "lib/broken.js:2:3: This character starts no token of the language.",
    },
    .{
        .path = "lib/unlinked.js",
        .kind = .link,
        .message = "lib/unlinked.js:1:10: The requested module does not provide an export with " ++
            "this name.",
    },
    .{
        .path = "lib/refused.ts",
        .kind = .attributes,
        .message = "\x0b\x00\x00\x00/value.json",
        .loaded_modules = &.{0},
        .import_type = "css",
    },
};

//
// Checks that link_program gives each module that cannot run a ModuleInfo record after the
// modules, with no code, its failure flag, its path, its message, the modules loaded before it
// failed and its `type` import attribute, counts them in the program's module count, and lists
// each address field of theirs in the relocation table on macOS.
//
test "link_program writes a record for each module that cannot run" {
    const gpa = testing.allocator;
    for (all_targets) |target| {
        var program: LinkedProgram = undefined;
        try init_linked_program(&program, target, true);
        defer deinit_linked_program(&program);
        var options = link_options(&program, target);
        options.failures = &test_failures;
        linker.free_layout(gpa, &program.layout);
        try linker.plan_layout(gpa, &program.modules, &program.link, options, &program.layout);

        var executable: executable_module.Executable = .{};
        defer executable_module.free_executable(gpa, &executable);
        var diagnostic: ModuleDiagnostic = undefined;
        try linker.link_program(gpa, &program.modules, options, &executable, &diagnostic);
        const layout = &program.layout;
        try testing.expectEqual(@as(u64, test_failures.len), layout.failure_count);
        try testing.expectEqual(expected_executable_size(layout), executable.size);
        const bytes = try executable_module.executable_bytes(gpa, &executable);
        defer gpa.free(bytes);

        const info = bytes[layout.data_offset + layout.program_info_offset ..];
        try testing.expectEqual(@as(u64, 1 + test_failures.len), std.mem.readInt(u64, info[0..8], .little));
        for (test_failures, 1..) |failure, index| {
            const record = info[linker.program_info_size + index * linker.module_info_size ..];
            var words: [14]u64 = undefined;
            for (&words, 0..) |*word, field| {
                word.* = std.mem.readInt(u64, record[field * 8 ..][0..8], .little);
            }
            try testing.expectEqual(@as(u64, 0), words[0]);
            try testing.expectEqual(@as(u64, 0), words[1]);
            try testing.expectEqual(linker.failure_flag(failure.kind), words[2]);
            const path_offset = words[3] - layout.base;
            try testing.expectEqual(@as(u64, failure.path.len), words[4]);
            try testing.expectEqualStrings(failure.path, bytes[path_offset..][0..failure.path.len]);
            const loaded_offset = words[5] - layout.base;
            try testing.expectEqual(@as(u64, 0), loaded_offset % 8);
            try testing.expectEqual(@as(u64, failure.loaded_modules.len), words[6]);
            for (failure.loaded_modules, 0..) |loaded, position| {
                const entry = bytes[loaded_offset + position * 8 ..][0..8];
                try testing.expectEqual(@as(u64, loaded), std.mem.readInt(u64, entry, .little));
            }
            try testing.expectEqual(@as(u64, 0), words[9]);
            const import_type = failure.import_type orelse "";
            try testing.expectEqual(@as(u64, import_type.len), words[13]);
            if (failure.import_type == null) {
                try testing.expectEqual(@as(u64, 0), words[12]);
            } else {
                const type_offset = words[12] - layout.base;
                try testing.expectEqualStrings(import_type, bytes[type_offset..][0..import_type.len]);
            }
            const message_offset = words[10] - layout.base;
            try testing.expectEqual(@as(u64, failure.message.len), words[11]);
            try testing.expectEqualStrings(
                failure.message,
                bytes[message_offset..][0..failure.message.len],
            );
        }
        const exports_address = layout.base + layout.data_offset + layout.program_info_offset +
            linker.program_info_size + (1 + test_failures.len) * linker.module_info_size;
        const entry_record = info[linker.program_info_size..];
        try testing.expectEqual(
            exports_address,
            std.mem.readInt(u64, entry_record[64..72], .little),
        );
        if (target_module.target_operating_system(target) == .macos) {
            const export_count = program.link.exports.len;
            const runtime_count = program.runtime.image.relocations.len;
            var data_count: u64 = 0;
            for (program.modules) |module| {
                data_count += module.module_code.data_relocations.len;
            }
            try testing.expectEqual(
                2 + 5 + 4 * test_failures.len + 1 + export_count + runtime_count + data_count,
                layout.relocation_count,
            );
        }
    }
}

//
// Checks that failures_rodata_size counts each failure's path and message, and failure_flag gives
// each kind its own flag.
//
test "failures_rodata_size and failure_flag describe the modules that cannot run" {
    try testing.expectEqual(@as(u64, 0), linker.failures_rodata_size(&.{}));
    var expected: u64 = 0;
    for (test_failures) |failure| {
        expected += failure.path.len + failure.message.len;
    }
    // The attributes failure holds one loaded module's index and the type css.
    expected += 8 + 3;
    try testing.expectEqual(expected, linker.failures_rodata_size(&test_failures));
    try testing.expectEqual(linker.module_flag_failed_resolution, linker.failure_flag(.resolution));
    try testing.expectEqual(linker.module_flag_failed_syntax, linker.failure_flag(.syntax));
    try testing.expectEqual(linker.module_flag_failed_link, linker.failure_flag(.link));
    try testing.expectEqual(linker.module_flag_failed_attributes, linker.failure_flag(.attributes));
}

test "position_at finds the source position of the code at an offset" {
    const positions = [_]machine_code.CodePosition{
        .{ .offset = 4, .line = 1, .column = 1 },
        .{ .offset = 20, .line = 2, .column = 5 },
        .{ .offset = 20, .line = 2, .column = 9 },
        .{ .offset = 60, .line = 7, .column = 3 },
    };
    try testing.expect(linker.position_at(&positions, 0) == null);
    try testing.expectEqual(@as(u32, 1), linker.position_at(&positions, 4).?.line);
    try testing.expectEqual(@as(u32, 1), linker.position_at(&positions, 19).?.line);
    try testing.expectEqual(@as(u32, 9), linker.position_at(&positions, 20).?.column);
    try testing.expectEqual(@as(u32, 2), linker.position_at(&positions, 59).?.line);
    try testing.expectEqual(@as(u32, 7), linker.position_at(&positions, 1000).?.line);
    try testing.expect(linker.position_at(&.{}, 5) == null);
}

//
// A module whose lowered record is `lowered` and whose code is empty, for the tests of what the
// linker gathers from lowered modules.
//
fn module_code_of(lowered: lower_module.LoweredModule) linker.ModuleCode {
    return .{
        .lowered = lowered,
        .code = &.{},
        .function_offsets = &.{},
        .frame_sizes = &.{},
        .positions = &.{},
        .function_infos = &.{},
        .code_relocations = &.{},
        .rodata = &.{},
        .data = &.{},
        .blob_places = &.{},
        .data_relocations = &.{},
    };
}

test "gather_key_narrowings passes on fixed starts and holders, and keeps every member when the program can undo a narrowing" {
    const gpa = testing.allocator;
    var first = lowered_with_requests(&.{});
    first.key_prefixes = &.{ "getUTC", "setUTC" };
    first.prototype_members = .{ .object = true };
    var second = lowered_with_requests(&.{});
    second.keys_from_array_iteration = true;
    second.prototype_members = .{ .object = true, .array = true };
    const codes = [_]linker.ModuleCode{ module_code_of(first), module_code_of(second) };
    var modules = [_]LinkModule{
        .{ .path = "a.js", .module_code = &codes[0], .request_modules = &.{} },
        .{ .path = "b.js", .module_code = &codes[1], .request_modules = &.{} },
    };
    var names: runtime_shake.ProgramNames = .{};
    var prefixes: std.ArrayList([]const u8) = .empty;
    defer prefixes.deinit(gpa);
    var holders: std.ArrayList([]const u8) = .empty;
    defer holders.deinit(gpa);
    try linker.gather_key_narrowings(gpa, &modules, &names, &prefixes, &holders);
    try testing.expect(!names.all);
    try testing.expectEqual(@as(usize, 2), names.prefixes.len);
    try testing.expectEqualStrings("getUTC", names.prefixes[0]);
    try testing.expectEqualStrings("setUTC", names.prefixes[1]);
    try testing.expectEqual(@as(usize, 3), names.holders.len);
    try testing.expectEqualStrings("object_prototype", names.holders[0]);
    try testing.expectEqualStrings("object_prototype", names.holders[1]);
    try testing.expectEqualStrings("array_prototype", names.holders[2]);
    try testing.expect(!linker.wants_call_sites(&modules));

    // A module that names `next` can replace the array iterator's next, so a key taken from an
    // iteration of an array literal could be anything.
    var third = lowered_with_requests(&.{});
    third.string_names = &.{"next"};
    const more_codes = [_]linker.ModuleCode{ module_code_of(second), module_code_of(third) };
    const more = [_]LinkModule{
        .{ .path = "b.js", .module_code = &more_codes[0], .request_modules = &.{} },
        .{ .path = "c.js", .module_code = &more_codes[1], .request_modules = &.{} },
    };
    var all_names: runtime_shake.ProgramNames = .{};
    prefixes.clearRetainingCapacity();
    holders.clearRetainingCapacity();
    try linker.gather_key_narrowings(gpa, &more, &all_names, &prefixes, &holders);
    try testing.expect(all_names.all);
    try testing.expect(linker.wants_call_sites(&more));
    // Without the iteration, naming next keeps nothing more.
    const alone = [_]LinkModule{.{ .path = "c.js", .module_code = &more_codes[1], .request_modules = &.{} }};
    var some_names: runtime_shake.ProgramNames = .{};
    try linker.gather_key_narrowings(gpa, &alone, &some_names, &prefixes, &holders);
    try testing.expect(!some_names.all);
    try testing.expect(!linker.wants_call_sites(&alone));

    // A key that starts with "get" can name getOwnPropertyNames, which lists keys it is given; one
    // that starts with "__" can name __proto__, which can change Array.prototype's prototype, and
    // a key on an array of the program's own then reaches anything.
    const Case = struct { prefix: []const u8, array: bool, all: bool };
    for ([_]Case{
        .{ .prefix = "get", .array = false, .all = true },
        .{ .prefix = "def", .array = false, .all = true },
        .{ .prefix = "__", .array = false, .all = true },
        .{ .prefix = "setP", .array = false, .all = false },
        .{ .prefix = "setP", .array = true, .all = true },
        .{ .prefix = "ne", .array = false, .all = false },
    }) |case| {
        var lowered = lowered_with_requests(&.{});
        const one = [_][]const u8{case.prefix};
        lowered.key_prefixes = &one;
        lowered.prototype_members = .{ .object = true, .array = case.array };
        const case_codes = [_]linker.ModuleCode{module_code_of(lowered)};
        const case_modules = [_]LinkModule{.{ .path = "d.js", .module_code = &case_codes[0], .request_modules = &.{} }};
        var case_names: runtime_shake.ProgramNames = .{};
        prefixes.clearRetainingCapacity();
        holders.clearRetainingCapacity();
        try linker.gather_key_narrowings(gpa, &case_modules, &case_names, &prefixes, &holders);
        try testing.expectEqual(case.all, case_names.all);
    }
}

test "wants_call_sites counts a key whose fixed start begins prepareStackTrace" {
    var lowered = lowered_with_requests(&.{});
    lowered.key_prefixes = &.{"prepare"};
    const codes = [_]linker.ModuleCode{module_code_of(lowered)};
    const modules = [_]LinkModule{.{ .path = "a.js", .module_code = &codes[0], .request_modules = &.{} }};
    try testing.expect(linker.wants_call_sites(&modules));
    var other = lowered_with_requests(&.{});
    other.key_prefixes = &.{"prepared"};
    const other_codes = [_]linker.ModuleCode{module_code_of(other)};
    const other_modules = [_]LinkModule{.{ .path = "a.js", .module_code = &other_codes[0], .request_modules = &.{} }};
    try testing.expect(!linker.wants_call_sites(&other_modules));
}

//
// Checks that append_module_function_names adds the globals a module names, the names it
// imports and the names it exports from another module, and the listed functions' name once
// when its strings name Object.values or Object.entries, but nothing for a namespace import.
//
test "append_module_function_names names what reaches a Node.js module's functions" {
    const gpa = testing.allocator;
    var imported = "existsSync".*;
    var exported_from = "readFileSync".*;
    var exported_as = "read".*;
    const bindings = [_]lower_module.ImportBinding{
        .{ .request = 0, .import_name = &imported, .location = .{ .line = 1, .column = 1 } },
        .{ .request = 0, .import_name = null, .location = .{ .line = 2, .column = 1 } },
    };
    const indirect = [_]lower_module.IndirectExport{
        .{ .export_name = &exported_as, .request = 0, .import_name = &exported_from, .location = .{ .line = 3, .column = 1 } },
    };
    var module: LoweredModule = .{
        .functions = &.{},
        .data_blobs = &.{},
        .global_count = 0,
        .import_bindings = @constCast(&bindings),
        .data_patches = &.{},
        .instantiate_info = 0,
        .body_info = 0,
        .has_top_level_await = false,
        .namespace_global = 0,
        .requested_modules = &.{},
        .local_exports = &.{},
        .indirect_exports = @constCast(&indirect),
        .star_exports = &.{},
        .global_names = &.{"CompressionStream"},
        .string_names = &.{ "log", "values", "entries" },
    };
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    try linker.append_module_function_names(gpa, &module, &names);
    try testing.expectEqual(@as(usize, 4), names.items.len);
    try testing.expectEqualStrings("CompressionStream", names.items[0]);
    try testing.expectEqualStrings("existsSync", names.items[1]);
    try testing.expectEqualStrings("readFileSync", names.items[2]);
    try testing.expectEqualStrings(linker.listed_functions_name, names.items[3]);

    names.clearRetainingCapacity();
    module.string_names = &.{"log"};
    module.global_names = &.{};
    try linker.append_module_function_names(gpa, &module, &names);
    try testing.expectEqual(@as(usize, 2), names.items.len);
    try testing.expect(linker.is_listing_values_name("values"));
    try testing.expect(linker.is_listing_values_name("entries"));
    try testing.expect(!linker.is_listing_values_name("keys"));
}
