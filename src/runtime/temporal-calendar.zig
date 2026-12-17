//
// The ISO 8601 calendar's date arithmetic as Temporal uses it: the limits of a date, the week
// and day counts, adding a date duration and the difference of two dates, and rounding that
// difference. It holds no runtime values. temporal_rs computes the same results for node 26.
// docs/temporal.md describes how Temporal.PlainDate uses it.
//

const std = @import("std");
const temporal_iso = @import("temporal-iso.zig");
const temporal_math = @import("temporal-math.zig");
const temporal_parse = @import("temporal-parse.zig");

const Date = temporal_iso.Date;
const RoundingMode = temporal_math.RoundingMode;
const Unit = temporal_math.Unit;

//
// The epoch days of the first and the last date Temporal allows: -271821-04-19 and
// 275760-09-13, a day either side of the Instant limits so that every date has a noon in range.
//
pub const min_epoch_days: i64 = -100_000_001;
pub const max_epoch_days: i64 = 100_000_000;

//
// A year beyond this is outside the limits however the month and day fall, and the epoch day
// sum stays far from overflow below it.
//
const year_bound: i64 = 300_000;

//
// Date fields before they are known to fit a Date.
//
pub const Fields = struct { year: i64, month: i64, day: i64 };

pub const Overflow = enum { constrain, reject };

pub const DateDuration = struct {
    years: i64 = 0,
    months: i64 = 0,
    weeks: i64 = 0,
    days: i64 = 0,

    pub fn sign(duration: DateDuration) i64 {
        inline for (.{ "years", "months", "weeks", "days" }) |name| {
            const field = @field(duration, name);
            if (field != 0) return if (field < 0) -1 else 1;
        }
        return 0;
    }
};

pub const Error = error{ InvalidDate, OutOfRange };

pub fn epoch_days_of(date: Date) i64 {
    std.debug.assert(date.month >= 1 and date.month <= 12);
    std.debug.assert(date.day >= 1 and date.day <= 31);
    return temporal_iso.epoch_days(date.year, date.month, date.day);
}

//
// ISODateWithinLimits for fields already known to name a real date.
//
pub fn is_within_limits(fields: Fields) bool {
    std.debug.assert(fields.month >= 1 and fields.month <= 12);
    if (fields.year > year_bound or fields.year < -year_bound) {
        return false;
    }
    const days = temporal_iso.epoch_days(fields.year, fields.month, fields.day);
    return days >= min_epoch_days and days <= max_epoch_days;
}

//
// A Date for fields that name a real date within the limits, else null.
//
pub fn date_of_fields(fields: Fields) ?Date {
    if (fields.month < 1 or fields.month > 12 or fields.day < 1 or fields.day > 31) {
        return null;
    }
    if (fields.year > year_bound or fields.year < -year_bound) {
        return null;
    }
    if (!temporal_parse.is_valid_date(fields.year, @intCast(fields.month), @intCast(fields.day))) {
        return null;
    }
    if (!is_within_limits(fields)) {
        return null;
    }
    return .{ .year = @intCast(fields.year), .month = @intCast(fields.month), .day = @intCast(fields.day) };
}

