//
// Tests for temporal-plain-month-day.zig: Temporal.PlainMonthDay's helpers, constructor, from,
// getters and methods, and PlainDate.prototype.toPlainMonthDay, through the shared test
// runtime. The expected strings are node 26's.
//

const std = @import("std");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_plain_month_day = @import("temporal-plain-month-day.zig");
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

fn expect_string(rt: *Runtime, outcome: test_runtime.Outcome, comptime class: []const u8, expected: []const u8) !void {
    const value = try value_of(outcome);
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal." ++ class ++ ".prototype.toString", value, &.{}), expected);
}

fn from(rt: *Runtime, item: Value, options: Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.PlainMonthDay.from", undefined_value, &.{ item, options });
}

fn method(rt: *Runtime, comptime name: []const u8, this: Value, arguments: []const Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.PlainMonthDay.prototype." ++ name, this, arguments);
}

fn construct(rt: *Runtime, arguments: []const Value) test_runtime.Outcome {
    return test_runtime.construct(rt, "Temporal.PlainMonthDay", arguments);
}

test "the checking year" {
    try std.testing.expectEqual(@as(i64, 1972), temporal_plain_month_day.checking_year(null));
    try std.testing.expectEqual(@as(i64, 1972), temporal_plain_month_day.checking_year(2024));
    try std.testing.expectEqual(@as(i64, 1971), temporal_plain_month_day.checking_year(2023));
    try std.testing.expectEqual(@as(i64, 1971), temporal_plain_month_day.checking_year(1e300));
}

test "the constructor and from" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_string(rt, construct(rt, &.{ number(2), number(29) }), "PlainMonthDay", "02-29");
    try test_runtime.expect_thrown(rt, construct(rt, &.{ number(2), number(30) }), "RangeError");
    try test_runtime.expect_thrown(rt, construct(rt, &.{ number(2), number(29), text(rt, "iso8601"), number(2023) }), "RangeError");
    try test_runtime.expect_thrown(rt, construct(rt, &.{ number(4), number(18), text(rt, "iso8601"), number(-271821) }), "RangeError");
    try expect_string(rt, construct(rt, &.{ number(4), number(19), text(rt, "iso8601"), number(-271821) }), "PlainMonthDay", "04-19");
    try test_runtime.expect_thrown(rt, construct(rt, &.{ number(1), number(1), number(5) }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainMonthDay", undefined_value, &.{}), "TypeError");
    try expect_string(rt, from(rt, object_with(rt, &.{ .{ "month", number(2) }, .{ "day", number(30) } }), undefined_value), "PlainMonthDay", "02-29");
    try expect_string(rt, from(rt, object_with(rt, &.{ .{ "month", number(2) }, .{ "day", number(29) }, .{ "year", number(2023) } }), undefined_value), "PlainMonthDay", "02-28");
    const reject = object_with(rt, &.{.{ "overflow", text(rt, "reject") }});
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "month", number(2) }, .{ "day", number(29) }, .{ "year", number(2023) } }), reject), "RangeError");
    try expect_string(rt, from(rt, object_with(rt, &.{ .{ "monthCode", text(rt, "M03") }, .{ "day", number(1) }, .{ "calendar", text(rt, "iso8601") } }), undefined_value), "PlainMonthDay", "03-01");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{.{ "month", number(1) }}), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{.{ "day", number(1) }}), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, number(5), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2023-02-29"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "02-29[u-ca=gregory]"), undefined_value), "RangeError");
    try expect_string(rt, from(rt, text(rt, "2024-07-04"), undefined_value), "PlainMonthDay", "07-04");
    const date_time = try value_of(test_runtime.call(rt, "Temporal.PlainDateTime.from", undefined_value, &.{text(rt, "2023-08-09T10:00")}));
    try expect_string(rt, from(rt, date_time, undefined_value), "PlainMonthDay", "08-09");
    const date = try value_of(test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "2024-03-09")}));
    try expect_string(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toPlainMonthDay", date, &.{}), "PlainMonthDay", "03-09");
    const sample = try value_of(from(rt, text(rt, "02-29"), undefined_value));
    try expect_string(rt, from(rt, sample, reject), "PlainMonthDay", "02-29");
}

