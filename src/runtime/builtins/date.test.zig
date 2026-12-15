//
// Tests of date.zig.
//

const std = @import("std");
const date = @import("date.zig");

const expectEqual = std.testing.expectEqual;
const expect = std.testing.expect;

test "days_from_civil and civil_from_days agree" {
    try expectEqual(@as(i64, 0), date.days_from_civil(1970, 1, 1));
    try expectEqual(@as(i64, 11017), date.days_from_civil(2000, 3, 1));
    try expectEqual(@as(i64, -1), date.days_from_civil(1969, 12, 31));
    var day: i64 = -800000;
    while (day < 800000) : (day += 997) {
        const civil = date.civil_from_days(day);
        try expectEqual(day, date.days_from_civil(civil.year, civil.month + 1, civil.day));
    }
}

test "fields_of splits a time value" {
    const fields = date.fields_of(1797172215250);
    try expectEqual([7]f64{ 2026, 11, 13, 14, 30, 15, 250 }, fields.values);
    try expectEqual(@as(f64, 0), fields.weekday);
    const before = date.fields_of(-1);
    try expectEqual([7]f64{ 1969, 11, 31, 23, 59, 59, 999 }, before.values);
}

test "make_day, make_time, make_date and time_clip" {
    try expectEqual(@as(f64, 20454), date.make_day(2026, 0, 1));
    try expectEqual(@as(f64, 20454 + 365 + 31 + 28 + 6), date.make_day(2026, 13, 35));
    try expect(std.math.isNan(date.make_day(std.math.inf(f64), 0, 1)));
    try expect(std.math.isNan(date.make_day(1e9, 0, 1)));
    try expectEqual(@as(f64, 3723004), date.make_time(1, 2, 3, 4.9));
    try expect(std.math.isNan(date.make_time(std.math.nan(f64), 0, 0, 0)));
    try expect(std.math.isNan(date.make_date(std.math.nan(f64), 0)));
    try expect(std.math.isNan(date.make_date(1e308, 1e308)));
    try expectEqual(@as(f64, 8.64e15), date.time_clip(8.64e15));
    try expect(std.math.isNan(date.time_clip(8.64e15 + 1)));
    try expectEqual(@as(f64, 1), date.time_clip(1.9));
}

test "time_from_fields maps two-digit years" {
    try expectEqual(@as(f64, 915148800000), date.time_from_fields(.{ 99, 0, 0, 0, 0, 0, 0 }, 2));
    try expectEqual(@as(f64, 1767225600000), date.time_from_fields(.{ 2026, 0, 0, 0, 0, 0, 0 }, 1));
    try expect(std.math.isNan(date.time_from_fields(.{ std.math.nan(f64), 0, 0, 0, 0, 0, 0 }, 1)));
}

test "parse_iso reads the date time string format" {
    try expectEqual(@as(f64, 1797120000000), date.parse_iso("2026-12-13").?.time);
    try expectEqual(@as(?f64, 0), date.parse_iso("2026").?.offset);
    try expectEqual(@as(?f64, null), date.parse_iso("2026-12-13T10:00").?.offset);
    const offset = date.parse_iso("2026-12-13T14:30:15.250+02:00").?;
    try expectEqual(@as(?f64, 7200000), offset.offset);
    try expectEqual(@as(?f64, -19800000), date.parse_iso("2026-12-13T14:30:15-05:30").?.offset);
    try expectEqual(@as(f64, 1797172215250), date.parse_iso("2026-12-13T14:30:15.2509Z").?.time);
    try expect(date.parse_iso("-000000-01-01T00:00:00Z") == null);
    try expect(date.parse_iso("2026-13-01") == null);
    try expect(date.parse_iso("2026-12-13T24:00:01Z") == null);
    try expect(date.parse_iso("2026-12-13T14") == null);
    try expect(date.parse_iso("2026-12-13T14:30:15.Z") == null);
    try expect(date.parse_iso("2026-12-13T14:30+0200") == null);
    try expect(date.parse_iso("2026-12-13T14:30+25:00") == null);
    try expect(date.parse_iso("2026-12-13x") == null);
    try expect(date.parse_iso("+275760-09-13T00:00:00.000Z") != null);
}

