//
// Tests for intl-date-interval.zig: ranges written the way node 26 writes them, in UTC.
//

const std = @import("std");
const interval = @import("intl-date-interval.zig");
const date_format = @import("intl-date-format.zig");
const date_pattern = @import("intl-date-pattern.zig");
const time_zone = @import("intl-time-zone.zig");

// 2020-01-05T13:04:05Z, a Sunday.
const start: f64 = 1578229445000;
const hour: f64 = 3600000;
const day: f64 = 24 * hour;

const Range = struct { text: []const u8, first_index: i8, spans: ?[2]interval.Span };

fn format_range(skeleton: []const u8, from: f64, to: f64, output: *date_format.Output) Range {
    const format = interval.IntervalFormat.init(skeleton, 'h', .gregory);
    const zone = time_zone.utc();
    const first_index = format.format_range(output, date_format.Calendar.of(from, zone), date_format.Calendar.of(to, zone));
    return .{ .text = output.slice(), .first_index = first_index, .spans = interval.spans_of(output, first_index) };
}

fn expect_range(skeleton: []const u8, from: f64, to: f64, expected: []const u8) !void {
    var output: date_format.Output = undefined;
    const range = format_range(skeleton, from, to, &output);
    try std.testing.expectEqualStrings(expected, range.text);
}

test "a range writes the fields that differ once each" {
    try expect_range("yMMMd", start, start + 2 * day, "Jan 5\u{2009}–\u{2009}7, 2020");
    try expect_range("yMMMd", start, start + 425 * day, "Jan 5, 2020\u{2009}–\u{2009}Mar 5, 2021");
    try expect_range("yMd", start, start + 2 * day, "1/5/2020\u{2009}–\u{2009}1/7/2020");
    try expect_range("MMMM", start, start + 60 * day, "January\u{2009}–\u{2009}March");
    try expect_range("MMMMEEEEd", start, start + 2 * day, "Sunday, January 5\u{2009}–\u{2009}Tuesday, January 7");
    try expect_range("yMMMMd", start, start + 2 * day, "January 5\u{2009}–\u{2009}7, 2020");
}

test "a time range shares its day period and date" {
    try expect_range("ahmm", start, start + 36 * 60000, "1:04\u{2009}–\u{2009}1:40 PM");
    try expect_range("ahmm", start, start + 2 * day + 2 * hour, "1/5/2020, 1:04 PM\u{2009}–\u{2009}1/7/2020, 3:04 PM");
    try expect_range("ah", start, start + 8 * hour, "1\u{2009}–\u{2009}9 PM");
    try expect_range("yMMMdahmm", start, start + 36 * 60000, "Jan 5, 2020, 1:04\u{2009}–\u{2009}1:40 PM");
}

test "a range with no differing field is one date" {
    var output: date_format.Output = undefined;
    const range = format_range("yMMMd", start, start + hour, &output);
    try std.testing.expectEqualStrings("Jan 5, 2020", range.text);
    try std.testing.expectEqual(@as(i8, -1), range.first_index);
    try std.testing.expect(range.spans == null);
}

test "spans mark the start and end dates" {
    var output: date_format.Output = undefined;
    const range = format_range("yMMMd", start, start + 2 * day, &output);
    const spans = range.spans.?;
    try std.testing.expectEqual(@as(u1, 0), spans[0].value);
    try std.testing.expectEqualStrings("5", range.text[spans[0].begin..spans[0].end]);
    try std.testing.expectEqual(@as(u1, 1), spans[1].value);
    try std.testing.expectEqualStrings("7", range.text[spans[1].begin..spans[1].end]);
}

test "an ISO 8601 range uses that calendar's interval patterns" {
    var output: date_format.Output = undefined;
    const format = interval.IntervalFormat.init("yMMMd", 'h', .iso8601);
    const zone = time_zone.utc();
    _ = format.format_range(&output, date_format.calendar_in(start, zone, .iso8601), date_format.calendar_in(start + 2 * day, zone, .iso8601));
    try std.testing.expectEqualStrings("2020 Jan 5\u{2013}7", output.slice());
    const numeric = interval.IntervalFormat.init("yMd", 'h', .iso8601);
    _ = numeric.format_range(&output, date_format.calendar_in(start, zone, .iso8601), date_format.calendar_in(start + 2 * day, zone, .iso8601));
    try std.testing.expectEqualStrings("2020-01-05\u{2009}\u{2013}\u{2009}2020-01-07", output.slice());
}
