//
// Tests nbytes.zig.
//

const std = @import("std");
const nbytes = @import("nbytes.zig");

const testing = std.testing;

//
// The answer search_string must give, found the slow way: the first match at or after
// `start` going forward, the last match at or before `start` going backward, or the
// haystack's length.
//
fn naive(comptime Char: type, haystack: []const Char, needle: []const Char, start: usize, forward: bool) usize {
    if (haystack.len < needle.len) return haystack.len;
    const last = haystack.len - needle.len;
    if (forward) {
        var i = start;
        while (i <= last) : (i += 1) {
            if (std.mem.eql(Char, haystack[i..][0..needle.len], needle)) return i;
        }
        return haystack.len;
    }
    var i: usize = @min(start, last) + 1;
    while (i > 0) {
        i -= 1;
        if (std.mem.eql(Char, haystack[i..][0..needle.len], needle)) return i;
    }
    return haystack.len;
}

//
// Checks search_string against naive for haystacks and needles over a small alphabet, so
// matches and near matches are common, with needles long enough to reach every strategy.
//
fn check_random(comptime Char: type, seed: u64) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var round: usize = 0;
    while (round < 400) : (round += 1) {
        var haystack: [600]Char = undefined;
        const haystack_length = 1 + random.uintLessThan(usize, haystack.len);
        const alphabet: Char = if (round % 3 == 0) 2 else 4;
        for (haystack[0..haystack_length]) |*unit| {
            unit.* = random.uintLessThan(Char, alphabet) + (if (Char == u16) 0x0100 else 0x61);
        }
        var needle: [300]Char = undefined;
        const needle_length = 1 + random.uintLessThan(usize, if (round % 5 == 0) needle.len else 12);
        const from = random.uintLessThan(usize, haystack_length);
        for (needle[0..needle_length], 0..) |*unit, index| {
            unit.* = if (round % 2 == 0 and from + index < haystack_length)
                haystack[from + index]
            else
                random.uintLessThan(Char, alphabet) + (if (Char == u16) 0x0100 else 0x61);
        }
        // node's callers only search forward from where the needle still fits, and
        // backward from inside the haystack, as indexOfString and indexOfBuffer check.
        for ([_]bool{ true, false }) |forward| {
            if (forward and needle_length > haystack_length) continue;
            const start = if (forward)
                random.uintLessThan(usize, haystack_length - needle_length + 1)
            else
                random.uintLessThan(usize, haystack_length);
            const want = naive(Char, haystack[0..haystack_length], needle[0..needle_length], start, forward);
            const got = nbytes.search_string(Char, &haystack, haystack_length, &needle, needle_length, start, forward);
            try testing.expectEqual(want, got);
        }
    }
}

test "search_string finds what a naive search finds, forward and backward, for bytes and two-byte units" {
    try check_random(u8, 1);
    try check_random(u8, 2);
    try check_random(u16, 3);
    try check_random(u16, 4);
}

test "search_string moves to Boyer-Moore on a long needle that nearly matches often" {
    var haystack: [4000]u8 = undefined;
    @memset(&haystack, 'a');
    haystack[3990] = 'b';
    var needle: [300]u8 = undefined;
    @memset(&needle, 'a');
    needle[299] = 'b';
    try testing.expectEqual(@as(usize, 3691), nbytes.search_string(u8, &haystack, haystack.len, &needle, needle.len, 0, true));
    try testing.expectEqual(@as(usize, 3691), nbytes.search_string(u8, &haystack, haystack.len, &needle, needle.len, 4000, false));
    var search = nbytes.StringSearch(u8).init(nbytes.Vector(u8).init(&needle, needle.len, true));
    try testing.expectEqual(nbytes.SearchStrategy.initial, search.strategy);
    try testing.expectEqual(@as(usize, 3691), search.search(nbytes.Vector(u8).init(&haystack, haystack.len, true), 0));
    try testing.expect(search.strategy != .initial);
}

test "search_string gives the haystack's length for a needle longer than it" {
    try testing.expectEqual(@as(usize, 2), nbytes.search_string(u8, "ab", 2, "abc", 3, 0, true));
}

test "the conversions between size_t and int wrap as C++'s do" {
    try testing.expectEqual(@as(i32, -1), nbytes.to_int(std.math.maxInt(usize)));
    try testing.expectEqual(std.math.maxInt(usize), nbytes.as_size(-1));
    try testing.expectEqual(@as(usize, 4), nbytes.add_shift(5, -1));
    try testing.expectEqual(@as(u8, 0x20), nbytes.highest_value_byte(u16, 0x2010));
}