test "parse_legacy reads the toString and toUTCString forms" {
    const utc = date.parse_legacy("Sun, 13 Dec 2026 14:30:15 GMT").?;
    try expectEqual(@as(f64, 1797172215000), utc.time);
    try expectEqual(@as(?f64, 0), utc.offset);
    const full = date.parse_legacy("Sun Dec 13 2026 14:30:15 GMT+0100 (Central European Time)").?;
    try expectEqual(@as(f64, 1797172215000), full.time);
    try expectEqual(@as(?f64, 3600000), full.offset);
    try expectEqual(@as(?f64, -5400000), date.parse_legacy("Dec 13 2026 10:00 UTC-01:30").?.offset);
    try expectEqual(@as(?f64, 7200000), date.parse_legacy("Dec 13 2026 10:00 +2").?.offset);
    try expectEqual(@as(?f64, null), date.parse_legacy("Dec 13 2026").?.offset);
    const negative = date.parse_legacy("Mon, 01 Jan -0500 00:00:00 GMT").?;
    try expectEqual(@as(f64, -77945673600000), negative.time);
    try expectEqual(date.parse_legacy("Dec 13 2026").?.time, date.parse_legacy("Dec 13 26").?.time);
    try expect(date.parse_legacy("Dec 13 99").?.time > 0);
    try expect(date.parse_legacy("not a date") == null);
    try expect(date.parse_legacy("Dec Jan 13 2026") == null);
    try expect(date.parse_legacy("Dec 13") == null);
    try expect(date.parse_legacy("Dec 40 2026") == null);
    try expect(date.parse_legacy("Dec 13 2026 1 2") == null);
    try expect(date.parse_legacy("Dec 13 2026 10:61") == null);
    try expect(date.parse_legacy("Dec 13 2026 10:") == null);
    try expect(date.parse_legacy("Dec 13 2026 10:00:") == null);
    try expect(date.parse_legacy("Dec 13 2026 10:00 10:00") == null);
    try expect(date.parse_legacy("Dec 13 2026 10:00 +123") == null);
    try expect(date.parse_legacy("Dec 13 2026 10:00 +1:2") == null);
    try expect(date.parse_legacy("Dec 13 2026 - ") == null);
    try expect(date.parse_legacy("Dec 13 2026 #") == null);
    try expect(date.parse_legacy("13 Dec 2026 10:00:00") != null);
}

test "modulo and day helpers" {
    try expectEqual(@as(f64, 86399999), date.time_within_day(-1));
    try expectEqual(@as(f64, -1), date.day_of(-1));
    try expectEqual(@as(f64, 0), date.modulo(-12, 12));
}

//
// UTC paths of the Date constructor, its statics and the UTC methods, through the runtime harness.
//
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

