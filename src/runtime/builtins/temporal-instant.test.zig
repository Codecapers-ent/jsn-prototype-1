//
// Tests for temporal-instant.zig: Temporal.Instant's constructor, statics and methods, through
// the shared test runtime. The expected strings and numbers are node 26's.
//

const std = @import("std");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_instant = @import("temporal-instant.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

fn options_with(rt: *Runtime, name: []const u8, value: Value) Value {
    const options = object.create_plain_object(rt);
    object.set_property(rt, options, object.key_from_bytes(rt, name), value) catch unreachable;
    return options;
}

fn instant(rt: *Runtime, source: []const u8) !Value {
    return test_runtime.call_value(rt, "Temporal.Instant.from", undefined_value, &.{text(rt, source)});
}

fn expect_string(rt: *Runtime, value: Value, options: []const Value, expected: []const u8) !void {
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Instant.prototype.toString", value, options), expected);
}

test "parsing, the getters and the epoch statics" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const value = try instant(rt, "2020-01-01T00:00:00.123456789+05:30");
    try expect_string(rt, value, &.{}, "2019-12-31T18:30:00.123456789Z");
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Temporal.Instant.prototype.epochMilliseconds", value), 1577817000123);
    try std.testing.expectEqual(@as(i128, 1577817000123456789), temporal_instant.epoch_of(value));
    const thousand = try test_runtime.call_value(rt, "Temporal.Instant.fromEpochMilliseconds", undefined_value, &.{number(1e12)});
    try expect_string(rt, thousand, &.{options_with(rt, "timeZone", text(rt, "Asia/Kolkata"))}, "2001-09-09T07:16:40+05:30");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Instant.from", undefined_value, &.{text(rt, "2020-01-01")}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Instant.fromEpochMilliseconds", undefined_value, &.{number(1.5)}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Instant.from", undefined_value, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Instant", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.Instant.compare", undefined_value, &.{ value, text(rt, "2020-01-01T00:00Z") }), -1);
}

test "arithmetic, differences and rounding" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const value = try instant(rt, "2020-01-01T00:00:00.123456789+05:30");
    const later = try instant(rt, "2020-01-02T00:00Z");
    const quarter = options_with(rt, "smallestUnit", text(rt, "minute"));
    object.set_property(rt, quarter, object.key_from_bytes(rt, "roundingIncrement"), number(15)) catch unreachable;
    const rounded = try test_runtime.call_value(rt, "Temporal.Instant.prototype.round", value, &.{quarter});
    try expect_string(rt, rounded, &.{}, "2019-12-31T18:30:00Z");
    const span = try test_runtime.call_value(rt, "Temporal.Instant.prototype.until", value, &.{ later, options_with(rt, "largestUnit", text(rt, "hour")) });
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", span, &.{}), "PT29H29M59.876543211S");
    const back = try test_runtime.call_value(rt, "Temporal.Instant.prototype.since", value, &.{ later, options_with(rt, "smallestUnit", text(rt, "second")) });
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", back, &.{}), "-PT106199S");
    const moved = try test_runtime.call_value(rt, "Temporal.Instant.prototype.add", value, &.{options_with(rt, "hours", number(1))});
    try expect_string(rt, moved, &.{options_with(rt, "fractionalSecondDigits", number(3))}, "2019-12-31T19:30:00.123Z");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Instant.prototype.add", value, &.{options_with(rt, "days", number(1))}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Instant.prototype.round", value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Instant.prototype.valueOf", value, &.{}), "TypeError");
}
