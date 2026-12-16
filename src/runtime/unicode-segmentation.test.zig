//
// Tests of unicode-segmentation.zig: grapheme, word and sentence boundaries and word statuses,
// with expectations taken from node 26 (ICU 78).
//

const std = @import("std");
const segmentation = @import("unicode-segmentation.zig");
const table = @import("unicode-segmentation-table.zig");

const Text = struct {
    units: []const u16,
    len: usize,

    pub fn at(self: Text, index: usize) u16 {
        return self.units[index];
    }
};

fn segments_of(granularity: segmentation.Granularity, utf8: []const u8, out: *[16]usize) ![]usize {
    var buffer: [64]u16 = undefined;
    const count = try std.unicode.utf8ToUtf16Le(&buffer, utf8);
    const text = Text{ .units = buffer[0..count], .len = count };
    var used: usize = 0;
    var position: usize = 0;
    while (position < count) {
        position = segmentation.next_boundary(text, granularity, position);
        out[used] = position;
        used += 1;
    }
    return out[0..used];
}

fn expect_ends(granularity: segmentation.Granularity, utf8: []const u8, expected: []const usize) !void {
    var out: [16]usize = undefined;
    try std.testing.expectEqualSlices(usize, expected, try segments_of(granularity, utf8, &out));
}

fn status_of(utf8: []const u8) !u16 {
    var buffer: [64]u16 = undefined;
    const count = try std.unicode.utf8ToUtf16Le(&buffer, utf8);
    return segmentation.word_status(Text{ .units = buffer[0..count], .len = count }, 0, count);
}

test "the table covers every code point and starts at zero" {
    try std.testing.expectEqual(@as(u21, 0), table.starts[0]);
    try std.testing.expectEqual(table.starts.len, table.values.len);
}

test "grapheme clusters" {
    try expect_ends(.grapheme, "ab", &.{ 1, 2 });
    try expect_ends(.grapheme, "\r\n", &.{2});
    try expect_ends(.grapheme, "e\u{301}x", &.{ 2, 3 });
    try expect_ends(.grapheme, "\u{1F1E6}\u{1F1E7}\u{1F1E8}", &.{ 4, 6 });
    try expect_ends(.grapheme, "\u{1F469}\u{200D}\u{1F4BB}", &.{5});
    try expect_ends(.grapheme, "\u{1100}\u{1161}\u{11A8}", &.{3});
    try expect_ends(.grapheme, "\u{915}\u{94D}\u{937}", &.{3});
}

test "words" {
    try expect_ends(.word, "hi there", &.{ 2, 3, 8 });
    try expect_ends(.word, "can't 3.5", &.{ 5, 6, 9 });
    try expect_ends(.word, "\u{301}\u{301}a", &.{ 2, 3 });
    try expect_ends(.word, "\u{AC00}a", &.{ 1, 2 });
    try expect_ends(.word, "x\n\u{301}\u{301}y", &.{ 1, 2, 4, 5 });
    try expect_ends(.word, "\u{1F1E6}\u{1F1E7}\u{1F1E8}", &.{ 4, 6 });
    try expect_ends(.word, "\u{6F22}\u{5B57}", &.{2});
    try expect_ends(.word, "  ", &.{2});
}

test "word statuses" {
    try std.testing.expect(segmentation.is_word_like(try status_of("a_")));
    try std.testing.expect(segmentation.is_word_like(try status_of("1_")));
    try std.testing.expect(segmentation.is_word_like(try status_of("__")));
    try std.testing.expect(!segmentation.is_word_like(try status_of("_")));
    try std.testing.expect(!segmentation.is_word_like(try status_of("a_\u{301}")));
    try std.testing.expect(!segmentation.is_word_like(try status_of("\u{AC00}\u{301}")));
    try std.testing.expect(segmentation.is_word_like(try status_of("\u{AC00}")));
    try std.testing.expect(segmentation.is_word_like(try status_of("\u{5D0}'")));
    try std.testing.expect(!segmentation.is_word_like(try status_of("\u{5D0}'\u{301}")));
    try std.testing.expect(segmentation.is_word_like(try status_of("\u{6F22}\u{5B57}")));
    try std.testing.expect(!segmentation.is_word_like(try status_of(" ")));
    try std.testing.expect(!segmentation.is_word_like(try status_of("")));
}

test "sentences" {
    try expect_ends(.sentence, "Hi. Bye.", &.{ 4, 8 });
    try expect_ends(.sentence, "Mr. smith went.", &.{15});
    try expect_ends(.sentence, "U.S. Army", &.{ 5, 9 });
    try expect_ends(.sentence, "Wait!\nNo", &.{ 6, 8 });
    try expect_ends(.sentence, "\"Go.\" Then", &.{ 6, 10 });
    try expect_ends(.sentence, "3.5 is it", &.{9});
}

test "boundaries from inside a surrogate pair" {
    var units = [_]u16{ 'a', 0xD83D, 0xDE00, 'b' };
    const text = Text{ .units = &units, .len = units.len };
    try std.testing.expectEqual(@as(usize, 1), segmentation.previous_boundary(text, .grapheme, 2));
    try std.testing.expectEqual(@as(usize, 3), segmentation.next_boundary(text, .grapheme, 1));
    try std.testing.expectEqual(@as(usize, 4), segmentation.previous_boundary(text, .word, 9));
    var lone = [_]u16{ 0xDC00, 0xD800 };
    const broken = Text{ .units = &lone, .len = lone.len };
    try std.testing.expectEqual(@as(usize, 1), segmentation.next_boundary(broken, .grapheme, 0));
}
