//
// Tests bun-ansi-wrap.zig: wrapped rows and the styles and hyperlinks carried across them,
// against results of Bun.wrapAnsi.
//

const std = @import("std");
const bun_ansi_wrap = @import("bun-ansi-wrap.zig");

const testing = std.testing;
const literal = std.unicode.utf8ToUtf16LeStringLiteral;

//
// Checks text wrapped to a number of columns.
//
fn expect_wrapped(
    comptime input: []const u8,
    columns: usize,
    options: bun_ansi_wrap.WrapOptions,
    comptime expected: []const u8,
) !void {
    const wrapped = try bun_ansi_wrap.wrap_ansi(
        testing.allocator,
        literal(input),
        columns,
        &options,
    );
    defer testing.allocator.free(wrapped);
    try testing.expectEqualSlices(u16, literal(expected), wrapped);
}

test "wraps between words and carries a style over the break" {
    try expect_wrapped(
        "the \x1b[31mred fox\x1b[39m runs",
        7,
        .{},
        "the \x1b[31mred\x1b[39m\n\x1b[31mfox\x1b[39m\nruns",
    );
}

test "closes and opens a hyperlink at a break" {
    try expect_wrapped(
        "\x1b]8;;u\x07ab cd\x1b]8;;\x07",
        2,
        .{},
        "\x1b]8;;u\x07ab\x1b]8;;\x07\n\x1b]8;;u\x07cd\x1b]8;;\x07",
    );
}

test "the options break words, fill rows and keep spaces" {
    try expect_wrapped("abcdef", 4, .{ .hard = true }, "abcd\nef");
    try expect_wrapped("ab cdef", 4, .{ .word_wrap = false }, "ab c\ndef");
    try expect_wrapped(" a b\r\n", 2, .{ .trim = false }, " a\n b\n");
}

test "wrapping frees what it holds when memory runs out" {
    const check = struct {
        //
        // Wraps text with an allocator that fails at one of its allocations.
        //
        fn run(gpa: std.mem.Allocator) !void {
            const input = literal("\x1b[1mab cdefgh\x1b[22m i");
            const wrapped = try bun_ansi_wrap.wrap_ansi(gpa, input, 3, &.{ .hard = true });
            gpa.free(wrapped);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, check.run, .{});
}