test "Date constructor, statics and UTC methods" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const undefined_value = value_module.undefined_value;
    const n = test_runtime.number;
    // Called: a string of the current time.
    switch (test_runtime.call(rt, "Date", undefined_value, &.{})) {
        .value => |value| try expect(value_module.is_string(value)),
        .thrown => return error.TestUnexpectedThrow,
    }
    // Constructed with no arguments: the current time.
    const current = test_runtime.construct(rt, "Date", &.{});
    try expect(current == .value);
    try expect(value_module.is_number(try test_runtime.call_value(rt, "Date.now", undefined_value, &.{})));
    // One Number, one string, one Date.
    const epoch_day = try test_runtime.call_value(rt, "Date.UTC", undefined_value, &.{ n(2000), n(0), n(2) });
    try expectEqual(@as(f64, 946771200000), value_module.to_number_unchecked(epoch_day));
    const from_number = test_runtime.construct(rt, "Date", &.{epoch_day}).value;
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.getTime", from_number, &.{}), 946771200000);
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.valueOf", from_number, &.{}), 946771200000);
    const from_text = test_runtime.construct(rt, "Date", &.{test_runtime.text(rt, "2000-01-02T00:00:00.000Z")}).value;
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.getTime", from_text, &.{}), 946771200000);
    const copy = test_runtime.construct(rt, "Date", &.{from_text}).value;
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.getTime", copy, &.{}), 946771200000);
    // Too large: TimeClip gives NaN.
    const invalid = test_runtime.construct(rt, "Date", &.{n(8.64e15 + 1)}).value;
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.getTime", invalid, &.{}), std.math.nan(f64));
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Date.prototype.toUTCString", invalid, &.{}), "Invalid Date");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Date.prototype.toISOString", invalid, &.{}), "RangeError");
    // Several fields: two-digit years map to 1900 + year.
    const fields = test_runtime.construct(rt, "Date", &.{ n(99), n(11), n(31), n(23), n(59), n(58), n(999) }).value;
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Date.prototype.toISOString", fields, &.{}), "1999-12-31T23:59:58.999Z");
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Date.prototype.toUTCString", fields, &.{}), "Fri, 31 Dec 1999 23:59:58 GMT");
    // Date.parse.
    try test_runtime.expect_number(test_runtime.call(rt, "Date.parse", undefined_value, &.{test_runtime.text(rt, "1970-01-01T00:00:01Z")}), 1000);
    try test_runtime.expect_number(test_runtime.call(rt, "Date.parse", undefined_value, &.{test_runtime.text(rt, "nonsense")}), std.math.nan(f64));
    const bad_texts = [_][]const u8{ "2000-0", "2000-01-01T25:00Z", "2000-01-01T12:00:00.Z", "caf\xe9" };
    for (bad_texts) |bad| {
        try test_runtime.expect_number(test_runtime.call(rt, "Date.parse", undefined_value, &.{test_runtime.text(rt, bad)}), std.math.nan(f64));
    }
    try test_runtime.expect_number(test_runtime.call(rt, "Date.parse", undefined_value, &.{test_runtime.text(rt, "Thu, 01 Jan 1970 00:00:02 GMT")}), 2000);
    // Date.UTC with only a year, and with a NaN field.
    try test_runtime.expect_number(test_runtime.call(rt, "Date.UTC", undefined_value, &.{n(1970)}), 0);
    try test_runtime.expect_number(test_runtime.call(rt, "Date.UTC", undefined_value, &.{ n(1970), n(std.math.nan(f64)) }), std.math.nan(f64));
    // UTC getters.
    const getters = [_]struct { []const u8, f64 }{
        .{ "Date.prototype.getUTCFullYear", 1999 },
        .{ "Date.prototype.getUTCMonth", 11 },
        .{ "Date.prototype.getUTCDate", 31 },
        .{ "Date.prototype.getUTCDay", 5 },
        .{ "Date.prototype.getUTCHours", 23 },
        .{ "Date.prototype.getUTCMinutes", 59 },
        .{ "Date.prototype.getUTCSeconds", 58 },
        .{ "Date.prototype.getUTCMilliseconds", 999 },
    };
    for (getters) |entry| {
        try test_runtime.expect_number(test_runtime.call(rt, entry[0], fields, &.{}), entry[1]);
        try test_runtime.expect_number(test_runtime.call(rt, entry[0], invalid, &.{}), std.math.nan(f64));
    }
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.getTimezoneOffset", invalid, &.{}), std.math.nan(f64));
    // thisTimeValue throws for a non-Date.
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Date.prototype.getTime", n(1), &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Date.prototype.getUTCFullYear", n(1), &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Date.prototype.setUTCHours", n(1), &.{n(1)}), "TypeError");
    // setTime and the UTC setters.
    const target = test_runtime.construct(rt, "Date", &.{n(0)}).value;
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setTime", target, &.{n(86400000)}), 86400000);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Date.prototype.setTime", n(1), &.{n(0)}), "TypeError");
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCFullYear", target, &.{ n(2001), n(1), n(3) }), 981158400000);
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCMonth", target, &.{ n(0), n(1) }), 978307200000);
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCDate", target, &.{n(2)}), 978393600000);
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCHours", target, &.{ n(1), n(2), n(3), n(4) }), 978397323004);
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCMinutes", target, &.{ n(0), n(0), n(0) }), 978397200000);
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCSeconds", target, &.{ n(1), n(5) }), 978397201005);
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCMilliseconds", target, &.{n(0)}), 978397201000);
    // A setter with no argument makes the time NaN; setUTCFullYear on NaN starts from +0.
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCDate", target, &.{}), std.math.nan(f64));
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCHours", target, &.{n(1)}), std.math.nan(f64));
    try test_runtime.expect_number(test_runtime.call(rt, "Date.prototype.setUTCFullYear", target, &.{n(1970)}), 0);
    // ISO years outside 0..9999.
    const far = test_runtime.construct(rt, "Date", &.{ n(-1), n(0) }).value;
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Date.prototype.toISOString", far, &.{}), "-000001-01-01T00:00:00.000Z");
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Date.prototype.toUTCString", far, &.{}), "Fri, 01 Jan -0001 00:00:00 GMT");
    const later = test_runtime.construct(rt, "Date", &.{ n(10000), n(0) }).value;
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Date.prototype.toISOString", later, &.{}), "+010000-01-01T00:00:00.000Z");
    // toJSON.
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Date.prototype.toJSON", later, &.{}), "+010000-01-01T00:00:00.000Z");
    try test_runtime.expect_value(test_runtime.call(rt, "Date.prototype.toJSON", invalid, &.{}), value_module.null_value);
}

