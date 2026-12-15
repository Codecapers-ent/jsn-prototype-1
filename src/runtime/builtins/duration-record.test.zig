//
// Tests for duration-record.zig: the duration string grammar and IsValidDuration.
//

const std = @import("std");
const duration = @import("duration-record.zig");

test "parse reads date and time units with a fraction on the last one" {
    const parsed = try duration.parse("-P1Y2M3W4DT5H6M7.5S");
    try std.testing.expect(parsed.negative);
    try std.testing.expectEqual(@as(u32, 1), parsed.years);
    try std.testing.expectEqual(@as(u32, 3), parsed.weeks);
    try std.testing.expectEqual(@as(u64, 4), parsed.days);
    try std.testing.expectEqual(@as(u64, 7), parsed.seconds);
    try std.testing.expectEqual(@as(u64, 500_000_000), parsed.fraction);
    const lower = try duration.parse("pt1,25h");
    try std.testing.expectEqual(@as(u64, 1), lower.hours);
    try std.testing.expectEqual(@as(u64, 250_000_000), lower.fraction);
}

test "parse gives temporal_rs's errors" {
    try std.testing.expectError(error.AbruptEnd, duration.parse(""));
    try std.testing.expectError(error.AbruptEnd, duration.parse("P"));
    try std.testing.expectError(error.AbruptEnd, duration.parse("P1"));
    try std.testing.expectError(error.AbruptEnd, duration.parse("P1.5D"));
    try std.testing.expectError(error.DurationDesignator, duration.parse("1D"));
    try std.testing.expectError(error.TimeDurationDesignator, duration.parse("PT"));
    try std.testing.expectError(error.TimeDurationDesignator, duration.parse("P1YT"));
    try std.testing.expectError(error.InvalidEnd, duration.parse("P1D "));
    try std.testing.expectError(error.InvalidEnd, duration.parse("PT1.5H1M"));
    try std.testing.expectError(error.DateDurationPartOrder, duration.parse("P1D1Y"));
    try std.testing.expectError(error.TimeDurationPartOrder, duration.parse("PT1S1M"));
    try std.testing.expectError(error.FractionPart, duration.parse("PT1.S"));
    try std.testing.expectError(error.FractionTooLong, duration.parse("PT1.1234567891S"));
    try std.testing.expectError(error.ValueExceededRange, duration.parse("P4294967296Y"));
    try std.testing.expectError(error.ValueExceededRange, duration.parse("P18446744073709551616D"));
}

test "is_valid checks signs, the date limits and the time limit" {
    try std.testing.expect(duration.is_valid(&.{ .years = 1, .hours = 2 }));
    try std.testing.expect(!duration.is_valid(&.{ .years = 1, .hours = -2 }));
    try std.testing.expect(!duration.is_valid(&.{ .weeks = 1 << 32 }));
    try std.testing.expect(duration.is_valid(&.{ .seconds = (1 << 53) - 1, .milliseconds = 999 }));
    try std.testing.expect(!duration.is_valid(&.{ .seconds = (1 << 53) - 1, .milliseconds = 1000 }));
    const record: duration.Record = .{ .minutes = -3, .nanoseconds = -1 };
    try std.testing.expectEqual(@as(i2, -1), record.sign());
}
