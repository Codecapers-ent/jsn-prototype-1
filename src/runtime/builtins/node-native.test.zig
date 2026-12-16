//
// Tests node-native.zig: the object of native functions the built-in Node.js modules reach as
// import.meta.jsn.
//

const std = @import("std");
const builtin = @import("builtin");
const define = @import("define.zig");
const function = @import("../function.zig");
const module_records = @import("../module-records.zig");
const program_info = @import("../program-info.zig");
const promise = @import("../promise.zig");
const node_native = @import("node-native.zig");
const object = @import("../object.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

//
// Checks the object has a null prototype, a cwd function that gives the test's own current
// directory, and the platform the tests run on.
//
test "create_native_object gives cwd and platform" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const native = node_native.create_native_object(rt);
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, native));

    const cwd = try object.get_property(rt, native, define.key_of(rt, "cwd"));
    const outcome = test_runtime.outcome_of(rt, function.call(rt, cwd, value_module.undefined_value, &.{}));
    var expected_buffer: [4096]u8 = undefined;
    const expected_length = try std.process.currentPath(std.testing.io, &expected_buffer);
    const expected = expected_buffer[0..expected_length];
    try test_runtime.expect_unicode_text(rt, outcome, expected);

    const platform = try object.get_property(rt, native, define.key_of(rt, "platform"));
    const expected_platform = switch (builtin.os.tag) {
        .macos => "darwin",
        .windows => "win32",
        else => "linux",
    };
    try test_runtime.expect_text(rt, .{ .value = platform }, expected_platform);
}

//
// Checks inspect gives the text node's util.inspect gives with its default options: a string
// quoted, a number as it is, and undefined when it has no argument.
//
test "inspect gives a value as util.inspect does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const native = node_native.create_native_object(rt);
    const inspect = try object.get_property(rt, native, define.key_of(rt, "inspect"));
    const quoted = function.call(rt, inspect, value_module.undefined_value, &.{test_runtime.text(rt, "x")});
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, quoted), "'x'");
    const number = function.call(rt, inspect, value_module.undefined_value, &.{test_runtime.number(42)});
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, number), "42");
    const nothing = function.call(rt, inspect, value_module.undefined_value, &.{});
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, nothing), "undefined");
}

//
// Checks each operating system's name is the one node's process.platform gives.
//
test "platform_name" {
    try testing.expectEqualStrings("linux", node_native.platform_name(.linux));
    try testing.expectEqualStrings("darwin", node_native.platform_name(.macos));
    try testing.expectEqualStrings("win32", node_native.platform_name(.windows));
}

//
// A ProgramInfo followed by its module records, as the linker lays them out.
//
const TwoModules = extern struct {
    program: program_info.ProgramInfo,
    modules: [2]program_info.ModuleInfo,
};

//
// Returns a module record with the path `path` and nothing else.
//
fn module_with_path(path: []const u8) program_info.ModuleInfo {
    return .{
        .instantiate_info = 0,
        .body_info = 0,
        .flags = 0,
        .path_address = @intFromPtr(path.ptr),
        .path_length = path.len,
        .requested_modules_address = 0,
        .requested_module_count = 0,
        .environment_cell_address = 0,
        .exports_address = 0,
        .export_count = 0,
    };
}

