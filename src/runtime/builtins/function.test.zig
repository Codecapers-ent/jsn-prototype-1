//
// Tests for function.zig.
//

const std = @import("std");
const function = @import("function.zig");
const json_test = @import("json.test.zig");
const platform_module = @import("../platform.zig");
const realm = @import("../realm.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Value = value_module.Value;

test "the Function constructor converts every argument to a string before it throws" {
    var platform: platform_module.Platform = undefined;
    const rt = json_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const symbol = @import("../symbol.zig");
    const object = @import("../object.zig");
    const arguments = [_]Value{
        string.string_from_latin1(rt, "a"),
        symbol.create_symbol(rt, string.string_from_latin1(rt, "s")),
        string.string_from_latin1(rt, "return a"),
    };
    try testing.expectError(error.Thrown, json_test.call_body(rt, function.function_constructor, &arguments));
    const expected = runtime_state.intrinsic(rt, .type_error_prototype);
    try testing.expectEqual(expected, try object.get_prototype_of(rt, rt.pending_exception));
    rt.pending_exception = value_module.undefined_value;
}

test "the Function constructor makes an empty function with no arguments and throws for source" {
    var platform: platform_module.Platform = undefined;
    const rt = json_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const empty = try json_test.call_body(rt, function.function_constructor, &.{});
    try testing.expect(value_module.is_object(empty));
    const arguments = [_]Value{string.string_from_latin1(rt, "return 1")};
    try testing.expectError(error.Thrown, json_test.call_body(rt, function.function_constructor, &arguments));
    const object = @import("../object.zig");
    const expected = runtime_state.intrinsic(rt, .eval_error_prototype);
    try testing.expectEqual(expected, try object.get_prototype_of(rt, rt.pending_exception));
    rt.pending_exception = value_module.undefined_value;
}

test "Function.prototype call, apply, bind and toString" {
    const test_runtime = @import("../test-runtime.zig");
    const call = test_runtime.call;
    const number = test_runtime.number;
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const max = test_runtime.lookup(rt, "Math.max");
    const undefined_value = value_module.undefined_value;
    try test_runtime.expect_number(call(rt, "Function.prototype.call", max, &.{ undefined_value, number(1), number(4) }), 4);
    try test_runtime.expect_number(call(rt, "Function.prototype.call", max, &.{}), -std.math.inf(f64));
    try test_runtime.expect_thrown(rt, call(rt, "Function.prototype.call", number(1), &.{}), "TypeError");
    const list = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(2), number(7) });
    try test_runtime.expect_number(call(rt, "Function.prototype.apply", max, &.{ undefined_value, list }), 7);
    try test_runtime.expect_number(call(rt, "Function.prototype.apply", max, &.{ undefined_value, undefined_value }), -std.math.inf(f64));
    const empty = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{});
    try test_runtime.expect_number(call(rt, "Function.prototype.apply", max, &.{ undefined_value, empty }), -std.math.inf(f64));
    // A sparse array gives undefined for its holes, and an array-like object is read by index.
    const sparse = try test_runtime.call_value(rt, "Array", undefined_value, &.{number(2)});
    try test_runtime.expect_number(call(rt, "Function.prototype.apply", max, &.{ undefined_value, sparse }), std.math.nan(f64));
    const like = try test_runtime.call_value(rt, "Object", undefined_value, &.{test_runtime.text(rt, "ab")});
    try test_runtime.expect_number(call(rt, "Function.prototype.apply", max, &.{ undefined_value, like }), std.math.nan(f64));
    try test_runtime.expect_thrown(rt, call(rt, "Function.prototype.apply", max, &.{ undefined_value, number(1) }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Function.prototype.apply", number(1), &.{}), "TypeError");
    const bound = try test_runtime.call_value(rt, "Function.prototype.bind", max, &.{ undefined_value, number(5) });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, @import("../object.zig").get(rt, bound, runtime_state.name_value(rt, .name), bound)), "bound max");
    try test_runtime.expect_number(test_runtime.outcome_of(rt, @import("../object.zig").get(rt, bound, runtime_state.name_value(rt, .length), bound)), 1);
    try test_runtime.expect_number(call(rt, "Function.prototype.call", bound, &.{ undefined_value, number(3) }), 5);
    const bound_twice = try test_runtime.call_value(rt, "Function.prototype.bind", bound, &.{});
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, @import("../object.zig").get(rt, bound_twice, runtime_state.name_value(rt, .name), bound_twice)), "bound bound max");
    try test_runtime.expect_thrown(rt, call(rt, "Function.prototype.bind", number(1), &.{}), "TypeError");
    try test_runtime.expect_text(rt, call(rt, "Function.prototype.toString", max, &.{}), "function max() { [native code] }");
    try test_runtime.expect_text(rt, call(rt, "Function.prototype.toString", bound, &.{}), "function () { [native code] }");
    const map_constructor = test_runtime.lookup(rt, "Map");
    try test_runtime.expect_text(rt, call(rt, "Function.prototype.toString", map_constructor, &.{}), "function Map() { [native code] }");
    try test_runtime.expect_thrown(rt, call(rt, "Function.prototype.toString", number(1), &.{}), "TypeError");
}

test "__native_function_name keeps only names that read as NativeFunction's PropertyName" {
    var platform: platform_module.Platform = undefined;
    const rt = json_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const kept = [_][]const u8{ "", "max", "$_a1", "get x", "set value", "[Symbol.iterator]", "[a[b]]", "get [q]" };
    for (kept) |name| {
        try testing.expect(function.__native_function_name(rt, string.string_from_latin1(rt, name)));
    }
    const left_out = [_][]const u8{ "a b", "a(){}", "1a", "[a] [b]", "[x", "get ", "[\"q\"]", "bound max" };
    for (left_out) |name| {
        try testing.expect(!function.__native_function_name(rt, string.string_from_latin1(rt, name)));
    }
}

test "__in_table finds a code point in a table of sorted ranges" {
    const start = function.id_start_table;
    const continue_table = function.id_continue_table;
    try testing.expect(function.__in_table('a', start));
    try testing.expect(!function.__in_table('1', start));
    try testing.expect(function.__in_table('1', continue_table));
    try testing.expect(function.__in_table(0x4e00, start));
    try testing.expect(!function.__in_table(' ', continue_table));
}
