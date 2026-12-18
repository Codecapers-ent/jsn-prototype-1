//
// Tests for temporal-calendar.zig: the ISO calendar's limits, week counts, date addition, date
// differences and their rounding. The expected results are node 26's.
//

const std = @import("std");
const temporal_calendar = @import("temporal-calendar.zig");

const Date = @import("temporal-iso.zig").Date;
const DateDuration = temporal_calendar.DateDuration;
const testing = std.testing;

fn date(year: i32, month: u8, day: u8) Date {
    return .{ .year = year, .month = month, .day = day };
}

fn expect_duration(expected: DateDuration, actual: DateDuration) !void {
    try testing.expectEqual(expected.years, actual.years);
    try testing.expectEqual(expected.months, actual.months);
    try testing.expectEqual(expected.weeks, actual.weeks);
    try testing.expectEqual(expected.days, actual.days);
}

test "the limits and the fields of a date" {
    try testing.expect(temporal_calendar.is_within_limits(.{ .year = -271821, .month = 4, .day = 19 }));
    try testing.expect(!temporal_calendar.is_within_limits(.{ .year = -271821, .month = 4, .day = 18 }));
    try testing.expect(temporal_calendar.is_within_limits(.{ .year = 275760, .month = 9, .day = 13 }));
    try testing.expect(!temporal_calendar.is_within_limits(.{ .year = 275760, .month = 9, .day = 14 }));
    try testing.expect(!temporal_calendar.is_within_limits(.{ .year = 1_000_000, .month = 1, .day = 1 }));
    try testing.expect(temporal_calendar.date_of_fields(.{ .year = 2024, .month = 2, .day = 30 }) == null);
    try testing.expect(temporal_calendar.date_of_fields(.{ .year = 2024, .month = 13, .day = 1 }) == null);
    try testing.expect(temporal_calendar.date_of_fields(.{ .year = 9_000_000, .month = 1, .day = 1 }) == null);
    try testing.expectEqual(date(2024, 2, 29), temporal_calendar.date_of_fields(.{ .year = 2024, .month = 2, .day = 29 }).?);
    try testing.expectEqual(@as(i2, -1), temporal_calendar.compare(date(2024, 1, 1), date(2024, 1, 2)));
    try testing.expectEqual(@as(i2, 0), temporal_calendar.compare(date(2024, 1, 1), date(2024, 1, 1)));
    try testing.expectEqual(@as(i2, 1), temporal_calendar.compare(date(2025, 1, 1), date(2024, 1, 2)));
}

test "weeks and days of the year" {
    try testing.expectEqual(@as(u8, 4), temporal_calendar.day_of_week(date(1970, 1, 1)));
    try testing.expectEqual(@as(u8, 1), temporal_calendar.day_of_week(date(2024, 12, 30)));
    try testing.expectEqual(@as(u16, 365), temporal_calendar.day_of_year(date(2024, 12, 30)));
    try testing.expectEqual(@as(u16, 366), temporal_calendar.days_in_year(2024));
    try testing.expectEqual(@as(u16, 365), temporal_calendar.days_in_year(2023));
    try testing.expectEqual(@as(u8, 53), temporal_calendar.weeks_in_year(2020));
    try testing.expectEqual(@as(u8, 53), temporal_calendar.weeks_in_year(2026));
    try testing.expectEqual(@as(u8, 52), temporal_calendar.weeks_in_year(2024));
    try testing.expectEqual(temporal_calendar.WeekOfYear{ .week = 1, .year = 2025 }, temporal_calendar.week_of_year(date(2024, 12, 30)));
    try testing.expectEqual(temporal_calendar.WeekOfYear{ .week = 53, .year = 2020 }, temporal_calendar.week_of_year(date(2021, 1, 1)));
    try testing.expectEqual(temporal_calendar.WeekOfYear{ .week = 24, .year = 2024 }, temporal_calendar.week_of_year(date(2024, 6, 15)));
}

