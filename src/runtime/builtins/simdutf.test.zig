//
// Tests simdutf.zig.
//

const std = @import("std");
const simdutf = @import("simdutf.zig");

const testing = std.testing;

test "ascii_validate_with_errors finds the first byte from 0x80 on, in a block or the tail" {
    try testing.expectEqual(simdutf.Result{ .error_code = .success, .count = 20 }, simdutf.ascii_validate_with_errors("abcdefghijklmnopqrst"));
    try testing.expectEqual(simdutf.Result{ .error_code = .too_large, .count = 5 }, simdutf.ascii_validate_with_errors("abcde\x80ghijklmnopqrst"));
    try testing.expectEqual(simdutf.Result{ .error_code = .too_large, .count = 18 }, simdutf.ascii_validate_with_errors("abcdefghijklmnopqr\xff"));
}

test "utf8_validate and utf8_validate_with_errors agree with the standard library and name each error" {
    const cases = [_]struct { bytes: []const u8, code: simdutf.ErrorCode, at: usize }{
        .{ .bytes = "plain ascii that is longer than sixteen", .code = .success, .at = 39 },
        .{ .bytes = "\xc3\xa9t\xc3\xa9 \xe2\x82\xac \xf0\x9f\x98\x80", .code = .success, .at = 14 },
        .{ .bytes = "a\xc3", .code = .too_short, .at = 1 },
        .{ .bytes = "a\xc3a", .code = .too_short, .at = 1 },
        .{ .bytes = "\xc0\x80", .code = .overlong, .at = 0 },
        .{ .bytes = "\xe0\x80\x80", .code = .overlong, .at = 0 },
        .{ .bytes = "\xed\xa0\x80", .code = .surrogate, .at = 0 },
        .{ .bytes = "\xf0\x80\x80\x80", .code = .overlong, .at = 0 },
        .{ .bytes = "\xf4\x90\x80\x80", .code = .too_large, .at = 0 },
        .{ .bytes = "\x80", .code = .too_long, .at = 0 },
        .{ .bytes = "\xf8", .code = .header_bits, .at = 0 },
        .{ .bytes = "\xe2\x82", .code = .too_short, .at = 0 },
        .{ .bytes = "\xf0\x9f\x98", .code = .too_short, .at = 0 },
    };
    for (cases) |case| {
        const result = simdutf.utf8_validate_with_errors(case.bytes);
        try testing.expectEqual(case.code, result.error_code);
        try testing.expectEqual(case.at, result.count);
        try testing.expectEqual(case.code == .success, simdutf.utf8_validate(case.bytes));
        try testing.expectEqual(std.unicode.utf8ValidateSlice(case.bytes), simdutf.utf8_validate(case.bytes));
    }
}

test "utf16_length_from_utf8 counts one unit a character and two for four-byte ones" {
    try testing.expectEqual(@as(usize, 6), simdutf.utf16_length_from_utf8("a\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80z"));
}

test "the UTF-16 checks and lengths treat paired and unpaired surrogates as simdutf does" {
    const paired = [_]u16{ 'a', 0xd83d, 0xde00, 0x20ac, 0xe9 };
    const lone_high = [_]u16{ 'a', 0xd83d };
    const lone_low = [_]u16{ 0xde00, 'b' };
    try testing.expect(simdutf.utf16_validate(&paired));
    try testing.expect(!simdutf.utf16_validate(&lone_high));
    try testing.expect(!simdutf.utf16_validate(&lone_low));
    try testing.expect(!simdutf.utf16_validate(&.{ 0xd83d, 'x' }));
    try testing.expectEqual(simdutf.Result{ .error_code = .success, .count = 5 }, simdutf.utf16_validate_with_errors(&paired));
    try testing.expectEqual(simdutf.Result{ .error_code = .surrogate, .count = 1 }, simdutf.utf16_validate_with_errors(&lone_high));
    try testing.expectEqual(simdutf.Result{ .error_code = .surrogate, .count = 0 }, simdutf.utf16_validate_with_errors(&lone_low));
    try testing.expectEqual(simdutf.Result{ .error_code = .surrogate, .count = 0 }, simdutf.utf16_validate_with_errors(&.{ 0xd83d, 'x' }));
    try testing.expectEqual(@as(usize, 1 + 4 + 3 + 2), simdutf.utf8_length_from_utf16(&paired));
    try testing.expectEqual(simdutf.Result{ .error_code = .surrogate, .count = 1 + 4 + 3 + 2 }, simdutf.utf8_length_from_utf16_with_replacement(&paired));
    try testing.expectEqual(simdutf.Result{ .error_code = .surrogate, .count = 4 }, simdutf.utf8_length_from_utf16_with_replacement(&lone_high));
    try testing.expectEqual(simdutf.Result{ .error_code = .surrogate, .count = 4 }, simdutf.utf8_length_from_utf16_with_replacement(&lone_low));
    try testing.expectEqual(simdutf.Result{ .error_code = .success, .count = 3 }, simdutf.utf8_length_from_utf16_with_replacement(&.{ 'a', 0xe9 }));
    var out: [5]u16 = undefined;
    simdutf.to_well_formed_utf16(&.{ 'a', 0xd83d, 'b', 0xde00, 0xd800 }, &out);
    try testing.expectEqualSlices(u16, &.{ 'a', 0xfffd, 'b', 0xfffd, 0xfffd }, &out);
    simdutf.to_well_formed_utf16(&paired, &out);
    try testing.expectEqualSlices(u16, &paired, &out);
}

