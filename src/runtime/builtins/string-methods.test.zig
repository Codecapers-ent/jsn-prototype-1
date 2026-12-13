//
// Tests of string-methods.zig.
//

const std = @import("std");
const string_methods = @import("string-methods.zig");

const testing = std.testing;

test "code_point_of pairs surrogates and marks lone ones" {
    const pair = [_]u16{ 0xD83D, 0xDE00, 'a' };
    const found = string_methods.code_point_of(&pair, 0);
    try testing.expectEqual(@as(u21, 0x1F600), found.code_point);
    try testing.expectEqual(@as(u2, 2), found.count);
    try testing.expect(!found.unpaired);
    const trail = string_methods.code_point_of(&pair, 1);
    try testing.expect(trail.unpaired);
    try testing.expectEqual(@as(u21, 0xDE00), trail.code_point);
    const plain = string_methods.code_point_of(&pair, 2);
    try testing.expectEqual(@as(u21, 'a'), plain.code_point);
    try testing.expect(!plain.unpaired);
    const lead_at_end = [_]u16{0xD800};
    try testing.expect(string_methods.code_point_of(&lead_at_end, 0).unpaired);
    const lead_then_letter = [_]u16{ 0xD800, 'x' };
    try testing.expect(string_methods.code_point_of(&lead_then_letter, 0).unpaired);
}

test "relative_index counts negatives from the end and clamps" {
    try testing.expectEqual(@as(usize, 3), string_methods.relative_index(-2, 5));
    try testing.expectEqual(@as(usize, 0), string_methods.relative_index(-9, 5));
    try testing.expectEqual(@as(usize, 5), string_methods.relative_index(9, 5));
    try testing.expectEqual(@as(usize, 2), string_methods.relative_index(2, 5));
    try testing.expectEqual(@as(usize, 5), string_methods.relative_index(std.math.inf(f64), 5));
}

test "clamp_index keeps an index within 0..length" {
    try testing.expectEqual(@as(usize, 0), string_methods.clamp_index(-1, 4));
    try testing.expectEqual(@as(usize, 4), string_methods.clamp_index(10, 4));
    try testing.expectEqual(@as(usize, 2), string_methods.clamp_index(2, 4));
}

test "index_of_units finds a needle from a position" {
    const haystack = [_]u16{ 'a', 'b', 'a', 'b' };
    const needle = [_]u16{ 'a', 'b' };
    try testing.expectEqual(@as(?usize, 0), string_methods.index_of_units(&haystack, &needle, 0));
    try testing.expectEqual(@as(?usize, 2), string_methods.index_of_units(&haystack, &needle, 1));
    try testing.expectEqual(@as(?usize, null), string_methods.index_of_units(&haystack, &needle, 3));
    try testing.expectEqual(@as(?usize, 4), string_methods.index_of_units(&haystack, &.{}, 4));
    try testing.expectEqual(@as(?usize, null), string_methods.index_of_units(&haystack, &.{}, 5));
}

test "is_trimmed knows white space and line terminators" {
    try testing.expect(string_methods.is_trimmed(' '));
    try testing.expect(string_methods.is_trimmed('\n'));
    try testing.expect(string_methods.is_trimmed(0xFEFF));
    try testing.expect(string_methods.is_trimmed(0x2029));
    try testing.expect(!string_methods.is_trimmed('a'));
    try testing.expect(!string_methods.is_trimmed(0x200B));
}

test "final_sigma picks the word-final form only after a letter at a word end" {
    const word = [_]u16{ 'O', 0x3A3 };
    try testing.expectEqual(@as(u21, 0x3C2), string_methods.final_sigma(&word, 1));
    const inner = [_]u16{ 'O', 0x3A3, 'A' };
    try testing.expectEqual(@as(u21, 0x3C3), string_methods.final_sigma(&inner, 1));
    const alone = [_]u16{0x3A3};
    try testing.expectEqual(@as(u21, 0x3C3), string_methods.final_sigma(&alone, 0));
}

test "is_cased_letter covers Latin, Greek and Cyrillic letters" {
    try testing.expect(string_methods.is_cased_letter('q'));
    try testing.expect(string_methods.is_cased_letter(0x3A9));
    try testing.expect(string_methods.is_cased_letter(0x416));
    try testing.expect(!string_methods.is_cased_letter(' '));
}
