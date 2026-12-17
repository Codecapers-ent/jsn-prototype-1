//
// Tests for temporal-zoned-date-time.zig: Temporal.ZonedDateTime's helpers, constructor,
// statics, getters and methods, and the conversions to it from PlainDate, PlainDateTime,
// Instant and Temporal.Now, through the shared test runtime. The expected strings are node 26's.
//

const std = @import("std");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_instant = @import("temporal-instant.zig");
const temporal_iso = @import("../temporal-iso.zig");
const test_runtime = @import("../test-runtime.zig");
const time_zone = @import("temporal-time-zone.zig");
const value_module = @import("../value.zig");
const zoned_module = @import("temporal-zoned-date-time.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;
const hour: i128 = 3_600_000_000_000;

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

fn expect_string(rt: *Runtime, comptime class: []const u8, outcome: test_runtime.Outcome, expected: []const u8) !void {
    const value = try value_of(outcome);
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal." ++ class ++ ".prototype.toString", value, &.{}), expected);
}

fn expect_zoned(rt: *Runtime, outcome: test_runtime.Outcome, expected: []const u8) !void {
    return expect_string(rt, "ZonedDateTime", outcome, expected);
}

fn from(rt: *Runtime, item: Value, options: Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.ZonedDateTime.from", undefined_value, &.{ item, options });
}

fn method(rt: *Runtime, comptime name: []const u8, this: Value, arguments: []const Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Temporal.ZonedDateTime.prototype." ++ name, this, arguments);
}

fn getter(rt: *Runtime, comptime name: []const u8, this: Value) test_runtime.Outcome {
    return test_runtime.call_getter(rt, "Temporal.ZonedDateTime.prototype." ++ name, this);
}

fn sample(rt: *Runtime) !Value {
    return value_of(from(rt, text(rt, "2024-03-31T00:30+00:00[Europe/London]"), undefined_value));
}

fn later_sample(rt: *Runtime) !Value {
    return value_of(from(rt, text(rt, "2024-11-03T09:15:30.5+00:00[Europe/London]"), undefined_value));
}

fn exact_offset(offset: i128) []const u8 {
    const buffer = struct {
        var bytes: [32]u8 = undefined;
    };
    var writer: std.Io.Writer = .fixed(&buffer.bytes);
    zoned_module.write_exact_offset(&writer, offset) catch unreachable;
    return writer.buffered();
}

test "the helpers" {
    try std.testing.expectEqualStrings("+00:00", exact_offset(0));
    try std.testing.expectEqualStrings("-00:01:15", exact_offset(-75_000_000_000));
    try std.testing.expectEqualStrings("+05:30:00.5", exact_offset(19_800_500_000_000));
    const london = time_zone.from_text("Europe/London").?;
    const date = temporal_iso.Date{ .year = 2024, .month = 3, .day = 31 };
    const midnight = temporal_iso.epoch_of_date_time(.{ .date = date, .time = .{} });
    const bounds = try zoned_module.day_length(.{ .epoch = midnight, .zone = london });
    try std.testing.expectEqual(@as(i128, 23) * hour, bounds.end - bounds.start);
    const gap = zoned_module.Wall{ .date = date, .time = .{ .hour = 1, .minute = 30 } };
    try std.testing.expectEqual(midnight + hour + hour / 2, try zoned_module.interpret(london, gap, .compatible, .prefer));
    try std.testing.expectEqual(midnight, try zoned_module.interpret(london, .{ .date = date, .time = null }, .compatible, .reject));
    const written = zoned_module.Wall{ .date = date, .time = .{ .hour = 3 }, .offset = @intCast(hour * 5) };
    try std.testing.expectError(error.OffsetMismatch, zoned_module.interpret(london, written, .compatible, .reject));
    try std.testing.expectEqual(midnight - 2 * hour, try zoned_module.interpret(london, written, .compatible, .use));
    try std.testing.expectEqual(midnight + 2 * hour, try zoned_module.interpret(london, written, .compatible, .ignore));
    try std.testing.expectEqual(midnight + 2 * hour, try zoned_module.interpret(london, written, .compatible, .prefer));
    // London's offset in 1800 was -00:01:15, which a string written to the minute matches.
    const old_date = temporal_iso.Date{ .year = 1800, .month = 1, .day = 1 };
    const old_local = temporal_iso.epoch_of_date_time(.{ .date = old_date, .time = .{} });
    const near = zoned_module.Wall{ .date = old_date, .time = .{}, .offset = -60_000_000_000, .match_minutes = true };
    try std.testing.expectEqual(old_local + 75_000_000_000, try zoned_module.interpret(london, near, .compatible, .reject));
    var strict = near;
    strict.match_minutes = false;
    try std.testing.expectError(error.OffsetMismatch, zoned_module.interpret(london, strict, .compatible, .reject));
    const exact = zoned_module.Wall{ .date = date, .time = .{}, .is_exact = true };
    try std.testing.expectEqual(midnight, try zoned_module.interpret(london, exact, .compatible, .reject));
    const far = zoned_module.Wall{ .date = .{ .year = 275760, .month = 9, .day = 14 }, .time = .{}, .is_exact = true };
    try std.testing.expectError(error.DayRange, zoned_module.interpret(london, far, .compatible, .reject));
    const edge = zoned_module.Wall{ .date = .{ .year = 275760, .month = 9, .day = 13 }, .time = .{ .nanosecond = 1 }, .is_exact = true };
    try std.testing.expectError(error.EpochRange, zoned_module.interpret(london, edge, .compatible, .reject));
    const same = try zoned_module.difference_zoned(.{ .epoch = 5, .zone = london }, .{ .epoch = 5, .zone = london }, .day);
    try std.testing.expectEqual(@as(i128, 0), same.time);
    const short = try zoned_module.difference_zoned(.{ .epoch = midnight, .zone = london }, .{ .epoch = midnight + 5 * hour, .zone = london }, .day);
    try std.testing.expectEqual(5 * hour, short.time);
    const back = try zoned_module.difference_zoned(.{ .epoch = midnight + 30 * hour, .zone = london }, .{ .epoch = midnight + 2 * hour, .zone = london }, .day);
    try std.testing.expectEqual(@as(i64, -1), back.date.days);
    try std.testing.expectEqual(@as(i128, -4) * hour, back.time);
    switch (zoned_module.intl_zone_of(.{ .offset = 90 })) {
        .offset => |minutes| try std.testing.expectEqual(@as(i32, 90), minutes),
        else => return error.TestUnexpectedResult,
    }
}

test "the constructor, from and compare" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const zero = temporal_instant.bigint_of(rt, 0);
    try expect_zoned(rt, test_runtime.construct(rt, "Temporal.ZonedDateTime", &.{ zero, text(rt, "+05:30") }), "1970-01-01T05:30:00+05:30[+05:30]");
    try expect_zoned(rt, test_runtime.construct(rt, "Temporal.ZonedDateTime", &.{ zero, text(rt, "UTC"), text(rt, "iso8601") }), "1970-01-01T00:00:00+00:00[UTC]");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.ZonedDateTime", &.{ zero, number(1) }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.ZonedDateTime", &.{ zero, text(rt, "Mars/Olympus") }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.ZonedDateTime", &.{ zero, text(rt, "UTC"), number(1) }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.ZonedDateTime", &.{ zero, text(rt, "UTC"), text(rt, "gregory") }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Temporal.ZonedDateTime", &.{ temporal_instant.bigint_of(rt, 8_640_000_000_000_000_000_001), text(rt, "UTC") }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.ZonedDateTime", undefined_value, &.{ zero, text(rt, "UTC") }), "TypeError");
    try expect_zoned(rt, from(rt, text(rt, "2024-03-31T01:30[Europe/London]"), undefined_value), "2024-03-31T02:30:00+01:00[Europe/London]");
    try expect_zoned(rt, from(rt, text(rt, "2024-10-27T01:30[Europe/London]"), object_with(rt, &.{.{ "disambiguation", text(rt, "later") }})), "2024-10-27T01:30:00+00:00[Europe/London]");
    try expect_zoned(rt, from(rt, text(rt, "2024-01-01[Asia/Tokyo]"), undefined_value), "2024-01-01T00:00:00+09:00[Asia/Tokyo]");
    try expect_zoned(rt, from(rt, text(rt, "2024-01-01T00:00Z[Asia/Tokyo]"), undefined_value), "2024-01-01T09:00:00+09:00[Asia/Tokyo]");
    try expect_zoned(rt, from(rt, text(rt, "2024-01-01T00:00+01:00[Europe/London]"), object_with(rt, &.{.{ "offset", text(rt, "use") }})), "2023-12-31T23:00:00+00:00[Europe/London]");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2024-01-01T00:00+01:00[Europe/London]"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2024-01-01T00:00[Mars/Olympus]"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2024-01-01T00:00[UTC][u-ca=gregory]"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "-271821-04-18T00:00[UTC]"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, text(rt, "2024-01-01T00:00"), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, number(5), undefined_value), "TypeError");
    const fields = [_]struct { []const u8, Value }{ .{ "year", number(2024) }, .{ "month", number(3) }, .{ "day", number(31) }, .{ "hour", number(1) }, .{ "minute", number(30) }, .{ "timeZone", text(rt, "Europe/London") } };
    try expect_zoned(rt, from(rt, object_with(rt, &fields), undefined_value), "2024-03-31T02:30:00+01:00[Europe/London]");
    try expect_zoned(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "monthCode", text(rt, "M01") }, .{ "day", number(1) }, .{ "hour", number(25) }, .{ "offset", text(rt, "+00:00") }, .{ "timeZone", text(rt, "UTC") }, .{ "calendar", text(rt, "iso8601") } }), undefined_value), "2024-01-01T23:00:00+00:00[UTC]");
    const reject = object_with(rt, &.{.{ "overflow", text(rt, "reject") }});
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(1) }, .{ "day", number(1) }, .{ "hour", number(25) }, .{ "timeZone", text(rt, "UTC") } }), reject), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(1) }, .{ "day", number(1) } }), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "month", number(1) }, .{ "day", number(1) }, .{ "timeZone", text(rt, "UTC") } }), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(1) }, .{ "month", number(1) }, .{ "timeZone", text(rt, "UTC") } }), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(1) }, .{ "day", number(1) }, .{ "timeZone", text(rt, "UTC") } }), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(1) }, .{ "day", number(1) }, .{ "offset", number(5) }, .{ "timeZone", text(rt, "UTC") } }), undefined_value), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(2024) }, .{ "month", number(1) }, .{ "day", number(1) }, .{ "offset", text(rt, "5") }, .{ "timeZone", text(rt, "UTC") } }), undefined_value), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, object_with(rt, &.{ .{ "year", number(300000) }, .{ "month", number(1) }, .{ "day", number(1) }, .{ "timeZone", text(rt, "UTC") } }), undefined_value), "RangeError");
    const london = try sample(rt);
    try expect_zoned(rt, from(rt, london, reject), "2024-03-31T00:30:00+00:00[Europe/London]");
    try test_runtime.expect_thrown(rt, from(rt, london, number(5)), "TypeError");
    try test_runtime.expect_thrown(rt, from(rt, london, object_with(rt, &.{.{ "disambiguation", text(rt, "x") }})), "RangeError");
    try test_runtime.expect_thrown(rt, from(rt, london, object_with(rt, &.{.{ "offset", text(rt, "x") }})), "RangeError");
    const compare = "Temporal.ZonedDateTime.compare";
    try test_runtime.expect_number(test_runtime.call(rt, compare, undefined_value, &.{ london, text(rt, "2024-03-31T00:00Z[UTC]") }), 1);
    try test_runtime.expect_number(test_runtime.call(rt, compare, undefined_value, &.{ text(rt, "2024-03-31T00:00Z[UTC]"), london }), -1);
    try test_runtime.expect_number(test_runtime.call(rt, compare, undefined_value, &.{ london, london }), 0);
    try test_runtime.expect_value(method(rt, "equals", london, &.{london}), value_module.true_value);
    try test_runtime.expect_value(method(rt, "equals", london, &.{text(rt, "2024-03-31T00:30Z[UTC]")}), value_module.false_value);
}

