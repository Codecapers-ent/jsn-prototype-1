//
// Tests program-info.zig.
//

const std = @import("std");
const program_info = @import("program-info.zig");

const testing = std.testing;

const ExportInfo = program_info.ExportInfo;
const ModuleInfo = program_info.ModuleInfo;
const ProgramInfo = program_info.ProgramInfo;

//
// A ProgramInfo followed by its module records, as the linker lays them out.
//
const TwoModules = extern struct {
    program: ProgramInfo,
    modules: [2]ModuleInfo,
};

fn empty_module() ModuleInfo {
    return .{
        .instantiate_info = 0,
        .body_info = 0,
        .flags = 0,
        .path_address = 0,
        .path_length = 0,
        .requested_modules_address = 0,
        .requested_module_count = 0,
        .environment_cell_address = 0,
        .exports_address = 0,
        .export_count = 0,
    };
}

test "apply_relocations does nothing when the image sits at its link-time base" {
    var slot: u64 = 0x1000;
    const table = [_]u64{@intFromPtr(&slot)};
    const program: ProgramInfo = .{
        .module_count = 1,
        .globals_address = 0,
        .globals_count = 0,
        .relocations_address = @intFromPtr(&table),
        .relocation_count = 1,
        .linked_image_base = 0x400000,
    };
    program_info.apply_relocations(&program, 0x400000);
    try testing.expectEqual(@as(u64, 0x1000), slot);
}

test "apply_relocations adds the slide to every listed slot" {
    var slots = [_]u64{ 0x10, 0x20, 0x30 };
    const slide: u64 = 0x8000;
    // The table and its entries hold link-time addresses: actual addresses minus the slide.
    const table = [_]u64{ @intFromPtr(&slots[0]) -% slide, @intFromPtr(&slots[2]) -% slide };
    const program: ProgramInfo = .{
        .module_count = 1,
        .globals_address = 0,
        .globals_count = 0,
        .relocations_address = @intFromPtr(&table) -% slide,
        .relocation_count = 2,
        .linked_image_base = 0x400000,
    };
    program_info.apply_relocations(&program, 0x400000 + slide);
    try testing.expectEqual(@as(u64, 0x10 + slide), slots[0]);
    try testing.expectEqual(@as(u64, 0x20), slots[1]);
    try testing.expectEqual(@as(u64, 0x30 + slide), slots[2]);
}

test "apply_relocations wraps a slide below the link-time base" {
    var slot: u64 = 0x9000;
    const slide: u64 = 0 -% @as(u64, 0x1000);
    const table = [_]u64{@intFromPtr(&slot) -% slide};
    const program: ProgramInfo = .{
        .module_count = 1,
        .globals_address = 0,
        .globals_count = 0,
        .relocations_address = @intFromPtr(&table) -% slide,
        .relocation_count = 1,
        .linked_image_base = 0x401000,
    };
    program_info.apply_relocations(&program, 0x400000);
    try testing.expectEqual(@as(u64, 0x8000), slot);
}