test "the getters, equals, with and toPlainDate" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const sample = try value_of(from(rt, text(rt, "02-29"), undefined_value));
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Temporal.PlainMonthDay.prototype.monthCode", sample), "M02");
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Temporal.PlainMonthDay.prototype.day", sample), 29);
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Temporal.PlainMonthDay.prototype.calendarId", sample), "iso8601");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Temporal.PlainMonthDay.prototype.day", number(1)), "TypeError");
    try test_runtime.expect_value(method(rt, "equals", sample, &.{text(rt, "02-29")}), value_module.true_value);
    const other_year = try value_of(construct(rt, &.{ number(2), number(29), text(rt, "iso8601"), number(2000) }));
    try test_runtime.expect_value(method(rt, "equals", sample, &.{other_year}), value_module.false_value);
    try expect_string(rt, method(rt, "with", sample, &.{object_with(rt, &.{.{ "day", number(1) }})}), "PlainMonthDay", "02-01");
    try expect_string(rt, method(rt, "with", sample, &.{object_with(rt, &.{.{ "year", number(2023) }})}), "PlainMonthDay", "02-28");
    try expect_string(rt, method(rt, "with", sample, &.{object_with(rt, &.{.{ "monthCode", text(rt, "M04") }})}), "PlainMonthDay", "04-29");
    try test_runtime.expect_thrown(rt, method(rt, "with", sample, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", sample, &.{sample}), "TypeError");
    try expect_string(rt, method(rt, "toPlainDate", sample, &.{object_with(rt, &.{.{ "year", number(2023) }})}), "PlainDate", "2023-02-28");
    try expect_string(rt, method(rt, "toPlainDate", sample, &.{object_with(rt, &.{.{ "year", number(2024) }})}), "PlainDate", "2024-02-29");
    try test_runtime.expect_thrown(rt, method(rt, "toPlainDate", sample, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toPlainDate", sample, &.{number(5)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toPlainDate", sample, &.{object_with(rt, &.{.{ "year", number(275761) }})}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "toPlainDate", sample, &.{object_with(rt, &.{.{ "year", number(1e10) }})}), "RangeError");
}

test "the strings" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const sample = try value_of(from(rt, text(rt, "02-29"), undefined_value));
    try test_runtime.expect_text(rt, method(rt, "toJSON", sample, &.{}), "02-29");
    try test_runtime.expect_text(rt, method(rt, "toString", sample, &.{object_with(rt, &.{.{ "calendarName", text(rt, "always") }})}), "1972-02-29[u-ca=iso8601]");
    try test_runtime.expect_text(rt, method(rt, "toString", sample, &.{object_with(rt, &.{.{ "calendarName", text(rt, "never") }})}), "02-29");
    try test_runtime.expect_thrown(rt, method(rt, "toString", sample, &.{object_with(rt, &.{.{ "calendarName", text(rt, "sometimes") }})}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "valueOf", sample, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", sample, &.{}), "RangeError");
}

test "toLocaleString writes the fields a month-day has with the iso8601 calendar" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const sample = try value_of(construct(rt, &.{ number(3), number(5) }));
    const iso = text(rt, "iso8601");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{.{ "calendar", iso }}) }), "03-05");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{ .{ "calendar", iso }, .{ "dateStyle", text(rt, "medium") } }) }), "Mar 5");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{ .{ "calendar", iso }, .{ "day", text(rt, "numeric") } }) }), "5");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{ .{ "calendar", iso }, .{ "year", text(rt, "numeric") } }) }), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", sample, &.{ text(rt, "en"), object_with(rt, &.{ .{ "calendar", iso }, .{ "timeStyle", text(rt, "short") } }) }), "TypeError");
}
