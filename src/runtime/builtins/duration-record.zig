//
// Built-in area: duration records (ECMA-262 Temporal, 7.5), which Intl.DurationFormat formats
// and Temporal.Duration will hold. ToTemporalDuration reads one from an object's fields or from
// an ISO 8601 duration string such as "P1DT2H30M", and IsValidDuration checks it. The errors are
// node 26's, whose V8 does this with the temporal_rs library: "Temporal error: " and then that
// library's message.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");
const temporal_math = @import("../temporal-math.zig");
const temporal_duration = @import("temporal-duration.zig");

pub const Unit = temporal_math.Unit;

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// A duration's ten fields. temporal_rs keeps the date fields and the first time fields as 64-bit
// integers and microseconds and nanoseconds as 128-bit ones, and a valid duration fits them.
//
pub const Record = struct {
    years: i64 = 0,
    months: i64 = 0,
    weeks: i64 = 0,
    days: i64 = 0,
    hours: i64 = 0,
    minutes: i64 = 0,
    seconds: i64 = 0,
    milliseconds: i64 = 0,
    microseconds: i128 = 0,
    nanoseconds: i128 = 0,

    //
    // DurationSign(duration): the sign of its first field that is not zero, or 0.
    //
    pub fn sign(record: *const Record) i2 {
        inline for (field_names_in_order) |name| {
            const value = @field(record, name);
            if (value < 0) return -1;
            if (value > 0) return 1;
        }
        return 0;
    }

    //
    // The whole time part, days included, in nanoseconds.
    //
    pub fn total_nanoseconds(record: *const Record) i256 {
        var total: i256 = record.nanoseconds;
        total += @as(i256, record.microseconds) * 1_000;
        total += @as(i256, record.milliseconds) * 1_000_000;
        total += @as(i256, record.seconds) * 1_000_000_000;
        total += @as(i256, record.minutes) * 60_000_000_000;
        total += @as(i256, record.hours) * 3_600_000_000_000;
        total += @as(i256, record.days) * 86_400_000_000_000;
        return total;
    }
};

//
// The fields from the largest unit to the smallest.
//
pub const field_names_in_order = [_][]const u8{
    "years", "months", "weeks", "days", "hours", "minutes", "seconds", "milliseconds", "microseconds", "nanoseconds",
};

//
// The fields in the order ToTemporalPartialDurationRecord reads them: alphabetical.
//
const field_names_alphabetical = [_][]const u8{
    "days", "hours", "microseconds", "milliseconds", "minutes", "months", "nanoseconds", "seconds", "weeks", "years",
};

pub fn throw_temporal(rt: *Runtime, kind: errors.ErrorKind, comptime message: []const u8) Thrown {
    return errors.throw_error(rt, kind, "Temporal error: " ++ message);
}

//
// IsValidDuration(record): every field has the same sign, years, months and weeks are below
// 2^32, and the time part, days included, is below 2^53 seconds.
//
pub fn is_valid(record: *const Record) bool {
    var sign: i2 = 0;
    inline for (field_names_in_order) |name| {
        const value = @field(record, name);
        if (value != 0) {
            const field_sign: i2 = if (value < 0) -1 else 1;
            if (sign != 0 and field_sign != sign) return false;
            sign = field_sign;
        }
    }
    const limit: i64 = 1 << 32;
    if (@abs(record.years) >= limit or @abs(record.months) >= limit or @abs(record.weeks) >= limit) return false;
    // temporal_rs first passes seconds and the smaller units through doubles, as their Numbers
    // would be, which can round a value just below the limit up to it.
    var rounded = record.*;
    rounded.seconds = through_double(i64, record.seconds);
    rounded.milliseconds = through_double(i64, record.milliseconds);
    rounded.microseconds = through_double(i128, record.microseconds);
    rounded.nanoseconds = through_double(i128, record.nanoseconds);
    const seconds_limit: i256 = (1 << 53) * 1_000_000_000;
    return @abs(rounded.total_nanoseconds()) < seconds_limit;
}

pub fn through_double(comptime T: type, value: T) T {
    const number: f64 = @floatFromInt(value);
    const bound = std.math.ldexp(@as(f64, 1.0), @bitSizeOf(T) - 1);
    if (number >= bound) return std.math.maxInt(T);
    if (number < -bound) return std.math.minInt(T);
    return @intFromFloat(number);
}

