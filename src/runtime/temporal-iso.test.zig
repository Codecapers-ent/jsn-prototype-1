//
// Tests for temporal-iso.zig: day numbers both ways, epoch nanoseconds and the strings written
// for dates, times and offsets.
//

const std = @import("std");
const iso = @import("temporal-iso.zig");

fn written(comptime write: anytype, args: anytype) ![]const u8 {
    const Static = struct {
        var buffer: [64]u8 = undefined;
    };
    var writer: std.Io.Writer = .fixed(&Static.buffer);
    try @call(.auto, write, .{&writer} ++ args);
    return writer.buffered();
}

test "day numbers round-trip over the whole range" {
    try std.testing.expectEqual(@as(i64, 0), iso.epoch_days(1970, 1, 1));
    try std.testing.expectEqual(@as(i64, -100_000_000), iso.epoch_days(-271821, 4, 20));
    try std.testing.expectEqual(@as(i64, 100_000_000), iso.epoch_days(275760, 9, 13));
    var day: i64 = -100_000_000;
    while (day <= 100_000_000) : (day += 9_999_991) {
        const date = iso.date_of_epoch_days(day);
        try std.testing.expectEqual(day, iso.epoch_days(date.year, date.month, date.day));
    }
    const leap = iso.date_of_epoch_days(iso.epoch_days(2000, 2, 29));
    try std.testing.expectEqual(@as(u8, 29), leap.day);
}

test "epoch nanoseconds to fields and back" {
    const fields = iso.date_time_of_epoch(-1);
    try std.testing.expectEqual(@as(i32, 1969), fields.date.year);
    try std.testing.expectEqual(@as(u16, 999), fields.time.nanosecond);
    try std.testing.expectEqual(@as(i128, -1), iso.epoch_of_date_time(fields));
    try std.testing.expect(iso.is_valid_epoch_nanoseconds(iso.max_epoch_nanoseconds));
    try std.testing.expect(!iso.is_valid_epoch_nanoseconds(iso.max_epoch_nanoseconds + 1));
}

test "dates, times and offsets as strings" {
    try std.testing.expectEqualStrings("+275760-09-13", try written(iso.write_date, .{iso.Date{ .year = 275760, .month = 9, .day = 13 }}));
    try std.testing.expectEqualStrings("-000001-01-01", try written(iso.write_date, .{iso.Date{ .year = -1, .month = 1, .day = 1 }}));
    try std.testing.expectEqualStrings("0099-12-31", try written(iso.write_date, .{iso.Date{ .year = 99, .month = 12, .day = 31 }}));
    const time = iso.Time{ .hour = 1, .minute = 2, .second = 3, .millisecond = 450 };
    try std.testing.expectEqualStrings("01:02:03.45", try written(iso.write_time, .{ time, iso.Precision.auto }));
    try std.testing.expectEqualStrings("01:02", try written(iso.write_time, .{ time, iso.Precision.minute }));
    try std.testing.expectEqualStrings("01:02:03", try written(iso.write_time, .{ time, iso.Precision{ .digits = 0 } }));
    try std.testing.expectEqualStrings("01:02:03.4500", try written(iso.write_time, .{ time, iso.Precision{ .digits = 4 } }));
    try std.testing.expectEqualStrings("-00:01", try written(iso.write_offset, .{@as(i128, -30_000_000_000)}));
    try std.testing.expectEqualStrings("+05:30", try written(iso.write_offset, .{@as(i128, 19_800_000_000_000)}));
}
