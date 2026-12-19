//
// Tests node-compile-cache.zig: module.constants, enableCompileCache's option reading, checks
// and result, flushCompileCache's check and getCompileCacheDir.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_compile_cache = @import("node-compile-cache.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

fn expect_coded(rt: *Runtime, outcome: test_runtime.Outcome, message: []const u8) !void {
    try testing.expect(outcome == .thrown);
    try expect_text(rt, try get(rt, outcome.thrown, "code"), "ERR_INVALID_ARG_TYPE");
    try expect_text(rt, try get(rt, outcome.thrown, "message"), message);
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
}

//
// Calls enableCompileCache with `arguments` and checks it gave status DISABLED with jsn's
// message.
//
fn expect_disabled(rt: *Runtime, enable: Value, arguments: []const Value) !void {
    const result = try function.call(rt, enable, undefined_value, arguments);
    try testing.expectEqual(value_module.from_number(3), try get(rt, result, "status"));
    try expect_text(rt, try get(rt, result, "message"), node_compile_cache.ahead_of_time_message);
    try testing.expectEqual(undefined_value, try get(rt, result, "directory"));
}

test "module.constants names the compile cache statuses in frozen null-prototype objects" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const constants = modules.export_of("node:module", "constants");
    const class = modules.export_of("node:module", "default");
    try testing.expectEqual(constants, try get(rt, class, "constants"));
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, constants));
    try testing.expect(!try object.is_extensible(rt, constants));
    const statuses = try get(rt, constants, "compileCacheStatus");
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, statuses));
    try testing.expect(!try object.is_extensible(rt, statuses));
    for (node_compile_cache.status_names, 0..) |name, position| {
        const value = value_module.from_number(@floatFromInt(position));
        try testing.expectEqual(value, try get(rt, statuses, name));
    }
}

test "enableCompileCache checks its directory and reports the cache disabled" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const enable = modules.export_of("node:module", "enableCompileCache");
    const class = modules.export_of("node:module", "default");
    try testing.expectEqual(enable, try get(rt, class, "enableCompileCache"));

    // No options, a directory string and an options object all reach the native step,
    // which reports the cache disabled; portable and readOnly given or not change nothing.
    try expect_disabled(rt, enable, &.{});
    try expect_disabled(rt, enable, &.{text(rt, "/tmp/cache")});
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "directory", text(rt, "/tmp/cache"));
    try node_shared.set_property(rt, options, "portable", value_module.true_value);
    try node_shared.set_property(rt, options, "readOnly", value_module.false_value);
    try expect_disabled(rt, enable, &.{options});

    // NODE_COMPILE_CACHE in process.env is the directory when none is given, and
    // NODE_COMPILE_CACHE_PORTABLE and NODE_COMPILE_CACHE_READONLY of "1" are read too.
    const process = try node_shared.read_global(rt, "process");
    const environment = try get(rt, process, "env");
    try node_shared.set_property(rt, environment, "NODE_COMPILE_CACHE", text(rt, "/tmp/from-env"));
    try node_shared.set_property(rt, environment, "NODE_COMPILE_CACHE_PORTABLE", text(rt, "1"));
    try expect_disabled(rt, enable, &.{object.create_plain_object(rt)});
    _ = try object.delete(rt, environment, define.key_of(rt, "NODE_COMPILE_CACHE"));
    _ = try object.delete(rt, environment, define.key_of(rt, "NODE_COMPILE_CACHE_PORTABLE"));

    // A directory that is not a string throws the native ERR_INVALID_ARG_TYPE.
    const bad = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad, "directory", value_module.from_number(5));
    try expect_coded(
        rt,
        test_runtime.outcome_of(rt, function.call(rt, enable, undefined_value, &.{bad})),
        "cacheDir should be a string",
    );
    try expect_coded(
        rt,
        test_runtime.outcome_of(rt, function.call(rt, enable, undefined_value, &.{value_module.null_value})),
        "cacheDir should be a string",
    );
}

test "enableCompileCache gives node's message when NODE_DISABLE_COMPILE_CACHE is set" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expect(platform_module.set_environment(&rt.platform, "NODE_DISABLE_COMPILE_CACHE", "1"));
    defer _ = platform_module.set_environment(&rt.platform, "NODE_DISABLE_COMPILE_CACHE", null);
    const native = try node_compile_cache.enable_natively(
        rt,
        text(rt, "/tmp/cache"),
        value_module.false_value,
        value_module.false_value,
    );
    try testing.expectEqual(value_module.from_number(3), native.status);
    try expect_text(rt, native.message, "Disabled by NODE_DISABLE_COMPILE_CACHE");
}

test "flushCompileCache checks its argument and getCompileCacheDir gives undefined" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const flush = modules.export_of("node:module", "flushCompileCache");
    try testing.expectEqual(undefined_value, try function.call(rt, flush, undefined_value, &.{}));
    try testing.expectEqual(
        undefined_value,
        try function.call(rt, flush, undefined_value, &.{value_module.true_value}),
    );
    try expect_coded(
        rt,
        test_runtime.outcome_of(rt, function.call(rt, flush, undefined_value, &.{value_module.from_number(1)})),
        "keepDeserializedCache should be a boolean",
    );
    const directory = modules.export_of("node:module", "getCompileCacheDir");
    try testing.expectEqual(undefined_value, try function.call(rt, directory, undefined_value, &.{}));
}
