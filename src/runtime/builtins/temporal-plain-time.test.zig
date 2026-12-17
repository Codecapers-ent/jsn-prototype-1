//
// Tests for temporal-plain-time.zig: Temporal.PlainTime's helpers, constructor, statics,
// getters and methods, through the shared test runtime. The expected strings are node 26's.
//

const std = @import("std");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_plain_time = @import("temporal-plain-time.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Time = @import("../temporal-iso.zig").Time;
const Value = value_module.Value;
const number = test_runtime.number;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

fn object_with(rt: *Runtime, entries: []const struct { []const u8, Value }) Value {
    const made = object.create_plain_object(rt);
    for (entries) |entry| {
        object.set_property(rt, made, object.key_from_bytes(rt, entry[0]), entry[1]) catch unreachable;
    }
    return made;
}

fn value_of(outcome: test_runtime.Outcome) !Value {
    return switch (outcome) {
        .value => |found| found,
        .thrown => error.TestUnexpectedResult,
    };
}

fn expect_time(rt: *Runtime, outcome: test_runtime.Outcome, expected: []const u8) !void {
    const value = try value_of(outcome);
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.PlainTime.prototype.toString", value, &.{}), expected);
}

fn expect_duration(rt: *Runtime, outcome: test_runtime.Outcome, expected: []const u8) !void {
    const value = try value_of(outcome);
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", value, &.{}), expected);
}

fn from(rt: *Runtime, item: Value, options: Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.PlainTime.from", undefined_value, &.{ item, options });
}

fn method(rt: *Runtime, comptime name: []const u8, this: Value, arguments: []const Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.PlainTime.prototype." ++ name, this, arguments);
}

test "the time helpers" {
    const noon = Time{ .hour = 12 };
    try std.testing.expectEqual(@as(u8, 1), temporal_plain_time.add_nanoseconds(noon, 13 * 3_600_000_000_000).hour);
    try std.testing.expectEqual(@as(u8, 23), temporal_plain_time.add_nanoseconds(.{}, -3_600_000_000_000).hour);
    const late = Time{ .hour = 23, .minute = 59, .second = 59, .millisecond = 999 };
    try std.testing.expectEqual(@as(i128, 86_400_000_000_000), temporal_plain_time.round_nanoseconds(late, .second, 1, .half_expand));
    try std.testing.expectEqual(@as(i128, 86_399_000_000_000), temporal_plain_time.round_nanoseconds(late, .second, 1, .trunc));
    const clamped = temporal_plain_time.regulate_time(.{ 25, -1, 61, 1000, 5, 6 }, .constrain).?;
    try std.testing.expectEqual(Time{ .hour = 23, .minute = 0, .second = 59, .millisecond = 999, .microsecond = 5, .nanosecond = 6 }, clamped);
    try std.testing.expectEqual(@as(?Time, null), temporal_plain_time.regulate_time(.{ 24, 0, 0, 0, 0, 0 }, .reject));
    const parsed = temporal_plain_time.time_of_parsed(.{ .hour = 1, .minute = 2, .second = 60, .fraction = .{ .digits = 4, .value = 1234 } });
    try std.testing.expectEqual(Time{ .hour = 1, .minute = 2, .second = 59, .millisecond = 123, .microsecond = 400 }, parsed);
    try std.testing.expect(temporal_plain_time.is_empty(@splat(null)));
}

test "the constructor, from and compare" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_time(rt, test_runtime.construct(rt, "Temporal.PlainTime", &.{}), "00:00:00");
    try expect_time(rt, test_runtime.construct(rt, "Temporal.PlainTime", &.{ number(1), number(2), number(3), number(4), number(5), number(6.9) }), "01:02:03.004005006");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainTime", &.{number(24)}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainTime", &.{number(std.math.inf(f64))}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainTime", undefined_value, &.{}), "TypeError");
    try expect_time(rt, from(rt, object_with(rt, &.{ .{ "hour", number(25) }, .{ "minute", number(-3) } }), undefined_value), "23:00:00");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{.{ "hour", number(25) }}), object_with(rt, &.{.{ "overflow", text(rt, "reject") }})), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object.create_plain_object(rt), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{.{ "hour", number(1) }}), number(5)), "TypeError");
    try expect_time(rt, from(rt, text(rt, "T12:34:56.5"), undefined_value), "12:34:56.5");
    try expect_time(rt, from(rt, text(rt, "2020-01-01T10:00:60"), undefined_value), "10:00:59");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2020-01-01"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "12:00Z"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, number(5), undefined_value), "TypeError");
    const time = try value_of(from(rt, text(rt, "13:45"), undefined_value));
    try expect_time(rt, from(rt, time, object_with(rt, &.{.{ "overflow", text(rt, "reject") }})), "13:45:00");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.PlainTime.compare", undefined_value, &.{ time, text(rt, "01:00") }), 1);
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.PlainTime.compare", undefined_value, &.{ text(rt, "01:00"), time }), -1);
    try test_runtime.expect_value(method(rt, "equals", time, &.{text(rt, "13:45:00")}), value_module.true_value);
}

