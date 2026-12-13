//
// Tests for regexp-engine.zig.
//

const std = @import("std");
const engine = @import("regexp-engine.zig");

const testing = std.testing;

fn units(comptime text: []const u8) []const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral(text);
}

fn first_match(comptime pattern: []const u8, comptime input: []const u8, expected: []const i64) !void {
    var message: []const u8 = "";
    var program = try engine.compile(testing.allocator, units(pattern), .{}, &message);
    defer program.deinit(testing.allocator);
    const captures = try testing.allocator.alloc(i64, program.capture_count * 2);
    defer testing.allocator.free(captures);
    var position: usize = 0;
    while (position <= units(input).len) : (position += 1) {
        if (engine.match_at(&program, units(input), position, captures)) {
            try testing.expectEqualSlices(i64, expected, captures);
            return;
        }
    }
    return error.NoMatch;
}

test "match_at finds groups, lookarounds, lazy repeats and backreferences" {
    try first_match("a(b+)c", "xabbbc", &.{ 1, 6, 2, 5 });
    try first_match("(?<y>\\d{4})-(\\d\\d)", "on 2024-05", &.{ 3, 10, 3, 7, 8, 10 });
    try first_match("(?<=\\$)\\d+", "cost $42", &.{ 6, 8 });
    try first_match("^(a+)+$", "aaaa", &.{ 0, 4, 0, 4 });
    try first_match("(a)|b", "b", &.{ 0, 1, -1, -1 });
    try first_match("x*?y", "xxy", &.{ 0, 3 });
    try first_match("(\\w)\\1", "hello", &.{ 2, 4, 2, 3 });
    try first_match("[^a-c]+", "abcxyz", &.{ 3, 6 });
    try first_match("(?!foo)\\w+", "foobar", &.{ 1, 6 });
}

test "compile reports syntax errors" {
    var message: []const u8 = "";
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units("(a"), .{}, &message));
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units("*"), .{}, &message));
}