//
// TimeDurationFromComponents: the hours and smaller units as one count of nanoseconds. A
// valid duration's fits in 128 bits.
//
pub fn time_nanoseconds(record: *const Record) i128 {
    var total: i128 = record.nanoseconds;
    total += record.microseconds * 1_000;
    total += @as(i128, record.milliseconds) * 1_000_000;
    total += @as(i128, record.seconds) * 1_000_000_000;
    total += @as(i128, record.minutes) * 60_000_000_000;
    total += @as(i128, record.hours) * 3_600_000_000_000;
    return total;
}

//
// DefaultTemporalLargestUnit(duration): the unit of its first field that is not zero, or
// nanoseconds.
//
pub fn default_largest_unit(record: *const Record) Unit {
    inline for (field_names_in_order, 0..) |name, index| {
        if (@field(record, name) != 0) return @enumFromInt(index);
    }
    return .nanosecond;
}

//
// CreateNegatedTemporalDuration's fields. Zero stays zero rather than becoming -0, as node's
// fields are integers.
//
pub fn negated(record: *const Record) Record {
    var result: Record = .{};
    inline for (field_names_in_order) |name| @field(result, name) = -@field(record, name);
    return result;
}

pub fn absolute(record: *const Record) Record {
    return if (record.sign() < 0) negated(record) else record.*;
}

//
// TemporalDurationFromInternal(internalDuration, largestUnit): the date fields as given, and
// the time duration spread over the units up to largestUnit, where a date unit takes whole
// 24-hour days. Null when the result is not a valid duration.
//
pub fn from_internal(date: Record, time: i128, largest: Unit) ?Record {
    var rest: u128 = @abs(time);
    var parts = [_]u128{0} ** 7; // days, hours, minutes, seconds, ms, µs, ns
    const divisors = [_]u128{ 24, 60, 60, 1000, 1000, 1000 };
    // The index of the largest part the time may fill: 0 for days ... 6 for nanoseconds.
    const top: usize = if (largest.is_date()) 0 else @intFromEnum(largest) - @intFromEnum(Unit.day);
    var index: usize = 6;
    while (index > top) : (index -= 1) {
        parts[index] = rest % divisors[index - 1];
        rest /= divisors[index - 1];
    }
    parts[top] = rest;
    const sign: i128 = if (time < 0) -1 else 1;
    var result: Record = .{ .years = date.years, .months = date.months, .weeks = date.weeks };
    const days = std.math.cast(i64, sign * @as(i128, @intCast(parts[0]))) orelse return null;
    result.days = std.math.add(i64, date.days, days) catch return null;
    result.hours = std.math.cast(i64, sign * @as(i128, @intCast(parts[1]))) orelse return null;
    result.minutes = std.math.cast(i64, sign * @as(i128, @intCast(parts[2]))) orelse return null;
    result.seconds = std.math.cast(i64, sign * @as(i128, @intCast(parts[3]))) orelse return null;
    result.milliseconds = std.math.cast(i64, sign * @as(i128, @intCast(parts[4]))) orelse return null;
    result.microseconds = sign * @as(i128, @intCast(parts[5]));
    result.nanoseconds = sign * @as(i128, @intCast(parts[6]));
    if (!is_valid(&result)) return null;
    return result;
}

//
// TemporalDurationToString(duration, precision), as temporal_rs writes it: the sign, P, the
// date units that are not zero, then after T the hours and minutes that are not zero and the
// seconds with their fraction. The seconds appear when they or their fraction are not zero,
// when nothing else would, or when the precision is fixed (null is auto).
//
pub fn write_string(writer: *std.Io.Writer, record: *const Record, precision: ?u4) std.Io.Writer.Error!void {
    const magnitude = absolute(record);
    if (record.sign() < 0) try writer.writeByte('-');
    try writer.writeByte('P');
    const has_date = magnitude.years != 0 or magnitude.months != 0 or magnitude.weeks != 0 or magnitude.days != 0;
    if (magnitude.years != 0) try writer.print("{d}Y", .{magnitude.years});
    if (magnitude.months != 0) try writer.print("{d}M", .{magnitude.months});
    if (magnitude.weeks != 0) try writer.print("{d}W", .{magnitude.weeks});
    if (magnitude.days != 0) try writer.print("{d}D", .{magnitude.days});
    var seconds_duration: i128 = magnitude.nanoseconds + magnitude.microseconds * 1_000;
    seconds_duration += @as(i128, magnitude.milliseconds) * 1_000_000 + @as(i128, magnitude.seconds) * 1_000_000_000;
    const whole_seconds = @divTrunc(seconds_duration, 1_000_000_000);
    const fraction: u32 = @intCast(@rem(seconds_duration, 1_000_000_000));
    const below_minute = !has_date and magnitude.hours == 0 and magnitude.minutes == 0;
    const write_seconds = whole_seconds != 0 or fraction != 0 or below_minute or precision != null;
    if (magnitude.hours != 0 or magnitude.minutes != 0 or write_seconds) try writer.writeByte('T');
    if (magnitude.hours != 0) try writer.print("{d}H", .{magnitude.hours});
    if (magnitude.minutes != 0) try writer.print("{d}M", .{magnitude.minutes});
    if (write_seconds) {
        try writer.print("{d}", .{whole_seconds});
        try temporal_math.write_fraction(writer, fraction, precision);
        try writer.writeByte('S');
    }
}

