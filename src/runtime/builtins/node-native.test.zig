//
// Tests node-native.zig: the object of native functions the built-in Node.js modules reach as
// import.meta.jsn.
//

const std = @import("std");
const builtin = @import("builtin");
const define = @import("define.zig");
const function = @import("../function.zig");
const function_info = @import("../function-info.zig");
const inspect_module = @import("../inspect.zig");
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
// Checks inspect's depth argument: depth 0 shows a nested object by its name only, Infinity shows every
// level, and a value that is not a number keeps node's default depth.
//
test "inspect takes a depth" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const native = node_native.create_native_object(rt);
    const inspect = try object.get_property(rt, native, define.key_of(rt, "inspect"));
    const inner = object.create_object(rt, value_module.null_value);
    const outer = object.create_object(rt, value_module.null_value);
    try object.set_property(rt, inner, define.key_of(rt, "b"), test_runtime.number(1));
    try object.set_property(rt, outer, define.key_of(rt, "a"), inner);
    const shallow = function.call(rt, inspect, value_module.undefined_value, &.{ outer, test_runtime.number(0) });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, shallow), "[Object: null prototype] { a: [Object: null prototype] }");
    const deep = function.call(rt, inspect, value_module.undefined_value, &.{ outer, test_runtime.number(std.math.inf(f64)) });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, deep), "[Object: null prototype] { a: [Object: null prototype] { b: 1 } }");
}

//
// Checks setInspect keeps a function for custom inspect methods and refuses anything else, and
// that inspect takes util.inspect's options as an object.
//
test "setInspect keeps util.inspect and inspect takes options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const native = node_native.create_native_object(rt);
    const set_inspect = try object.get_property(rt, native, define.key_of(rt, "setInspect"));
    const inspect = try object.get_property(rt, native, define.key_of(rt, "inspect"));
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, set_inspect, value_module.undefined_value, &.{test_runtime.number(1)})), "TypeError");
    try test_runtime.expect_value(test_runtime.outcome_of(rt, function.call(rt, set_inspect, value_module.undefined_value, &.{inspect})), value_module.undefined_value);
    try testing.expectEqual(inspect, rt.inspect_function);

    const options = object.create_object(rt, value_module.null_value);
    try object.set_property(rt, options, define.key_of(rt, "depth"), test_runtime.number(0));
    const inner = object.create_object(rt, value_module.null_value);
    try object.set_property(rt, inner, define.key_of(rt, "b"), test_runtime.number(1));
    const outer = object.create_object(rt, value_module.null_value);
    try object.set_property(rt, outer, define.key_of(rt, "a"), inner);
    const shown = function.call(rt, inspect, value_module.undefined_value, &.{ outer, options });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, shown), "[Object: null prototype] { a: [Object: null prototype] }");
}

//
// Checks depth_limit_of turns each kind of depth argument into a depth limit.
//
test "depth_limit_of" {
    try testing.expectEqual(inspect_module.default_depth, inspect_module.depth_limit_of(value_module.undefined_value));
    try testing.expectEqual(@as(u64, 0), inspect_module.depth_limit_of(test_runtime.number(-1)));
    try testing.expectEqual(@as(u64, 0), inspect_module.depth_limit_of(test_runtime.number(std.math.nan(f64))));
    try testing.expectEqual(@as(u64, 3), inspect_module.depth_limit_of(test_runtime.number(3.7)));
    try testing.expectEqual(std.math.maxInt(u64), inspect_module.depth_limit_of(test_runtime.number(std.math.inf(f64))));
    try testing.expectEqual(std.math.maxInt(u64), inspect_module.depth_limit_of(test_runtime.number(1e30)));
}

//
// Checks format gives util.format's text: directives take values, and the rest follow.
//
test "format gives a value as util.format does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const native = node_native.create_native_object(rt);
    const format = try object.get_property(rt, native, define.key_of(rt, "format"));
    const formatted = function.call(rt, format, value_module.undefined_value, &.{
        test_runtime.text(rt, "%s is %d"),
        test_runtime.text(rt, "x"),
        test_runtime.number(42),
        test_runtime.text(rt, "more"),
    });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, formatted), "x is 42 more");
    const nothing = function.call(rt, format, value_module.undefined_value, &.{});
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, nothing), "");
}

//
// Checks pid gives the test process's id.
//
test "pid gives the process id" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const native = node_native.create_native_object(rt);
    const pid = try object.get_property(rt, native, define.key_of(rt, "pid"));
    const outcome = test_runtime.outcome_of(rt, function.call(rt, pid, value_module.undefined_value, &.{}));
    switch (builtin.os.tag) {
        .linux => try test_runtime.expect_number(outcome, @floatFromInt(std.os.linux.getpid())),
        .macos => try test_runtime.expect_number(outcome, @floatFromInt(std.c.getpid())),
        else => try testing.expect(value_module.to_number_unchecked(outcome.value) > 0),
    }
}

//
// Checks monotonicMilliseconds gives a positive number that never goes back.
//
test "monotonicMilliseconds only goes forward" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const native = node_native.create_native_object(rt);
    const now = try object.get_property(rt, native, define.key_of(rt, "monotonicMilliseconds"));
    const first = test_runtime.outcome_of(rt, function.call(rt, now, value_module.undefined_value, &.{}));
    const second = test_runtime.outcome_of(rt, function.call(rt, now, value_module.undefined_value, &.{}));
    const first_number = value_module.to_number_unchecked(first.value);
    try testing.expect(first_number > 0);
    try testing.expect(value_module.to_number_unchecked(second.value) >= first_number);
}

//
// Checks typeTag names the class of objects and gives "" for a value that is not an object.
//
test "typeTag names an object's kind" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const native = node_native.create_native_object(rt);
    const type_tag = try object.get_property(rt, native, define.key_of(rt, "typeTag"));
    const cases = [_]struct { value: value_module.Value, tag: []const u8 }{
        .{ .value = test_runtime.number(1), .tag = "" },
        .{ .value = object.create_object(rt, value_module.null_value), .tag = "ordinary" },
        .{ .value = test_runtime.construct(rt, "Map", &.{}).value, .tag = "map" },
        .{ .value = test_runtime.construct(rt, "ArrayBuffer", &.{}).value, .tag = "array_buffer" },
        .{ .value = test_runtime.construct(rt, "SharedArrayBuffer", &.{}).value, .tag = "shared_array_buffer" },
        .{ .value = test_runtime.lookup(rt, "Map"), .tag = "function" },
    };
    for (cases) |case| {
        const tag = function.call(rt, type_tag, value_module.undefined_value, &.{case.value});
        try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, tag), case.tag);
    }
}

//
// Checks each kind of function gets its typeTag name.
//
test "tag_of_function_kind" {
    try testing.expectEqualStrings("function", node_native.tag_of_function_kind(.normal));
    try testing.expectEqualStrings("function", node_native.tag_of_function_kind(.arrow));
    try testing.expectEqualStrings("generator_function", node_native.tag_of_function_kind(.generator));
    try testing.expectEqualStrings("generator_function", node_native.tag_of_function_kind(.generator_method));
    try testing.expectEqualStrings("async_generator_function", node_native.tag_of_function_kind(.async_generator));
    try testing.expectEqualStrings("async_generator_function", node_native.tag_of_function_kind(.async_generator_method));
    try testing.expectEqualStrings("async_function", node_native.tag_of_function_kind(.async_function));
    try testing.expectEqualStrings("async_function", node_native.tag_of_function_kind(.async_arrow));
    try testing.expectEqualStrings("async_function", node_native.tag_of_function_kind(.async_method));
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
