//
// The arithmetic Temporal shares (ECMA-262 Temporal, 13): its units, its rounding modes and
// RoundNumberToIncrement on exact integers, and the division TotalTimeDuration makes. It holds
// no runtime values, so the built-ins in builtins/temporal*.zig and their tests use it alike.
// docs/temporal.md describes how the pieces fit.
//

const std = @import("std");

//
// The units, from the largest to the smallest, in the order of Table 21. Their order is how
// LargerOfTwoTemporalUnits compares them.
//
pub const Unit = enum(u4) {
    year,
    month,
    week,
    day,
    hour,
    minute,
    second,
    millisecond,
    microsecond,
    nanosecond,

    //
    // IsCalendarUnit: years, months and weeks, whose length depends on the calendar.
    //
    pub fn is_calendar(unit: Unit) bool {
        return @intFromEnum(unit) <= @intFromEnum(Unit.week);
    }

    //
    // TemporalUnitCategory(unit) is date: days and the calendar units.
    //
    pub fn is_date(unit: Unit) bool {
        return @intFromEnum(unit) <= @intFromEnum(Unit.day);
    }

    //
    // The unit's length in nanoseconds; a day counts 24 hours. Null for the calendar units.
    //
    pub fn nanoseconds(unit: Unit) ?i128 {
        return switch (unit) {
            .year, .month, .week => null,
            .day => nanoseconds_per_day,
            .hour => 3_600_000_000_000,
            .minute => 60_000_000_000,
            .second => 1_000_000_000,
            .millisecond => 1_000_000,
            .microsecond => 1_000,
            .nanosecond => 1,
        };
    }

    //
    // MaximumTemporalDurationRoundingIncrement(unit): null for the date units.
    //
    pub fn maximum_increment(unit: Unit) ?u32 {
        return switch (unit) {
            .year, .month, .week, .day => null,
            .hour => 24,
            .minute, .second => 60,
            .millisecond, .microsecond, .nanosecond => 1000,
        };
    }
};

//
// LargerOfTwoTemporalUnits(a, b).
//
pub fn larger(a: Unit, b: Unit) Unit {
    return if (@intFromEnum(a) <= @intFromEnum(b)) a else b;
}

pub const nanoseconds_per_day: i128 = 86_400_000_000_000;

//
// maxTimeDuration: a time duration's magnitude is at most 2^53 seconds less one nanosecond.
//
pub const max_time_duration: i128 = (1 << 53) * 1_000_000_000 - 1;

//
// The rounding modes, in the order GetRoundingModeOption lists their names.
//
pub const RoundingMode = enum(u4) {
    ceil,
    floor,
    expand,
    trunc,
    half_ceil,
    half_floor,
    half_expand,
    half_trunc,
    half_even,
};

//
// NegateRoundingMode(roundingMode): the mode that rounds a negated number the same way.
//
pub fn negate_mode(mode: RoundingMode) RoundingMode {
    return switch (mode) {
        .ceil => .floor,
        .floor => .ceil,
        .half_ceil => .half_floor,
        .half_floor => .half_ceil,
        else => mode,
    };
}

pub const rounding_mode_names = [_][]const u8{
    "ceil", "floor", "expand", "trunc", "halfCeil", "halfFloor", "halfExpand", "halfTrunc", "halfEven",
};

//
// The unsigned rounding modes of Table 22.
//
const UnsignedMode = enum { infinity, zero, half_infinity, half_zero, half_even };

//
// GetUnsignedRoundingMode(roundingMode, sign).
//
fn unsigned_mode(mode: RoundingMode, negative: bool) UnsignedMode {
    return switch (mode) {
        .ceil => if (negative) .zero else .infinity,
        .floor => if (negative) .infinity else .zero,
        .expand => .infinity,
        .trunc => .zero,
        .half_ceil => if (negative) .half_zero else .half_infinity,
        .half_floor => if (negative) .half_infinity else .half_zero,
        .half_expand => .half_infinity,
        .half_trunc => .half_zero,
        .half_even => .half_even,
    };
}