pub fn require_valid(rt: *Runtime, record: Record) Thrown!Record {
    if (!is_valid(&record)) return throw_temporal(rt, .range_error, "Duration was not valid.");
    return record;
}

//
// ToTemporalDuration(item) for an item that is not a Temporal.Duration: an object's fields, or a
// duration string. Anything else is a TypeError.
//
pub fn to_duration(rt: *Runtime, item: Value) Thrown!Record {
    if (object_layout.is_class(item, .temporal_duration)) return temporal_duration.record_of(item);
    if (value_module.is_object(item)) return from_fields(rt, item);
    if (value_module.is_string(item)) {
        const gpa = runtime_state.system_allocator(rt);
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        string.append_utf8(rt, &bytes, gpa, item, true) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        const parsed = parse(bytes.items) catch |failure| return throw_parse_error(rt, failure);
        return require_valid(rt, try record_of_parsed(rt, &parsed));
    }
    return throw_temporal(rt, .type_error, "Duration argument must be Duration or string.");
}

//
// A partial duration record: the fields given, with a bit for each in `present`, in the order
// of field_names_in_order. A microseconds or nanoseconds field too large for 128 bits is kept
// as an error to throw later, as temporal_rs reports it only when it builds the duration.
//
pub const Partial = struct {
    record: Record = .{},
    present: u10 = 0,
    too_large: enum { none, microseconds, nanoseconds } = .none,
};

//
// ToTemporalPartialDurationRecord(item): reads the fields in alphabetical order. Each that is
// not undefined must be an integral Number; one of the 64-bit fields beyond 64 bits is its own
// RangeError at once. At least one field must be given.
//
pub fn partial_from_fields(rt: *Runtime, item: Value) Thrown!Partial {
    if (!value_module.is_object(item)) return throw_temporal(rt, .type_error, "Must provide a duration.");
    var partial: Partial = .{};
    inline for (field_names_alphabetical) |name| {
        const raw = try object.get(rt, item, define.key_of(rt, name), item);
        if (raw != undefined_value) {
            const number = try conversions.to_number(rt, raw);
            if (!std.math.isFinite(number) or @trunc(number) != number) {
                return throw_temporal(rt, .range_error, "Expected finite integer.");
            }
            const index = comptime field_index(name);
            partial.present |= @as(u10, 1) << index;
            const FieldType = @TypeOf(@field(partial.record, name));
            const bound = std.math.ldexp(@as(f64, 1.0), @bitSizeOf(FieldType) - 1);
            if (number >= bound or number < -bound) {
                if (comptime std.mem.eql(u8, name, "microseconds")) {
                    if (partial.too_large == .none) partial.too_large = .microseconds;
                } else if (comptime std.mem.eql(u8, name, "nanoseconds")) {
                    if (partial.too_large == .none) partial.too_large = .nanoseconds;
                } else {
                    return throw_temporal(rt, .range_error, "Duration field out of range.");
                }
            } else {
                @field(partial.record, name) = @intFromFloat(number);
            }
        }
    }
    if (partial.present == 0) return throw_temporal(rt, .type_error, "Did not provide any valid Duration fields.");
    return partial;
}

fn field_index(comptime name: []const u8) u4 {
    for (field_names_in_order, 0..) |candidate, index| {
        if (std.mem.eql(u8, candidate, name)) return index;
    }
    unreachable;
}

//
// Duration::from_partial_duration: the fields given over `base`'s, then the deferred range
// error, then the validity check.
//
pub fn complete_partial(rt: *Runtime, partial: *const Partial, base: *const Record) Thrown!Record {
    switch (partial.too_large) {
        .none => {},
        .microseconds => return throw_temporal(rt, .range_error, "\u{03BC}s out of range"),
        .nanoseconds => return throw_temporal(rt, .range_error, "ns out of range"),
    }
    var record = base.*;
    inline for (field_names_in_order, 0..) |name, index| {
        if (partial.present & (@as(u10, 1) << index) != 0) @field(record, name) = @field(partial.record, name);
    }
    return require_valid(rt, record);
}