pub fn compare(one: Date, two: Date) i2 {
    const left = epoch_days_of(one);
    const right = epoch_days_of(two);
    std.debug.assert(left >= min_epoch_days - 400_000 and right >= min_epoch_days - 400_000);
    return switch (std.math.order(left, right)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

//
// The ISO day of the week, Monday 1 to Sunday 7. 1970-01-01 was a Thursday.
//
pub fn day_of_week(date: Date) u8 {
    const result: u8 = @intCast(@mod(epoch_days_of(date) + 3, 7) + 1);
    std.debug.assert(result >= 1 and result <= 7);
    return result;
}

pub fn day_of_year(date: Date) u16 {
    const result: u16 = @intCast(epoch_days_of(date) - temporal_iso.epoch_days(date.year, 1, 1) + 1);
    std.debug.assert(result >= 1 and result <= 366);
    return result;
}

pub fn days_in_year(year: i64) u16 {
    std.debug.assert(year >= -year_bound and year <= year_bound);
    return if (temporal_parse.is_leap_year(year)) 366 else 365;
}

//
// ISO weeks a year has: 53 when it starts on a Thursday, or on a Wednesday in a leap year.
//
pub fn weeks_in_year(year: i64) u8 {
    std.debug.assert(year >= -year_bound and year <= year_bound);
    const first = day_of_week(.{ .year = @intCast(year), .month = 1, .day = 1 });
    if (first == 4 or (first == 3 and temporal_parse.is_leap_year(year))) {
        return 53;
    }
    return 52;
}

pub const WeekOfYear = struct { week: u8, year: i32 };

//
// The ISO week a date falls in and the year that week belongs to.
//
pub fn week_of_year(date: Date) WeekOfYear {
    const ordinal: i64 = day_of_year(date);
    const week = @divFloor(ordinal - day_of_week(date) + 10, 7);
    std.debug.assert(week >= 0 and week <= 53);
    if (week < 1) {
        return .{ .week = weeks_in_year(date.year - 1), .year = date.year - 1 };
    }
    if (week > weeks_in_year(date.year)) {
        return .{ .week = 1, .year = date.year + 1 };
    }
    return .{ .week = @intCast(week), .year = date.year };
}

//
// BalanceISOYearMonth: a month count past 12 or below 1 moves into the year.
//
pub fn balance_year_month(year: i64, month: i64) Fields {
    const index = month - 1;
    const result = Fields{ .year = year + @divFloor(index, 12), .month = @mod(index, 12) + 1, .day = 1 };
    std.debug.assert(result.month >= 1 and result.month <= 12);
    return result;
}

//
// RegulateISODate: the month and day kept in range by constrain, or refused by reject. The
// month and day must already be at least 1.
//
pub fn regulate(fields: Fields, overflow: Overflow) ?Fields {
    std.debug.assert(fields.month >= 1 and fields.day >= 1);
    if (fields.year > year_bound or fields.year < -year_bound) {
        return null;
    }
    const month: u8 = @intCast(@min(fields.month, 12));
    const longest: i64 = temporal_parse.days_in_month(fields.year, month);
    if (overflow == .reject and (fields.month > 12 or fields.day > longest)) {
        return null;
    }
    return .{ .year = fields.year, .month = month, .day = @min(fields.day, longest) };
}

//
// CalendarDateAdd for the ISO calendar: years and months first, the day kept in the month as
// `overflow` says, then weeks and days.
//
pub fn add(date: Date, duration: DateDuration, overflow: Overflow) Error!Date {
    const years = std.math.add(i64, date.year, duration.years) catch return error.OutOfRange;
    const months = std.math.add(i64, date.month, duration.months) catch return error.OutOfRange;
    const balanced = balance_year_month(years, months);
    if (balanced.year > year_bound or balanced.year < -year_bound) {
        return error.OutOfRange;
    }
    const regulated = regulate(.{ .year = balanced.year, .month = balanced.month, .day = date.day }, overflow) orelse return error.InvalidDate;
    const start = temporal_iso.epoch_days(regulated.year, regulated.month, regulated.day);
    const weeks = std.math.mul(i64, duration.weeks, 7) catch return error.OutOfRange;
    const days = std.math.add(i64, start, weeks) catch return error.OutOfRange;
    const end = std.math.add(i64, days, duration.days) catch return error.OutOfRange;
    if (end < min_epoch_days or end > max_epoch_days) {
        return error.OutOfRange;
    }
    return temporal_iso.date_of_epoch_days(end);
}

//
// ISODateSurpasses: whether year, month and day (the day perhaps past the month's end) lie
// beyond `two` in the direction of `sign`.
//
pub fn surpasses(sign: i64, year: i64, month: i64, day: i64, two: Date) bool {
    std.debug.assert(sign == 1 or sign == -1);
    if (year != two.year) {
        return sign * (year - two.year) > 0;
    }
    if (month != two.month) {
        return sign * (month - two.month) > 0;
    }
    return sign * (day - two.day) > 0;
}

//
// CalendarDateUntil for the ISO calendar: whole years, then months, then weeks when they are
// the largest unit, then days, from `one` to `two`.
//
pub fn difference(one: Date, two: Date, largest: Unit) DateDuration {
    std.debug.assert(largest.is_date());
    const sign: i64 = -@as(i64, compare(one, two));
    if (sign == 0) {
        return .{};
    }
    var result: DateDuration = .{};
    if (largest == .year or largest == .month) {
        if (largest == .year) {
            result.years = @as(i64, two.year) - one.year;
            if (surpasses(sign, @as(i64, one.year) + result.years, one.month, one.day, two)) {
                result.years -= sign;
            }
        }
        const base_year = @as(i64, one.year) + result.years;
        result.months = (@as(i64, two.year) - base_year) * 12 + (@as(i64, two.month) - one.month);
        const moved = balance_year_month(base_year, @as(i64, one.month) + result.months);
        if (surpasses(sign, moved.year, moved.month, one.day, two)) {
            result.months -= sign;
        }
    }
    const intermediate = balance_year_month(@as(i64, one.year) + result.years, @as(i64, one.month) + result.months);
    const constrained = regulate(.{ .year = intermediate.year, .month = intermediate.month, .day = one.day }, .constrain).?;
    const days = epoch_days_of(two) - temporal_iso.epoch_days(constrained.year, constrained.month, constrained.day);
    std.debug.assert(days == 0 or (days < 0) == (sign < 0));
    if (largest == .week) {
        result.weeks = @divTrunc(days, 7);
        result.days = days - result.weeks * 7;
    } else {
        result.days = days;
    }
    return result;
}

pub fn __round_difference_set_unit(duration: *DateDuration, unit: Unit, value: i64) void {
    switch (unit) {
        .year => duration.years = value,
        .month => duration.months = value,
        .week => duration.weeks = value,
        else => duration.days = value,
    }
}

//
// RoundRelativeDuration for a date difference from `origin` to `dest`: NudgeToCalendarUnit (or
// the day rounding it equals here) and then BubbleRelativeDuration. `increment` steps of the
// smallest unit are rounded with `mode`, and a carry may move into the larger units.
//
pub fn round_difference(
    origin: Date,
    dest: Date,
    duration: DateDuration,
    largest: Unit,
    smallest: Unit,
    increment: u32,
    mode: RoundingMode,
) Error!DateDuration {
    std.debug.assert(largest.is_date() and smallest.is_date());
    std.debug.assert(increment >= 1);
    const sign = duration.sign();
    if (sign == 0) {
        return duration;
    }
    var start: DateDuration = .{};
    const value: i64 = switch (smallest) {
        .year => duration.years,
        .month => blk: {
            start.years = duration.years;
            break :blk duration.months;
        },
        .week => blk: {
            start.years = duration.years;
            start.months = duration.months;
            break :blk duration.weeks + @divTrunc(duration.days, 7);
        },
        else => blk: {
            start = .{ .years = duration.years, .months = duration.months, .weeks = duration.weeks };
            break :blk duration.days;
        },
    };
    const step: i64 = increment;
    const truncated = @divTrunc(value, step) * step;
    var end = start;
    __round_difference_set_unit(&start, smallest, truncated);
    __round_difference_set_unit(&end, smallest, truncated + step * sign);
    const start_days = epoch_days_of(try add(origin, start, .constrain));
    const end_days = epoch_days_of(try add(origin, end, .constrain));
    const dest_days = epoch_days_of(dest);
    const numerator: i128 = @abs(dest_days - start_days);
    const denominator: i128 = @abs(end_days - start_days);
    const scaled: i128 = sign * (@as(i128, @abs(truncated)) * denominator + numerator * step);
    const rounded = @divExact(temporal_math.round_to_increment(scaled, step * denominator, mode), denominator);
    if (rounded != truncated + step * sign) {
        return start;
    }
    var result = end;
    if (largest == smallest) {
        return result;
    }
    // BubbleRelativeDuration: each larger unit takes the carry while the rounded end reaches it.
    var index: usize = @intFromEnum(smallest);
    while (index > @intFromEnum(largest)) {
        index -= 1;
        const unit: Unit = @enumFromInt(index);
        if (unit == .week and largest != .week) {
            continue;
        }
        var carried: DateDuration = .{ .years = result.years };
        if (unit == .year) {
            carried.years += sign;
        } else {
            carried.months = result.months;
        }
        if (unit == .month) {
            carried.months += sign;
        }
        if (unit == .week) {
            carried.weeks = result.weeks + sign;
        }
        const carried_days = epoch_days_of(try add(origin, carried, .constrain));
        if (sign * (end_days - carried_days) < 0) {
            break;
        }
        result = carried;
    }
    return result;
}

test {
    _ = @import("temporal-calendar.test.zig");
}
