//
// Tests for temporal-plain-date-time.zig: Temporal.PlainDateTime's helpers, constructor,
// statics, getters and methods, PlainDate.prototype.toPlainDateTime and
// Temporal.Now.plainDateTimeISO, through the shared test runtime. The expected strings are
// node 26's.
//

const std = @import("std");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_plain_date_time = @import("temporal-plain-date-time.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const DateTime = temporal_iso.DateTime;
const Runtime = runtime_state.Runtime;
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

fn expect_date_time(rt: *Runtime, outcome: test_runtime.Outcome, expected: []const u8) !void {
    const value = try value_of(outcome);
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.PlainDateTime.prototype.toString", value, &.{}), expected);
}

fn expect_duration(rt: *Runtime, outcome: test_runtime.Outcome, expected: []const u8) !void {
    const value = try value_of(outcome);
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", value, &.{}), expected);
}

fn from(rt: *Runtime, item: Value, options: Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.PlainDateTime.from", undefined_value, &.{ item, options });
}

fn method(rt: *Runtime, comptime name: []const u8, this: Value, arguments: []const Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.PlainDateTime.prototype." ++ name, this, arguments);
}

fn sample(rt: *Runtime) !Value {
    return value_of(from(rt, text(rt, "2024-01-31T13:45:10.123456789"), undefined_value));
}

test "the date-time helpers" {
    const first = DateTime{ .date = .{ .year = 2024, .month = 1, .day = 31 }, .time = .{ .hour = 1 } };
    const second = DateTime{ .date = .{ .year = 2024, .month = 1, .day = 31 }, .time = .{ .hour = 2 } };
    try std.testing.expectEqual(@as(i2, -1), temporal_plain_date_time.compare_date_times(first, second));
    try std.testing.expectEqual(@as(i2, 1), temporal_plain_date_time.compare_date_times(second, first));
    try std.testing.expectEqual(@as(i2, 0), temporal_plain_date_time.compare_date_times(first, first));
    try std.testing.expect(temporal_plain_date_time.is_within_limits(first));
    try std.testing.expect(!temporal_plain_date_time.is_within_limits(.{ .date = .{ .year = -271821, .month = 4, .day = 19 }, .time = .{} }));
    try std.testing.expect(temporal_plain_date_time.is_within_limits(.{ .date = .{ .year = -271821, .month = 4, .day = 19 }, .time = .{ .nanosecond = 1 } }));
    try std.testing.expectEqual(temporal_iso.Date{ .year = 2024, .month = 2, .day = 1 }, temporal_plain_date_time.add_days(first.date, 1));
    try std.testing.expectEqual(temporal_iso.Date{ .year = 2023, .month = 12, .day = 31 }, temporal_plain_date_time.add_days(.{ .year = 2024, .month = 1, .day = 1 }, -1));
    const empty = temporal_plain_date_time.Fields{};
    try std.testing.expect(empty.is_empty());
}

test "the constructor, from and compare" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_date_time(rt, test_runtime.construct(rt, "Temporal.PlainDateTime", &.{ number(2024), number(1), number(31) }), "2024-01-31T00:00:00");
    try expect_date_time(rt, test_runtime.construct(rt, "Temporal.PlainDateTime", &.{ number(2024), number(1), number(31), number(13), number(45), number(10), number(1), number(2), number(3), text(rt, "iso8601") }), "2024-01-31T13:45:10.001002003");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDateTime", &.{ number(2024), number(13), number(1) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDateTime", &.{ number(2024), number(1), number(1), number(24) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDateTime", &.{ number(275760), number(9), number(14) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDateTime", &.{ number(-271821), number(4), number(19) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDateTime", &.{ number(2024), number(1), number(1), number(0), number(0), number(0), number(0), number(0), number(0), number(5) }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDateTime", undefined_value, &.{}), "TypeError");
    try expect_date_time(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(2) }, .{ "day", number(30) }, .{ "hour", number(25) } }), undefined_value), "2024-02-29T23:00:00");
    try expect_date_time(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "monthCode", text(rt, "M03") }, .{ "day", number(1) }, .{ "calendar", text(rt, "iso8601") } }), undefined_value), "2024-03-01T00:00:00");
    const reject = object_with(rt, &.{.{ "overflow", text(rt, "reject") }});
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(2) }, .{ "day", number(30) } }), reject), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(2) }, .{ "day", number(1) }, .{ "minute", number(60) } }), reject), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object.create_plain_object(rt), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{.{ "hour", number(1) }}), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{.{ "year", number(2024) }}), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "day", number(1) } }), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(-271821) }, .{ "month", number(4) }, .{ "day", number(19) } }), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, number(5), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2024-01-01T00:00Z"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "+275760-09-14T00:00"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2024-01-01T00:00[u-ca=gregory]"), undefined_value), "RangeError");
    try expect_date_time(rt, from(rt, text(rt, "2024-01-01T10:00:60"), undefined_value), "2024-01-01T10:00:59");
    try expect_date_time(rt, from(rt, text(rt, "2024-01-01"), undefined_value), "2024-01-01T00:00:00");
    const date_time = try sample(rt);
    try expect_date_time(rt, from(rt, date_time, reject), "2024-01-31T13:45:10.123456789");
    const date = try value_of(test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "2024-05-05")}));
    try expect_date_time(rt, from(rt, date, undefined_value), "2024-05-05T00:00:00");
    const edge = try value_of(test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "-271821-04-19")}));
    try test_runtime.expect_thrown(rt, from(rt, edge, undefined_value), "RangeError");
    const compare = "Temporal.PlainDateTime.compare";
    try test_runtime.expect_number(test_runtime.call(rt, compare, undefined_value, &.{ date_time, text(rt, "2024-01-31T13:45") }), 1);
    try test_runtime.expect_number(test_runtime.call(rt, compare, undefined_value, &.{ text(rt, "2024-01-30"), date_time }), -1);
    try test_runtime.expect_value(method(rt, "equals", date_time, &.{text(rt, "2024-01-31T13:45:10.123456789")}), value_module.true_value);
}