//
// RoundNumberToIncrement(x, increment, roundingMode) on integers: x rounded to a multiple of
// increment, which is positive. ApplyUnsignedRoundingMode works on |x|, so the halves and ties
// follow the mode for x's sign.
//
pub fn round_to_increment(x: i128, increment: i128, mode: RoundingMode) i128 {
    std.debug.assert(increment > 0);
    const negative = x < 0;
    const magnitude: i128 = if (negative) -x else x;
    const quotient = @divFloor(magnitude, increment);
    const remainder = magnitude - quotient * increment;
    var rounded = quotient;
    if (remainder != 0) {
        const up = switch (unsigned_mode(mode, negative)) {
            .zero => false,
            .infinity => true,
            .half_zero, .half_infinity, .half_even => blk: {
                const twice = remainder * 2;
                if (twice < increment) break :blk false;
                if (twice > increment) break :blk true;
                break :blk switch (unsigned_mode(mode, negative)) {
                    .half_zero => false,
                    .half_infinity => true,
                    else => @mod(quotient, 2) != 0,
                };
            },
        };
        if (up) rounded += 1;
    }
    const result = rounded * increment;
    return if (negative) -result else result;
}

//
// RoundNumberToIncrementAsIfPositive: rounds x as the mode would round a positive number,
// which Instant and ZonedDateTime use for epoch nanoseconds.
//
pub fn round_to_increment_as_if_positive(x: i128, increment: i128, mode: RoundingMode) i128 {
    const quotient = @divFloor(x, increment);
    const remainder = x - quotient * increment;
    var rounded = quotient;
    if (remainder != 0) {
        const up = switch (unsigned_mode(mode, false)) {
            .zero => false,
            .infinity => true,
            .half_zero, .half_infinity, .half_even => |unsigned| blk: {
                const twice = remainder * 2;
                if (twice < increment) break :blk false;
                if (twice > increment) break :blk true;
                break :blk switch (unsigned) {
                    .half_zero => false,
                    .half_infinity => true,
                    else => @mod(quotient, 2) != 0,
                };
            },
        };
        if (up) rounded += 1;
    }
    return rounded * increment;
}

//
// The Number nearest numerator / denominator, as TotalTimeDuration asks. When both are below
// 2^53 a double division rounds once; otherwise the quotient is taken in 128-bit floating
// point, which holds every numerator and denominator a duration can have exactly, and then
// rounded to a double.
//
pub fn divide_to_number(numerator: i128, denominator: i128) f64 {
    if (denominator == 1) return @floatFromInt(numerator);
    if (@abs(numerator) < (1 << 53) and @abs(denominator) < (1 << 53)) {
        return @as(f64, @floatFromInt(numerator)) / @as(f64, @floatFromInt(denominator));
    }
    const quotient = @as(f128, @floatFromInt(numerator)) / @as(f128, @floatFromInt(denominator));
    return @floatCast(quotient);
}

//
// ValidateTemporalRoundingIncrement(increment, dividend, inclusive): what is wrong with the
// increment, or null.
//
pub const IncrementProblem = enum { exceeds_maximum, not_divisor };

pub fn validate_increment(increment: u32, dividend: u64, inclusive: bool) ?IncrementProblem {
    const maximum = if (inclusive) dividend else dividend - 1;
    if (increment > maximum) return .exceeds_maximum;
    if (dividend % increment != 0) return .not_divisor;
    return null;
}

//
// FormatFractionalSeconds's digits: the nanoseconds of a second written to `precision` digits,
// or with trailing zeros removed when precision is null (auto). Writes nothing for zero digits
// or for no fraction in auto, and the "." otherwise.
//
pub fn write_fraction(writer: *std.Io.Writer, nanoseconds: u32, precision: ?u4) std.Io.Writer.Error!void {
    var digits: [9]u8 = undefined;
    _ = std.fmt.bufPrint(&digits, "{d:0>9}", .{nanoseconds}) catch unreachable;
    const count: usize = if (precision) |fixed| fixed else blk: {
        var length: usize = 9;
        while (length > 0 and digits[length - 1] == '0') length -= 1;
        break :blk length;
    };
    if (count == 0) return;
    try writer.writeByte('.');
    try writer.writeAll(digits[0..count]);
}

test {
    _ = @import("temporal-math.test.zig");
}
