//
// Tests bun-ansi.zig: which units belong to an escape sequence, and text with its sequences
// stripped, against results of Bun.stripANSI.
//

const std = @import("std");
const bun_ansi = @import("bun-ansi.zig");

const testing = std.testing;

//
// Checks the text that is left of Latin-1 text, or that it is kept as it is for a null.
//
fn expect_stripped(input: []const u8, expected: ?[]const u8) !void {
    const stripped = try bun_ansi.strip_ansi(u8, testing.allocator, input);
    defer if (stripped) |text| {
        testing.allocator.free(text);
    };
    if (expected) |text| {
        try testing.expectEqualStrings(text, stripped.?);
    } else {
        try testing.expect(stripped == null);
    }
}

test "strips styles, hyperlinks and short escapes" {
    try expect_stripped("\x1b[31mred\x1b[39m text", "red text");
    try expect_stripped("\x1b]8;;http://a b.c\x07link\x1b]8;;\x1b\\", "link");
    try expect_stripped("a\x1b(Bb\x1b7c\x9b1md", "abcd");
    try expect_stripped("plain", null);
    try expect_stripped("", null);
}

test "a sequence cut short or aborted ends where Bun ends it" {
    try expect_stripped("a\x1b[31\x18b", "ab");
    try expect_stripped("a\x1b]0;title\x1b[1mb", "ab");
    try expect_stripped("a\x1b]0;never ends", "a");
    try expect_stripped("a\x9cb", null);
    try expect_stripped("a\x9cb\x1b[m", "a\x9cb");
}

test "stripping frees what it holds when memory runs out" {
    const text: []const u8 = "a\x1b[31mred\x1b[39m text";
    const check = struct {
        //
        // Strips the text with an allocator that fails at one of its allocations.
        //
        fn run(gpa: std.mem.Allocator, input: []const u8) !void {
            const stripped = try bun_ansi.strip_ansi(u8, gpa, input);
            gpa.free(stripped.?);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, check.run, .{text});
}

test "SGR codes map to the codes that close them" {
    try testing.expectEqual(@as(u32, 22), bun_ansi.sgr_close_code(1));
    try testing.expectEqual(@as(u32, 39), bun_ansi.sgr_close_code(97));
    try testing.expectEqual(@as(u32, 0), bun_ansi.sgr_close_code(99));
    try testing.expect(bun_ansi.is_sgr_end_code(49));
    try testing.expect(!bun_ansi.is_sgr_end_code(48));
}
