//
// Tests for temporal-parse.zig: the date-time, instant, time, year-month and month-day
// productions, the annotations and the errors node 26 reports for malformed strings.
//

const std = @import("std");
const parse = @import("temporal-parse.zig");

test "date-time strings in their extended and basic forms" {
    const record = try parse.parse_ixdtf("2020-01-02T03:04:05.123456789+05:30[Asia/Kolkata][u-ca=iso8601]", .date_time);
    try std.testing.expectEqual(@as(i32, 2020), record.date.?.year);
    try std.testing.expectEqual(@as(u8, 2), record.date.?.day);
    try std.testing.expectEqual(@as(u8, 5), record.time.?.second);
    try std.testing.expectEqual(@as(?u32, 123456789), record.time.?.fraction.?.nanoseconds());
    try std.testing.expectEqual(@as(i32, 330), record.offset.?.offset.minute.minutes());
    try std.testing.expectEqualStrings("Asia/Kolkata", record.zone.?.zone.name);
    try std.testing.expectEqualStrings("iso8601", record.calendar.?);

    const basic = try parse.parse_ixdtf("20200102T0304", .date_time);
    try std.testing.expectEqual(@as(u8, 4), basic.time.?.minute);
    const extended = try parse.parse_ixdtf("-271821-04-20", .date_time);
    try std.testing.expectEqual(@as(i32, -271821), extended.date.?.year);
}

test "the errors a malformed string reports" {
    const cases = [_]struct { []const u8, parse.Error }{
        .{ "", error.AbruptEnd },
        .{ "x", error.DateYear },
        .{ "-000000-01-01", error.DateExtendedYear },
        .{ "2020-13-01", error.InvalidMonthRange },
        .{ "2020-02-30", error.InvalidDayRange },
        .{ "2020-0101", error.DateSeparator },
        .{ "2020-01-01T24:00", error.TimeHour },
        .{ "2020-01-01T0000:00", error.TimeSeparator },
        .{ "2020-01-01T00:00:00.Z", error.FractionPart },
        .{ "2020-01-01T00:00Z ", error.InvalidEnd },
        .{ "2020-01-01T00:00Z[+01:00:00]", error.InvalidMinutePrecisionOffset },
        .{ "2020-01-01T00:00Z[!foo=bar]", error.UnrecognizedCritical },
        .{ "2020-01-01T00:00Z[!u-ca=iso8601][u-ca=gregory]", error.DuplicateCriticalCalendar },
        .{ "2020-01-01T00:00:00+01:00:00.1234567891", error.FractionalTimeMoreThanNineDigits },
        .{ "1970-01-01T00:00:00.1234567890", error.FractionalTimeMoreThanNineDigits },
    };
    for (cases) |case| {
        try std.testing.expectError(case[1], parse.parse_ixdtf(case[0], .date_time));
    }
}

test "instant strings need a time and an offset" {
    const instant = try parse.parse_instant("2020-01-01T00:00Z[Foo/Bar][u-ca=foo]");
    try std.testing.expect(instant.offset == .z);
    try std.testing.expectError(error.InstantFieldsMissing, parse.parse_instant("2020-01-01T00:00"));
    try std.testing.expectError(error.UtcDesignatorInDateTime, parse.parse_date_time("2020-01-01T00:00Z"));
}

test "time, year-month and month-day strings" {
    const time = try parse.parse_time_string("T10:20");
    try std.testing.expectEqual(@as(u8, 20), time.minute);
    try std.testing.expectError(error.AmbiguousTimeMonthDay, parse.parse_time_string("1214"));
    try std.testing.expectError(error.AmbiguousTimeYearMonth, parse.parse_time_string("2021-12"));
    try std.testing.expectError(error.TimeRequired, parse.parse_time_string("2020-01-01"));

    const year_month = try parse.parse_year_month_string("2020-05");
    try std.testing.expectEqual(@as(u8, 5), year_month.date.?.month);
    const month_day = try parse.parse_month_day_string("--02-29");
    try std.testing.expectEqual(@as(u8, 29), month_day.date.?.day);
    try std.testing.expectError(error.CalendarNotIso, parse.parse_month_day_string("02-29[u-ca=gregory]"));

    // ixdtf 0.6.5 takes a reading as a month-day from the start however far it gets, and reads
    // nothing after a year-month's or month-day's annotations.
    try std.testing.expectError(error.AmbiguousTimeMonthDay, parse.parse_time_string("121430"));
    _ = try parse.parse_time_string("T121430");
    const trailing = try parse.parse_year_month_string("2020-01[UTC]xyz");
    try std.testing.expectEqual(@as(u8, 1), trailing.date.?.month);
}

test "ixdtf 0.6.5's annotation quirks" {
    // The byte after a key's first, and after a value's first, is read without looking for
    // the "=" or "]" that would end it.
    try std.testing.expectError(error.AnnotationKeyChar, parse.parse_instant("2020-01-01T00:00Z[x=bar]"));
    try std.testing.expectError(error.AnnotationValueChar, parse.parse_instant("2020-01-01T00:00Z[ab=c]"));
    _ = try parse.parse_instant("2020-01-01T00:00Z[ab=cd]");
    try std.testing.expectError(error.UnrecognizedCritical, parse.parse_instant("2020-01-01T00:00Z[!foo=bar]"));
    try std.testing.expectError(error.DuplicateCriticalCalendar, parse.parse_instant("2020-01-01T00:00Z[u-ca=iso8601][!u-ca=iso8601]"));
}

test "time zone identifiers and time zones taken from strings" {
    const offset = try parse.parse_time_zone_identifier("-0530");
    try std.testing.expectEqual(@as(i32, -330), offset.offset.minutes());
    const name = try parse.parse_time_zone_identifier("America/New_York");
    try std.testing.expectEqualStrings("America/New_York", name.name);
    try std.testing.expectError(error.InvalidMinutePrecisionOffset, parse.parse_time_zone_identifier("+05:30:00"));

    try std.testing.expect(parse.parse_time_zone_from_string("2020-01-01T00:00Z").? == .utc);
    const annotated = parse.parse_time_zone_from_string("2020-01-01T00:00+01:00[Europe/Paris]").?;
    try std.testing.expectEqualStrings("Europe/Paris", annotated.zone.name);
    try std.testing.expect(parse.parse_time_zone_from_string("2020-01-01T00:00+01:00:30") == null);
    try std.testing.expect(parse.parse_time_zone_from_string("nonsense") == null);
}

test "UTC offsets alone" {
    const temporal_parse_module = @import("temporal-parse.zig");
    try std.testing.expectEqual(@as(i64, 19_800_000_000_000), (try temporal_parse_module.parse_utc_offset("+05:30")).nanoseconds());
    try std.testing.expectEqual(@as(i64, -75_000_000_000), (try temporal_parse_module.parse_utc_offset("-00:01:15")).nanoseconds());
    try std.testing.expectEqual(@as(i64, 3_600_000_000_500), (try temporal_parse_module.parse_utc_offset("+01:00:00.0000005")).nanoseconds());
    try std.testing.expectError(error.OffsetNeedsSign, temporal_parse_module.parse_utc_offset("05:30"));
    try std.testing.expect(std.meta.isError(temporal_parse_module.parse_utc_offset("+05:30x")));
    try std.testing.expectError(error.FractionalTimeMoreThanNineDigits, temporal_parse_module.parse_utc_offset("+01:00:00.0000000001"));
}
