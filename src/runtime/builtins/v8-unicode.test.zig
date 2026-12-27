//
// Tests v8-unicode.zig.
//

const std = @import("std");
const v8_unicode = @import("v8-unicode.zig");
const string = @import("../string.zig");

const testing = std.testing;

//
// Decodes `bytes` as String::NewFromUtf8 does and checks the units and whether they were
// kept one-byte.
//
fn expect_decoded(bytes: []const u8, expected: []const u16, one_byte: bool) !void {
    const decoder = v8_unicode.Utf8Decoder.init(bytes);
    try testing.expectEqual(expected.len, decoder.utf16_length);
    try testing.expectEqual(one_byte, decoder.is_one_byte());
    var units: [64]u16 = undefined;
    decoder.decode(u16, units[0..decoder.utf16_length], bytes);
    try testing.expectEqualSlices(u16, expected, units[0..decoder.utf16_length]);
    if (one_byte) {
        var narrow: [64]u8 = undefined;
        decoder.decode(u8, narrow[0..decoder.utf16_length], bytes);
        for (expected, narrow[0..expected.len]) |wide, byte| try testing.expectEqual(wide, byte);
    }
}

test "Utf8Decoder replaces each maximal bad subpart with one U+FFFD" {
    try expect_decoded("plain ascii text", &.{ 'p', 'l', 'a', 'i', 'n', ' ', 'a', 's', 'c', 'i', 'i', ' ', 't', 'e', 'x', 't' }, true);
    try expect_decoded("caf\xc3\xa9", &.{ 'c', 'a', 'f', 0xe9 }, true);
    try expect_decoded("\xe2\x82\xac\xf0\x9f\x98\x80", &.{ 0x20ac, 0xd83d, 0xde00 }, false);
    try expect_decoded("a\xc3", &.{ 'a', 0xfffd }, false);
    try expect_decoded("\xe2\x82a", &.{ 0xfffd, 'a' }, false);
    try expect_decoded("\xf0\x9f\x98", &.{0xfffd}, false);
    try expect_decoded("\xc0\x80", &.{ 0xfffd, 0xfffd }, false);
    try expect_decoded("\xed\xa0\x80", &.{ 0xfffd, 0xfffd, 0xfffd }, false);
    try expect_decoded("\x80\x80", &.{ 0xfffd, 0xfffd }, false);
    try expect_decoded("\xf4\x90\x80\x80", &.{ 0xfffd, 0xfffd, 0xfffd, 0xfffd }, false);
    try expect_decoded("\xe0\xa0\xc3\xa9", &.{ 0xfffd, 0xe9 }, false);
    try expect_decoded("", &.{}, true);
}

test "Utf8Decoder agrees with the WHATWG decoder of the standard library on random bytes" {
    var prng = std.Random.DefaultPrng.init(0x5eed);
    const random = prng.random();
    var bytes: [40]u8 = undefined;
    var round: usize = 0;
    while (round < 2000) : (round += 1) {
        const len = random.uintLessThan(usize, bytes.len);
        for (bytes[0..len]) |*byte| {
            byte.* = switch (random.uintLessThan(u8, 4)) {
                0 => random.uintLessThan(u8, 0x80),
                1 => 0x80 + random.uintLessThan(u8, 0x40),
                else => random.int(u8),
            };
        }
        const decoder = v8_unicode.Utf8Decoder.init(bytes[0..len]);
        var units: [80]u16 = undefined;
        decoder.decode(u16, units[0..decoder.utf16_length], bytes[0..len]);
        var expected: std.ArrayList(u16) = .empty;
        defer expected.deinit(testing.allocator);
        var index: usize = 0;
        while (index < len) {
            const first = bytes[index];
            const sequence = std.unicode.utf8ByteSequenceLength(first) catch {
                try expected.append(testing.allocator, 0xfffd);
                index += 1;
                continue;
            };
            var taken: usize = 1;
            var good = true;
            while (taken < sequence) : (taken += 1) {
                if (index + taken >= len) {
                    good = false;
                    break;
                }
                const next = bytes[index + taken];
                const low: u8 = if (taken == 1 and first == 0xe0) 0xa0 else if (taken == 1 and first == 0xf0) 0x90 else 0x80;
                const high: u8 = if (taken == 1 and first == 0xed) 0x9f else if (taken == 1 and first == 0xf4) 0x8f else 0xbf;
                if (next < low or next > high) {
                    good = false;
                    break;
                }
            }
            if (!good or (sequence == 2 and first < 0xc2) or first > 0xf4) {
                try expected.append(testing.allocator, 0xfffd);
                index += if (first >= 0xc2 and first <= 0xf4) taken else 1;
                continue;
            }
            const code_point = try std.unicode.utf8Decode(bytes[index..][0..sequence]);
            if (code_point > 0xffff) {
                try expected.append(testing.allocator, v8_unicode.lead_surrogate(code_point));
                try expected.append(testing.allocator, v8_unicode.trail_surrogate(code_point));
            } else {
                try expected.append(testing.allocator, @intCast(code_point));
            }
            index += sequence;
        }
        try testing.expectEqualSlices(u16, expected.items, units[0..decoder.utf16_length]);
    }
}

