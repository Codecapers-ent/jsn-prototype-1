//
// Tests for temporal.zig: the Temporal namespace and the shared option readers, through the
// shared test runtime.
//

const std = @import("std");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal = @import("temporal.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const testing = std.testing;
const text = test_runtime.text;

fn options_with(rt: *Runtime, name: []const u8, value: Value) !Value {
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, name), value);
    return options;
}

test "the namespace has its tag and Duration" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Object.prototype.toString", test_runtime.lookup(rt, "Temporal"), &.{}), "[object Temporal]");
}

test "unit options take singular and plural names and auto" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const plural = try temporal.get_unit_option(rt, try options_with(rt, "unit", text(rt, "hours")), "unit", "T", false);
    try testing.expectEqual(temporal.UnitChoice{ .unit = .hour }, plural.?);
    const auto = try temporal.get_unit_option(rt, try options_with(rt, "unit", text(rt, "auto")), "unit", "T", false);
    try testing.expectEqual(temporal.UnitChoice.auto, auto.?);
    try testing.expectEqual(@as(?temporal.UnitChoice, null), try temporal.get_unit_option(rt, object.create_plain_object(rt), "unit", "T", false));
    try testing.expectError(error.Thrown, temporal.get_unit_option(rt, object.create_plain_object(rt), "unit", "T", true));
    try testing.expectError(error.Thrown, temporal.validate_unit(rt, .{ .unit = .day }, .time, false));
    try testing.expectError(error.Thrown, temporal.validate_unit(rt, .auto, .datetime, false));
    try testing.expectEqual(@as(?@import("../temporal-math.zig").Unit, null), try temporal.validate_unit(rt, .auto, .datetime, true));
}

test "increments, modes and fraction digits" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(@as(u32, 1), try temporal.get_rounding_increment(rt, object.create_plain_object(rt)));
    try testing.expectEqual(@as(u32, 2), try temporal.get_rounding_increment(rt, try options_with(rt, "roundingIncrement", test_runtime.number(2.9))));
    try testing.expectError(error.Thrown, temporal.get_rounding_increment(rt, try options_with(rt, "roundingIncrement", test_runtime.number(0))));
    try testing.expectEqual(.half_even, try temporal.get_rounding_mode(rt, try options_with(rt, "roundingMode", text(rt, "halfEven")), .trunc, "T"));
    try testing.expectEqual(@as(?u4, 3), try temporal.get_fractional_second_digits(rt, try options_with(rt, "fractionalSecondDigits", test_runtime.number(3.9))));
    try testing.expectEqual(@as(?u4, null), try temporal.get_fractional_second_digits(rt, try options_with(rt, "fractionalSecondDigits", text(rt, "auto"))));
    try testing.expectError(error.Thrown, temporal.get_fractional_second_digits(rt, try options_with(rt, "fractionalSecondDigits", value_module.null_value)));
    const precision = temporal.seconds_string_precision(null, 2);
    try testing.expectEqual(@as(u32, 10), precision.increment);
}
