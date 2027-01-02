//
// Tests bun-ansi-width.zig: the columns of clusters, escape sequences and Ambiguous code points,
// against results of Bun.stringWidth.
//

const std = @import("std");
const bun_ansi_width = @import("bun-ansi-width.zig");

const testing = std.testing;

//
// Checks the columns of text, without its escape sequences and with Ambiguous code points narrow.
//
fn expect_width(comptime text: []const u8, expected: usize) !void {
    const units = std.unicode.utf8ToUtf16LeStringLiteral(text);
    try testing.expectEqual(expected, bun_ansi_width.utf16_width(units, true, false));
}

test "a cluster is as wide as a terminal draws it" {
    try expect_width("日本", 4);
    try expect_width("👩‍👩‍👧", 2);
    try expect_width("👍🏽", 2);
    try expect_width("🇯🇵🇯", 3);
    try expect_width("1\u{fe0f}\u{20e3}", 2);
    try expect_width("©\u{fe0f}", 2);
    try expect_width("e\u{301}", 1);
    try expect_width("각", 2);
    try expect_width("क्षि", 2);
}

test "escape sequences take no column unless they are counted" {
    try expect_width("\x1b[31me\x1b[39m\u{301}", 1);
    const red = "\x1b[31mred\x1b[39m";
    try testing.expectEqual(@as(usize, 3), bun_ansi_width.latin1_width(red, true, false));
    try testing.expectEqual(@as(usize, 11), bun_ansi_width.latin1_width(red, false, false));
}

test "an Ambiguous code point takes two columns when asked" {
    try testing.expectEqual(@as(u8, 1), bun_ansi_width.code_point_width(0xa7, false));
    try testing.expectEqual(@as(u8, 2), bun_ansi_width.code_point_width(0xa7, true));
    try testing.expectEqual(@as(u8, 0), bun_ansi_width.code_point_width(0xad, true));
}

test "every code point can be measured on its own" {
    const family = std.unicode.utf8ToUtf16LeStringLiteral("👩‍👩‍👧");
    const width = bun_ansi_width.per_code_point_text_width(u16, family, true, false);
    try testing.expectEqual(@as(usize, 6), width);
    try testing.expectEqual(@as(u8, 1), bun_ansi_width.per_code_point_width(0xad, false));
    try testing.expectEqual(@as(u8, 1), bun_ansi_width.per_code_point_width(0xffffe, true));
}
