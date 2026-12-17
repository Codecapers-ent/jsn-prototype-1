//
// Tests for temporal-plain-date.zig: Temporal.PlainDate's constructor, statics, getters and
// methods, through the shared test runtime. The expected strings and numbers are node 26's.
//

const std = @import("std");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_plain_date = @import("temporal-plain-date.zig");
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

fn from(rt: *Runtime, item: Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{item});
}

fn expect_string(rt: *Runtime, outcome: test_runtime.Outcome, expected: []const u8) !void {
    const value = switch (outcome) {
        .value => |found| found,
        .thrown => return error.TestUnexpectedResult,
    };
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toString", value, &.{}), expected);
}

fn expect_duration(rt: *Runtime, outcome: test_runtime.Outcome, expected: []const u8) !void {
    const value = switch (outcome) {
        .value => |found| found,
        .thrown => return error.TestUnexpectedResult,
    };
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", value, &.{}), expected);
}

test "the constructor, from and compare" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_string(rt, test_runtime.construct(rt, "Temporal.PlainDate", &.{ number(2024.7), number(1.9), number(1.2) }), "2024-01-01");
    try expect_string(rt, test_runtime.construct(rt, "Temporal.PlainDate", &.{ number(-5), number(1), number(1) }), "-000005-01-01");
    try expect_string(rt, test_runtime.construct(rt, "Temporal.PlainDate", &.{ number(2024), number(2), number(29), text(rt, "ISO8601") }), "2024-02-29");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDate", &.{ number(2024), number(2), number(30) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDate", &.{ number(275760), number(9), number(14) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDate", &.{ number(1e10), number(1), number(1) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDate", &.{ number(2024), number(1), number(1), number(5) }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDate", &.{ number(2024), number(1), number(1), text(rt, "gregory") }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.PlainDate", &.{ number(2024), number(1), number(1), text(rt, "foo") }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate", undefined_value, &.{}), "TypeError");

    try expect_string(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(2) }, .{ "day", number(30) } })), "2024-02-29");
    try expect_string(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "monthCode", text(rt, "M02") }, .{ "day", number(3) }, .{ "calendar", text(rt, "2024-01-01") } })), "2024-02-03");
    try expect_string(rt, from(rt, text(rt, "2024-01-05T10:00[UTC][u-ca=iso8601]")), "2024-01-05");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "monthCode", text(rt, "M13") }, .{ "day", number(3) } })), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "monthCode", text(rt, "M01L") }, .{ "day", number(3) } })), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "monthCode", text(rt, "M1") }, .{ "day", number(3) } })), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "monthCode", number(1) }, .{ "day", number(3) } })), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "monthCode", text(rt, "M02") }, .{ "month", number(3) }, .{ "day", number(3) } })), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "day", number(3) } })), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(0) }, .{ "day", number(3) } })), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(1e10) }, .{ "month", number(1) }, .{ "day", number(3) } })), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(1) }, .{ "day", number(3) }, .{ "calendar", number(5) } })), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2024-01-05[u-ca=gregory]")), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "-271821-04-18")), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2024-01-05T10:00Z")), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, number(5)), "TypeError");
    const reject = object_with(rt, &.{.{ "overflow", text(rt, "reject") }});
    const late = object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(2) }, .{ "day", number(30) } });
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{ late, reject }), "RangeError");
    const thirteenth = object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(13) }, .{ "day", number(1) } });
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{ thirteenth, reject }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{ late, number(5) }), "TypeError");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.PlainDate.compare", undefined_value, &.{ text(rt, "2024-01-01"), text(rt, "2024-01-02") }), -1);
}

test "the getters" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const value = try test_runtime.call_value(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "2024-12-30")});
    try std.testing.expectEqual(@as(u8, 30), temporal_plain_date.date_of(value).day);
    const prototype = "Temporal.PlainDate.prototype.";
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, prototype ++ "calendarId", value), "iso8601");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, prototype ++ "monthCode", value), "M12");
    try test_runtime.expect_value(test_runtime.call_getter(rt, prototype ++ "era", value), undefined_value);
    try test_runtime.expect_value(test_runtime.call_getter(rt, prototype ++ "eraYear", value), undefined_value);
    try test_runtime.expect_value(test_runtime.call_getter(rt, prototype ++ "inLeapYear", value), value_module.true_value);
    const numbers = .{
        .{ "year", 2024 },      .{ "month", 12 },       .{ "day", 30 },         .{ "dayOfWeek", 1 },
        .{ "dayOfYear", 365 },  .{ "weekOfYear", 1 },   .{ "yearOfWeek", 2025 }, .{ "daysInWeek", 7 },
        .{ "daysInMonth", 31 }, .{ "daysInYear", 366 }, .{ "monthsInYear", 12 },
    };
    inline for (numbers) |entry| {
        try test_runtime.expect_number(test_runtime.call_getter(rt, prototype ++ entry[0], value), entry[1]);
    }
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, prototype ++ "year", object.create_plain_object(rt)), "TypeError");
}