test "Latin-1 converts to UTF-8, whole or into a short buffer, and back with its errors" {
    try testing.expectEqual(@as(usize, 6), simdutf.utf8_length_from_latin1("ab\xe9\xff"));
    var long: [40]u8 = undefined;
    for (&long, 0..) |*byte, index| byte.* = if (index == 30) 0xe9 else 'a' + @as(u8, @intCast(index % 26));
    var utf8: [80]u8 = undefined;
    const written = simdutf.latin1_to_utf8_convert(&long, &utf8);
    try testing.expectEqual(@as(usize, 41), written);
    try testing.expect(std.unicode.utf8ValidateSlice(utf8[0..written]));
    try testing.expectEqual(@as(usize, 41), simdutf.convert_latin1_to_utf8_safe(&long, &utf8));
    try testing.expectEqualSlices(u8, utf8[0..41], utf8[0..written]);
    var short: [31]u8 = undefined;
    try testing.expectEqual(@as(usize, 30), simdutf.convert_latin1_to_utf8_safe(&long, &short));
    try testing.expectEqual(@as(usize, 3), simdutf.latin1_to_utf8_convert_safe("a\xe9b", short[0..3]));
    try testing.expectEqual(@as(usize, 1), simdutf.latin1_to_utf8_convert_safe("a\xe9b", short[0..2]));
    var latin: [80]u8 = undefined;
    try testing.expectEqual(simdutf.Result{ .error_code = .success, .count = 40 }, simdutf.utf8_to_latin1_convert_with_errors(utf8[0..written], &latin));
    try testing.expectEqualSlices(u8, &long, latin[0..40]);
    try testing.expectEqual(simdutf.ErrorCode.too_large, simdutf.utf8_to_latin1_convert_with_errors("\xc4\x80", &latin).error_code);
    try testing.expectEqual(simdutf.ErrorCode.too_large, simdutf.utf8_to_latin1_convert_with_errors("\xe2\x82\xac", &latin).error_code);
    try testing.expectEqual(simdutf.ErrorCode.too_large, simdutf.utf8_to_latin1_convert_with_errors("\xf0\x9f\x98\x80", &latin).error_code);
    try testing.expectEqual(simdutf.ErrorCode.overlong, simdutf.utf8_to_latin1_convert_with_errors("\xc1\x81", &latin).error_code);
    try testing.expectEqual(simdutf.ErrorCode.too_short, simdutf.utf8_to_latin1_convert_with_errors("\xc3", &latin).error_code);
    try testing.expectEqual(simdutf.ErrorCode.too_short, simdutf.utf8_to_latin1_convert_with_errors("\xc3a", &latin).error_code);
    try testing.expectEqual(simdutf.ErrorCode.too_long, simdutf.utf8_to_latin1_convert_with_errors("\x80", &latin).error_code);
    try testing.expectEqual(simdutf.ErrorCode.header_bits, simdutf.utf8_to_latin1_convert_with_errors("\xff", &latin).error_code);
}

