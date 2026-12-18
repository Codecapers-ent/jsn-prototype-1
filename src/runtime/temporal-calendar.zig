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

//
// InvalidDate is a day or month that `reject` refuses; OutOfRange a date past the limits; and
// EpochDaysOutOfRange a day count that temporal_rs refuses before it checks the limits.
//
//
// DayRange and EpochRange come from a time zone that turns a date-time into an instant: a local
// time too far from the epoch, or an instant outside an Instant's range.
//
pub const Error = error{ InvalidDate, OutOfRange, EpochDaysOutOfRange, DayRange, EpochRange };

//
// The largest epoch day count temporal_rs balances a date to before it checks the limits.
//
const max_balanced_epoch_days: i64 = 100_000_001;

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
    if (start < min_epoch_days or start > max_epoch_days) {
        return error.OutOfRange;
    }
    const weeks = std.math.mul(i64, duration.weeks, 7) catch return error.EpochDaysOutOfRange;
    const days = std.math.add(i64, start, weeks) catch return error.EpochDaysOutOfRange;
    const end = std.math.add(i64, days, duration.days) catch return error.EpochDaysOutOfRange;
    if (end > max_balanced_epoch_days or end < -max_balanced_epoch_days) {
        return error.EpochDaysOutOfRange;
    }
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
// RoundRelativeDuration for a date difference from `origin` to `dest`: NudgeToDayOrTime for
// days, which finds no dates and so stays inside the limits, else NudgeToCalendarUnit, and then
// BubbleRelativeDuration. `increment` steps of the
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
    const ends = DateTimeEnds{ .origin = origin, .dest = dest };
    if (smallest == .day) {
        const rounded = try round_date_time_difference(ends, .{ .date = duration }, largest, smallest, increment, mode);
        return rounded.date;
    }
    return round_calendar_difference(ends, duration, duration.sign(), largest, smallest, increment, mode);
}

//
// The time zone of a ZonedDateTime difference: how it turns a local date and time of day into
// an instant (GetEpochNanosecondsFor with `compatible`), and the exact instants of both ends.
//
pub const Zone = struct {
    context: *const anyopaque,
    convert: *const fn (context: *const anyopaque, date: Date, time: i64) Error!i128,
    origin_epoch: i128,
    dest_epoch: i128,
};

//
// The two date-times a difference runs between, each a date and its nanoseconds since midnight,
// and the time zone that places them when they belong to ZonedDateTimes.
//
pub const DateTimeEnds = struct {
    origin: Date,
    origin_time: i64 = 0,
    dest: Date,
    dest_time: i64 = 0,
    zone: ?Zone = null,

    //
    // The nanoseconds from the epoch of `date` at the origin's time of day: as UTC, or in the
    // time zone.
    //
    pub fn at_origin_time(ends: DateTimeEnds, date: Date) Error!i128 {
        if (ends.zone) |zone| return zone.convert(zone.context, date, ends.origin_time);
        return @as(i128, epoch_days_of(date)) * temporal_math.nanoseconds_per_day + ends.origin_time;
    }

    pub fn origin_nanoseconds(ends: DateTimeEnds) i128 {
        if (ends.zone) |zone| return zone.origin_epoch;
        return @as(i128, epoch_days_of(ends.origin)) * temporal_math.nanoseconds_per_day + ends.origin_time;
    }

    pub fn dest_nanoseconds(ends: DateTimeEnds) i128 {
        if (ends.zone) |zone| return zone.dest_epoch;
        return @as(i128, epoch_days_of(ends.dest)) * temporal_math.nanoseconds_per_day + ends.dest_time;
    }
};

//
// NudgeToCalendarUnit and BubbleRelativeDuration from `ends.origin`: the smallest unit's count
// is truncated to the increment, the date-times a step either side are found (a step further
// out when the destination lies beyond them, as a time zone can make it), and the
// destination's progress between them is rounded. `sign` is the whole duration's, its time
// included.
//
pub fn round_calendar_difference(
    ends: DateTimeEnds,
    duration: DateDuration,
    sign: i64,
    largest: Unit,
    smallest: Unit,
    increment: u32,
    mode: RoundingMode,
) Error!DateDuration {
    std.debug.assert(largest.is_date() and smallest.is_date());
    std.debug.assert(sign >= -1 and sign <= 1);
    if (sign == 0) {
        return duration;
    }
    const step: i64 = increment;
    var window = try __round_calendar_window(ends, duration, sign, smallest, step, false);
    const dest = ends.dest_nanoseconds();
    var expanded = false;
    const outside = sign * (dest - window.start_epoch) < 0 or sign * (window.end_epoch - dest) < 0;
    if (outside and (smallest == .year or smallest == .month)) {
        window = try __round_calendar_window(ends, duration, sign, smallest, step, true);
        expanded = true;
    }
    const numerator: i128 = @intCast(@abs(dest - window.start_epoch));
    const denominator: i128 = @intCast(@abs(window.end_epoch - window.start_epoch));
    std.debug.assert(denominator > 0);
    const scaled: i128 = sign * (@as(i128, @abs(window.r1)) * denominator + numerator * step);
    const rounded = @divExact(temporal_math.round_to_increment(scaled, step * denominator, mode), denominator);
    var result = window.start;
    var nudged = window.start_epoch;
    if (rounded == window.r1 + step * sign) {
        result = window.end;
        nudged = window.end_epoch;
        expanded = true;
    }
    if (!expanded or smallest == .week or largest == smallest) {
        return result;
    }
    return bubble(ends, result, sign, nudged, largest, temporal_math.larger(smallest, .day));
}

