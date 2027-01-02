//
// Tests bun-markdown-ansi.zig against what Bun 1.4.5's Bun.markdown.ansi gives.
//

const std = @import("std");
const ansi = @import("bun-markdown-ansi.zig");

const testing = std.testing;

//
// Checks the terminal's text of `source`.
//
fn expect_ansi(source: []const u8, theme: ansi.Theme, expected: []const u8) !void {
    const made = try ansi.render_to_ansi(testing.allocator, source, theme);
    defer testing.allocator.free(made);
    try testing.expectEqualStrings(expected, made);
}

test "headings, lists, quotes and links wrap as Bun wraps them" {
    const nested = "# T *e*\n\n> - a **b** `c` and [l](u) more words\n> - [x] z";
    try expect_ansi(nested, .{ .columns = 24 },
        "\x1b[1m\x1b[35mT \x1b[3me\x1b[23m\x1b[1m\x1b[35m\x1b[0m\n\x1b[2m═══\x1b[0m\n\n" ++
        "\x1b[38;5;242m│ \x1b[39m  \x1b[36m• \x1b[0ma \x1b[1mb\x1b[22m \x1b[48;5;236m" ++
        "\x1b[38;5;215mc\x1b[39m\x1b[49m and \x1b[34m\x1b[4ml\x1b[24m\x1b[39m\x1b[2m (u" ++
        "\x1b[2m)\x1b[39m\x1b[22m\n\x1b[38;5;242m│ \x1b[39m    more words\n\x1b[38;5;24" ++
        "2m│ \x1b[39m  \x1b[32m☒ \x1b[0mz\n");
    try expect_ansi("1. x\n\n![alt](a.png) ![](b 't')", .{ .colors = false },
        "   1. x\n\n[img] alt [img] t\n");
}

test "tables and code are drawn in boxes, JavaScript in color" {
    try expect_ansi("|a|b|\n|-:|-|\n|**one two three**|日|", .{ .columns = 20 },
        "\x1b[2m┌────────────┬─────┐\x1b[0m\n\x1b[2m│\x1b[0m \x1b[1m         a\x1b[0m " ++
        "\x1b[2m│\x1b[0m \x1b[1mb\x1b[0m   \x1b[2m│\x1b[0m\n\x1b[2m├────────────┼─────┤" ++
        "\x1b[0m\n\x1b[2m│\x1b[0m    \x1b[1mone two\x1b[0m \x1b[2m│\x1b[0m 日  \x1b[2m│" ++
        "\x1b[0m\n\x1b[2m│\x1b[0m \x1b[1m     three\x1b[22m \x1b[2m│\x1b[0m     \x1b[2m" ++
        "│\x1b[0m\n\x1b[2m└────────────┴─────┘\x1b[0m\n");
    try expect_ansi("```ts\nimport a from 'x'; // c\n```", .{},
        "\x1b[2m┌─ \x1b[0m\x1b[2m\x1b[3mts\x1b[0m\n\x1b[2m│ \x1b[0m\x1b[0m\x1b[35mimpor" ++
        "t\x1b[0m a \x1b[0m\x1b[35mfrom\x1b[0m \x1b[0m\x1b[32m'x'\x1b[0m\x1b[0m\x1b[2m;" ++
        "\x1b[0m \x1b[0m\x1b[2m// c\x1b[0m\n\x1b[2m└─\x1b[0m\n");
}

test "a link is an escape sequence, and the document's own control characters are left out" {
    try expect_ansi("[a](b) \x07red", .{ .hyperlinks = true },
        "\x1b]8;;b\x1b\\\x1b[34m\x1b[4ma\x1b[24m\x1b[39m\x1b]8;;\x1b\\ red\x1b[0m\n");
}