test "modules_of returns the records that follow the program header" {
    var layout: TwoModules = .{
        .program = .{
            .module_count = 2,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{ empty_module(), empty_module() },
    };
    layout.modules[0].flags = program_info.module_flag_async;
    layout.modules[1].body_info = 0x40;
    const modules = program_info.modules_of(&layout.program);
    try testing.expectEqual(@as(usize, 2), modules.len);
    try testing.expectEqual(program_info.module_flag_async, modules[0].flags);
    try testing.expectEqual(@as(u64, 0x40), modules[1].body_info);
    try testing.expectEqual(@intFromPtr(&layout.modules[0]), @intFromPtr(&modules[0]));
}

test "globals_of returns no cells for zero and the cells otherwise" {
    var cells = [_]u64{ 1, 2, 3 };
    var program: ProgramInfo = .{
        .module_count = 1,
        .globals_address = 0,
        .globals_count = 0,
        .relocations_address = 0,
        .relocation_count = 0,
        .linked_image_base = 0,
    };
    try testing.expectEqual(@as(usize, 0), program_info.globals_of(&program).len);
    program.globals_address = @intFromPtr(&cells);
    program.globals_count = 3;
    const globals = program_info.globals_of(&program);
    try testing.expectEqualSlices(u64, &cells, globals);
    globals[1] = 7;
    try testing.expectEqual(@as(u64, 7), cells[1]);
}

test "path_of and requested_modules_of read the module's slices" {
    const path = "/src/main.js";
    const requested = [_]u64{ 2, 0, 1 };
    var module = empty_module();
    try testing.expectEqualStrings("", program_info.path_of(&module));
    try testing.expectEqual(@as(usize, 0), program_info.requested_modules_of(&module).len);
    module.path_address = @intFromPtr(path.ptr);
    module.path_length = path.len;
    module.requested_modules_address = @intFromPtr(&requested);
    module.requested_module_count = requested.len;
    try testing.expectEqualStrings(path, program_info.path_of(&module));
    try testing.expectEqualSlices(u64, &requested, program_info.requested_modules_of(&module));
}

//
// Checks import_type_of tells a module without a `type` import attribute from one whose type is
// empty, and FailedAttributes reads each string of a failure message.
//
test "import_type_of and FailedAttributes read import attributes" {
    var module = empty_module();
    try testing.expect(program_info.import_type_of(&module) == null);
    try testing.expectEqualStrings("", program_info.url_suffix_of(&module));
    const import_type = "?a#b\x00json";
    module.instance_address = @intFromPtr(import_type.ptr);
    module.instance_length = import_type.len;
    try testing.expectEqualStrings("json", program_info.import_type_of(&module).?);
    try testing.expectEqualStrings("?a#b", program_info.url_suffix_of(&module));
    module.instance_length = "?a#b".len;
    try testing.expect(program_info.import_type_of(&module) == null);
    try testing.expectEqualStrings("?a#b", program_info.url_suffix_of(&module));
    module.instance_length += 1;
    try testing.expectEqualStrings("", program_info.import_type_of(&module).?);

    var strings: program_info.FailedAttributes = .{ .rest = "\x02\x00\x00\x00/a\x00\x00\x00\x00\x01\x00\x00\x00b" };
    try testing.expectEqualStrings("/a", strings.next().?);
    try testing.expectEqualStrings("", strings.next().?);
    try testing.expectEqualStrings("b", strings.next().?);
    try testing.expect(strings.next() == null);
}

test "exports_of and export_name_of read export records" {
    const name = "default";
    const records = [_]ExportInfo{
        .{
            .name_address = @intFromPtr(name.ptr),
            .name_length = name.len,
            .kind = program_info.export_kind_binding,
            .module_index = 0,
            .slot = 3,
        },
        .{
            .name_address = 0,
            .name_length = 0,
            .kind = program_info.export_kind_global,
            .module_index = 1,
            .slot = 0,
        },
    };
    var module = empty_module();
    try testing.expectEqual(@as(usize, 0), program_info.exports_of(&module).len);
    module.exports_address = @intFromPtr(&records);
    module.export_count = records.len;
    const exports = program_info.exports_of(&module);
    try testing.expectEqual(@as(usize, 2), exports.len);
    try testing.expectEqual(@as(u64, 3), exports[0].slot);
    try testing.expectEqualStrings("default", program_info.export_name_of(&exports[0]));
    try testing.expectEqualStrings("", program_info.export_name_of(&exports[1]));
}

test "function_info_at turns an aligned address into a FunctionInfo pointer" {
    const storage: u64 align(8) = 0;
    const info = program_info.function_info_at(@intFromPtr(&storage));
    try testing.expectEqual(@intFromPtr(&storage), @intFromPtr(info));
}