fn from_fields(rt: *Runtime, item: Value) Thrown!Record {
    const partial = try partial_from_fields(rt, item);
    return complete_partial(rt, &partial, &.{});
}

pub fn throw_invalid(rt: *Runtime) Thrown {
    return throw_temporal(rt, .range_error, "Duration was not valid.");
}

//
// The ways a duration string can fail to parse, with temporal_rs's messages.
//
pub const ParseError = error{
    AbruptEnd,
    InvalidEnd,
    DurationDesignator,
    TimeDurationDesignator,
    ValueExceededRange,
    DateDurationPartOrder,
    TimeDurationPartOrder,
    FractionPart,
    FractionTooLong,
};

pub fn parse_error_message(failure: ParseError) []const u8 {
    return switch (failure) {
        error.AbruptEnd => "Temporal error: Parsing ended abruptly.",
        error.InvalidEnd => "Temporal error: Unexpected character found after parsing was completed.",
        error.DurationDesignator => "Temporal error: Invalid duration designator.",
        error.TimeDurationDesignator => "Temporal error: Invalid time duration designator.",
        error.ValueExceededRange => "Temporal error: Provided Duration field value exceeds supported range.",
        error.DateDurationPartOrder => "Temporal error: Invalid date duration part order.",
        error.TimeDurationPartOrder => "Temporal error: Invalid time duration part order.",
        error.FractionPart => "Temporal error: Invalid character while parsing fraction part value.",
        error.FractionTooLong => "Temporal error: Fractional time exceeds nine digits.",
    };
}

fn throw_parse_error(rt: *Runtime, failure: ParseError) Thrown {
    return errors.throw_range_error(rt, parse_error_message(failure));
}

//
// A parsed duration string before its fields are balanced: the date fields, the whole hours,
// minutes and seconds, and the fraction of the last time unit written, in nanoseconds of that
// unit's one (0 to 999,999,999).
//
pub const Parsed = struct {
    negative: bool = false,
    years: u32 = 0,
    months: u32 = 0,
    weeks: u32 = 0,
    days: u64 = 0,
    hours: u64 = 0,
    minutes: u64 = 0,
    seconds: u64 = 0,
    fraction: u64 = 0,
    // The unit the fraction belongs to.
    fraction_unit: enum { none, hours, minutes, seconds } = .none,
};

const Cursor = struct {
    text: []const u8,
    position: usize = 0,

    fn peek(cursor: *const Cursor) ?u8 {
        return if (cursor.position < cursor.text.len) cursor.text[cursor.position] else null;
    }

    fn next(cursor: *Cursor) ?u8 {
        const byte = cursor.peek() orelse return null;
        cursor.position += 1;
        return byte;
    }

    fn next_digit(cursor: *Cursor) ?u8 {
        const byte = cursor.peek() orelse return null;
        if (!std.ascii.isDigit(byte)) return null;
        cursor.position += 1;
        return byte - '0';
    }

    fn integer(cursor: *Cursor, first: u8) ParseError!u64 {
        var value: u64 = first;
        while (cursor.next_digit()) |digit| {
            value = std.math.mul(u64, value, 10) catch return error.ValueExceededRange;
            value = std.math.add(u64, value, digit) catch return error.ValueExceededRange;
        }
        return value;
    }
};

