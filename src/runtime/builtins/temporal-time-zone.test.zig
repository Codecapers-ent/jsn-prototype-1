//
// Tests for temporal-time-zone.zig: reading time zones from identifiers and strings, their
// offsets and their identifiers. The expected offsets are node 26's.
//

const std = @import("std");
const time_zone = @import("temporal-time-zone.zig");

fn identifier(zone: time_zone.TimeZone) []const u8 {
    const buffer = struct {
        var bytes: [64]u8 = undefined;
    };
    var writer: std.Io.Writer = .fixed(&buffer.bytes);
    time_zone.write_id(&writer, zone) catch unreachable;
    return writer.buffered();
}

test "zones from identifiers and strings" {
    try std.testing.expectEqualStrings("Europe/Paris", identifier(time_zone.from_text("europe/paris").?));
    try std.testing.expectEqualStrings("UTC", identifier(time_zone.from_text("utc").?));
    try std.testing.expectEqualStrings("-05:30", identifier(time_zone.from_text("-0530").?));
    try std.testing.expectEqualStrings("+01:00", identifier(time_zone.from_text("2020-01-01T00:00+01:00").?));
    try std.testing.expectEqualStrings("UTC", identifier(time_zone.from_text("2020-01-01T00:00Z").?));
    try std.testing.expectEqualStrings("Asia/Tokyo", identifier(time_zone.from_text("2020-01-01T00:00Z[Asia/Tokyo]").?));
    try std.testing.expect(time_zone.from_text("Mars/Olympus") == null);
    try std.testing.expect(time_zone.from_text("2020-01-01T00:00+01:00:30") == null);
}

test "offsets at an instant" {
    const new_york = time_zone.from_text("America/New_York").?;
    // 2020-01-01T00:00Z is winter in New York, 2020-07-01T00:00Z summer.
    try std.testing.expectEqual(@as(i128, -5 * 3_600_000_000_000), time_zone.offset_nanoseconds(new_york, 1_577_836_800_000_000_000));
    try std.testing.expectEqual(@as(i128, -4 * 3_600_000_000_000), time_zone.offset_nanoseconds(new_york, 1_593_561_600_000_000_000));
    try std.testing.expectEqual(@as(i128, 330 * 60_000_000_000), time_zone.offset_nanoseconds(time_zone.from_text("+05:30").?, 0));
    try std.testing.expectEqual(@as(i128, 0), time_zone.offset_nanoseconds(time_zone.utc(), -1));
}
