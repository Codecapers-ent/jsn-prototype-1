//
// Tests node-sea.zig: isSea gives false, and the asset functions check their arguments and
// throw node's ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const object = @import("../object.zig");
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

fn expect_code(rt: *Runtime, result: runtime_state.Thrown!Value, code: []const u8) !void {
    const outcome = test_runtime.outcome_of(rt, result);
    try testing.expect(outcome == .thrown);
    const found = try object.get_property(rt, outcome.thrown, define.key_of(rt, "code"));
    try testing.expect(string.equals_latin1(rt, found, code));
}

test "isSea gives false and the asset functions throw node's errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const is_sea = modules.export_of("node:sea", "isSea");
    try testing.expectEqual(value_module.false_value, try function.call(rt, is_sea, undefined_value, &.{}));
    const default_export = modules.export_of("node:sea", "default");
    try testing.expectEqual(is_sea, try object.get_property(rt, default_export, define.key_of(rt, "isSea")));
    const not_in_sea = "ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION";
    const get_asset = modules.export_of("node:sea", "getAsset");
    try expect_code(rt, function.call(rt, get_asset, undefined_value, &.{text(rt, "a")}), not_in_sea);
    try expect_code(rt, function.call(rt, get_asset, undefined_value, &.{ text(rt, "a"), text(rt, "utf8") }), not_in_sea);
    try expect_code(rt, function.call(rt, get_asset, undefined_value, &.{ text(rt, "a"), value_module.from_number(5) }), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, function.call(rt, get_asset, undefined_value, &.{value_module.from_number(1)}), "ERR_INVALID_ARG_TYPE");
    const raw = modules.export_of("node:sea", "getRawAsset");
    try expect_code(rt, function.call(rt, raw, undefined_value, &.{text(rt, "a")}), not_in_sea);
    try expect_code(rt, function.call(rt, raw, undefined_value, &.{}), "ERR_INVALID_ARG_TYPE");
    const blob = modules.export_of("node:sea", "getAssetAsBlob");
    try expect_code(rt, function.call(rt, blob, undefined_value, &.{text(rt, "a")}), not_in_sea);
    const keys = modules.export_of("node:sea", "getAssetKeys");
    try expect_code(rt, function.call(rt, keys, undefined_value, &.{}), not_in_sea);
}