fn expect_locale(expected: []const u8, time: f64, style: date.LocaleStyle, form: date.Format) !void {
    var buffer: [160]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try date.write_locale(&writer, date.fields_of(time), style.with_defaults(form));
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

test "write_locale writes node's en-US forms" {
    const time: f64 = 1706738709000; // 2024-01-31T22:05:09Z, a Wednesday
    try expect_locale("1/31/2024, 10:05:09 PM", time, .{}, .full);
    try expect_locale("1/31/2024", time, .{}, .date);
    try expect_locale("10:05:09 PM", time, .{}, .time);
    try expect_locale("22:05:09", time, .{ .hour12 = false }, .time);
    try expect_locale("January 31, 2024", time, .{ .year = .numeric, .month = .long, .day = .numeric }, .date);
    try expect_locale("Wednesday, Jan 31", time, .{ .weekday = .long, .month = .short, .day = .numeric }, .date);
    try expect_locale("W, J 2024", time, .{ .weekday = .narrow, .month = .narrow, .year = .numeric }, .date);
    try expect_locale("Wed, 01/31/24", time, .{ .weekday = .short, .month = .two_digit, .day = .two_digit, .year = .two_digit }, .date);
    try expect_locale("2024", time, .{ .year = .numeric }, .full);
    try expect_locale("31, 10 PM", time, .{ .day = .numeric, .hour = .numeric }, .full);
    try expect_locale("05:09", time, .{ .minute = .numeric, .second = .numeric }, .time);
    try expect_locale("09", time, .{ .second = .two_digit }, .time);
    try expect_locale("12 AM", 0, .{ .hour = .numeric }, .time);
    try expect_locale("1 BC", date.make_date(date.make_day(0, 0, 1), 0), .{ .year = .numeric }, .date);
}

test "component_of and is_utc_zone read option values" {
    try expectEqual(date.Component.two_digit, date.component_of("2-digit").?);
    try expectEqual(@as(?date.Component, null), date.component_of("wide"));
    try expect(date.is_utc_zone("UTC"));
    try expect(date.is_utc_zone("Etc/GMT"));
    try expect(!date.is_utc_zone("America/New_York"));
    try expect(!date.is_utc_zone("Europe/Amsterdam/Long"));
}

test "local time getters, setters, setYear and Date.parse agree with the time zone offset" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const n = test_runtime.number;
    const nan = std.math.nan(f64);
    const call = test_runtime.call;
    const P = "Date.prototype.";
    // new Date(2000, 0, 1) is local midnight: its fields read back in any time zone.
    const local = test_runtime.construct(rt, "Date", &.{ n(2000), n(0), n(1) }).value;
    const local_getters = [_]struct { []const u8, f64 }{
        .{ "getFullYear", 2000 }, .{ "getMonth", 0 },   .{ "getDate", 1 },         .{ "getDay", 6 },
        .{ "getHours", 0 },       .{ "getMinutes", 0 }, .{ "getSeconds", 0 },      .{ "getMilliseconds", 0 },
        .{ "getYear", 100 },
    };
    inline for (local_getters) |entry| {
        try test_runtime.expect_number(call(rt, P ++ entry[0], local, &.{}), entry[1]);
    }
    const midnight = value_module.to_number_unchecked(try test_runtime.call_value(rt, P ++ "getTime", local, &.{}));
    const offset = value_module.to_number_unchecked(try test_runtime.call_value(rt, P ++ "getTimezoneOffset", local, &.{}));
    try expectEqual(@as(f64, 946684800000), midnight - offset * 60000);
    // Date.parse of a date-time with no offset reads local time.
    try test_runtime.expect_number(call(rt, "Date.parse", value_module.undefined_value, &.{test_runtime.text(rt, "2000-01-01T00:00")}), midnight);
    // Local setters.
    const target = test_runtime.construct(rt, "Date", &.{ n(2000), n(0), n(1) }).value;
    _ = try test_runtime.call_value(rt, P ++ "setHours", target, &.{ n(5), n(6), n(7), n(8) });
    try test_runtime.expect_number(call(rt, P ++ "getHours", target, &.{}), 5);
    try test_runtime.expect_number(call(rt, P ++ "getMinutes", target, &.{}), 6);
    try test_runtime.expect_number(call(rt, P ++ "getSeconds", target, &.{}), 7);
    try test_runtime.expect_number(call(rt, P ++ "getMilliseconds", target, &.{}), 8);
    _ = try test_runtime.call_value(rt, P ++ "setMonth", target, &.{ n(1), n(3) });
    try test_runtime.expect_number(call(rt, P ++ "getMonth", target, &.{}), 1);
    try test_runtime.expect_number(call(rt, P ++ "getDate", target, &.{}), 3);
    _ = try test_runtime.call_value(rt, P ++ "setFullYear", target, &.{n(2010)});
    try test_runtime.expect_number(call(rt, P ++ "getFullYear", target, &.{}), 2010);
    try test_runtime.expect_number(call(rt, P ++ "setFullYear", target, &.{n(std.math.inf(f64))}), nan);
    const invalid = test_runtime.construct(rt, "Date", &.{n(nan)}).value;
    try test_runtime.expect_number(call(rt, P ++ "setHours", invalid, &.{n(1)}), nan);
    try test_runtime.expect_number(call(rt, P ++ "setFullYear", invalid, &.{n(2000)}), midnight);
    // setYear: two-digit years are 19xx; NaN makes the date invalid; an invalid date starts at +0.
    const year = test_runtime.construct(rt, "Date", &.{ n(2000), n(0), n(1) }).value;
    const in_1999 = value_module.to_number_unchecked(try test_runtime.call_value(rt, "Date.prototype.valueOf", test_runtime.construct(rt, "Date", &.{ n(1999), n(0), n(1) }).value, &.{}));
    try test_runtime.expect_number(call(rt, P ++ "setYear", year, &.{n(99)}), in_1999);
    try test_runtime.expect_number(call(rt, P ++ "getFullYear", year, &.{}), 1999);
    try test_runtime.expect_number(call(rt, P ++ "getYear", year, &.{}), 99);
    _ = try test_runtime.call_value(rt, P ++ "setYear", year, &.{n(2005.7)});
    try test_runtime.expect_number(call(rt, P ++ "getFullYear", year, &.{}), 2005);
    try test_runtime.expect_number(call(rt, P ++ "setYear", year, &.{n(nan)}), nan);
    try test_runtime.expect_number(call(rt, P ++ "getTime", year, &.{}), nan);
    _ = try test_runtime.call_value(rt, P ++ "setYear", year, &.{n(2000)});
    try test_runtime.expect_number(call(rt, P ++ "getFullYear", year, &.{}), 2000);
    try test_runtime.expect_number(call(rt, P ++ "getMonth", year, &.{}), 0);
    try test_runtime.expect_number(call(rt, P ++ "getDate", year, &.{}), 1);
    try test_runtime.expect_number(call(rt, P ++ "getHours", year, &.{}), 0);
    try test_runtime.expect_thrown(rt, call(rt, P ++ "setYear", n(1), &.{n(2000)}), "TypeError");
}

