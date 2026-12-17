//
// Tests node-modules.zig: evaluating native built-in modules against module records made by
// hand, as the linker lays them out, and checking the export cells and globals they fill.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const module_records = @import("../module-records.zig");
const node_modules = @import("node-modules.zig");
const object = @import("../object.zig");
const program_info = @import("../program-info.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const ExportInfo = program_info.ExportInfo;
const ModuleInfo = program_info.ModuleInfo;
const ProgramInfo = program_info.ProgramInfo;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// A ProgramInfo followed by its module records, as the linker lays them out, for a program of
// `count` modules.
//
fn Program(comptime count: usize) type {
    return extern struct {
        program: ProgramInfo,
        modules: [count]ModuleInfo,
    };
}

//
// Returns an export record for `name` bound to program cell `slot`.
//
fn export_record(name: []const u8, slot: u64) ExportInfo {
    return .{
        .name_address = @intFromPtr(name.ptr),
        .name_length = name.len,
        .kind = program_info.export_kind_global,
        .module_index = 0,
        .slot = slot,
    };
}

//
// Returns a module record for the module at `path`, with the export records and requested
// module indexes given, which must outlive the test.
//
fn module_info(path: []const u8, exports: []const ExportInfo, requested: []const u64) ModuleInfo {
    return .{
        .instantiate_info = 0,
        .body_info = 0,
        .flags = 0,
        .path_address = @intFromPtr(path.ptr),
        .path_length = path.len,
        .requested_modules_address = @intFromPtr(requested.ptr),
        .requested_module_count = requested.len,
        .environment_cell_address = 0,
        .exports_address = @intFromPtr(exports.ptr),
        .export_count = exports.len,
    };
}

//
// Points the runtime at `program` and its global cells and makes its module records. The
// caller deinits the module records before the runtime.
//
fn install_program(rt: *Runtime, program: *ProgramInfo, globals: []u64) void {
    program.globals_address = @intFromPtr(globals.ptr);
    program.globals_count = globals.len;
    rt.program = program;
    module_records.init_module_records(rt);
}

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

test "evaluate_native_module fills the colors default export" {
    //
    // node:internal/util/colors exports one object: every color name empty, hasColors false,
    // shouldColorize returning false and refresh returning undefined, each property writable,
    // enumerable and configurable as an object literal makes them.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const exports = [_]ExportInfo{export_record("default", 0)};
    var program: Program(1) = .{
        .program = .{
            .module_count = 1,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{module_info("node:internal/util/colors", &exports, &.{})},
    };
    var globals = [_]u64{value_module.empty_value};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    const result = try node_modules.evaluate_native_module(rt, 0);
    try testing.expectEqual(value_module.undefined_value, result);
    const colors = globals[0];
    try testing.expect(value_module.is_object(colors));
    const names = [_][]const u8{
        "blue", "green", "white", "yellow", "red", "gray", "clear", "reset",
    };
    for (names) |name| {
        const value = try property(rt, colors, name);
        try testing.expect(string.equals_latin1(rt, value, ""));
    }
    try testing.expectEqual(value_module.false_value, try property(rt, colors, "hasColors"));
    const should_colorize = try property(rt, colors, "shouldColorize");
    const answer = try function.call(rt, should_colorize, colors, &.{value_module.undefined_value});
    try testing.expectEqual(value_module.false_value, answer);
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(
        try property(rt, should_colorize, "length"),
    ));
    const refresh = try property(rt, colors, "refresh");
    const refreshed = try function.call(rt, refresh, colors, &.{});
    try testing.expectEqual(value_module.undefined_value, refreshed);
    var descriptor: object.PropertyDescriptor = .{};
    const blue_key = define.key_of(rt, "blue");
    const found = object.ordinary_get_own_property(rt, colors, blue_key, &descriptor);
    try testing.expect(found);
    try testing.expect(descriptor.fields & object.descriptor_field.writable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);
}

test "evaluate_native_module fills path/posix exports from node:path" {
    //
    // node:path/posix takes the posix object from its node:path dependency as its default
    // export and each named export from the object's property of that name, so the values are
    // the half's own.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const half = object.create_plain_object(rt);
    const resolve = object.create_plain_object(rt);
    define.define_value(rt, half, "resolve", resolve, 7);
    define.define_value(rt, half, "sep", test_runtime.text(rt, "/"), 7);
    define.define_value(rt, half, "posix", half, 7);
    const path_exports = [_]ExportInfo{export_record("posix", 0)};
    const posix_exports = [_]ExportInfo{
        export_record("default", 1),
        export_record("resolve", 2),
        export_record("sep", 3),
        export_record("posix", 4),
    };
    const requested = [_]u64{0};
    var program: Program(2) = .{
        .program = .{
            .module_count = 2,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:path", &path_exports, &.{}),
            module_info("node:path/posix", &posix_exports, &requested),
        },
    };
    var globals = [_]u64{half} ++ [_]u64{value_module.empty_value} ** 4;
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    _ = try node_modules.evaluate_native_module(rt, 1);
    try testing.expectEqual(half, globals[1]);
    try testing.expectEqual(resolve, globals[2]);
    try testing.expect(string.equals_latin1(rt, globals[3], "/"));
    try testing.expectEqual(half, globals[4]);
}

test "evaluate_native_module defines the Buffer global" {
    //
    // node:internal/globals/buffer defines Buffer on the global object from node:buffer's
    // export, writable, not enumerable and configurable, and exports nothing itself.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const buffer = object.create_plain_object(rt);
    const buffer_exports = [_]ExportInfo{export_record("Buffer", 0)};
    const requested = [_]u64{0};
    var program: Program(2) = .{
        .program = .{
            .module_count = 2,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:buffer", &buffer_exports, &.{}),
            module_info("node:internal/globals/buffer", &.{}, &requested),
        },
    };
    var globals = [_]u64{buffer};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    _ = try node_modules.evaluate_native_module(rt, 1);
    const global = runtime_state.intrinsic(rt, .global_object);
    try testing.expectEqual(buffer, try property(rt, global, "Buffer"));
    var descriptor: object.PropertyDescriptor = .{};
    const buffer_key = define.key_of(rt, "Buffer");
    const found = object.ordinary_get_own_property(rt, global, buffer_key, &descriptor);
    try testing.expect(found);
    try testing.expect(descriptor.fields & object.descriptor_field.writable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);
}

test "evaluate_native_module fills timers exports from the globals" {
    //
    // node:timers gives the global timer functions as named exports and in its default object,
    // with promises from node:timers/promises, in node's order in the default object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const promises = object.create_plain_object(rt);
    const promises_exports = [_]ExportInfo{export_record("default", 0)};
    const timers_exports = [_]ExportInfo{
        export_record("default", 1),
        export_record("setTimeout", 2),
        export_record("clearTimeout", 3),
        export_record("setInterval", 4),
        export_record("clearInterval", 5),
        export_record("setImmediate", 6),
        export_record("clearImmediate", 7),
        export_record("promises", 8),
    };
    const requested = [_]u64{0};
    var program: Program(2) = .{
        .program = .{
            .module_count = 2,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:timers/promises", &promises_exports, &.{}),
            module_info("node:timers", &timers_exports, &requested),
        },
    };
    var globals = [_]u64{promises} ++ [_]u64{value_module.empty_value} ** 8;
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    _ = try node_modules.evaluate_native_module(rt, 1);
    const global = runtime_state.intrinsic(rt, .global_object);
    try testing.expectEqual(try property(rt, global, "setTimeout"), globals[2]);
    try testing.expectEqual(try property(rt, global, "clearImmediate"), globals[7]);
    try testing.expectEqual(promises, globals[8]);
    const timers = globals[1];
    try testing.expectEqual(globals[2], try property(rt, timers, "setTimeout"));
    try testing.expectEqual(promises, try property(rt, timers, "promises"));
}

test "evaluate_native_module fills module and util/types exports" {
    //
    // node:module takes its values from the CommonJS loader and puts Module, createRequire and
    // isBuiltin on the Module class; node:util/types takes each check from the checks object
    // and makes a default object holding the same checks.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const module_class = object.create_plain_object(rt);
    const builtin_modules = object.create_plain_object(rt);
    const create_require = object.create_plain_object(rt);
    const is_builtin = object.create_plain_object(rt);
    const types = object.create_plain_object(rt);
    const is_map = object.create_plain_object(rt);
    define.define_value(rt, types, "isMap", is_map, 7);
    const commonjs_exports = [_]ExportInfo{
        export_record("Module", 0),
        export_record("builtinModules", 1),
        export_record("createRequire", 2),
        export_record("isBuiltin", 3),
    };
    const module_exports = [_]ExportInfo{
        export_record("default", 4),
        export_record("Module", 5),
        export_record("builtinModules", 6),
        export_record("createRequire", 7),
        export_record("isBuiltin", 8),
    };
    const types_exports = [_]ExportInfo{export_record("default", 9)};
    const util_types_exports = [_]ExportInfo{
        export_record("default", 10),
        export_record("isMap", 11),
    };
    const requested_commonjs = [_]u64{0};
    const requested_types = [_]u64{2};
    var program: Program(4) = .{
        .program = .{
            .module_count = 4,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:internal/commonjs", &commonjs_exports, &.{}),
            module_info("node:module", &module_exports, &requested_commonjs),
            module_info("node:internal/util/types", &types_exports, &.{}),
            module_info("node:util/types", &util_types_exports, &requested_types),
        },
    };
    var globals = [_]u64{
        module_class, builtin_modules, create_require, is_builtin,
        value_module.empty_value, value_module.empty_value, value_module.empty_value,
        value_module.empty_value, value_module.empty_value, types,
        value_module.empty_value, value_module.empty_value,
    };
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    _ = try node_modules.evaluate_native_module(rt, 1);
    try testing.expectEqual(module_class, globals[4]);
    try testing.expectEqual(module_class, globals[5]);
    try testing.expectEqual(builtin_modules, globals[6]);
    try testing.expectEqual(create_require, globals[7]);
    try testing.expectEqual(is_builtin, globals[8]);
    try testing.expectEqual(module_class, try property(rt, module_class, "Module"));
    try testing.expectEqual(create_require, try property(rt, module_class, "createRequire"));
    try testing.expectEqual(is_builtin, try property(rt, module_class, "isBuiltin"));

    _ = try node_modules.evaluate_native_module(rt, 3);
    try testing.expectEqual(is_map, globals[11]);
    try testing.expectEqual(is_map, try property(rt, globals[10], "isMap"));
    try testing.expect(globals[10] != types);
}
