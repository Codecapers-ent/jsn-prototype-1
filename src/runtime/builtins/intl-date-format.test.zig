//
// Tests for intl-date-format.zig: patterns written the way node 26 writes them.
//

const std = @import("std");
const format = @import("intl-date-format.zig");
const time_zone = @import("intl-time-zone.zig");

// 2020-01-05T13:04:05.678Z, a Sunday.
const time: f64 = 1578229445678;

fn expect_format(pattern: []const u8, zone: time_zone.TimeZone, expected: []const u8) !void {
    var output: format.Output = undefined;
    format.format(&output, pattern, time, zone, .gregory);
    try std.testing.expectEqualStrings(expected, output.slice());
}

test "format writes numbers, names and quoted text" {
    const utc = time_zone.utc();
    try expect_format("EEEE, MMMM d, y 'at' h:mm:ss\u{202F}a zzzz", utc, "Sunday, January 5, 2020 at 1:04:05 PM Coordinated Universal Time");
    try expect_format("M/d/yy, HH:mm:ss.SSS", utc, "1/5/20, 13:04:05.678");
    try expect_format("GGGG GGGGG EEEEE LLL MMMMM", utc, "Anno Domini A S Jan J");
    try expect_format("h B, h BBBB, K k", utc, "1 in the afternoon, 1 in the afternoon, 1 13");
    try expect_format("'o''clock' ''", utc, "o'clock '");
    try expect_format("ss.S SS", utc, "05.6 67");
    const sydney = time_zone.TimeZone{ .zone = time_zone.find("Australia/Sydney").? };
    try expect_format("d h:mm a z", sydney, "6 12:04 AM GMT+11");
}

test "format records each field's id and place" {
    var output: format.Output = undefined;
    format.format(&output, "MMM d, h:mm b", time, time_zone.utc(), .gregory);
    try std.testing.expectEqualStrings("Jan 5, 1:04 PM", output.slice());
    const parts = output.field_parts();
    try std.testing.expectEqual(@as(usize, 5), parts.len);
    try std.testing.expectEqual(format.id_of('M').?, parts[0].id);
    try std.testing.expectEqual(format.id_of('b').?, parts[4].id);
    try std.testing.expectEqualStrings("PM", output.slice()[parts[4].begin..parts[4].end]);
}

test "calendar_in leaves the era names out of the ISO 8601 calendar" {
    var output: format.Output = undefined;
    format.format(&output, "G y-MM-dd", time, time_zone.utc(), .iso8601);
    try std.testing.expectEqualStrings(" 2020-01-05", output.slice());
    try std.testing.expect(!format.calendar_in(time, time_zone.utc(), .iso8601).named_eras);
    try std.testing.expect(format.calendar_in(time, time_zone.utc(), .gregory).named_eras);
}