test "the getters" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const london = try sample(rt);
    const names = [_][]const u8{ "year", "month", "day", "hour", "minute", "second", "millisecond", "microsecond", "nanosecond", "dayOfWeek", "dayOfYear", "weekOfYear", "yearOfWeek", "hoursInDay", "daysInWeek", "daysInMonth", "daysInYear", "monthsInYear", "offsetNanoseconds", "epochMilliseconds" };
    const expected = [_]f64{ 2024, 3, 31, 0, 30, 0, 0, 0, 0, 7, 91, 13, 2024, 23, 7, 31, 366, 12, 0, 1711845000000 };
    inline for (names, 0..) |name, index| {
        try test_runtime.expect_number(getter(rt, name, london), expected[index]);
    }
    try test_runtime.expect_text(rt, getter(rt, "monthCode", london), "M03");
    try test_runtime.expect_text(rt, getter(rt, "timeZoneId", london), "Europe/London");
    try test_runtime.expect_text(rt, getter(rt, "calendarId", london), "iso8601");
    try test_runtime.expect_text(rt, getter(rt, "offset", london), "+00:00");
    try test_runtime.expect_value(getter(rt, "inLeapYear", london), value_module.true_value);
    const old = try value_of(test_runtime.construct(rt, "Temporal.ZonedDateTime", &.{ temporal_instant.bigint_of(rt, -5364662400000000000), text(rt, "Europe/London") }));
    try test_runtime.expect_text(rt, getter(rt, "offset", old), "-00:01:15");
    try test_runtime.expect_text(rt, method(rt, "toString", old, &.{}), "1799-12-31T23:58:45-00:01[Europe/London]");
    try test_runtime.expect_thrown(rt, getter(rt, "hour", number(1)), "TypeError");
    try test_runtime.expect_thrown(rt, getter(rt, "year", number(1)), "TypeError");
    try test_runtime.expect_thrown(rt, getter(rt, "epochNanoseconds", number(1)), "TypeError");
}

