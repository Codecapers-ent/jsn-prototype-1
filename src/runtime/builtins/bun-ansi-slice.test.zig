//
// Tests bun-ansi-slice.zig: slices by column with the styles, hyperlinks and ellipsis around
// them, against results of Bun.sliceAnsi.
//

const std = @import("std");
const bun_ansi_slice = @import("bun-ansi-slice.zig");

const testing = std.testing;
const literal = std.unicode.utf8ToUtf16LeStringLiteral;

//
// Checks the units of a slice that is new text.
//
fn expect_slice(
    comptime input: []const u8,
    start: f64,
    end: f64,
    comptime ellipsis: []const u8,
    comptime expected: []const u8,
) !void {
    const result = try bun_ansi_slice.slice_ansi(
        testing.allocator,
        literal(input),
        start,
        end,
        literal(ellipsis),
        false,
    );
    defer if (result == .units) {
        testing.allocator.free(result.units);
    };
    try testing.expect(result == .units);
    try testing.expectEqualSlices(u16, literal(expected), result.units);
}

test "slices by column with the open styles around the text" {
    try expect_slice("a\x1b[31mred\x1b[39mb", 1, 3, "", "\x1b[31mre\x1b[39m");
    try expect_slice("\x1b[1;2mabc\x1b[22m", 1, 2, "", "\x1b[1m\x1b[2mb\x1b[22m");
    try expect_slice("日本語", 2, 4, "", "本");
    try expect_slice("\x1b]8;;u\x07link\x1b]8;;\x07", 1, 3, "", "\x1b]8;;u\x07in\x1b]8;;\x07");
}

test "a negative end counts back and an ellipsis takes the place of cut text" {
    try expect_slice("hello world", -5, std.math.inf(f64), "", "world");
    try expect_slice("hello world", 0, 6, "…", "hello…");
    try expect_slice("\x1b[31mhello world\x1b[39m", 2, 8, "…", "\x1b[31m…lo w…\x1b[39m");
}

test "a slice of everything or nothing makes no text" {
    const gpa = testing.allocator;
    const text = literal("日本");
    const whole = try bun_ansi_slice.slice_ansi(gpa, text, 0, std.math.inf(f64), &.{}, false);
    try testing.expect(whole == .unchanged);
    const nothing = try bun_ansi_slice.slice_ansi(gpa, text, 9, 12, &.{}, false);
    try testing.expect(nothing == .empty);
}

test "slicing frees what it holds when memory runs out" {
    const check = struct {
        //
        // Slices text with an allocator that fails at one of its allocations.
        //
        fn run(gpa: std.mem.Allocator) !void {
            const input = literal("a\x1b[31m日本\x1b[39m\x1b[1mword\x1b[22m");
            const dots = literal("…");
            const result = try bun_ansi_slice.slice_ansi(gpa, input, 1, 7, dots, false);
            gpa.free(result.units);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, check.run, .{});
}
