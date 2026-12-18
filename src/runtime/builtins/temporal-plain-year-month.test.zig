//
// Tests for temporal-plain-year-month.zig: Temporal.PlainYearMonth's helpers, constructor,
// statics, getters and methods, and PlainDate.prototype.toPlainYearMonth, through the shared
// test runtime. The expected strings are node 26's.
//

const std = @import("std");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_plain_year_month = @import("temporal-plain-year-month.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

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

//
// The outcome's string through its own toString, which picks the class's method.
//
fn expect_string(rt: *Runtime, outcome: test_runtime.Outcome, comptime class: []const u8, expected: []const u8) !void {
    const value = try value_of(outcome);
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal." ++ class ++ ".prototype.toString", value, &.{}), expected);
}

fn from(rt: *Runtime, item: Value, options: Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.PlainYearMonth.from", undefined_value, &.{ item, options });
}

fn method(rt: *Runtime, comptime name: []const u8, this: Value, arguments: []const Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.PlainYearMonth.prototype." ++ name, this, arguments);
}

fn construct(rt: *Runtime, arguments: []const Value) test_runtime.Outcome {
    return test_runtime.construct(rt, "Temporal.PlainYearMonth", arguments);
}

test "the year-month limits" {
    try std.testing.expect(temporal_plain_year_month.is_within_limits(2024, 2));
    try std.testing.expect(temporal_plain_year_month.is_within_limits(-271821, 4));
    try std.testing.expect(!temporal_plain_year_month.is_within_limits(-271821, 3));
    try std.testing.expect(temporal_plain_year_month.is_within_limits(275760, 9));
    try std.testing.expect(!temporal_plain_year_month.is_within_limits(275760, 10));
}

test "the constructor, from and compare" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_string(rt, construct(rt, &.{ number(2024), number(2) }), "PlainYearMonth", "2024-02");
    const with_day = try value_of(construct(rt, &.{ number(2024), number(2), text(rt, "iso8601"), number(15) }));
    try test_runtime.expect_text(rt, method(rt, "toString", with_day, &.{object_with(rt, &.{.{ "calendarName", text(rt, "always") }})}), "2024-02-15[u-ca=iso8601]");
    try test_runtime.expect_thrown(rt, construct(rt, &.{ number(2024), number(13) }), "RangeError");
    try test_runtime.expect_thrown(rt, construct(rt, &.{ number(275760), number(10) }), "RangeError");
    try test_runtime.expect_thrown(rt, construct(rt, &.{ number(2024), number(1), number(5) }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainYearMonth", undefined_value, &.{}), "TypeError");
    try expect_string(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(13) } }), undefined_value), "PlainYearMonth", "2024-12");
    try expect_string(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "monthCode", text(rt, "M05") } }), undefined_value), "PlainYearMonth", "2024-05");
    const reject = object_with(rt, &.{.{ "overflow", text(rt, "reject") }});
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(13) } }), reject), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{.{ "month", number(1) }}), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{.{ "year", number(1) }}), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(-271821) }, .{ "month", number(3) } }), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(1e10) }, .{ "month", number(3) } }), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, number(5), undefined_value), "TypeError");
    try expect_string(rt, from(rt, text(rt, "2024-02-15"), undefined_value), "PlainYearMonth", "2024-02");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2024-02[u-ca=gregory]"), undefined_value), "RangeError");
    const date = try value_of(test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "2024-03-09")}));
    try expect_string(rt, from(rt, date, undefined_value), "PlainYearMonth", "2024-03");
    try expect_string(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toPlainYearMonth", date, &.{}), "PlainYearMonth", "2024-03");
    const sample = try value_of(from(rt, text(rt, "2024-02"), undefined_value));
    try expect_string(rt, from(rt, sample, reject), "PlainYearMonth", "2024-02");
    const compare = "Temporal.PlainYearMonth.compare";
    try test_runtime.expect_number(test_runtime.call(rt, compare, undefined_value, &.{ sample, text(rt, "2024-03") }), -1);
    try test_runtime.expect_number(test_runtime.call(rt, compare, undefined_value, &.{ text(rt, "2024-03"), sample }), 1);
    try test_runtime.expect_value(method(rt, "equals", sample, &.{text(rt, "2024-02")}), value_module.true_value);
    try test_runtime.expect_value(method(rt, "equals", sample, &.{with_day}), value_module.false_value);
}