test "with, withPlainTime, withTimeZone and withCalendar" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const london = try sample(rt);
    try expect_zoned(rt, method(rt, "with", london, &.{object_with(rt, &.{.{ "hour", number(1) }})}), "2024-03-31T02:30:00+01:00[Europe/London]");
    try expect_zoned(rt, method(rt, "with", london, &.{object_with(rt, &.{ .{ "day", number(1) }, .{ "offset", text(rt, "+05:00") } })}), "2024-03-01T00:30:00+00:00[Europe/London]");
    try test_runtime.expect_thrown(rt, method(rt, "with", london, &.{ object_with(rt, &.{ .{ "day", number(1) }, .{ "offset", text(rt, "+05:00") } }), object_with(rt, &.{.{ "offset", text(rt, "reject") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", london, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", london, &.{london}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", london, &.{text(rt, "2024-01-01")}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", london, &.{object_with(rt, &.{.{ "calendar", text(rt, "iso8601") }})}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", london, &.{object_with(rt, &.{.{ "timeZone", text(rt, "UTC") }})}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "with", london, &.{ object_with(rt, &.{.{ "hour", number(1) }}), number(5) }), "TypeError");
    try expect_zoned(rt, method(rt, "withPlainTime", london, &.{}), "2024-03-31T00:00:00+00:00[Europe/London]");
    try expect_zoned(rt, method(rt, "withPlainTime", london, &.{text(rt, "12:00")}), "2024-03-31T12:00:00+01:00[Europe/London]");
    try test_runtime.expect_thrown(rt, method(rt, "withPlainTime", london, &.{number(3)}), "TypeError");
    try expect_zoned(rt, method(rt, "withTimeZone", london, &.{text(rt, "Asia/Tokyo")}), "2024-03-31T09:30:00+09:00[Asia/Tokyo]");
    try test_runtime.expect_thrown(rt, method(rt, "withTimeZone", london, &.{number(3)}), "TypeError");
    try expect_zoned(rt, method(rt, "withCalendar", london, &.{text(rt, "iso8601")}), "2024-03-31T00:30:00+00:00[Europe/London]");
    try test_runtime.expect_thrown(rt, method(rt, "withCalendar", london, &.{undefined_value}), "TypeError");
    try expect_zoned(rt, method(rt, "startOfDay", london, &.{}), "2024-03-31T00:00:00+00:00[Europe/London]");
}

test "add, subtract, until and since" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const london = try sample(rt);
    try expect_zoned(rt, method(rt, "add", london, &.{object_with(rt, &.{.{ "days", number(1) }})}), "2024-04-01T00:30:00+01:00[Europe/London]");
    try expect_zoned(rt, method(rt, "add", london, &.{object_with(rt, &.{.{ "hours", number(24) }})}), "2024-04-01T01:30:00+01:00[Europe/London]");
    try expect_zoned(rt, method(rt, "subtract", london, &.{object_with(rt, &.{ .{ "months", number(1) }, .{ "hours", number(1) } })}), "2024-02-28T23:30:00+00:00[Europe/London]");
    try expect_zoned(rt, method(rt, "add", london, &.{text(rt, "P1Y2M3DT4H")}), "2025-06-03T04:30:00+01:00[Europe/London]");
    try expect_zoned(rt, method(rt, "add", london, &.{object_with(rt, &.{.{ "hours", number(1e9) }})}), "+116103-09-15T17:30:00+01:00[Europe/London]");
    try test_runtime.expect_thrown(rt, method(rt, "add", london, &.{object_with(rt, &.{.{ "years", number(300000) }})}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "add", london, &.{ text(rt, "P1D"), number(5) }), "TypeError");
    const zero = try value_of(test_runtime.construct(rt, "Temporal.ZonedDateTime", &.{ temporal_instant.bigint_of(rt, 0), text(rt, "UTC") }));
    try test_runtime.expect_thrown(rt, method(rt, "subtract", zero, &.{object_with(rt, &.{.{ "days", number(100000001) }})}), "RangeError");
    const edge = try value_of(from(rt, text(rt, "+275760-09-12T12:00[-10:00]"), undefined_value));
    try test_runtime.expect_thrown(rt, method(rt, "add", edge, &.{object_with(rt, &.{.{ "days", number(1) }})}), "RangeError");
    const later = try later_sample(rt);
    const until_name = "until";
    try expect_string(rt, "Duration", method(rt, until_name, london, &.{later}), "PT5216H45M30.5S");
    try expect_string(rt, "Duration", method(rt, "since", london, &.{later}), "-PT5216H45M30.5S");
    try expect_string(rt, "Duration", method(rt, until_name, london, &.{ later, object_with(rt, &.{.{ "largestUnit", text(rt, "year") }}) }), "P7M3DT8H45M30.5S");
    try expect_string(rt, "Duration", method(rt, until_name, london, &.{ later, object_with(rt, &.{.{ "largestUnit", text(rt, "day") }}) }), "P217DT8H45M30.5S");
    try expect_string(rt, "Duration", method(rt, until_name, london, &.{ later, object_with(rt, &.{ .{ "largestUnit", text(rt, "month") }, .{ "smallestUnit", text(rt, "day") }, .{ "roundingMode", text(rt, "halfExpand") } }) }), "P7M3D");
    try expect_string(rt, "Duration", method(rt, "since", later, &.{ london, object_with(rt, &.{ .{ "smallestUnit", text(rt, "minute") }, .{ "roundingIncrement", number(15) } }) }), "PT5216H45M");
    try expect_string(rt, "Duration", method(rt, until_name, london, &.{london}), "PT0S");
    try expect_string(rt, "Duration", method(rt, until_name, london, &.{ london, object_with(rt, &.{.{ "largestUnit", text(rt, "day") }}) }), "PT0S");
    const five = try value_of(method(rt, "add", london, &.{object_with(rt, &.{.{ "hours", number(5) }})}));
    try expect_string(rt, "Duration", method(rt, until_name, london, &.{ five, object_with(rt, &.{.{ "smallestUnit", text(rt, "day") }}) }), "PT0S");
    try expect_string(rt, "Duration", method(rt, "since", london, &.{ five, object_with(rt, &.{ .{ "largestUnit", text(rt, "day") }, .{ "smallestUnit", text(rt, "minute") } }) }), "-PT5H");
    try test_runtime.expect_thrown(rt, method(rt, until_name, london, &.{ later, object_with(rt, &.{ .{ "largestUnit", text(rt, "minute") }, .{ "smallestUnit", text(rt, "hour") } }) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, until_name, london, &.{ later, object_with(rt, &.{.{ "smallestUnit", text(rt, "auto") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, until_name, london, &.{ later, object_with(rt, &.{ .{ "smallestUnit", text(rt, "hour") }, .{ "roundingIncrement", number(24) } }) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, until_name, london, &.{ text(rt, "2024-11-03T09:15Z[UTC]"), object_with(rt, &.{.{ "largestUnit", text(rt, "day") }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, until_name, london, &.{ later, number(5) }), "TypeError");
}

test "round, transitions and the strings" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const london = try sample(rt);
    const later = try later_sample(rt);
    try expect_zoned(rt, method(rt, "round", london, &.{text(rt, "hour")}), "2024-03-31T02:00:00+01:00[Europe/London]");
    try expect_zoned(rt, method(rt, "round", london, &.{text(rt, "nanosecond")}), "2024-03-31T00:30:00+00:00[Europe/London]");
    try expect_zoned(rt, method(rt, "round", london, &.{object_with(rt, &.{.{ "smallestUnit", text(rt, "day") }})}), "2024-03-31T00:00:00+00:00[Europe/London]");
    try expect_zoned(rt, method(rt, "round", later, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "minute") }, .{ "roundingIncrement", number(30) }, .{ "roundingMode", text(rt, "ceil") } })}), "2024-11-03T09:30:00+00:00[Europe/London]");
    try test_runtime.expect_thrown(rt, method(rt, "round", london, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "day") }, .{ "roundingIncrement", number(2) } })}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", london, &.{text(rt, "month")}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "round", london, &.{number(5)}), "TypeError");
    try expect_zoned(rt, method(rt, "getTimeZoneTransition", london, &.{text(rt, "next")}), "2024-03-31T02:00:00+01:00[Europe/London]");
    try expect_zoned(rt, method(rt, "getTimeZoneTransition", london, &.{object_with(rt, &.{.{ "direction", text(rt, "previous") }})}), "2023-10-29T01:00:00+00:00[Europe/London]");
    const utc = try value_of(method(rt, "withTimeZone", london, &.{text(rt, "UTC")}));
    try test_runtime.expect_value(method(rt, "getTimeZoneTransition", utc, &.{text(rt, "next")}), value_module.null_value);
    try test_runtime.expect_thrown(rt, method(rt, "getTimeZoneTransition", london, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "getTimeZoneTransition", london, &.{number(5)}), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "getTimeZoneTransition", london, &.{object.create_plain_object(rt)}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "getTimeZoneTransition", london, &.{text(rt, "sideways")}), "RangeError");
    try test_runtime.expect_text(rt, method(rt, "toJSON", london, &.{}), "2024-03-31T00:30:00+00:00[Europe/London]");
    try test_runtime.expect_text(rt, method(rt, "toString", london, &.{object_with(rt, &.{ .{ "smallestUnit", text(rt, "second") }, .{ "offset", text(rt, "never") }, .{ "timeZoneName", text(rt, "critical") } })}), "2024-03-31T00:30:00[!Europe/London]");
    try test_runtime.expect_text(rt, method(rt, "toString", london, &.{object_with(rt, &.{ .{ "fractionalSecondDigits", number(3) }, .{ "calendarName", text(rt, "always") } })}), "2024-03-31T00:30:00.000+00:00[Europe/London][u-ca=iso8601]");
    try test_runtime.expect_text(rt, method(rt, "toString", london, &.{object_with(rt, &.{ .{ "calendarName", text(rt, "critical") }, .{ "timeZoneName", text(rt, "never") }, .{ "offset", text(rt, "never") } })}), "2024-03-31T00:30:00[!u-ca=iso8601]");
    try test_runtime.expect_thrown(rt, method(rt, "toString", london, &.{object_with(rt, &.{.{ "smallestUnit", text(rt, "hour") }})}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "toString", london, &.{object_with(rt, &.{.{ "smallestUnit", text(rt, "day") }})}), "RangeError");
    try test_runtime.expect_thrown(rt, method(rt, "toString", london, &.{number(5)}), "TypeError");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", london, &.{text(rt, "en-US")}), "3/31/2024, 12:30:00 AM GMT");
    try test_runtime.expect_text(rt, method(rt, "toLocaleString", london, &.{ text(rt, "en-US"), object_with(rt, &.{.{ "month", text(rt, "long") }}) }), "March");
    try test_runtime.expect_thrown(rt, method(rt, "toLocaleString", london, &.{ text(rt, "en-US"), object_with(rt, &.{.{ "timeZone", text(rt, "UTC") }}) }), "TypeError");
    try test_runtime.expect_thrown(rt, method(rt, "valueOf", london, &.{}), "TypeError");
}

test "the conversions to and from other types" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const london = try sample(rt);
    try expect_string(rt, "Instant", method(rt, "toInstant", london, &.{}), "2024-03-31T00:30:00Z");
    try expect_string(rt, "PlainDate", method(rt, "toPlainDate", london, &.{}), "2024-03-31");
    try expect_string(rt, "PlainTime", method(rt, "toPlainTime", london, &.{}), "00:30:00");
    try expect_string(rt, "PlainDateTime", method(rt, "toPlainDateTime", london, &.{}), "2024-03-31T00:30:00");
    try expect_string(rt, "PlainTime", test_runtime.call(rt, "Temporal.PlainTime.from", undefined_value, &.{london}), "00:30:00");
    try expect_string(rt, "PlainDate", test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{london}), "2024-03-31");
    try expect_string(rt, "PlainDateTime", test_runtime.call(rt, "Temporal.PlainDateTime.from", undefined_value, &.{london}), "2024-03-31T00:30:00");
    try expect_string(rt, "Instant", test_runtime.call(rt, "Temporal.Instant.from", undefined_value, &.{london}), "2024-03-31T00:30:00Z");
    const date = try value_of(test_runtime.call(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "2024-03-31")}));
    try expect_zoned(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toZonedDateTime", date, &.{text(rt, "Europe/London")}), "2024-03-31T00:00:00+00:00[Europe/London]");
    try expect_zoned(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toZonedDateTime", date, &.{object_with(rt, &.{ .{ "timeZone", text(rt, "Europe/London") }, .{ "plainTime", text(rt, "01:30") } })}), "2024-03-31T02:30:00+01:00[Europe/London]");
    try expect_zoned(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toZonedDateTime", date, &.{london}), "2024-03-31T00:00:00+00:00[Europe/London]");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDate.prototype.toZonedDateTime", date, &.{number(1)}), "TypeError");
    const date_time = try value_of(test_runtime.call(rt, "Temporal.PlainDateTime.from", undefined_value, &.{text(rt, "2024-10-27T01:30")}));
    try expect_zoned(rt, test_runtime.call(rt, "Temporal.PlainDateTime.prototype.toZonedDateTime", date_time, &.{ text(rt, "Europe/London"), object_with(rt, &.{.{ "disambiguation", text(rt, "earlier") }}) }), "2024-10-27T01:30:00+01:00[Europe/London]");
    try expect_zoned(rt, test_runtime.call(rt, "Temporal.PlainDateTime.prototype.toZonedDateTime", date_time, &.{text(rt, "UTC")}), "2024-10-27T01:30:00+00:00[UTC]");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDateTime.prototype.toZonedDateTime", date_time, &.{ text(rt, "Europe/London"), number(5) }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.PlainDateTime.prototype.toZonedDateTime", date_time, &.{ text(rt, "Europe/London"), object_with(rt, &.{.{ "disambiguation", text(rt, "reject") }}) }), "RangeError");
    const instant = try value_of(test_runtime.call(rt, "Temporal.Instant.from", undefined_value, &.{text(rt, "2024-01-01T00:00Z")}));
    try expect_zoned(rt, test_runtime.call(rt, "Temporal.Instant.prototype.toZonedDateTimeISO", instant, &.{text(rt, "America/New_York")}), "2023-12-31T19:00:00-05:00[America/New_York]");
    const now = try value_of(test_runtime.call(rt, "Temporal.Now.zonedDateTimeISO", undefined_value, &.{text(rt, "UTC")}));
    try test_runtime.expect_text(rt, getter(rt, "timeZoneId", now), "UTC");
    _ = try value_of(test_runtime.call(rt, "Temporal.Now.zonedDateTimeISO", undefined_value, &.{}));
}
