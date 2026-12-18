//
// Tests for temporal-math.zig: units, rounding to an increment in each mode, the division
// TotalTimeDuration makes, increment validation and fraction digits.
//

const std = @import("std");
const temporal_math = @import("temporal-math.zig");

const testing = std.testing;
const Unit = temporal_math.Unit;

test "units compare and know their lengths" {
    try testing.expectEqual(Unit.day, temporal_math.larger(.hour, .day));
    try testing.expectEqual(Unit.year, temporal_math.larger(.year, .nanosecond));
    try testing.expect(Unit.week.is_calendar());
    try testing.expect(!Unit.day.is_calendar());
    try testing.expect(Unit.day.is_date());
    try testing.expect(!Unit.hour.is_date());
    try testing.expectEqual(@as(?i128, null), Unit.month.nanoseconds());
    try testing.expectEqual(@as(?i128, 60_000_000_000), Unit.minute.nanoseconds());
    try testing.expectEqual(@as(?u32, 24), Unit.hour.maximum_increment());
    try testing.expectEqual(@as(?u32, null), Unit.day.maximum_increment());
}

test "rounding to an increment follows each mode" {
    const round = temporal_math.round_to_increment;
    // 2.5 and -2.5 in each mode, as node rounds them.
    const cases = [_]struct { mode: temporal_math.RoundingMode, up: i128, down: i128 }{
        .{ .mode = .ceil, .up = 30, .down = -20 },
        .{ .mode = .floor, .up = 20, .down = -30 },
        .{ .mode = .expand, .up = 30, .down = -30 },
        .{ .mode = .trunc, .up = 20, .down = -20 },
        .{ .mode = .half_ceil, .up = 30, .down = -20 },
        .{ .mode = .half_floor, .up = 20, .down = -30 },
        .{ .mode = .half_expand, .up = 30, .down = -30 },
        .{ .mode = .half_trunc, .up = 20, .down = -20 },
        .{ .mode = .half_even, .up = 20, .down = -20 },
    };
    for (cases) |case| {
        try testing.expectEqual(case.up, round(25, 10, case.mode));
        try testing.expectEqual(case.down, round(-25, 10, case.mode));
    }
    try testing.expectEqual(@as(i128, 40), round(35, 10, .half_even));
    try testing.expectEqual(@as(i128, 30), round(26, 10, .half_trunc));
    try testing.expectEqual(@as(i128, 20), round(20, 10, .expand));
    try testing.expectEqual(@as(i128, -20), temporal_math.round_to_increment_as_if_positive(-15, 10, .half_trunc));
    try testing.expectEqual(@as(i128, -10), temporal_math.round_to_increment_as_if_positive(-15, 10, .half_expand));
}

test "division to a Number and increment checks" {
    try testing.expectEqual(@as(f64, 1.5), temporal_math.divide_to_number(3, 2));
    try testing.expectEqual(@as(f64, 1e-9), temporal_math.divide_to_number(1, 1_000_000_000));
    try testing.expectEqual(@as(f64, 9007199254740994), temporal_math.divide_to_number(9007199254740993999, 1000));
    try testing.expectEqual(@as(f64, 2.5), temporal_math.divide_to_number(100_000_000_000_000_000_000, 40_000_000_000_000_000_000));
    try testing.expectEqual(@as(f64, -0.75), temporal_math.divide_to_number(-3 << 60, 4 << 60));
    try testing.expectEqual(@as(?temporal_math.IncrementProblem, null), temporal_math.validate_increment(15, 60, false));
    try testing.expectEqual(@as(?temporal_math.IncrementProblem, .exceeds_maximum), temporal_math.validate_increment(60, 60, false));
    try testing.expectEqual(@as(?temporal_math.IncrementProblem, null), temporal_math.validate_increment(60, 60, true));
    try testing.expectEqual(@as(?temporal_math.IncrementProblem, .not_divisor), temporal_math.validate_increment(7, 60, false));
}

test "fraction digits" {
    var buffer: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try temporal_math.write_fraction(&writer, 120_000_000, null);
    try temporal_math.write_fraction(&writer, 0, null);
    try temporal_math.write_fraction(&writer, 5, 3);
    try temporal_math.write_fraction(&writer, 5, 0);
    try testing.expectEqualStrings(".12.000", writer.buffered());
}