//
// NudgeToCalendarUnit's total, as TotalRelativeDuration takes it: the steps of `unit` from the
// origin, truncated, and the destination's progress through the next step, as the Number
// nearest the exact fraction.
//
pub fn total_calendar_difference(ends: DateTimeEnds, duration: DateDuration, sign: i64, unit: Unit) Error!f64 {
    std.debug.assert(unit.is_date());
    std.debug.assert(sign == -1 or sign == 1);
    var window = try __round_calendar_window(ends, duration, sign, unit, 1, false);
    const dest = ends.dest_nanoseconds();
    const outside = sign * (dest - window.start_epoch) < 0 or sign * (window.end_epoch - dest) < 0;
    if (outside and (unit == .year or unit == .month)) {
        window = try __round_calendar_window(ends, duration, sign, unit, 1, true);
    }
    const numerator = dest - window.start_epoch;
    const denominator = window.end_epoch - window.start_epoch;
    std.debug.assert(denominator != 0);
    return temporal_math.divide_to_number(@as(i128, window.r1) * denominator + sign * numerator, denominator);
}

//
// ComputeNudgeWindow: the durations of `r1` and a step further of the smallest unit, and the
// instants they reach from the origin. `shift` moves both a step further, for a destination
// past the first window.
//
pub const NudgeWindow = struct {
    r1: i64,
    start: DateDuration,
    end: DateDuration,
    start_epoch: i128,
    end_epoch: i128,
};

pub fn __round_calendar_window(ends: DateTimeEnds, duration: DateDuration, sign: i64, smallest: Unit, step: i64, shift: bool) Error!NudgeWindow {
    std.debug.assert(sign == -1 or sign == 1);
    std.debug.assert(step >= 1);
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
    var r1 = @divTrunc(value, step) * step;
    if (shift) {
        r1 += step * sign;
    }
    var end = start;
    __round_difference_set_unit(&start, smallest, r1);
    __round_difference_set_unit(&end, smallest, r1 + step * sign);
    var start_epoch = ends.origin_nanoseconds();
    if (start.sign() != 0) {
        start_epoch = try ends.at_origin_time(try add(ends.origin, start, .constrain));
    }
    const end_epoch = try ends.at_origin_time(try add(ends.origin, end, .constrain));
    return .{ .r1 = r1, .start = start, .end = end, .start_epoch = start_epoch, .end_epoch = end_epoch };
}

//
// BubbleRelativeDuration: each unit larger than `from` up to `largest` takes a carry while the
// date-time it reaches is not past `nudged`, the rounded destination. Weeks take part only when
// they are the largest unit.
//
pub fn bubble(ends: DateTimeEnds, duration: DateDuration, sign: i64, nudged: i128, largest: Unit, from: Unit) Error!DateDuration {
    std.debug.assert(sign == -1 or sign == 1);
    std.debug.assert(from.is_date());
    var result = duration;
    var index: usize = @intFromEnum(from);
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
        const carried_nanoseconds = try ends.at_origin_time(try add(ends.origin, carried, .constrain));
        if (sign * (nudged - carried_nanoseconds) < 0) {
            break;
        }
        result = carried;
    }
    return result;
}

//
// A difference of two date-times: a date part and the nanoseconds of its time part.
//
pub const DateTimeDuration = struct {
    date: DateDuration = .{},
    time: i128 = 0,

    pub fn sign(duration: DateTimeDuration) i64 {
        const date_sign = duration.date.sign();
        if (date_sign != 0) return date_sign;
        return std.math.sign(duration.time);
    }
};