test "arithmetic and differences" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const value = try test_runtime.call_value(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "2024-01-31")});
    const month = object_with(rt, &.{.{ "months", number(1) }});
    try expect_string(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.add", value, &.{month}), "2024-02-29");
    try expect_string(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.add", value, &.{text(rt, "PT25H")}), "2024-02-01");
    try expect_string(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.subtract", value, &.{text(rt, "P1Y3D")}), "2023-01-28");
    const reject = object_with(rt, &.{.{ "overflow", text(rt, "reject") }});
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.add", value, &.{ month, reject }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.add", value, &.{text(rt, "P1000000Y")}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.add", value, &.{}), "TypeError");

    const later = text(rt, "2025-03-20");
    const until = "Temporal.PlainDate.prototype.until";
    try expect_duration(rt, test_runtime.call(rt, until, value, &.{later}), "P414D");
    try expect_duration(rt, test_runtime.call(rt, until, value, &.{ later, object_with(rt, &.{.{ "largestUnit", text(rt, "year") }}) }), "P1Y1M20D");
    try expect_duration(rt, test_runtime.call(rt, until, value, &.{ later, object_with(rt, &.{ .{ "smallestUnit", text(rt, "month") }, .{ "roundingMode", text(rt, "halfExpand") } }) }), "P14M");
    try expect_duration(rt, test_runtime.call(rt, until, value, &.{ later, object_with(rt, &.{.{ "largestUnit", text(rt, "auto") }}) }), "P414D");
    try expect_duration(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.since", value, &.{ later, object_with(rt, &.{ .{ "smallestUnit", text(rt, "week") }, .{ "roundingMode", text(rt, "ceil") } }) }), "-P59W");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, until, value, &.{ later, object_with(rt, &.{.{ "smallestUnit", text(rt, "hour") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, until, value, &.{ later, object_with(rt, &.{.{ "smallestUnit", text(rt, "auto") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, until, value, &.{ later, object_with(rt, &.{.{ "largestUnit", text(rt, "hour") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, until, value, &.{ later, object_with(rt, &.{ .{ "largestUnit", text(rt, "day") }, .{ "smallestUnit", text(rt, "month") } }) }), "RangeError");
    try test_runtime.expect_value(test_runtime.call(rt, "Temporal.PlainDate.prototype.equals", value, &.{text(rt, "2024-01-31")}), value_module.true_value);
    try test_runtime.expect_value(test_runtime.call(rt, "Temporal.PlainDate.prototype.equals", value, &.{text(rt, "2024-02-01")}), value_module.false_value);
}

test "with, withCalendar and the strings" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const value = try test_runtime.call_value(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "2024-12-30")});
    const with = "Temporal.PlainDate.prototype.with";
    try expect_string(rt, test_runtime.call(rt, with, value, &.{object_with(rt, &.{ .{ "day", number(31) }, .{ "month", number(2) } })}), "2024-02-29");
    try expect_string(rt, test_runtime.call(rt, with, value, &.{object_with(rt, &.{.{ "monthCode", text(rt, "M03") }})}), "2024-03-30");
    try expect_string(rt, test_runtime.call(rt, with, value, &.{object_with(rt, &.{.{ "year", number(2023) }})}), "2023-12-30");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, with, value, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, with, value, &.{text(rt, "2024-01-01")}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, with, value, &.{value}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, with, value, &.{object_with(rt, &.{.{ "calendar", text(rt, "iso8601") }})}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, with, value, &.{object_with(rt, &.{.{ "timeZone", text(rt, "UTC") }})}), "TypeError");
    const with_calendar = "Temporal.PlainDate.prototype.withCalendar";
    try expect_string(rt, test_runtime.call(rt, with_calendar, value, &.{text(rt, "2024-01-01[u-ca=iso8601]")}), "2024-12-30");
    try expect_string(rt, test_runtime.call(rt, with_calendar, value, &.{value}), "2024-12-30");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, with_calendar, value, &.{text(rt, "gregory")}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, with_calendar, value, &.{text(rt, "2024-01-01[u-ca=gregory]")}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, with_calendar, value, &.{text(rt, "foo")}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, with_calendar, value, &.{}), "TypeError");

    const to_string = "Temporal.PlainDate.prototype.toString";
    try test_runtime.expect_text(rt, test_runtime.call(rt, to_string, value, &.{object_with(rt, &.{.{ "calendarName", text(rt, "always") }})}), "2024-12-30[u-ca=iso8601]");
    try test_runtime.expect_text(rt, test_runtime.call(rt, to_string, value, &.{object_with(rt, &.{.{ "calendarName", text(rt, "critical") }})}), "2024-12-30[!u-ca=iso8601]");
    try test_runtime.expect_text(rt, test_runtime.call(rt, to_string, value, &.{object_with(rt, &.{.{ "calendarName", text(rt, "never") }})}), "2024-12-30");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, to_string, value, &.{object_with(rt, &.{.{ "calendarName", text(rt, "x") }})}), "RangeError");
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toJSON", value, &.{}), "2024-12-30");
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toLocaleString", value, &.{text(rt, "en-US")}), "12/30/2024");
    const tokyo = object_with(rt, &.{.{ "timeZone", text(rt, "Asia/Tokyo") }});
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toLocaleString", value, &.{ text(rt, "en-US"), tokyo }), "12/30/2024");
    const hour = object_with(rt, &.{.{ "hour", text(rt, "numeric") }});
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toLocaleString", value, &.{ text(rt, "en-US"), hour }), "TypeError");
    const style = object_with(rt, &.{.{ "timeStyle", text(rt, "short") }});
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toLocaleString", value, &.{ text(rt, "en-US"), style }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.valueOf", value, &.{}), "TypeError");
}

test "Temporal.Now.plainDateISO" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const today = try test_runtime.call_value(rt, "Temporal.Now.plainDateISO", undefined_value, &.{text(rt, "UTC")});
    try std.testing.expect(temporal_plain_date.date_of(today).year >= 2024);
    const local = try test_runtime.call_value(rt, "Temporal.Now.plainDateISO", undefined_value, &.{});
    try std.testing.expect(temporal_plain_date.date_of(local).year >= 2024);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Now.plainDateISO", undefined_value, &.{text(rt, "Mars")}), "RangeError");
}
