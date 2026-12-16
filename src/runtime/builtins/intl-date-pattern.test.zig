//
// Tests for intl-date-pattern.zig: the patterns node 26's ICU picks for English skeletons.
//

const std = @import("std");
const pattern = @import("intl-date-pattern.zig");

fn expect_best(skeleton: []const u8, hour_letter: u8, match_hour: bool, expected: []const u8) !void {
    const result = pattern.best_pattern(skeleton, hour_letter, .{ .match_hour_length = match_hour });
    try std.testing.expectEqualStrings(expected, result.slice());
}

test "best_pattern finds English's patterns for whole skeletons" {
    try expect_best("yMd", 'h', true, "M/d/y");
    try expect_best("yMMMd", 'h', true, "MMM d, y");
    try expect_best("yMMMMEEEEd", 'h', true, "EEEE, MMMM d, y");
    try expect_best("hm", 'h', true, "h:mm\u{202F}a");
    try expect_best("Hm", 'h', true, "HH:mm");
    try expect_best("Ed", 'h', true, "d EEE");
    try expect_best("jmm", 'h', false, "h:mm\u{202F}a");
    try expect_best("jmm", 'H', false, "HH:mm");
}

test "best_pattern joins dates and times and appends missing fields" {
    try expect_best("MMMMmm", 'h', true, "LLLL 'at' m");
    try expect_best("yhms", 'h', true, "y, h:mm:ss\u{202F}a");
    try expect_best("dhs", 'h', true, "d, h\u{202F}a ('second': s)");
    try expect_best("mmSSS", 'h', true, "mm:ss.SSS");
}

test "skeleton_of and the hour-cycle rewrites" {
    try std.testing.expectEqualStrings("ahmmss", pattern.skeleton_of("h:mm:ss\u{202F}a").slice());
    try std.testing.expectEqualStrings("yMd", pattern.skeleton_of("M/d/y").slice());
    try std.testing.expectEqualStrings("hmm", pattern.skeleton_of("h:mm").slice());
    try std.testing.expectEqualStrings("M/d, HH:mm", pattern.replace_hour_cycle("M/d, hh:mm", .h23).slice());
    try std.testing.expectEqualStrings("d HH", pattern.replace_hour_cycle("dHH", .h23).slice());
    try std.testing.expectEqualStrings("'h' K", pattern.replace_hour_cycle("'h' h", .h11).slice());
    try std.testing.expect(pattern.hour_cycle_of("'h' HH:mm") == .h23);
    try std.testing.expectEqualStrings("HHmm", pattern.replace_skeleton_hour_cycle("ahhmm", .h23).slice());
}