//
// DifferenceISODateTime: the time difference, borrowing a day when its sign is against the
// dates', then the calendar difference, whose days move into the time when `largest` is a time
// unit.
//
pub fn difference_date_time(ends: DateTimeEnds, largest: Unit) DateTimeDuration {
    var time: i128 = @as(i128, ends.dest_time) - ends.origin_time;
    const time_sign: i64 = std.math.sign(time);
    const date_sign: i64 = -@as(i64, compare(ends.origin, ends.dest));
    var adjusted = ends.dest;
    if (time_sign != 0 and time_sign == -date_sign) {
        adjusted = temporal_iso.date_of_epoch_days(epoch_days_of(ends.dest) + time_sign);
        time -= time_sign * temporal_math.nanoseconds_per_day;
    }
    const date_largest = temporal_math.larger(.day, largest);
    var date = difference(ends.origin, adjusted, date_largest);
    if (largest != date_largest) {
        time += @as(i128, date.days) * temporal_math.nanoseconds_per_day;
        date.days = 0;
    }
    std.debug.assert(@abs(time) < temporal_math.nanoseconds_per_day or !largest.is_date());
    return .{ .date = date, .time = time };
}

//
// RoundRelativeDuration for a date-time difference: NudgeToCalendarUnit for a calendar unit,
// else NudgeToDayOrTime, then BubbleRelativeDuration when the rounding carried into a new day.
//
pub fn round_date_time_difference(
    ends: DateTimeEnds,
    duration: DateTimeDuration,
    largest: Unit,
    smallest: Unit,
    increment: u32,
    mode: RoundingMode,
) Error!DateTimeDuration {
    const sign = duration.sign();
    if (smallest.is_calendar() or (ends.zone != null and smallest == .day)) {
        const date = try round_calendar_difference(ends, duration.date, sign, largest, smallest, increment, mode);
        return .{ .date = date };
    }
    if (ends.zone != null) {
        return nudge_to_zoned_time(ends, duration, if (sign == 0) 1 else sign, largest, smallest, increment, mode);
    }
    const day = temporal_math.nanoseconds_per_day;
    const total = duration.time + @as(i128, duration.date.days) * day;
    const rounded = temporal_math.round_to_increment(total, smallest.nanoseconds().? * increment, mode);
    const whole_days = @divTrunc(total, day);
    const rounded_days = @divTrunc(rounded, day);
    const expanded = std.math.sign(rounded_days - whole_days) == std.math.sign(total);
    var result = DateTimeDuration{ .date = duration.date, .time = rounded };
    result.date.days = 0;
    if (largest.is_date()) {
        result.date.days = @intCast(rounded_days);
        result.time = rounded - rounded_days * day;
    }
    if (!expanded or sign == 0) {
        return result;
    }
    const nudged = ends.dest_nanoseconds() + (rounded - total);
    const bubbled = try bubble(ends, result.date, sign, nudged, largest, .day);
    if (std.meta.eql(bubbled, result.date)) {
        return result;
    }
    return .{ .date = bubbled };
}

//
// NudgeToZonedTime and BubbleRelativeDuration: the time part rounded within the day the date
// part reaches, whose length the time zone sets, carrying into the next day when the rounded
// time passes that day's end.
//
pub fn nudge_to_zoned_time(
    ends: DateTimeEnds,
    duration: DateTimeDuration,
    sign: i64,
    largest: Unit,
    smallest: Unit,
    increment: u32,
    mode: RoundingMode,
) Error!DateTimeDuration {
    std.debug.assert(ends.zone != null);
    std.debug.assert(sign == -1 or sign == 1);
    const start_date = try add(ends.origin, duration.date, .constrain);
    const end_date = temporal_iso.date_of_epoch_days(epoch_days_of(start_date) + sign);
    const start = try ends.at_origin_time(start_date);
    const end = try ends.at_origin_time(end_date);
    const unit = smallest.nanoseconds().? * increment;
    var rounded = temporal_math.round_to_increment(duration.time, unit, mode);
    const beyond = rounded - (end - start);
    var result = DateTimeDuration{ .date = duration.date };
    var nudged = rounded + start;
    var expanded = false;
    if (std.math.sign(beyond) != -sign) {
        rounded = temporal_math.round_to_increment(beyond, unit, mode);
        nudged = rounded + end;
        result.date.days += sign;
        expanded = true;
    }
    result.time = rounded;
    if (!expanded) {
        return result;
    }
    const bubbled = try bubble(ends, result.date, sign, nudged, largest, .day);
    if (std.meta.eql(bubbled, result.date)) {
        return result;
    }
    return .{ .date = bubbled };
}

test {
    _ = @import("temporal-calendar.test.zig");
}