test "encode writes whole characters only, joins surrogate pairs and replaces lone ones" {
    var buffer: [32]u8 = undefined;
    const wide = [_]u16{ 'a', 0xe9, 0x20ac, 0xd83d, 0xde00, 0xd800, 'z' };
    var result = v8_unicode.encode(u16, &wide, &buffer, buffer.len, false, true);
    try testing.expectEqualSlices(u8, "a\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80\xef\xbf\xbdz", buffer[0..result.bytes_written]);
    try testing.expectEqual(@as(usize, 7), result.characters_processed);
    result = v8_unicode.encode(u16, &wide, &buffer, buffer.len, false, false);
    try testing.expectEqualSlices(u8, "a\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80\xed\xa0\x80z", buffer[0..result.bytes_written]);
    result = v8_unicode.encode(u16, &wide, &buffer, 8, false, true);
    try testing.expectEqualSlices(u8, "a\xc3\xa9\xe2\x82\xac", buffer[0..result.bytes_written]);
    try testing.expectEqual(@as(usize, 3), result.characters_processed);
    result = v8_unicode.encode(u16, &wide, &buffer, 10, true, true);
    try testing.expectEqualSlices(u8, "a\xc3\xa9\xe2\x82\xac\x00", buffer[0..result.bytes_written]);
    result = v8_unicode.encode(u16, &wide, &buffer, 11, false, true);
    try testing.expectEqual(@as(usize, 10), result.bytes_written);
    const narrow = "caf\xe9 and some more ascii text that runs past the leading copy loop" ++ "\xff";
    var long: [160]u8 = undefined;
    result = v8_unicode.encode(u8, narrow, &long, long.len, false, true);
    var expected: [160]u8 = undefined;
    const expected_length = @import("simdutf.zig").latin1_to_utf8_convert(narrow, &expected);
    try testing.expectEqualSlices(u8, expected[0..expected_length], long[0..result.bytes_written]);
    result = v8_unicode.encode(u8, "\xe9\xe9", &long, 3, false, false);
    try testing.expectEqual(@as(usize, 2), result.bytes_written);
}

test "write_leading_ascii copies whole blocks of ASCII and stops at the first block that is not" {
    var source: [96]u8 = undefined;
    @memset(&source, 'a');
    source[40] = 0xe9;
    var dest: [96]u8 = undefined;
    try testing.expectEqual(@as(usize, 32), v8_unicode.write_leading_ascii(&source, &dest, source.len));
    try testing.expectEqual(@as(usize, 0), v8_unicode.write_leading_ascii(&source, &dest, 63));
}

test "utf8_length counts a lone surrogate as three bytes and a pair as four" {
    try testing.expectEqual(@as(usize, 6), v8_unicode.utf8_length(.{ .latin1 = "ab\xe9\xff", .utf16 = null }));
    try testing.expectEqual(@as(usize, 1 + 4 + 3), v8_unicode.utf8_length(.{ .latin1 = null, .utf16 = &.{ 'a', 0xd83d, 0xde00, 0x20ac } }));
    try testing.expectEqual(@as(usize, 1 + 3 + 3 + 3), v8_unicode.utf8_length(.{ .latin1 = null, .utf16 = &.{ 'a', 0xd83d, 'b' + 0x20ab, 0xde00 } }));
    var buffer: [16]u8 = undefined;
    try testing.expectEqual(@as(usize, 4), v8_unicode.write_utf8(.{ .latin1 = "ab\xe9", .utf16 = null }, &buffer, buffer.len, false, true));
    try testing.expectEqual(@as(usize, 3), v8_unicode.write_utf8(.{ .latin1 = null, .utf16 = &.{0xdc00} }, &buffer, buffer.len, false, true));
    try testing.expectEqualSlices(u8, "\xef\xbf\xbd", buffer[0..3]);
    try testing.expect(v8_unicode.is_surrogate_pair(0xd800, 0xdc00));
    try testing.expectEqual(@as(u32, 0x1f600), v8_unicode.combine_surrogate_pair(0xd83d, 0xde00));
    try testing.expectEqual(@as(usize, 0), v8_unicode.non_ascii_start("\x80abc"));
    try testing.expectEqual(@as(usize, 20), v8_unicode.non_ascii_start("abcdefghijklmnopqrst"));
    //
    // Like V8's, the count stops at the start of the aligned word that holds the first
    // non-ASCII byte, so where the bytes sit decides it: these copies are placed.
    //
    var aligned: [32]u8 align(@alignOf(usize)) = undefined;
    const text = "abcdefghijklmnopq\xc3\xa9";
    @memcpy(aligned[0..text.len], text);
    try testing.expectEqual(@as(usize, 17), v8_unicode.non_ascii_start(aligned[0..text.len]));
    // Six bytes past a word boundary, the bytes from 2 to 9 and then from 10 to 17 are
    // read as words, and the second holds the non-ASCII byte.
    @memcpy(aligned[6 .. 6 + text.len], text);
    try testing.expectEqual(@as(usize, 10), v8_unicode.non_ascii_start(aligned[6 .. 6 + text.len]));
}