test "swap_bytes16, 32 and 64 reverse each group and refuse a length that does not divide" {
    var bytes = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    try testing.expect(nbytes.swap_bytes16(&bytes));
    try testing.expectEqualSlices(u8, &.{ 2, 1, 4, 3, 6, 5, 8, 7 }, &bytes);
    try testing.expect(nbytes.swap_bytes32(&bytes));
    try testing.expectEqualSlices(u8, &.{ 3, 4, 1, 2, 7, 8, 5, 6 }, &bytes);
    try testing.expect(nbytes.swap_bytes64(&bytes));
    try testing.expectEqualSlices(u8, &.{ 6, 5, 8, 7, 2, 1, 4, 3 }, &bytes);
    try testing.expect(!nbytes.swap_bytes16(bytes[0..3]));
    try testing.expect(!nbytes.swap_bytes32(bytes[0..6]));
    try testing.expect(!nbytes.swap_bytes64(bytes[0..4]));
}

test "base64_decode decodes either alphabet, skips white space and junk, and stops at '='" {
    var out: [32]u8 = undefined;
    try testing.expectEqualSlices(u8, "hello world", out[0..nbytes.base64_decode(u8, &out, "aGVsbG8gd29ybGQ=")]);
    try testing.expectEqualSlices(u8, "hello world", out[0..nbytes.base64_decode(u8, &out, "aGVsbG8gd29ybGQ")]);
    try testing.expectEqualSlices(u8, "hello world", out[0..nbytes.base64_decode(u8, &out, "aGVs bG8g\nd29y*bGQ")]);
    try testing.expectEqualSlices(u8, "\xfb\xff", out[0..nbytes.base64_decode(u8, &out, "-_8")]);
    try testing.expectEqualSlices(u8, "\xfb\xff", out[0..nbytes.base64_decode(u8, &out, "+/8=")]);
    try testing.expectEqualSlices(u8, "hi", out[0..nbytes.base64_decode(u8, &out, "aGk=aGk=")]);
    try testing.expectEqual(@as(usize, 0), nbytes.base64_decode(u8, &out, "a"));
    try testing.expectEqual(@as(usize, 3), nbytes.base64_decode(u8, out[0..3], "aGVsbG8="));
    const wide = [_]u16{ 'a', 'G', 0x161, 'k' };
    try testing.expectEqualSlices(u8, "hi", out[0..nbytes.base64_decode(u16, &out, &wide)]);
    try testing.expectEqual(@as(usize, 2), nbytes.base64_decoded_size(u8, "aGk="));
    try testing.expectEqual(@as(usize, 1), nbytes.base64_decoded_size(u8, "aA=="));
    try testing.expectEqual(@as(usize, 0), nbytes.base64_decoded_size_fast(1));
    try testing.expectEqual(@as(i8, -1), nbytes.unbase64(u16, 0x141));
    try testing.expectEqual(@as(i8, -2), nbytes.unbase64(u8, ' '));
}

test "hex_decode stops at the first unit that is no hex digit and hex_encode writes lower case" {
    var out: [8]u8 = undefined;
    try testing.expectEqualSlices(u8, "\xab\xcd\x01", out[0..nbytes.hex_decode(u8, &out, "abCD01")]);
    try testing.expectEqualSlices(u8, "\xab", out[0..nbytes.hex_decode(u8, &out, "abxz01")]);
    try testing.expectEqualSlices(u8, "\xab", out[0..nbytes.hex_decode(u8, &out, "abc")]);
    try testing.expectEqualSlices(u8, "\xab", out[0..nbytes.hex_decode(u8, out[0..1], "abcd")]);
    try testing.expectEqual(@as(usize, 0), nbytes.hex_decode(u16, &out, &.{ 0x161, '1' }));
    var text: [8]u8 = undefined;
    try testing.expectEqualSlices(u8, "00ff7a", text[0..nbytes.hex_encode("\x00\xff\x7a", &text)]);
    try testing.expectEqual(@as(u8, 'f'), nbytes.nibble(15));
}

test "force_ascii clears each top bit, word-aligned or not" {
    var source: [64]u8 = undefined;
    for (&source, 0..) |*byte, index| byte.* = @intCast((index * 37) & 0xff);
    for ([_]usize{ 0, 1, 3, 8 }) |src_offset| {
        for ([_]usize{ 0, 3 }) |dst_offset| {
            for ([_]usize{ 5, 16, 40 }) |len| {
                var dest: [64]u8 = undefined;
                nbytes.force_ascii(source[src_offset..][0..len], dest[dst_offset..][0..len]);
                for (source[src_offset..][0..len], dest[dst_offset..][0..len]) |from, to| {
                    try testing.expectEqual(from & 0x7f, to);
                }
            }
        }
    }
}