test "balancing, regulating and adding" {
    try testing.expectEqual(temporal_calendar.Fields{ .year = 2025, .month = 1, .day = 1 }, temporal_calendar.balance_year_month(2024, 13));
    try testing.expectEqual(temporal_calendar.Fields{ .year = 2023, .month = 12, .day = 1 }, temporal_calendar.balance_year_month(2024, 0));
    try testing.expectEqual(temporal_calendar.Fields{ .year = 2024, .month = 2, .day = 29 }, temporal_calendar.regulate(.{ .year = 2024, .month = 2, .day = 31 }, .constrain).?);
    try testing.expectEqual(temporal_calendar.Fields{ .year = 2024, .month = 12, .day = 1 }, temporal_calendar.regulate(.{ .year = 2024, .month = 13, .day = 1 }, .constrain).?);
    try testing.expect(temporal_calendar.regulate(.{ .year = 2024, .month = 2, .day = 31 }, .reject) == null);
    try testing.expect(temporal_calendar.regulate(.{ .year = 9_000_000, .month = 1, .day = 1 }, .constrain) == null);
    try testing.expectEqual(date(2024, 2, 29), try temporal_calendar.add(date(2024, 1, 31), .{ .months = 1 }, .constrain));
    try testing.expectError(error.InvalidDate, temporal_calendar.add(date(2024, 1, 31), .{ .months = 1 }, .reject));
    try testing.expectEqual(date(2023, 1, 28), try temporal_calendar.add(date(2024, 1, 31), .{ .years = -1, .days = -3 }, .constrain));
    try testing.expectEqual(date(2024, 2, 14), try temporal_calendar.add(date(2024, 1, 31), .{ .weeks = 2 }, .constrain));
    try testing.expectError(error.OutOfRange, temporal_calendar.add(date(275760, 9, 13), .{ .days = 1 }, .constrain));
    try testing.expectError(error.OutOfRange, temporal_calendar.add(date(2024, 1, 1), .{ .years = 1_000_000 }, .constrain));
    try testing.expectError(error.OutOfRange, temporal_calendar.add(date(2024, 1, 1), .{ .years = std.math.maxInt(i64) }, .constrain));
    try testing.expectError(error.EpochDaysOutOfRange, temporal_calendar.add(date(2024, 1, 1), .{ .weeks = std.math.maxInt(i64) }, .constrain));
    try testing.expectError(error.EpochDaysOutOfRange, temporal_calendar.add(date(1970, 1, 1), .{ .days = 100_000_002 }, .constrain));
    try testing.expectError(error.OutOfRange, temporal_calendar.add(date(1970, 1, 1), .{ .days = 100_000_001 }, .constrain));
}

test "differences by their largest unit" {
    try testing.expect(temporal_calendar.surpasses(1, 2024, 2, 31, date(2024, 2, 29)));
    try testing.expect(!temporal_calendar.surpasses(-1, 2024, 2, 31, date(2024, 2, 29)));
    try testing.expect(!temporal_calendar.surpasses(1, 2023, 12, 31, date(2024, 1, 1)));
    try expect_duration(.{}, temporal_calendar.difference(date(2024, 1, 1), date(2024, 1, 1), .year));
    try expect_duration(.{ .days = 395 }, temporal_calendar.difference(date(2024, 1, 31), date(2025, 3, 1), .day));
    try expect_duration(.{ .years = 1, .months = 1, .days = 1 }, temporal_calendar.difference(date(2024, 1, 31), date(2025, 3, 1), .year));
    try expect_duration(.{ .months = 13, .days = 1 }, temporal_calendar.difference(date(2024, 1, 31), date(2025, 3, 1), .month));
    try expect_duration(.{ .weeks = 56, .days = 3 }, temporal_calendar.difference(date(2024, 1, 31), date(2025, 3, 1), .week));
    try expect_duration(.{ .years = -1, .months = -1, .days = -1 }, temporal_calendar.difference(date(2025, 3, 1), date(2024, 1, 31), .year));
    try expect_duration(.{ .days = 29 }, temporal_calendar.difference(date(2024, 1, 31), date(2024, 2, 29), .month));
    try expect_duration(.{ .months = -1 }, temporal_calendar.difference(date(2024, 3, 31), date(2024, 2, 29), .month));
    try expect_duration(.{ .years = 3, .months = 11, .days = 30 }, temporal_calendar.difference(date(2020, 2, 29), date(2024, 2, 28), .year));
}