test "the getters, with, add and subtract" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const sample = try value_of(from(rt, text(rt, "2024-02"), undefined_value));
    const names = [_][]const u8{ "year", "month", "daysInMonth", "daysInYear", "monthsInYear" };
    const expected = [_]f64{ 2024, 2, 29, 366, 12 };
    inline for (names, 0..) |name, index| {
        try test_runtime.expect_number(test_runtime.call_getter(rt, "Temporal.PlainYearMonth.prototype." ++ name, sample), expected[index]);
    }
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Temporal.PlainYearMonth.prototype.monthCode", sample), "M02");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Temporal.PlainYearMonth.prototype.calendarId", sample), "iso8601");
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Temporal.PlainYearMonth.prototype.inLeapYear", sample), value_module.true_value);
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Temporal.PlainYearMonth.prototype.era", sample), undefined_value);
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Temporal.PlainYearMonth.prototype.year", number(1)), "TypeError");
    try expect_string(rt, method(rt, "with", sample, &.{object_with(rt, &.{.{ "month", number(5) }})}), "PlainYearMonth", "2024-05");
    try expect_string(rt, method(rt, "with", sample, &.{object_with(rt, &.{ .{ "year", number(2025) }, .{ "day", number(3) } })}), "PlainYearMonth", "2025-02");
    try test_runtime.expect_thrown(rt, method(rt, "with", sample, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", sample, &.{sample}), "TypeError");
    try expect_string(rt, method(rt, "add", sample, &.{text(rt, "P1Y1M")}), "PlainYearMonth", "2025-03");
    try expect_string(rt, method(rt, "subtract", sample, &.{object_with(rt, &.{.{ "months", number(3) }})}), "PlainYearMonth", "2023-11");
    try test_runtime.expect_thrown(rt, method(rt, "add", sample, &.{text(rt, "P1D")}), "RangeError");
    const low = try value_of(from(rt, text(rt, "-271821-05"), undefined_value));
    try test_runtime.expect_thrown(rt, method(rt, "subtract", low, &.{text(rt, "P1M")}), "RangeError");
    const high = try value_of(from(rt, text(rt, "+275760-09"), undefined_value));
    try test_runtime.expect_thrown(rt, method(rt, "add", high, &.{text(rt, "P1M")}), "RangeError");
}

test "until, since, toPlainDate and the strings" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const sample = try value_of(from(rt, text(rt, "2024-02"), undefined_value));
    const other = text(rt, "2026-07");
    try expect_string(rt, method(rt, "until", sample, &.{other}), "Duration", "P2Y5M");
    // The same month gives a zero duration, even at the latest month, whose first day the
    // difference could not otherwise step past.
    try expect_string(rt, method(rt, "until", sample, &.{text(rt, "2024-02")}), "Duration", "PT0S");
    const latest = try value_of(from(rt, text(rt, "+275760-09"), undefined_value));
    try expect_string(rt, method(rt, "until", latest, &.{text(rt, "+275760-09")}), "Duration", "PT0S");
    try expect_string(rt, method(rt, "since", sample, &.{ other, object_with(rt, &.{.{ "largestUnit", text(rt, "month") }}) }), "Duration", "-P29M");
    try expect_string(rt, method(rt, "until", sample, &.{ other, object_with(rt, &.{ .{ "smallestUnit", text(rt, "year") }, .{ "roundingMode", text(rt, "ceil") } }) }), "Duration", "P3Y");
    try test_runtime.expect_thrown(rt, method(rt, "until", sample, &.{ other, object_with(rt, &.{.{ "largestUnit", text(rt, "day") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "until", sample, &.{ other, object_with(rt, &.{.{ "smallestUnit", text(rt, "hour") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "until", sample, &.{ other, object_with(rt, &.{.{ "roundingIncrement", number(2e9) }}) }), "RangeError");
    try expect_string(rt, method(rt, "toPlainDate", sample, &.{object_with(rt, &.{.{ "day", number(31) }})}), "PlainDate", "2024-02-29");
    try test_runtime.expect_thrown(rt, method(rt, "toPlainDate", sample, &.{number(5)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toPlainDate", sample, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_text(rt, method(rt, "toJSON", sample, &.{}), "2024-02");
    try test_runtime.expect_text(rt, method(rt, "toString", sample, &.{object_with(rt, &.{.{ "calendarName", text(rt, "critical") }})}), "2024-02-01[!u-ca=iso8601]");
    try test_runtime.expect_text(rt, method(rt, "toString", sample, &.{object_with(rt, &.{.{ "calendarName", text(rt, "never") }})}), "2024-02");
    try test_runtime.expect_thrown(rt, method(rt, "valueOf", sample, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en-US"), object_with(rt, &.{.{ "timeStyle", text(rt, "short") }}) }), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", sample, &.{}), "RangeError");
}

test "toLocaleString writes the fields a year-month has with the iso8601 calendar" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const sample = try value_of(construct(rt, &.{ number(2024), number(3) }));
    const iso = text(rt, "iso8601");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{.{ "calendar", iso }}) }), "2024-03");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{ .{ "calendar", iso }, .{ "dateStyle", text(rt, "full") } }) }), "2024 March");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{ .{ "calendar", iso }, .{ "month", text(rt, "short") }, .{ "day", text(rt, "2-digit") } }) }), "Mar");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", sample, &.{text(rt, "en-u-ca-iso8601")}), "2024-03");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{.{ "calendar", text(rt, "gregory") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{ .{ "calendar", iso }, .{ "day", text(rt, "numeric") } }) }), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{ .{ "calendar", iso }, .{ "hour", text(rt, "numeric") } }) }), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{ .{ "calendar", iso }, .{ "weekday", text(rt, "long") } }) }), "TypeError");
}
