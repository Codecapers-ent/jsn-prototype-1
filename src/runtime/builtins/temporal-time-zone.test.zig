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

const hour: i128 = 3_600_000_000_000;
const temporal_iso = @import("../temporal-iso.zig");

fn local(year: i32, month: u8, day: u8, hours: i128) i128 {
    return temporal_iso.epoch_of_date_time(.{ .date = .{ .year = year, .month = month, .day = day }, .time = .{} }) + hours * hour;
}

test "equality and the candidates for a wall-clock time" {
    const london = time_zone.from_text("Europe/London").?;
    try std.testing.expect(time_zone.equals(london, time_zone.from_text("europe/london").?));
    try std.testing.expect(!time_zone.equals(london, time_zone.utc()));
    try std.testing.expect(time_zone.equals(time_zone.from_text("+00:00").?, time_zone.from_text("-00:00").?));
    // 2024-03-31 01:30 is in London's spring gap; 2024-10-27 01:30 is in its autumn overlap.
    const gap = local(2024, 3, 31, 1) + hour / 2;
    const overlap = local(2024, 10, 27, 1) + hour / 2;
    try std.testing.expectEqual(@as(usize, 0), (try time_zone.possible_epochs(london, gap)).slice().len);
    try std.testing.expectEqual(@as(usize, 2), (try time_zone.possible_epochs(london, overlap)).slice().len);
    try std.testing.expectEqual(@as(usize, 1), (try time_zone.possible_epochs(london, local(2024, 1, 1, 12))).slice().len);
    try std.testing.expectEqual(gap, try time_zone.epoch_for(london, gap, .compatible));
    try std.testing.expectEqual(gap, try time_zone.epoch_for(london, gap, .later));
    try std.testing.expectEqual(gap - hour, try time_zone.epoch_for(london, gap, .earlier));
    try std.testing.expectError(error.Ambiguous, time_zone.epoch_for(london, gap, .reject));
    try std.testing.expectEqual(overlap - hour, try time_zone.epoch_for(london, overlap, .compatible));
    try std.testing.expectEqual(overlap, try time_zone.epoch_for(london, overlap, .later));
    try std.testing.expectError(error.Ambiguous, time_zone.epoch_for(london, overlap, .reject));
    try std.testing.expectError(error.EpochRange, time_zone.epoch_for(time_zone.utc(), local(275760, 9, 13, 25), .compatible));
}

test "the start of a day, wall-clock times and transitions" {
    const london = time_zone.from_text("Europe/London").?;
    const start = try time_zone.start_of_day(london, .{ .year = 2024, .month = 7, .day = 1 });
    try std.testing.expectEqual(local(2024, 7, 1, 0) - hour, start);
    const wall = time_zone.local_of(london, start);
    try std.testing.expectEqual(@as(u8, 1), wall.date.day);
    try std.testing.expectEqual(@as(u16, 0), wall.time.hour);
    const next = time_zone.transition(london, local(2024, 1, 1, 0), .next).?;
    try std.testing.expectEqual(local(2024, 3, 31, 1), next);
    const previous = time_zone.transition(london, local(2024, 1, 1, 0), .previous).?;
    try std.testing.expectEqual(local(2023, 10, 29, 1), previous);
    try std.testing.expect(time_zone.transition(time_zone.utc(), 0, .next) == null);
    try std.testing.expect(time_zone.transition(time_zone.from_text("+05:30").?, 0, .previous) == null);
}
