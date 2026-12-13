//
// Tests test-runtime.zig.
//

const std = @import("std");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const undefined_value = value_module.undefined_value;

test "lookup finds a dotted path and call returns its value" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expect(value_module.is_object(test_runtime.lookup(rt, "Math.max")));
    const two = test_runtime.number(2);
    const outcome = test_runtime.call(rt, "Math.max", undefined_value, &.{ test_runtime.number(1), two });
    try test_runtime.expect_number(outcome, 2);
    try test_runtime.expect_value(outcome, two);
    const value = try test_runtime.call_value(rt, "Math.abs", undefined_value, &.{test_runtime.number(-3)});
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(value));
    try test_runtime.expect_number(test_runtime.call(rt, "Number", undefined_value, &.{test_runtime.text(rt, "x")}), std.math.nan(f64));
}

test "call reports a throw and the helpers check its name and text results" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const outcome = test_runtime.call(rt, "JSON.parse", undefined_value, &.{test_runtime.text(rt, "{")});
    try test_runtime.expect_thrown(rt, outcome, "SyntaxError");
    try testing.expectEqual(undefined_value, rt.pending_exception);
    try testing.expectError(error.TestUnexpectedThrow, test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{test_runtime.text(rt, "{")}));
    try testing.expectError(error.TestUnexpectedThrow, test_runtime.expect_number(outcome, 1));
    try testing.expectError(error.TestUnexpectedThrow, test_runtime.expect_text(rt, outcome, "a"));
    try testing.expectError(error.TestUnexpectedThrow, test_runtime.expect_value(outcome, undefined_value));
    const text_outcome = test_runtime.call(rt, "JSON.stringify", undefined_value, &.{test_runtime.number(5)});
    try test_runtime.expect_text(rt, text_outcome, "5");
    try testing.expectError(error.TestExpectedThrow, test_runtime.expect_thrown(rt, text_outcome, "Error"));
}

test "construct runs a constructor with new and reports its throws" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = test_runtime.construct(rt, "Map", &.{});
    try testing.expect(value_module.is_object(made.value));
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Map", &.{test_runtime.number(1)}), "TypeError");
}

test "call_getter calls the getter of an accessor property" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const map = test_runtime.construct(rt, "Map", &.{}).value;
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Map.prototype.size", map), 0);
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Map.prototype.size", undefined_value), "TypeError");
}
