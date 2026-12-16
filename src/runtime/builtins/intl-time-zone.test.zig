//
// Tests for intl-time-zone.zig: IDs, offsets, transitions and names, checked against node 26.
//

const std = @import("std");
const tz = @import("intl-time-zone.zig");

fn name_of(zone: tz.TimeZone, style: tz.NameStyle, time: f64) ![]const u8 {
    const buffer = struct {
        var bytes: [128]u8 = undefined;
    };
    var writer = std.Io.Writer.fixed(&buffer.bytes);
    try tz.write_name(&writer, zone, style, time);
    return writer.buffered();
}

fn id_text(zone: tz.TimeZone) ![]const u8 {
    const buffer = struct {
        var bytes: [64]u8 = undefined;
    };
    var writer = std.Io.Writer.fixed(&buffer.bytes);
    try tz.write_id(&writer, zone);
    return writer.buffered();
}

// 2020-01-05T13:04:05Z and 2020-07-05T13:04:05Z.
const january: f64 = 1578229445000;
const july: f64 = 1593954245000;

test "find accepts IDs in any case and resolves links" {
    const sydney = tz.find("australia/sydney").?;
    try std.testing.expectEqualStrings("Australia/Sydney", tz.id_of(sydney));
    try std.testing.expect(tz.find("Not/AZone") == null);
    try std.testing.expectEqual(@as(?i32, 330), tz.parse_offset("+05:30"));
    try std.testing.expectEqual(@as(?i32, -480), tz.parse_offset("-08"));
    try std.testing.expect(tz.parse_offset("+5:30") == null);
    try std.testing.expectEqualStrings("+05:30", try id_text(.{ .offset = 330 }));
}

test "offsets follow daylight saving time" {
    const new_york = tz.TimeZone{ .zone = tz.find("America/New_York").? };
    try std.testing.expectEqual(@as(f64, -5 * 3600000), tz.offsets_at(new_york, january).total());
    try std.testing.expectEqual(@as(f64, -4 * 3600000), tz.offsets_at(new_york, july).total());
    const next = tz.next_transition(new_york, january, false).?;
    try std.testing.expectEqual(@as(f64, 1583650800000), next.time);
    try std.testing.expectEqual(@as(f64, 0), tz.offsets_at(tz.utc(), july).total());
}

test "write_name writes English names in each style" {
    const new_york = tz.TimeZone{ .zone = tz.find("America/New_York").? };
    try std.testing.expectEqualStrings("EST", try name_of(new_york, .short, january));
    try std.testing.expectEqualStrings("Eastern Daylight Time", try name_of(new_york, .long, july));
    try std.testing.expectEqualStrings("GMT-5", try name_of(new_york, .short_offset, january));
    try std.testing.expectEqualStrings("GMT-04:00", try name_of(new_york, .long_offset, july));
    try std.testing.expectEqualStrings("ET", try name_of(new_york, .short_generic, july));
    try std.testing.expectEqualStrings("Eastern Time", try name_of(new_york, .long_generic, july));
    try std.testing.expectEqualStrings("Coordinated Universal Time", try name_of(tz.utc(), .long, july));
    try std.testing.expectEqualStrings("GMT+05:30", try name_of(.{ .offset = 330 }, .long, july));
}
