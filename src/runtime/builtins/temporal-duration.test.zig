//
// Tests for temporal-duration.zig: Temporal.Duration's constructor, statics and methods,
// through the shared test runtime. The expected strings and numbers are node 26's.
//

const std = @import("std");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

fn duration(rt: *Runtime, fields: []const f64) Value {
    var arguments: [10]Value = undefined;
    for (fields, 0..) |field, index| arguments[index] = number(field);
    return test_runtime.construct(rt, "Temporal.Duration", arguments[0..fields.len]).value;
}

fn options_with(rt: *Runtime, name: []const u8, value: Value) Value {
    const options = object.create_plain_object(rt);
    object.set_property(rt, options, object.key_from_bytes(rt, name), value) catch unreachable;
    return options;
}

fn expect_string(rt: *Runtime, value: Value, expected: []const u8) !void {
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", value, &.{}), expected);
}

test "construction, from and the getters" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const value = duration(rt, &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 });
    try expect_string(rt, value, "P1Y2M3W4DT5H6M7.00800901S");
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Temporal.Duration.prototype.weeks", value), 3);
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Temporal.Duration.prototype.sign", value), 1);
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Temporal.Duration.prototype.blank", duration(rt, &.{})), value_module.true_value);
    const parsed = try test_runtime.call_value(rt, "Temporal.Duration.from", undefined_value, &.{text(rt, "PT1.5H")});
    try expect_string(rt, parsed, "PT1H30M");
    const fields = try test_runtime.call_value(rt, "Temporal.Duration.from", undefined_value, &.{options_with(rt, "hours", number(-2))});
    try expect_string(rt, fields, "-PT2H");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.Duration", &.{ number(1), number(-1) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.Duration", &.{number(1.5)}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.from", undefined_value, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Temporal.Duration.prototype.years", object.create_plain_object(rt)), "TypeError");
}

test "arithmetic, with, negated and abs" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const hour = duration(rt, &.{ 0, 0, 0, 0, 1 });
    try expect_string(rt, try test_runtime.call_value(rt, "Temporal.Duration.prototype.add", hour, &.{text(rt, "PT59M60S")}), "PT2H");
    try expect_string(rt, try test_runtime.call_value(rt, "Temporal.Duration.prototype.subtract", hour, &.{text(rt, "PT90M")}), "-PT30M");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.add", duration(rt, &.{1}), &.{text(rt, "P1M")}), "RangeError");
    try expect_string(rt, try test_runtime.call_value(rt, "Temporal.Duration.prototype.with", hour, &.{options_with(rt, "minutes", number(5))}), "PT1H5M");
    try expect_string(rt, try test_runtime.call_value(rt, "Temporal.Duration.prototype.negated", hour, &.{}), "-PT1H");
    const negative = duration(rt, &.{-1});
    try expect_string(rt, try test_runtime.call_value(rt, "Temporal.Duration.prototype.abs", negative, &.{}), "P1Y");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.Duration.compare", undefined_value, &.{ options_with(rt, "hours", number(25)), options_with(rt, "days", number(1)) }), 1);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.compare", undefined_value, &.{ text(rt, "P1Y"), text(rt, "P2Y") }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.valueOf", hour, &.{}), "TypeError");
}

test "round, total and toString options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const value = duration(rt, &.{ 0, 0, 0, 1, 25 });
    try expect_string(rt, try test_runtime.call_value(rt, "Temporal.Duration.prototype.round", value, &.{options_with(rt, "largestUnit", text(rt, "day"))}), "P2DT1H");
    try expect_string(rt, try test_runtime.call_value(rt, "Temporal.Duration.prototype.round", duration(rt, &.{ 0, 0, 0, 1, 12 }), &.{text(rt, "day")}), "P2D");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.round", value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.round", value, &.{object.create_plain_object(rt)}), "RangeError");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.Duration.prototype.total", duration(rt, &.{ 0, 0, 0, 0, 1 }), &.{text(rt, "minutes")}), 60);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.total", value, &.{text(rt, "year")}), "RangeError");
    const nanosecond = duration(rt, &.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 });
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", nanosecond, &.{options_with(rt, "fractionalSecondDigits", number(3))}), "PT0.000S");
    const ceiling = options_with(rt, "fractionalSecondDigits", number(0));
    try object.set_property(rt, ceiling, object.key_from_bytes(rt, "roundingMode"), text(rt, "ceil"));
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", nanosecond, &.{ceiling}), "PT1S");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", nanosecond, &.{options_with(rt, "smallestUnit", text(rt, "hour"))}), "RangeError");
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toJSON", value, &.{}), "P1DT25H");
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toLocaleString", duration(rt, &.{ 0, 0, 0, 1 }), &.{}), "1 day");
}