//
// Returns a program of two modules, the entry module at /app/main.js and node:path.
//
fn two_modules() TwoModules {
    return .{
        .program = .{
            .module_count = 2,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{ module_with_path("/app/main.js"), module_with_path("node:path") },
    };
}

//
// Calls the native function `name` of `native` with `arguments`.
//
fn call_native(rt: anytype, native: value_module.Value, name: []const u8, arguments: []const value_module.Value) test_runtime.Outcome {
    const method = object.get_property(rt, native, define.key_of(rt, name)) catch unreachable;
    return test_runtime.outcome_of(rt, function.call(rt, method, value_module.undefined_value, arguments));
}

//
// Checks moduleCount, moduleIndexOf, moduleIndexOfPath and modulePath find the program's modules
// by import.meta and by path, and that an index that names no module throws a TypeError.
//
test "the module functions find the program's modules" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var program = two_modules();
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);
    const native = node_native.create_native_object(rt);

    try test_runtime.expect_number(call_native(rt, native, "moduleCount", &.{}), 2);
    const meta = module_records.import_meta_of(rt, 0);
    try test_runtime.expect_number(call_native(rt, native, "moduleIndexOf", &.{meta}), 0);
    try test_runtime.expect_number(call_native(rt, native, "moduleIndexOf", &.{test_runtime.number(1)}), -1);
    const main_path = test_runtime.text(rt, "/app/main.js");
    try test_runtime.expect_number(call_native(rt, native, "moduleIndexOfPath", &.{main_path}), 0);
    const other_path = test_runtime.text(rt, "/app/other.js");
    try test_runtime.expect_number(call_native(rt, native, "moduleIndexOfPath", &.{other_path}), -1);
    try test_runtime.expect_number(call_native(rt, native, "moduleIndexOfPath", &.{test_runtime.number(0)}), -1);
    try test_runtime.expect_text(rt, call_native(rt, native, "modulePath", &.{test_runtime.number(1)}), "node:path");

    const bad_indexes = [_]value_module.Value{
        test_runtime.number(2), test_runtime.number(-1), test_runtime.number(0.5), main_path,
    };
    for (bad_indexes) |index| {
        try test_runtime.expect_thrown(rt, call_native(rt, native, "modulePath", &.{index}), "TypeError");
    }

    const meta_url = try object.get_property(rt, meta, define.key_of(rt, "filename"));
    try test_runtime.expect_text(rt, .{ .value = meta_url }, "/app/main.js");
    const meta_dirname = try object.get_property(rt, meta, define.key_of(rt, "dirname"));
    try test_runtime.expect_text(rt, .{ .value = meta_dirname }, "/app");
    const builtin_meta = module_records.import_meta_of(rt, 1);
    const builtin_filename = try object.get_property(rt, builtin_meta, define.key_of(rt, "filename"));
    try testing.expectEqual(value_module.undefined_value, builtin_filename);
}

//
// Checks evaluateModule gives the namespace of a module being evaluated or already evaluated,
// throws what a module's evaluation threw, and throws node's ERR_REQUIRE_ASYNC_MODULE message for
// a module that waits on a top-level await.
//
test "evaluateModule gives a module's namespace or what its evaluation threw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var program = two_modules();
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);
    const native = node_native.create_native_object(rt);
    const zero = test_runtime.number(0);

    const record = module_records.record_of(rt, 0);
    record.status = .evaluating;
    const namespace = module_records.namespace_of(rt, 0);
    try testing.expectEqual(namespace, call_native(rt, native, "evaluateModule", &.{zero}).value);

    record.status = .evaluated;
    record.cycle_root = 0;
    const fulfilled = promise.create_intrinsic_promise(rt);
    promise.fulfill_promise(rt, fulfilled, value_module.undefined_value);
    record.top_level_promise = fulfilled;
    try testing.expectEqual(namespace, call_native(rt, native, "evaluateModule", &.{zero}).value);

    record.status = .evaluating_async;
    record.top_level_promise = promise.create_intrinsic_promise(rt);
    const waiting = call_native(rt, native, "evaluateModule", &.{zero});
    try test_runtime.expect_thrown(rt, waiting, "Error");

    record.status = .evaluated;
    record.top_level_promise = value_module.undefined_value;
    record.evaluation_error = test_runtime.number(7);
    const threw = call_native(rt, native, "evaluateModule", &.{zero});
    try testing.expectEqual(test_runtime.number(7), threw.thrown);
}

//
// Checks requireFacade gives the namespace of a module with no default export, and throws a
// TypeError for an index that names no module.
//
test "requireFacade gives a module's namespace" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var program = two_modules();
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);
    const native = node_native.create_native_object(rt);

    const facade = call_native(rt, native, "requireFacade", &.{test_runtime.number(1)});
    try testing.expectEqual(module_records.namespace_of(rt, 1), facade.value);
    try test_runtime.expect_thrown(rt, call_native(rt, native, "requireFacade", &.{test_runtime.number(5)}), "TypeError");
}
