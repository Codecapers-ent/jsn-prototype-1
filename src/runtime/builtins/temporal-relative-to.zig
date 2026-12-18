//
// Built-in area: the relativeTo option of Temporal.Duration's compare, round and total
// (ECMA-262 Temporal, 7.5: GetTemporalRelativeToOption and the operations that use it). A
// relativeTo is a PlainDate, which gives years, months and weeks their lengths in the ISO
// calendar, or a ZonedDateTime, whose time zone also sets the length of each day. jsn supports
// the iso8601 calendar only. docs/temporal.md describes it.
//

const std = @import("std");
const define = @import("define.zig");
const duration_record = @import("duration-record.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal = @import("temporal.zig");
const temporal_calendar = @import("../temporal-calendar.zig");
const temporal_duration = @import("temporal-duration.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_math = @import("../temporal-math.zig");
const temporal_parse = @import("../temporal-parse.zig");
const temporal_plain_date = @import("temporal-plain-date.zig");
const temporal_plain_date_time = @import("temporal-plain-date-time.zig");
const temporal_plain_time = @import("temporal-plain-time.zig");
const temporal_zoned_date_time = @import("temporal-zoned-date-time.zig");
const time_zone = @import("temporal-time-zone.zig");
const value_module = @import("../value.zig");

const Date = temporal_iso.Date;
const DateDuration = temporal_calendar.DateDuration;
const DateTime = temporal_iso.DateTime;
const DateTimeDuration = temporal_calendar.DateTimeDuration;
const DateTimeEnds = temporal_calendar.DateTimeEnds;
const Record = duration_record.Record;
const RoundingMode = temporal_math.RoundingMode;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Time = temporal_iso.Time;
const TimeZone = time_zone.TimeZone;
const Unit = temporal_math.Unit;
const Value = value_module.Value;
const Wall = temporal_zoned_date_time.Wall;
const Zoned = temporal_zoned_date_time.Zoned;
const nanoseconds_per_day = temporal_math.nanoseconds_per_day;
const undefined_value = value_module.undefined_value;

//
// What a relativeTo option holds: nothing, a date (a PlainDate's, or a PlainDateTime's without
// its time), or a ZonedDateTime's instant and time zone.
//
pub const RelativeTo = union(enum) {
    none,
    plain: Date,
    zoned: Zoned,
};

// ==== Reading the option ====

//
// GetTemporalRelativeToOption(options) for an options object: a ZonedDateTime or a PlainDate
// as it is, a PlainDateTime's date, a property bag, or a string. Each without a time zone is a
// date.
//
pub fn read(rt: *Runtime, options: Value) Thrown!RelativeTo {
    std.debug.assert(value_module.is_object(options));
    const value = try object.get(rt, options, define.key_of(rt, "relativeTo"), options);
    if (value == undefined_value) {
        return .none;
    }
    if (value_module.is_object(value)) {
        return read_object(rt, value);
    }
    if (!value_module.is_string(value)) {
        return temporal.throw_temporal(rt, .type_error, "relativeTo must be object or string.");
    }
    return read_string(rt, value);
}

//
// An object relativeTo. A property bag gives its calendar, then its fields in alphabetical
// order with offset and timeZone among them; its date-time is kept in range. Without a
// timeZone it is a date. With one its offset, if written, must be one the zone has there.
//
pub fn read_object(rt: *Runtime, value: Value) Thrown!RelativeTo {
    std.debug.assert(value_module.is_object(value));
    if (object_layout.is_class(value, .temporal_zoned_date_time)) {
        return .{ .zoned = temporal_zoned_date_time.zoned_of(value) };
    }
    if (object_layout.is_class(value, .temporal_plain_date) or object_layout.is_class(value, .temporal_plain_date_time)) {
        return .{ .plain = temporal_plain_date.date_of(value) };
    }
    const calendar = try object.get(rt, value, define.key_of(rt, "calendar"), value);
    if (calendar != undefined_value) {
        try temporal_plain_date.to_calendar_identifier(rt, calendar);
    }
    const fields = try temporal_zoned_date_time.read_fields(rt, value, true);
    const date_time = try temporal_zoned_date_time.resolve(rt, fields.date_time, .constrain);
    const zone = fields.zone orelse return .{ .plain = date_time.date };
    const wall = Wall{ .date = date_time.date, .time = date_time.time, .offset = fields.offset };
    return zoned_of_wall(rt, zone, wall);
}

//
// A string relativeTo: a date-time, with a time zone annotation for a ZonedDateTime. A Z
// needs an annotation. A written offset is matched to the minute unless it has seconds.
//
pub fn read_string(rt: *Runtime, value: Value) Thrown!RelativeTo {
    std.debug.assert(value_module.is_string(value));
    var bytes = temporal.utf8_of(rt, value);
    defer temporal.free_utf8(rt, &bytes);
    const record = temporal_parse.parse_ixdtf(bytes.items, .date_time) catch |failure| return temporal.throw_parse_error(rt, failure);
    const is_z = record.offset != null and record.offset.? == .z;
    if (record.zone == null and is_z) {
        return temporal.throw_parse_error(rt, error.UtcDesignatorInDateTime);
    }
    var zone: ?TimeZone = null;
    if (record.zone) |annotation| {
        zone = time_zone.from_parsed(annotation.zone) orelse return temporal.throw_temporal(rt, .range_error, "Unknown time zone identifier");
    }
    if (record.calendar) |calendar| {
        try temporal_plain_date.canonicalize_calendar(rt, calendar);
    }
    const parsed = record.date.?;
    const fields = temporal_calendar.Fields{ .year = parsed.year, .month = parsed.month, .day = parsed.day };
    const date = temporal_calendar.date_of_fields(fields) orelse return temporal_plain_date.throw_outside_limits(rt);
    const found = zone orelse return .{ .plain = date };
    var wall = Wall{ .date = date, .time = null };
    const time = record.time orelse return zoned_of_wall(rt, found, wall);
    wall.time = temporal_plain_time.time_of_parsed(time);
    if (record.offset) |written| switch (written) {
        .z => wall.is_exact = true,
        .offset => |offset| {
            if (offset.fraction) |fraction| {
                if (fraction.nanoseconds() == null) {
                    return temporal.throw_parse_error(rt, error.FractionalTimeMoreThanNineDigits);
                }
            }
            wall.offset = offset.nanoseconds();
            wall.match_minutes = offset.second == null;
        },
    };
    return zoned_of_wall(rt, found, wall);
}

//
// InterpretISODateTimeOffset with compatible disambiguation and offset "reject".
//
fn zoned_of_wall(rt: *Runtime, zone: TimeZone, wall: Wall) Thrown!RelativeTo {
    std.debug.assert(wall.time != null or wall.offset == null);
    const epoch = temporal_zoned_date_time.interpret(zone, wall, .compatible, .reject) catch |failure| {
        return temporal_zoned_date_time.throw_interpret_error(rt, failure);
    };
    std.debug.assert(temporal_iso.is_valid_epoch_nanoseconds(epoch));
    return .{ .zoned = .{ .epoch = epoch, .zone = zone } };
}

// ==== Where a duration reaches ====

pub fn date_part(record: *const Record) DateDuration {
    return .{ .years = record.years, .months = record.months, .weeks = record.weeks, .days = record.days };
}

//
// AddZonedDateTime(relativeTo, duration, constrain): the instant the duration reaches.
//
pub fn zoned_target(rt: *Runtime, zoned: Zoned, record: *const Record) Thrown!i128 {
    const time = duration_record.time_nanoseconds(record);
    return temporal_zoned_date_time.add_to_zoned(rt, zoned, date_part(record), time, .constrain);
}

//
// The date-time a duration reaches from midnight of `date`: its time with 24-hour days added
// to midnight, whose whole days join its years, months and weeks in the calendar addition.
//
pub fn plain_target(rt: *Runtime, date: Date, record: *const Record) Thrown!DateTime {
    const time = temporal_duration.with_24_hour_days(record);
    std.debug.assert(date.month >= 1 and date.month <= 12);
    var part = date_part(record);
    part.days = std.math.cast(i64, @divFloor(time, nanoseconds_per_day)) orelse return duration_record.throw_invalid(rt);
    const target = temporal_calendar.add(date, part, .constrain) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
    const time_of_day = Time.from_nanoseconds(@intCast(@mod(time, nanoseconds_per_day)));
    return .{ .date = target, .time = time_of_day };
}

//
// The difference as a Duration: TemporalDurationFromInternal.
//
fn to_record(rt: *Runtime, result: DateTimeDuration, largest: Unit) Thrown!Record {
    const date = Record{ .years = result.date.years, .months = result.date.months, .weeks = result.date.weeks, .days = result.date.days };
    return duration_record.from_internal(date, result.time, largest) orelse duration_record.throw_invalid(rt);
}

fn check_time_duration(rt: *Runtime, time: i128) Thrown!i128 {
    if (@abs(time) > temporal_math.max_time_duration) {
        return temporal.throw_temporal(rt, .range_error, "TimeDuration exceeds maxTimeDuration.");
    }
    return time;
}

//
// The two ends of a plain difference, from midnight of `date` to `target`, each within the
// date-time limits.
//
fn plain_ends(rt: *Runtime, date: Date, target: DateTime) Thrown!DateTimeEnds {
    _ = try temporal_plain_date_time.check_limits(rt, .{ .date = date, .time = .{} });
    _ = try temporal_plain_date_time.check_limits(rt, target);
    return .{ .origin = date, .dest = target.date, .dest_time = target.time.nanoseconds() };
}

//
// The two ends of a zoned difference, with the time zone placing the dates it tries. The
// ends hold a pointer to `zoned.zone`, which must outlive them.
//
fn zoned_ends(zoned: *const Zoned, target: i128) DateTimeEnds {
    const start = time_zone.local_of(zoned.zone, zoned.epoch);
    const end = time_zone.local_of(zoned.zone, target);
    return .{
        .origin = start.date,
        .origin_time = start.time.nanoseconds(),
        .dest = end.date,
        .dest_time = end.time.nanoseconds(),
        .zone = .{ .context = &zoned.zone, .convert = temporal_zoned_date_time.__zone_convert, .origin_epoch = zoned.epoch, .dest_epoch = target },
    };
}

// ==== round ====

//
// Temporal.Duration.prototype.round with a relativeTo: where the duration reaches, then the
// difference from relativeTo to there, rounded: DifferencePlainDateTimeWithRounding or
// DifferenceZonedDateTimeWithRounding. A zoned result with a date largest unit keeps its days
// and balances its time up to hours.
//
pub fn round(rt: *Runtime, record: *const Record, relative: RelativeTo, largest: Unit, smallest: Unit, increment: u32, mode: RoundingMode) Thrown!Record {
    std.debug.assert(relative != .none);
    std.debug.assert(increment >= 1);
    switch (relative) {
        .none => unreachable,
        .plain => |date| {
            const target = try plain_target(rt, date, record);
            if (temporal_plain_date_time.compare_date_times(.{ .date = date, .time = .{} }, target) == 0) {
                return to_record(rt, .{}, largest);
            }
            const ends = try plain_ends(rt, date, target);
            var result = temporal_calendar.difference_date_time(ends, largest);
            if (smallest != .nanosecond or increment != 1) {
                result = temporal_calendar.round_date_time_difference(ends, result, largest, smallest, increment, mode) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
            }
            return to_record(rt, result, largest);
        },
        .zoned => |zoned| {
            const target = try zoned_target(rt, zoned, record);
            if (!largest.is_date()) {
                const rounded = temporal_math.round_to_increment(target - zoned.epoch, smallest.nanoseconds().? * increment, mode);
                return to_record(rt, .{ .time = try check_time_duration(rt, rounded) }, largest);
            }
            const other = Zoned{ .epoch = target, .zone = zoned.zone };
            const result = try temporal_zoned_date_time.round_difference(rt, zoned, other, largest, smallest, increment, mode);
            return to_record(rt, result, .hour);
        },
    }
}

// ==== total ====

//
// Temporal.Duration.prototype.total with a relativeTo: DifferencePlainDateTimeWithTotal or
// DifferenceZonedDateTimeWithTotal from relativeTo to where the duration reaches.
//
pub fn total(rt: *Runtime, record: *const Record, relative: RelativeTo, unit: Unit) Thrown!f64 {
    std.debug.assert(relative != .none);
    switch (relative) {
        .none => unreachable,
        .plain => |date| {
            const target = try plain_target(rt, date, record);
            if (temporal_plain_date_time.compare_date_times(.{ .date = date, .time = .{} }, target) == 0) {
                return 0;
            }
            const ends = try plain_ends(rt, date, target);
            return total_relative(rt, ends, temporal_calendar.difference_date_time(ends, unit), unit);
        },
        .zoned => |zoned| {
            const target = try zoned_target(rt, zoned, record);
            if (!unit.is_date()) {
                return temporal_math.divide_to_number(target - zoned.epoch, unit.nanoseconds().?);
            }
            const other = Zoned{ .epoch = target, .zone = zoned.zone };
            const difference = temporal_zoned_date_time.difference_zoned(zoned, other, unit) catch |failure| return time_zone.throw_error(rt, failure);
            return total_relative(rt, zoned_ends(&zoned, target), difference, unit);
        },
    }
}

//
// TotalRelativeDuration: a calendar unit, or a day of a time zone, counts the steps from the
// origin and the progress through the next one; any other unit divides the time with 24-hour
// days.
//
pub fn total_relative(rt: *Runtime, ends: DateTimeEnds, duration: DateTimeDuration, unit: Unit) Thrown!f64 {
    std.debug.assert(ends.origin_time >= 0 and ends.origin_time < nanoseconds_per_day);
    if (unit.is_calendar() or (ends.zone != null and unit == .day)) {
        const sign: i64 = if (duration.sign() < 0) -1 else 1;
        return temporal_calendar.total_calendar_difference(ends, duration.date, sign, unit) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
    }
    const time = duration.time + @as(i128, duration.date.days) * nanoseconds_per_day;
    return temporal_math.divide_to_number(time, unit.nanoseconds().?);
}

// ==== compare ====

//
// Temporal.Duration.compare for durations that are not equal: with a ZonedDateTime and a date
// unit, the instants each reaches; else their times with days, which a calendar unit turns
// into days from a PlainDate that must be given.
//
pub fn compare(rt: *Runtime, one: *const Record, two: *const Record, relative: RelativeTo) Thrown!i2 {
    const largest_one = duration_record.default_largest_unit(one);
    const largest_two = duration_record.default_largest_unit(two);
    if (relative == .zoned and (largest_one.is_date() or largest_two.is_date())) {
        const first = try zoned_target(rt, relative.zoned, one);
        const second = try zoned_target(rt, relative.zoned, two);
        return order(first, second);
    }
    var days_one = one.days;
    var days_two = two.days;
    if (largest_one.is_calendar() or largest_two.is_calendar()) {
        if (relative != .plain) {
            return temporal.throw_temporal(rt, .range_error, "");
        }
        days_one = try date_duration_days(rt, one, relative.plain);
        days_two = try date_duration_days(rt, two, relative.plain);
    }
    const first = duration_record.time_nanoseconds(one) + @as(i128, days_one) * nanoseconds_per_day;
    const second = duration_record.time_nanoseconds(two) + @as(i128, days_two) * nanoseconds_per_day;
    return order(try check_time_duration(rt, first), try check_time_duration(rt, second));
}

fn order(first: i128, second: i128) i2 {
    if (first < second) {
        return -1;
    }
    if (first > second) {
        return 1;
    }
    return 0;
}

//
// DateDurationDays: the duration's days and the days its years, months and weeks span from
// `date`.
//
pub fn date_duration_days(rt: *Runtime, record: *const Record, date: Date) Thrown!i64 {
    var part = date_part(record);
    part.days = 0;
    if (part.sign() == 0) {
        return record.days;
    }
    const later = temporal_calendar.add(date, part, .constrain) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
    const spanned = temporal_calendar.epoch_days_of(later) - temporal_calendar.epoch_days_of(date);
    std.debug.assert(@abs(spanned) < 1 << 40);
    return std.math.add(i64, record.days, spanned) catch duration_record.throw_invalid(rt);
}

test {
    _ = @import("temporal-relative-to.test.zig");
}