test "UTF-8 and UTF-16 convert both ways, with errors where the input is malformed" {
    const text = "plain ascii prefix! \xc3\xa9 \xe2\x82\xac \xf0\x9f\x98\x80 end";
    var units: [64]u16 = undefined;
    const result = simdutf.utf8_to_utf16_convert_with_errors(text, &units);
    try testing.expectEqual(simdutf.ErrorCode.success, result.error_code);
    var expected: [64]u16 = undefined;
    const expected_length = try std.unicode.utf8ToUtf16Le(&expected, text);
    try testing.expectEqualSlices(u16, expected[0..expected_length], units[0..result.count]);
    var valid: [64]u16 = undefined;
    try testing.expectEqual(result.count, simdutf.utf8_to_utf16_convert_valid(text, &valid));
    try testing.expectEqualSlices(u16, units[0..result.count], valid[0..result.count]);
    try testing.expectEqual(@as(usize, 0), simdutf.utf8_to_utf16_convert_valid("\x80", &valid));
    var bytes: [64]u8 = undefined;
    const back = simdutf.utf16_to_utf8_convert(units[0..result.count], &bytes);
    try testing.expectEqualSlices(u8, text, bytes[0..back]);
    try testing.expectEqual(@as(usize, 0), simdutf.utf16_to_utf8_convert(&.{ 'a', 0xd83d }, &bytes));
    try testing.expectEqual(@as(usize, 0), simdutf.utf16_to_utf8_convert(&.{ 0xde00, 'a' }, &bytes));
    try testing.expectEqual(@as(usize, 0), simdutf.utf16_to_utf8_convert(&.{ 0xd83d, 'a' }, &bytes));
    const errors = [_]struct { bytes: []const u8, code: simdutf.ErrorCode }{
        .{ .bytes = "\xc3", .code = .too_short },
        .{ .bytes = "\xc3a", .code = .too_short },
        .{ .bytes = "\xc0\x80", .code = .overlong },
        .{ .bytes = "\xe2\x82", .code = .too_short },
        .{ .bytes = "\xe2a\x82", .code = .too_short },
        .{ .bytes = "\xe2\x82a", .code = .too_short },
        .{ .bytes = "\xe0\x80\x80", .code = .overlong },
        .{ .bytes = "\xed\xa0\x80", .code = .surrogate },
        .{ .bytes = "\xf0\x9f\x98", .code = .too_short },
        .{ .bytes = "\xf0a\x98\x80", .code = .too_short },
        .{ .bytes = "\xf0\x9fa\x80", .code = .too_short },
        .{ .bytes = "\xf0\x9f\x98a", .code = .too_short },
        .{ .bytes = "\xf0\x80\x80\x80", .code = .overlong },
        .{ .bytes = "\xf4\x90\x80\x80", .code = .too_large },
        .{ .bytes = "\x80", .code = .too_long },
        .{ .bytes = "\xff", .code = .header_bits },
    };
    for (errors) |case| {
        try testing.expectEqual(case.code, simdutf.utf8_to_utf16_convert_with_errors(case.bytes, &units).error_code);
    }
}

//
// Decodes `text` with base64_to_binary_safe into a buffer of `room` bytes and checks the
// result, the bytes and the count read.
//
fn expect_decoded(text: []const u8, options: u64, last: simdutf.LastChunk, room: usize, code: simdutf.ErrorCode, count: usize, bytes: []const u8) !void {
    var buffer: [64]u8 = undefined;
    var outlen = room;
    const result = simdutf.base64_to_binary_safe(u8, text, &buffer, &outlen, options, last, false);
    try testing.expectEqual(code, result.error_code);
    try testing.expectEqual(count, result.count);
    if (code == .success) try testing.expectEqualSlices(u8, bytes, buffer[0..outlen]);
    var units: [64]u16 = undefined;
    for (text, 0..) |byte, index| units[index] = byte;
    var wide_outlen = room;
    const wide = simdutf.base64_to_binary_safe(u16, units[0..text.len], &buffer, &wide_outlen, options, last, false);
    try testing.expectEqual(result, wide);
    try testing.expectEqual(outlen, wide_outlen);
}