//
// ParseTemporalDurationString's grammar, as temporal_rs reads it: an optional ASCII sign, P, the
// date units in order, then T and the time units in order, where only the last unit written may
// have a fraction of up to nine digits after "." or ",". Letters may be in either case.
//
pub fn parse(text: []const u8) ParseError!Parsed {
    var cursor: Cursor = .{ .text = text };
    var result: Parsed = .{};
    if (cursor.peek()) |byte| {
        if (byte == '+' or byte == '-') {
            result.negative = byte == '-';
            cursor.position += 1;
        }
    }
    const designator = cursor.next() orelse return error.AbruptEnd;
    if (designator != 'P' and designator != 'p') return error.DurationDesignator;
    if (cursor.peek() == null) return error.AbruptEnd;
    // The date units: years, months, weeks and days, each at most once and in that order.
    var previous_date: u8 = 0;
    while (cursor.next_digit()) |first| {
        const value = try cursor.integer(first);
        const unit = cursor.next() orelse return error.AbruptEnd;
        const rank: u8 = switch (std.ascii.toUpper(unit)) {
            'Y' => 1,
            'M' => 2,
            'W' => 3,
            'D' => 4,
            else => return error.AbruptEnd,
        };
        if (previous_date > rank) return error.DateDurationPartOrder;
        switch (rank) {
            1 => result.years = std.math.cast(u32, value) orelse return error.ValueExceededRange,
            2 => result.months = std.math.cast(u32, value) orelse return error.ValueExceededRange,
            3 => result.weeks = std.math.cast(u32, value) orelse return error.ValueExceededRange,
            else => result.days = value,
        }
        previous_date = rank;
    }
    // The time units after T: hours, minutes and seconds.
    if (cursor.peek()) |byte| {
        if (byte == 'T' or byte == 't') {
            cursor.position += 1;
            var previous_time: u8 = 0;
            while (cursor.next_digit()) |first| {
                const value = try cursor.integer(first);
                const fraction = try parse_fraction(&cursor);
                const unit = cursor.next() orelse return error.AbruptEnd;
                const rank: u8 = switch (std.ascii.toUpper(unit)) {
                    'H' => 1,
                    'M' => 2,
                    'S' => 3,
                    else => return error.AbruptEnd,
                };
                if (previous_time > rank) return error.TimeDurationPartOrder;
                switch (rank) {
                    1 => result.hours = value,
                    2 => result.minutes = value,
                    else => result.seconds = value,
                }
                previous_time = rank;
                if (fraction) |nanoseconds| {
                    result.fraction = nanoseconds;
                    result.fraction_unit = switch (rank) {
                        1 => .hours,
                        2 => .minutes,
                        else => .seconds,
                    };
                    break;
                }
            }
            if (previous_time == 0) return error.TimeDurationDesignator;
        }
    }
    if (cursor.peek() != null) return error.InvalidEnd;
    return result;
}

//
// A fraction after "." or ",": its value in billionths, or null when there is none.
//
fn parse_fraction(cursor: *Cursor) ParseError!?u64 {
    const separator = cursor.peek() orelse return null;
    if (separator != '.' and separator != ',') return null;
    cursor.position += 1;
    var value: u64 = 0;
    var count: usize = 0;
    while (cursor.next_digit()) |digit| {
        if (count < 9) value = value * 10 + digit;
        count += 1;
    }
    if (count == 0) return error.FractionPart;
    if (count > 9) return error.FractionTooLong;
    while (count < 9) : (count += 1) value *= 10;
    return value;
}

//
// The record of a parsed string: a fraction of an hour or a minute becomes the smaller time
// units, and the sign applies to every field. A field beyond 64 bits cannot be valid.
//
fn record_of_parsed(rt: *Runtime, parsed: *const Parsed) Thrown!Record {
    var record: Record = .{
        .years = parsed.years,
        .months = parsed.months,
        .weeks = parsed.weeks,
        .days = std.math.cast(i64, parsed.days) orelse return throw_temporal(rt, .range_error, "Duration was not valid."),
        .hours = std.math.cast(i64, parsed.hours) orelse return throw_temporal(rt, .range_error, "Duration was not valid."),
        .minutes = std.math.cast(i64, parsed.minutes) orelse return throw_temporal(rt, .range_error, "Duration was not valid."),
        .seconds = std.math.cast(i64, parsed.seconds) orelse return throw_temporal(rt, .range_error, "Duration was not valid."),
    };
    const unit_nanoseconds: u64 = switch (parsed.fraction_unit) {
        .none => 0,
        .hours => 3_600,
        .minutes => 60,
        .seconds => 1,
    };
    var rest: i128 = @as(i128, parsed.fraction) * unit_nanoseconds;
    if (parsed.fraction_unit == .hours) {
        record.minutes = @intCast(@divTrunc(rest, 60_000_000_000));
        rest = @rem(rest, 60_000_000_000);
    }
    if (parsed.fraction_unit == .hours or parsed.fraction_unit == .minutes) {
        record.seconds = @intCast(@divTrunc(rest, 1_000_000_000));
        rest = @rem(rest, 1_000_000_000);
    }
    record.milliseconds = @intCast(@divTrunc(rest, 1_000_000));
    record.microseconds = @divTrunc(@rem(rest, 1_000_000), 1_000);
    record.nanoseconds = @rem(rest, 1_000);
    if (parsed.negative) {
        inline for (field_names_in_order) |name| @field(record, name) = -@field(record, name);
    }
    return record;
}

test {
    _ = @import("duration-record.test.zig");
}