test "the getters, add and with" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const date_time = try sample(rt);
    const names = [_][]const u8{ "year", "month", "day", "hour", "minute", "second", "millisecond", "microsecond", "nanosecond", "dayOfWeek", "daysInMonth" };
    const expected = [_]f64{ 2024, 1, 31, 13, 45, 10, 123, 456, 789, 3, 31 };
    inline for (names, 0..) |name, index| {
        try test_runtime.expect_number(test_runtime.call_getter(rt, "Temporal.PlainDateTime.prototype." ++ name, date_time), expected[index]);
    }
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Temporal.PlainDateTime.prototype.monthCode", date_time), "M01");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Temporal.PlainDateTime.prototype.hour", number(1)), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Temporal.PlainDateTime.prototype.year", number(1)), "TypeError");
    try expect_date_time(rt, method(rt, "add", date_time, &.{object_with(rt, &.{.{ "hours", number(12) }})}), "2024-02-01T01:45:10.123456789");
    try expect_date_time(rt, method(rt, "add", date_time, &.{text(rt, "P1M")}), "2024-02-29T13:45:10.123456789");
    try expect_date_time(rt, method(rt, "subtract", date_time, &.{object_with(rt, &.{ .{ "months", number(1) }, .{ "minutes", number(50) } })}), "2023-12-31T12:55:10.123456789");
    try expect_date_time(rt, method(rt, "subtract", date_time, &.{object_with(rt, &.{.{ "hours", number(14) }})}), "2024-01-30T23:45:10.123456789");
    try test_runtime.expect_thrown(rt, method(rt, "add", date_time, &.{ text(rt, "P1M"), object_with(rt, &.{.{ "overflow", text(rt, "reject") }}) }), "RangeError");
    const low = try value_of(from(rt, text(rt, "-271821-04-19T00:00:00.000000001"), undefined_value));
    try test_runtime.expect_thrown(rt, method(rt, "subtract", low, &.{text(rt, "PT0.000000001S")}), "RangeError");
    try expect_date_time(rt, method(rt, "with", date_time, &.{object_with(rt, &.{ .{ "day", number(15) }, .{ "hour", number(2) } })}), "2024-01-15T02:45:10.123456789");
    try expect_date_time(rt, method(rt, "with", date_time, &.{object_with(rt, &.{ .{ "monthCode", text(rt, "M02") }, .{ "second", number(61) } })}), "2024-02-29T13:45:59.123456789");
    try test_runtime.expect_thrown(rt, method(rt, "with", date_time, &.{ object_with(rt, &.{.{ "second", number(61) }}), object_with(rt, &.{.{ "overflow", text(rt, "reject") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", date_time, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", date_time, &.{date_time}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", date_time, &.{text(rt, "2024-01-01")}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", date_time, &.{object_with(rt, &.{ .{ "hour", number(1) }, .{ "calendar", text(rt, "iso8601") } })}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", date_time, &.{object_with(rt, &.{ .{ "hour", number(1) }, .{ "timeZone", text(rt, "UTC") } })}), "TypeError");
    try expect_date_time(rt, method(rt, "withCalendar", date_time, &.{text(rt, "iso8601")}), "2024-01-31T13:45:10.123456789");
    try test_runtime.expect_thrown(rt, method(rt, "withCalendar", date_time, &.{text(rt, "gregory")}), "RangeError");
    try expect_date_time(rt, method(rt, "withPlainTime", date_time, &.{}), "2024-01-31T00:00:00");
    try expect_date_time(rt, method(rt, "withPlainTime", date_time, &.{text(rt, "05:06")}), "2024-01-31T05:06:00");
    try test_runtime.expect_thrown(rt, method(rt, "withPlainTime", date_time, &.{number(3)}), "TypeError");
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toString", try value_of(method(rt, "toPlainDate", date_time, &.{})), &.{}), "2024-01-31");
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.PlainTime.prototype.toString", try value_of(method(rt, "toPlainTime", date_time, &.{})), &.{}), "13:45:10.123456789");
    try test_runtime.expect_thrown(rt, method(rt, "valueOf", date_time, &.{}), "TypeError");
}

test "until, since and round" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const date_time = try sample(rt);
    const other = text(rt, "2021-07-04T23:59:59.999999999");
    try expect_duration(rt, method(rt, "until", date_time, &.{other}), "-P940DT13H45M10.12345679S");
    try expect_duration(rt, method(rt, "since", date_time, &.{ other, object_with(rt, &.{ .{ "largestUnit", text(rt, "year") }, .{ "smallestUnit", text(rt, "hour") } }) }), "P2Y6M26DT13H");
    try expect_duration(rt, method(rt, "until", date_time, &.{ other, object_with(rt, &.{ .{ "largestUnit", text(rt, "month") }, .{ "smallestUnit", text(rt, "week") }, .{ "roundingMode", text(rt, "ceil") } }) }), "-P30M3W");
    try expect_duration(rt, method(rt, "until", date_time, &.{ other, object_with(rt, &.{.{ "largestUnit", text(rt, "minute") }}) }), "-PT1354425M10.12345679S");
    try test_runtime.expect_thrown(rt, method(rt, "until", date_time, &.{ other, object_with(rt, &.{.{ "smallestUnit", text(rt, "auto") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "until", date_time, &.{ other, object_with(rt, &.{ .{ "largestUnit", text(rt, "day") }, .{ "smallestUnit", text(rt, "year") } }) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "until", date_time, &.{ other, object_with(rt, &.{ .{ "smallestUnit", text(rt, "hour") }, .{ "roundingIncrement", number(24) } }) }), "RangeError");
    try expect_date_time(rt, method(rt, "round", date_time, &.{text(rt, "hour")}), "2024-01-31T14:00:00");
    try expect_date_time(rt, method(rt, "round", date_time, &.{object_with(rt, &.{.{ "smallestUnit", text(rt, "day") }})}), "2024-02-01T00:00:00");
    try expect_date_time(rt, method(rt, "round", date_time, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "minute") }, .{ "roundingIncrement", number(30) }, .{ "roundingMode", text(rt, "floor") } })}), "2024-01-31T13:30:00");
    try test_runtime.expect_thrown(rt, method(rt, "round", date_time, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "day") }, .{ "roundingIncrement", number(2) } })}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", date_time, &.{text(rt, "month")}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", date_time, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "hour") }, .{ "roundingIncrement", number(24) } })}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", date_time, &.{}), "TypeError");
    const high = try value_of(from(rt, text(rt, "+275760-09-13T23:59:59.9"), undefined_value));
    try test_runtime.expect_thrown(rt, method(rt, "round", high, &.{text(rt, "second")}), "RangeError");
}