test "base64_to_binary_safe decodes forgiving base64, padded or not, with white space, and names each error" {
    try expect_decoded("aGVsbG8gd29ybGQ=", simdutf.base64_default, .loose, 64, .success, 16, "hello world");
    try expect_decoded("aGVsbG8gd29ybGQ", simdutf.base64_default, .loose, 64, .success, 15, "hello world");
    try expect_decoded(" aGVs\nbG8g\td29y bGQ= ", simdutf.base64_default, .loose, 64, .success, 21, "hello world");
    try expect_decoded("aGVsbG8gd29ybGQ=", simdutf.base64_default, .loose, 4, .output_buffer_too_small, 4, "");
    try expect_decoded("aGVsbG8gd29ybGQ=", simdutf.base64_default, .loose, 11, .success, 16, "hello world");
    try expect_decoded("aGVs*G8", simdutf.base64_default, .loose, 64, .invalid_base64_character, 4, "");
    try expect_decoded("a", simdutf.base64_default, .loose, 64, .base64_input_remainder, 1, "");
    try expect_decoded("aGk==", simdutf.base64_default, .loose, 64, .invalid_base64_character, 3, "");
    try expect_decoded("aGk=", simdutf.base64_default, .strict, 64, .success, 4, "hi");
    try expect_decoded("aGl=", simdutf.base64_default, .strict, 64, .base64_extra_bits, 3, "");
    try expect_decoded("aGk", simdutf.base64_default, .strict, 64, .base64_input_remainder, 3, "");
    try expect_decoded("aGVsbG8-", simdutf.base64_url, .loose, 64, .success, 8, "hello>");
    try expect_decoded("aGVsbG8+", simdutf.base64_url, .loose, 64, .invalid_base64_character, 7, "");
    try expect_decoded("aGVsbG8-", simdutf.base64_default_or_url, .loose, 64, .success, 8, "hello>");
    try expect_decoded("aGVsbG8gd29y", simdutf.base64_default, .stop_before_partial, 64, .success, 12, "hello wor");
    try expect_decoded("aGVsbG8gd2", simdutf.base64_default, .stop_before_partial, 64, .success, 8, "hello ");
    try expect_decoded("=", simdutf.base64_default, .loose, 64, .invalid_base64_character, 0, "");
    try expect_decoded("  ", simdutf.base64_default, .loose, 64, .success, 2, "");
    try expect_decoded("aGVs*G8", simdutf.base64_default_accept_garbage, .loose, 64, .success, 7, "hel\x1b");
}

test "base64_to_binary_safe decodes up to a bad character when asked to" {
    var buffer: [16]u8 = undefined;
    var outlen: usize = buffer.len;
    const result = simdutf.base64_to_binary_safe(u8, "aGVsbG8*", &buffer, &outlen, simdutf.base64_default, .loose, true);
    try testing.expectEqual(simdutf.ErrorCode.invalid_base64_character, result.error_code);
    try testing.expectEqual(@as(usize, 7), result.count);
    try testing.expectEqualSlices(u8, "hel", buffer[0..outlen]);
}

test "a two-byte unit above 0xFF is never base64 and is never white space" {
    var buffer: [8]u8 = undefined;
    var outlen: usize = buffer.len;
    const result = simdutf.base64_to_binary_safe(u16, &.{ 'a', 'G', 'k', 0x13d }, &buffer, &outlen, simdutf.base64_default, .loose, false);
    try testing.expectEqual(simdutf.ErrorCode.invalid_base64_character, result.error_code);
    try testing.expect(!simdutf.is_ignorable(u16, 0x120, simdutf.base64_default));
    try testing.expect(simdutf.is_ignorable(u16, 0x120, simdutf.base64_default_accept_garbage));
    try testing.expect(simdutf.is_ignorable(u8, ' ', simdutf.base64_default));
}

