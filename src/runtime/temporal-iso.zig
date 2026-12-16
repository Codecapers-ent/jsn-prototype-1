//
// ISO 8601 dates and times as Temporal counts them: the proleptic Gregorian calendar, epoch
// nanoseconds and their limits, and the strings temporal_rs writes for them. It holds no runtime
// values. docs/temporal.md describes how the Temporal built-ins use it.
//

const std = @import("std");
const temporal_math = @import("temporal-math.zig");

pub const nanoseconds_per_day = temporal_math.nanoseconds_per_day;

//
// The largest epoch nanoseconds an Instant may have: 10^8 days either side of the epoch.
//
pub const max_epoch_nanoseconds: i128 = 8_640_000_000_000_000_000_000;

pub fn is_valid_epoch_nanoseconds(nanoseconds: i128) bool {
    return nanoseconds >= -max_epoch_nanoseconds and nanoseconds <= max_epoch_nanoseconds;
}

pub const Date = struct { year: i32, month: u8, day: u8 };

pub const Time = struct {
    hour: u8 = 0,
    minute: u8 = 0,
    second: u8 = 0,
    millisecond: u16 = 0,
    microsecond: u16 = 0,
    nanosecond: u16 = 0,

    //
    // The nanoseconds since midnight.
    //
    pub fn nanoseconds(time: Time) i64 {
        return ((@as(i64, time.hour) * 60 + time.minute) * 60 + time.second) * 1_000_000_000 +
            @as(i64, time.millisecond) * 1_000_000 + @as(i64, time.microsecond) * 1000 + time.nanosecond;
    }

    //
    // The nanoseconds of the second.
    //
    pub fn subsecond(time: Time) u32 {
        return @as(u32, time.millisecond) * 1_000_000 + @as(u32, time.microsecond) * 1000 + time.nanosecond;
    }

    pub fn from_nanoseconds(total: i64) Time {
        std.debug.assert(total >= 0 and total < nanoseconds_per_day);
        const ns: u64 = @intCast(total);
        return .{
            .hour = @intCast(ns / 3_600_000_000_000),
            .minute = @intCast(ns / 60_000_000_000 % 60),
            .second = @intCast(ns / 1_000_000_000 % 60),
            .millisecond = @intCast(ns / 1_000_000 % 1000),
            .microsecond = @intCast(ns / 1000 % 1000),
            .nanosecond = @intCast(ns % 1000),
        };
    }
};

pub const DateTime = struct { date: Date, time: Time };

//
// The day number of a date counted from 1970-01-01.
//
pub fn epoch_days(year: i64, month: i64, day: i64) i64 {
    const y = if (month <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const year_of_era = y - era * 400;
    const shifted_month = if (month <= 2) month + 9 else month - 3;
    const day_of_year = @divFloor(153 * shifted_month + 2, 5) + day - 1;
    const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100) + day_of_year;
    return era * 146097 + day_of_era - 719468;
}

pub fn date_of_epoch_days(days: i64) Date {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const day_of_era = z - era * 146097;
    const year_of_era = @divFloor(day_of_era - @divFloor(day_of_era, 1460) + @divFloor(day_of_era, 36524) - @divFloor(day_of_era, 146096), 365);
    const day_of_year = day_of_era - (365 * year_of_era + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100));
    const shifted_month = @divFloor(5 * day_of_year + 2, 153);
    const day = day_of_year - @divFloor(153 * shifted_month + 2, 5) + 1;
    const month = if (shifted_month < 10) shifted_month + 3 else shifted_month - 9;
    const year = year_of_era + era * 400 + @as(i64, if (month <= 2) 1 else 0);
    return .{ .year = @intCast(year), .month = @intCast(month), .day = @intCast(day) };
}

//
// The date and time of an epoch nanosecond count, as UTC wall-clock fields.
//
pub fn date_time_of_epoch(nanoseconds: i128) DateTime {
    const days = @divFloor(nanoseconds, nanoseconds_per_day);
    const rest = nanoseconds - days * nanoseconds_per_day;
    return .{
        .date = date_of_epoch_days(@intCast(days)),
        .time = Time.from_nanoseconds(@intCast(rest)),
    };
}

//
// The epoch nanoseconds of wall-clock fields read as UTC.
//
pub fn epoch_of_date_time(date_time: DateTime) i128 {
    const days = epoch_days(date_time.date.year, date_time.date.month, date_time.date.day);
    return @as(i128, days) * nanoseconds_per_day + date_time.time.nanoseconds();
}

// ==== Strings ====

//
// How many digits of the seconds a string shows: up to the minute, an exact number of
// fraction digits, or as many as the value needs (auto).
//
pub const Precision = union(enum) {
    auto,
    minute,
    digits: u4,
};

//
// A year as four digits from 0 to 9999, else as a sign and six digits.
//
pub fn write_year(writer: *std.Io.Writer, year: i32) std.Io.Writer.Error!void {
    if (year >= 0 and year <= 9999) {
        try writer.print("{d:0>4}", .{@as(u32, @intCast(year))});
    } else {
        try writer.print("{c}{d:0>6}", .{ @as(u8, if (year < 0) '-' else '+'), @abs(year) });
    }
}

pub fn write_date(writer: *std.Io.Writer, date: Date) std.Io.Writer.Error!void {
    try write_year(writer, date.year);
    try writer.print("-{d:0>2}-{d:0>2}", .{ date.month, date.day });
}

pub fn write_time(writer: *std.Io.Writer, time: Time, precision: Precision) std.Io.Writer.Error!void {
    try writer.print("{d:0>2}:{d:0>2}", .{ time.hour, time.minute });
    switch (precision) {
        .minute => return,
        .auto => {
            try writer.print(":{d:0>2}", .{time.second});
            try temporal_math.write_fraction(writer, time.subsecond(), null);
        },
        .digits => |count| {
            try writer.print(":{d:0>2}", .{time.second});
            try temporal_math.write_fraction(writer, time.subsecond(), count);
        },
    }
}

//
// An offset written to the minute: its nanoseconds rounded half away from zero.
//
pub fn write_offset(writer: *std.Io.Writer, offset_nanoseconds: i128) std.Io.Writer.Error!void {
    const rounded = temporal_math.round_to_increment(offset_nanoseconds, 60_000_000_000, .half_expand);
    const minutes: i64 = @intCast(@divTrunc(rounded, 60_000_000_000));
    const magnitude: u64 = @abs(minutes);
    try writer.print("{c}{d:0>2}:{d:0>2}", .{ @as(u8, if (minutes < 0) '-' else '+'), magnitude / 60, magnitude % 60 });
}

test {
    _ = @import("temporal-iso.test.zig");
}