test "the getters, add and with" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const time = try value_of(test_runtime.construct(rt, "Temporal.PlainTime", &.{ number(13), number(45), number(10), number(123), number(456), number(789) }));
    const expected = [_]f64{ 13, 45, 10, 123, 456, 789 };
    inline for (temporal_plain_time.field_names, 0..) |name, index| {
        try test_runtime.expect_number(test_runtime.call_getter(rt, "Temporal.PlainTime.prototype." ++ name, time), expected[index]);
    }
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Temporal.PlainTime.prototype.hour", number(1)), "TypeError");
    try expect_time(rt, method(rt, "add", time, &.{object_with(rt, &.{ .{ "days", number(1) }, .{ "hours", number(12) } })}), "01:45:10.123456789");
    try expect_time(rt, method(rt, "subtract", time, &.{text(rt, "PT14H")}), "23:45:10.123456789");
    try expect_time(rt, method(rt, "with", time, &.{object_with(rt, &.{.{ "hour", number(30) }})}), "23:45:10.123456789");
    try test_runtime.expect_thrown(rt, method(rt, "with", time, &.{ object_with(rt, &.{.{ "hour", number(30) }}), object_with(rt, &.{.{ "overflow", text(rt, "reject") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", time, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", time, &.{time}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", time, &.{text(rt, "12:00")}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", time, &.{object_with(rt, &.{ .{ "hour", number(1) }, .{ "calendar", text(rt, "iso8601") } })}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", time, &.{object_with(rt, &.{ .{ "hour", number(1) }, .{ "timeZone", text(rt, "UTC") } })}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "valueOf", time, &.{}), "TypeError");
}

test "until, since and round" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const time = try value_of(test_runtime.construct(rt, "Temporal.PlainTime", &.{ number(13), number(45), number(10), number(123), number(456), number(789) }));
    const other = text(rt, "01:02:03");
    try expect_duration(rt, method(rt, "until", time, &.{other}), "-PT12H43M7.123456789S");
    try expect_duration(rt, method(rt, "since", time, &.{other}), "PT12H43M7.123456789S");
    try expect_duration(rt, method(rt, "until", time, &.{ other, object_with(rt, &.{.{ "largestUnit", text(rt, "minute") }}) }), "-PT763M7.123456789S");
    try expect_duration(rt, method(rt, "since", time, &.{ other, object_with(rt, &.{ .{ "smallestUnit", text(rt, "second") }, .{ "roundingIncrement", number(30) }, .{ "roundingMode", text(rt, "ceil") } }) }), "PT12H43M30S");
    try test_runtime.expect_thrown(rt, method(rt, "until", time, &.{ other, object_with(rt, &.{.{ "largestUnit", text(rt, "day") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "until", time, &.{ other, object_with(rt, &.{.{ "smallestUnit", text(rt, "auto") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "until", time, &.{ other, object_with(rt, &.{ .{ "largestUnit", text(rt, "second") }, .{ "smallestUnit", text(rt, "hour") } }) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "until", time, &.{ other, object_with(rt, &.{ .{ "smallestUnit", text(rt, "hour") }, .{ "roundingIncrement", number(5) } }) }), "RangeError");
    try expect_time(rt, method(rt, "round", time, &.{text(rt, "hour")}), "14:00:00");
    try expect_time(rt, method(rt, "round", time, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "minute") }, .{ "roundingIncrement", number(15) } })}), "13:45:00");
    try test_runtime.expect_thrown(rt, method(rt, "round", text(rt, "x"), &.{text(rt, "hour")}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", time, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", time, &.{number(5)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", time, &.{text(rt, "day")}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", time, &.{object.create_plain_object(rt)}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", time, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "hour") }, .{ "roundingIncrement", number(24) } })}), "RangeError");
}

test "the strings" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const time = try value_of(test_runtime.construct(rt, "Temporal.PlainTime", &.{ number(13), number(45), number(10), number(123), number(456), number(789) }));
    try test_runtime.expect_text(rt, method(rt, "toJSON", time, &.{}), "13:45:10.123456789");
    try test_runtime.expect_text(rt, method(rt, "toString", time, &.{object_with(rt, &.{.{ "smallestUnit", text(rt, "minute") }})}), "13:45");
    try test_runtime.expect_text(rt, method(rt, "toString", time, &.{object_with(rt, &.{.{ "fractionalSecondDigits", number(2) }})}), "13:45:10.12");
    try test_runtime.expect_text(rt, method(rt, "toString", time, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "second") }, .{ "roundingMode", text(rt, "ceil") } })}), "13:45:11");
    try test_runtime.expect_thrown(rt, method(rt, "toString", time, &.{object_with(rt, &.{.{ "smallestUnit", text(rt, "hour") }})}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "toString", time, &.{object_with(rt, &.{.{ "smallestUnit", text(rt, "day") }})}), "RangeError");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", time, &.{text(rt, "en-US")}), "1:45:10 PM");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", time, &.{ text(rt, "en-US"), object_with(rt, &.{.{ "timeZone", text(rt, "Asia/Tokyo") }}) }), "1:45:10 PM");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", time, &.{ text(rt, "en-US"), object_with(rt, &.{.{ "year", text(rt, "numeric") }}) }), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", time, &.{ text(rt, "en-US"), object_with(rt, &.{.{ "dateStyle", text(rt, "short") }}) }), "TypeError");
}

test "Temporal.Now.plainTimeISO" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const now = try test_runtime.call_value(rt, "Temporal.Now.plainTimeISO", undefined_value, &.{text(rt, "UTC")});
    try std.testing.expect(temporal_plain_time.time_of(now).hour < 24);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Now.plainTimeISO", undefined_value, &.{text(rt, "Mars")}), "RangeError");
}
