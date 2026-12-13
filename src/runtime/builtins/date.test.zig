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