test "the strings" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const date_time = try sample(rt);
    try test_runtime.expect_text(rt, method(rt, "toJSON", date_time, &.{}), "2024-01-31T13:45:10.123456789");
    try test_runtime.expect_text(rt, method(rt, "toString", date_time, &.{object_with(rt, &.{.{ "smallestUnit", text(rt, "minute") }})}), "2024-01-31T13:45");
    try test_runtime.expect_text(rt, method(rt, "toString", date_time, &.{object_with(rt, &.{ .{ "calendarName", text(rt, "always") }, .{ "fractionalSecondDigits", number(2) } })}), "2024-01-31T13:45:10.12[u-ca=iso8601]");
    try test_runtime.expect_text(rt, method(rt, "toString", date_time, &.{object_with(rt, &.{.{ "calendarName", text(rt, "critical") }})}), "2024-01-31T13:45:10.123456789[!u-ca=iso8601]");
    const late = try value_of(from(rt, text(rt, "2021-07-04T23:59:59.999"), undefined_value));
    try test_runtime.expect_text(rt, method(rt, "toString", late, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "second") }, .{ "roundingMode", text(rt, "ceil") } })}), "2021-07-05T00:00:00");
    try test_runtime.expect_thrown(rt, method(rt, "toString", date_time, &.{object_with(rt, &.{.{ "smallestUnit", text(rt, "hour") }})}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "toString", date_time, &.{object_with(rt, &.{.{ "calendarName", text(rt, "sometimes") }})}), "RangeError");
    const high = try value_of(from(rt, text(rt, "+275760-09-13T23:59:59.9"), undefined_value));
    try test_runtime.expect_thrown(rt, method(rt, "toString", high, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "second") }, .{ "roundingMode", text(rt, "ceil") } })}), "RangeError");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", date_time, &.{text(rt, "en-US")}), "1/31/2024, 1:45:10 PM");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", date_time, &.{ text(rt, "en-US"), object_with(rt, &.{ .{ "dateStyle", text(rt, "full") }, .{ "timeZone", text(rt, "Asia/Tokyo") } }) }), "Wednesday, January 31, 2024");
}

test "PlainDate.prototype.toPlainDateTime and Temporal.Now.plainDateTimeISO" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const date = try value_of(test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "2024-05-05")}));
    const to_date_time = "Temporal.PlainDate.prototype.toPlainDateTime";
    try expect_date_time(rt, test_runtime.call(rt, to_date_time, date, &.{}), "2024-05-05T00:00:00");
    try expect_date_time(rt, test_runtime.call(rt, to_date_time, date, &.{object_with(rt, &.{.{ "hour", number(25) }})}), "2024-05-05T23:00:00");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, to_date_time, date, &.{number(3)}), "TypeError");
    const edge = try value_of(test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "-271821-04-19")}));
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, to_date_time, edge, &.{}), "RangeError");
    try expect_date_time(rt, test_runtime.call(rt, to_date_time, edge, &.{text(rt, "00:00:01")}), "-271821-04-19T00:00:01");
    const now = try test_runtime.call_value(rt, "Temporal.Now.plainDateTimeISO", undefined_value, &.{text(rt, "UTC")});
    try std.testing.expect(temporal_plain_date_time.date_time_of(now).date.year >= 2024);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Now.plainDateTimeISO", undefined_value, &.{text(rt, "Mars")}), "RangeError");
}
