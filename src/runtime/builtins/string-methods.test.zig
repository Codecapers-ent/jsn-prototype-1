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

fn expect_normalized(input: []const u16, compatibility: bool, compose: bool, expected: []const u16) !void {
    const result = try string_methods.normalize_units(testing.allocator, input, compatibility, compose);
    defer testing.allocator.free(result);
    try testing.expectEqualSlices(u16, expected, result);
}

test "normalize_units decomposes, orders and composes" {
    // é and e + U+0301.
    try expect_normalized(&.{0xE9}, false, false, &.{ 'e', 0x301 });
    try expect_normalized(&.{ 'e', 0x301 }, false, true, &.{0xE9});
    // Canonical ordering: dot below (220) moves before acute (230); then ḍ composes and keeps the acute.
    try expect_normalized(&.{ 'd', 0x301, 0x323 }, false, false, &.{ 'd', 0x323, 0x301 });
    try expect_normalized(&.{ 'd', 0x301, 0x323 }, false, true, &.{ 0x1E0D, 0x301 });
    // Compatibility: ﬁ -> fi, ① -> 1; canonical forms keep them.
    try expect_normalized(&.{ 0xFB01, 0x2460 }, true, true, &.{ 'f', 'i', '1' });
    try expect_normalized(&.{0xFB01}, false, true, &.{0xFB01});
    // Exclusion: U+0958 stays decomposed under NFC.
    try expect_normalized(&.{0x958}, false, true, &.{ 0x915, 0x93C });
    // Singleton: Ohm sign becomes omega.
    try expect_normalized(&.{0x2126}, false, true, &.{0x3A9});
    // Lone surrogates and astral code points pass through.
    try expect_normalized(&.{ 0xD800, 0xD83D, 0xDE00 }, true, true, &.{ 0xD800, 0xD83D, 0xDE00 });
    try expect_normalized(&.{}, false, true, &.{});
    // Astral decomposition: U+1D15E musical half note.
    try expect_normalized(&.{ 0xD834, 0xDD5E }, false, false, &.{ 0xD834, 0xDD57, 0xD834, 0xDD65 });
}

test "normalize_units handles Hangul algorithmically" {
    try expect_normalized(&.{0xD55C}, false, false, &.{ 0x1112, 0x1161, 0x11AB });
    try expect_normalized(&.{0xAC00}, false, false, &.{ 0x1100, 0x1161 });
    try expect_normalized(&.{ 0x1112, 0x1161, 0x11AB }, false, true, &.{0xD55C});
    // A trailing jamo after an LVT syllable does not combine.
    try expect_normalized(&.{ 0xD55C, 0x11AB }, false, true, &.{ 0xD55C, 0x11AB });
}

test "compose_canonically blocks and skips leading non-starters" {
    // A starter between blocks: a + b + U+0301 keeps the acute on b? b has no acute composite.
    try expect_normalized(&.{ 0x301, 'a' }, false, true, &.{ 0x301, 'a' });
    // Same class blocks the second mark: a + U+0301 + U+0300 -> á + U+0300.
    try expect_normalized(&.{ 'a', 0x301, 0x300 }, false, true, &.{ 0xE1, 0x300 });
    try testing.expectEqual(@as(usize, 0), string_methods.compose_canonically(&.{}));
    try testing.expectEqual(@as(u8, 0), string_methods.combining_class('a'));
    try testing.expect(string_methods.combining_class(0x301) > string_methods.combining_class(0x323));
    try testing.expectEqual(@as(?u21, null), string_methods.compose_pair('q', 0x301));
}