test "toLocaleString reads its options and Symbol.toPrimitive orders its conversions" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const n = test_runtime.number;
    const t = test_runtime.text;
    const undef = value_module.undefined_value;
    const call = test_runtime.call;
    const object = @import("../object.zig");
    const function = @import("../function.zig");
    const define = @import("define.zig");
    const P = "Date.prototype.";
    const options = struct {
        fn of(runtime: anytype, json: []const u8) !value_module.Value {
            return test_runtime.call_value(runtime, "JSON.parse", value_module.undefined_value, &.{test_runtime.text(runtime, json)});
        }
    }.of;
    const time = test_runtime.construct(rt, "Date", &.{n(1706738709000)}).value; // 2024-01-31T22:05:09Z
    const en = t(rt, "en-US");
    try test_runtime.expect_text(rt, call(rt, P ++ "toLocaleString", time, &.{ en, try options(rt, "{\"timeZone\":\"UTC\"}") }), "1/31/2024, 10:05:09 PM");
    try test_runtime.expect_text(rt, call(rt, P ++ "toLocaleDateString", time, &.{ en, try options(rt, "{\"timeZone\":\"utc\",\"month\":\"long\",\"day\":\"numeric\"}") }), "January 31");
    try test_runtime.expect_text(rt, call(rt, P ++ "toLocaleTimeString", time, &.{ en, try options(rt, "{\"timeZone\":\"Etc/UTC\",\"hour12\":false}") }), "22:05:09");
    try test_runtime.expect_text(rt, call(rt, P ++ "toLocaleString", time, &.{ en, try options(rt, "{\"timeZone\":\"UTC\",\"year\":\"2-digit\",\"month\":\"2-digit\",\"day\":\"2-digit\"}") }), "01/31/24");
    try test_runtime.expect_text(rt, call(rt, P ++ "toLocaleTimeString", time, &.{ en, try options(rt, "{\"timeZone\":\"UTC\",\"hour\":\"2-digit\",\"minute\":\"2-digit\"}") }), "10:05 PM");
    try test_runtime.expect_text(rt, call(rt, P ++ "toLocaleDateString", time, &.{ en, try options(rt, "{\"timeZone\":\"zulu\",\"weekday\":\"long\",\"month\":\"short\",\"day\":\"numeric\"}") }), "Wednesday, Jan 31");
    const bad_options = [_][]const u8{ "{\"month\":\"wide\"}", "{\"year\":\"num\\u00e9rique\"}", "{\"day\":\"aaaaaaaaaaaaaaaaaaaaaaaa\"}" };
    for (bad_options) |json| {
        try test_runtime.expect_thrown(rt, call(rt, P ++ "toLocaleString", time, &.{ en, try options(rt, json) }), "RangeError");
    }
    try test_runtime.expect_thrown(rt, call(rt, P ++ "toLocaleString", time, &.{ en, value_module.null_value }), "TypeError");
    const symbol_option = try options(rt, "{}");
    try object.set_property(rt, symbol_option, define.key_of(rt, "month"), try test_runtime.call_value(rt, "Symbol", undef, &.{}));
    try test_runtime.expect_thrown(rt, call(rt, P ++ "toLocaleString", time, &.{ en, symbol_option }), "TypeError");
    const invalid = test_runtime.construct(rt, "Date", &.{n(std.math.nan(f64))}).value;
    inline for (.{ "toLocaleString", "toLocaleDateString", "toLocaleTimeString" }) |name| {
        try test_runtime.expect_text(rt, call(rt, P ++ name, invalid, &.{}), "Invalid Date");
    }
    // Date.prototype[Symbol.toPrimitive].
    const prototype = test_runtime.lookup(rt, "Date.prototype");
    const method = try object.get_property(rt, prototype, test_runtime.lookup(rt, "Symbol.toPrimitive"));
    const epoch = test_runtime.construct(rt, "Date", &.{n(0)}).value;
    try test_runtime.expect_number(test_runtime.outcome_of(rt, function.call(rt, method, epoch, &.{t(rt, "number")})), 0);
    inline for (.{ "string", "default" }) |hint| {
        switch (test_runtime.outcome_of(rt, function.call(rt, method, epoch, &.{t(rt, hint)}))) {
            .value => |value| try expect(value_module.is_string(value)),
            .thrown => return error.TestUnexpectedThrow,
        }
    }
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, method, epoch, &.{t(rt, "bad")})), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, method, epoch, &.{})), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, method, epoch, &.{n(1)})), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, method, n(1), &.{t(rt, "number")})), "TypeError");
    // valueOf of a plain object returns the object, so "number" falls back to toString.
    const plain = try options(rt, "{}");
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, function.call(rt, method, plain, &.{t(rt, "number")})), "[object Object]");
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, function.call(rt, method, plain, &.{t(rt, "string")})), "[object Object]");
    const unconvertible = try options(rt, "{\"toString\":1,\"valueOf\":2}");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, method, unconvertible, &.{t(rt, "number")})), "TypeError");
}