test "binary_to_base64 and base64_length_from_binary pad or not as the options say" {
    var out: [32]u8 = undefined;
    try testing.expectEqualSlices(u8, "aGVsbG8gd29ybGQ=", out[0..simdutf.binary_to_base64("hello world", &out, simdutf.base64_default)]);
    try testing.expectEqualSlices(u8, "aGVsbG8gd29ybGQ", out[0..simdutf.binary_to_base64("hello world", &out, simdutf.base64_url)]);
    try testing.expectEqualSlices(u8, "aGk=", out[0..simdutf.binary_to_base64("hi", &out, simdutf.base64_default)]);
    try testing.expectEqualSlices(u8, "aA==", out[0..simdutf.binary_to_base64("h", &out, simdutf.base64_default)]);
    try testing.expectEqualSlices(u8, "aA", out[0..simdutf.binary_to_base64("h", &out, simdutf.base64_url)]);
    try testing.expectEqualSlices(u8, "-_8", out[0..simdutf.binary_to_base64("\xfb\xff", &out, simdutf.base64_url)]);
    try testing.expectEqualSlices(u8, "+/8=", out[0..simdutf.binary_to_base64("\xfb\xff", &out, simdutf.base64_default)]);
    try testing.expectEqual(@as(usize, 16), simdutf.base64_length_from_binary(11, simdutf.base64_default));
    try testing.expectEqual(@as(usize, 15), simdutf.base64_length_from_binary(11, simdutf.base64_url));
    try testing.expectEqual(@as(usize, 16), simdutf.base64_length_from_binary(11, simdutf.base64_url_with_padding));
    try testing.expectEqual(@as(usize, 15), simdutf.base64_length_from_binary(11, simdutf.base64_default_no_padding));
    try testing.expectEqual(@as(usize, 12), simdutf.base64_length_from_binary(9, simdutf.base64_url));
}

test "find_end and patch_tail_result report padding and lengths as simdutf does" {
    const reduced = simdutf.find_end(u8, "aGk= \n", simdutf.base64_default);
    try testing.expectEqual(@as(usize, 1), reduced.equalsigns);
    try testing.expectEqual(@as(usize, 3), reduced.equallocation);
    try testing.expectEqual(@as(usize, 3), reduced.srclen);
    try testing.expectEqual(@as(usize, 6), reduced.full_input_length);
    const garbage = simdutf.find_end(u8, "aG=k=", simdutf.base64_default_accept_garbage);
    try testing.expectEqual(@as(usize, 2), garbage.equallocation);
    try testing.expectEqual(@as(usize, 3), garbage.full_input_length);
    const patched = simdutf.patch_tail_result(.{ .error_code = .invalid_base64_character, .input_count = 1, .output_count = 0, .padding_error = true }, 0, 0, 3, 6, .loose);
    try testing.expectEqual(@as(usize, 3), patched.input_count);
    try testing.expectEqual(simdutf.Result{ .error_code = .success, .count = 2 }, (simdutf.FullResult{ .error_code = .success, .input_count = 4, .output_count = 2 }).to_result());
    try testing.expectEqual(simdutf.Result{ .error_code = .too_short, .count = 4 }, (simdutf.FullResult{ .error_code = .too_short, .input_count = 4, .output_count = 2 }).to_result());
}

test "maximal_binary_length_from_base64, base64_to_binary and utf16_to_latin1_convert" {
    try testing.expectEqual(@as(usize, 2), simdutf.maximal_binary_length_from_base64(u8, "aGk="));
    try testing.expectEqual(@as(usize, 1), simdutf.maximal_binary_length_from_base64(u8, "aA=="));
    try testing.expectEqual(@as(usize, 3), simdutf.maximal_binary_length_from_base64(u16, &.{ 'a', 'G', 'V', 's' }));
    try testing.expectEqual(@as(usize, 0), simdutf.maximal_binary_length_from_base64(u8, "a"));
    try testing.expectEqual(@as(usize, 0), simdutf.maximal_binary_length_from_base64(u8, ""));
    var out: [8]u8 = undefined;
    try testing.expectEqual(simdutf.Result{ .error_code = .success, .count = 2 }, simdutf.base64_to_binary(u8, "aGk=", &out, simdutf.base64_default, .loose));
    try testing.expectEqualSlices(u8, "hi", out[0..2]);
    try testing.expectEqual(simdutf.ErrorCode.invalid_base64_character, simdutf.base64_to_binary(u8, "a*k=", &out, simdutf.base64_default, .loose).error_code);
    try testing.expectEqual(simdutf.ErrorCode.base64_input_remainder, simdutf.base64_to_binary(u8, "aGkxa", &out, simdutf.base64_default, .loose).error_code);
    try testing.expectEqual(@as(usize, 2), simdutf.utf16_to_latin1_convert(&.{ 'a', 0xe9 }, &out));
    try testing.expectEqualSlices(u8, "a\xe9", out[0..2]);
    try testing.expectEqual(@as(usize, 0), simdutf.utf16_to_latin1_convert(&.{ 'a', 0x100 }, &out));
    try testing.expectEqual(@as(usize, 0), simdutf.utf16_to_latin1_convert(&.{}, &out));
}