test "rounding a difference" {
    const origin = date(2024, 1, 31);
    const dest = date(2025, 3, 20);
    const by_month = temporal_calendar.difference(origin, dest, .month);
    try expect_duration(.{ .months = 14 }, try temporal_calendar.round_difference(origin, dest, by_month, .month, .month, 1, .half_expand));
    try expect_duration(.{ .months = 13 }, try temporal_calendar.round_difference(origin, dest, by_month, .month, .month, 1, .trunc));
    try expect_duration(.{ .months = 10 }, try temporal_calendar.round_difference(origin, dest, by_month, .month, .month, 5, .trunc));
    const by_year = temporal_calendar.difference(origin, dest, .year);
    try expect_duration(.{ .years = 1 }, try temporal_calendar.round_difference(origin, dest, by_year, .year, .year, 1, .half_expand));
    const by_week = temporal_calendar.difference(origin, dest, .week);
    try expect_duration(.{ .weeks = 60 }, try temporal_calendar.round_difference(origin, dest, by_week, .week, .week, 1, .ceil));
    const by_day = temporal_calendar.difference(origin, dest, .day);
    try expect_duration(.{ .days = 410 }, try temporal_calendar.round_difference(origin, dest, by_day, .day, .day, 5, .trunc));
    const start = date(2024, 1, 1);
    const end = date(2024, 12, 15);
    const yearly = temporal_calendar.difference(start, end, .year);
    try expect_duration(.{ .years = 1 }, try temporal_calendar.round_difference(start, end, yearly, .year, .month, 1, .ceil));
    try expect_duration(.{ .months = 11, .days = 30 }, try temporal_calendar.round_difference(start, end, yearly, .year, .day, 30, .ceil));
    try expect_duration(.{ .months = 11 }, try temporal_calendar.round_difference(start, end, yearly, .year, .week, 10, .trunc));
    const weekly = temporal_calendar.difference(start, end, .week);
    try expect_duration(.{ .weeks = 50 }, try temporal_calendar.round_difference(start, end, weekly, .week, .day, 7, .ceil));
    try expect_duration(.{}, try temporal_calendar.round_difference(start, start, .{}, .year, .month, 1, .ceil));
    try testing.expectError(error.OutOfRange, temporal_calendar.round_difference(date(275760, 9, 1), date(275760, 9, 13), .{ .days = 12 }, .year, .year, 1, .ceil));
    // Rounding to days counts whole days, so it needs no window past the latest date.
    try expect_duration(.{ .days = 12 }, try temporal_calendar.round_difference(date(275760, 9, 1), date(275760, 9, 13), .{ .days = 12 }, .day, .day, 1, .ceil));
}

test "the total of a difference in a calendar unit" {
    const ends: temporal_calendar.DateTimeEnds = .{ .origin = date(2024, 1, 1), .dest = date(2024, 2, 15) };
    try testing.expectEqual(@as(f64, 1.4827586206896552), try temporal_calendar.total_calendar_difference(ends, .{ .months = 1, .days = 14 }, 1, .month));
    const year: temporal_calendar.DateTimeEnds = .{ .origin = date(2024, 1, 1), .dest = date(2025, 1, 1) };
    try testing.expectEqual(@as(f64, 1), try temporal_calendar.total_calendar_difference(year, .{ .years = 1 }, 1, .year));
    const back: temporal_calendar.DateTimeEnds = .{ .origin = date(2024, 3, 1), .dest = date(2024, 2, 15) };
    try testing.expectEqual(@as(f64, -0.5172413793103449), try temporal_calendar.total_calendar_difference(back, .{ .days = -15 }, -1, .month));
}
