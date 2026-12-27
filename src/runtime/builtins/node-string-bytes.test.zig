//
// Tests node-string-bytes.zig.
//

const std = @import("std");
const node_string_bytes = @import("node-string-bytes.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Encoding = node_string_bytes.Encoding;

//
// The units of a Latin-1 string.
//
fn narrow(bytes: []const u8) string.Units {
    return .{ .latin1 = bytes, .utf16 = null };
}

//
// The units of a two-byte string.
//
fn wide(units: []const u16) string.Units {
    return .{ .latin1 = null, .utf16 = units };
}

test "parse_encoding_name reads node's names, exact spellings and any case, else the default" {
    const cases = [_]struct { name: []const u8, encoding: Encoding }{
        .{ .name = "utf8", .encoding = .utf8 },      .{ .name = "UTF-8", .encoding = .utf8 },
        .{ .name = "utf16le", .encoding = .ucs2 },   .{ .name = "UTF-16LE", .encoding = .ucs2 },
        .{ .name = "ucs2", .encoding = .ucs2 },      .{ .name = "Ucs-2", .encoding = .ucs2 },
        .{ .name = "latin1", .encoding = .latin1 },  .{ .name = "LATIN1", .encoding = .latin1 },
        .{ .name = "binary", .encoding = .latin1 },  .{ .name = "BINARY", .encoding = .latin1 },
        .{ .name = "buffer", .encoding = .buffer },  .{ .name = "Buffer", .encoding = .buffer },
        .{ .name = "base64", .encoding = .base64 },  .{ .name = "BASE64", .encoding = .base64 },
        .{ .name = "base64url", .encoding = .base64url }, .{ .name = "Base64Url", .encoding = .base64url },
        .{ .name = "ascii", .encoding = .ascii },    .{ .name = "ASCII", .encoding = .ascii },
        .{ .name = "hex", .encoding = .hex },        .{ .name = "HEX", .encoding = .hex },
        .{ .name = "utf8\x00junk", .encoding = .utf8 }, .{ .name = "nope", .encoding = .latin1 },
        .{ .name = "utf9", .encoding = .latin1 },    .{ .name = "", .encoding = .latin1 },
        .{ .name = "hexx", .encoding = .latin1 },    .{ .name = "bogus", .encoding = .latin1 },
        .{ .name = "ascii2", .encoding = .latin1 },  .{ .name = "latin2", .encoding = .latin1 },
        .{ .name = "ucs3", .encoding = .latin1 },
    };
    for (cases) |case| {
        try testing.expectEqual(case.encoding, node_string_bytes.parse_encoding_name(case.name, .latin1));
    }
    try testing.expect(node_string_bytes.string_equal_no_case("AbC", "abc"));
    try testing.expect(!node_string_bytes.string_equal_no_case("abcd", "abc"));
    try testing.expect(node_string_bytes.c_equal_at("xxtin1", 2, "tin1"));
    try testing.expect(!node_string_bytes.c_equal_at("xxtin12", 2, "tin1"));
    try testing.expectEqual(@as(u8, 0), node_string_bytes.char_at("a", 4));
}

test "write writes each encoding, stopping at what fits" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var buf: [128]u8 = undefined;
    try testing.expectEqual(@as(usize, 3), node_string_bytes.write(rt, buf[0..3], narrow("hello"), .latin1));
    try testing.expectEqualSlices(u8, "hel", buf[0..3]);
    try testing.expectEqual(@as(usize, 2), node_string_bytes.write(rt, &buf, wide(&.{ 0x141, 'b' }), .ascii));
    try testing.expectEqualSlices(u8, "\x41b", buf[0..2]);
    try testing.expectEqual(@as(usize, 3), node_string_bytes.write(rt, buf[0..4], narrow("a\xe9\xe9"), .utf8));
    try testing.expectEqualSlices(u8, "a\xc3\xa9", buf[0..3]);
    try testing.expectEqual(@as(usize, 8), node_string_bytes.write(rt, &buf, wide(&.{ 'a', 0xd83d, 0xde00, 0xd800 }), .utf8));
    try testing.expectEqualSlices(u8, "a\xf0\x9f\x98\x80", buf[0..5]);
    try testing.expectEqual(@as(usize, 1), node_string_bytes.write(rt, buf[0..4], wide(&.{ 'a', 0xd83d, 0xde00 }), .utf8));
    var long: [40]u16 = undefined;
    for (&long, 0..) |*unit, index| unit.* = if (index == 20) 0xdc00 else 0x20ac;
    try testing.expectEqual(@as(usize, 120), node_string_bytes.write(rt, &buf, wide(&long), .utf8));
    try testing.expectEqualSlices(u8, "\xef\xbf\xbd", buf[60..63]);
    try testing.expectEqual(@as(usize, 9), node_string_bytes.write(rt, buf[0..10], wide(&long), .buffer));
    try testing.expectEqual(@as(usize, 4), node_string_bytes.write(rt, buf[0..5], narrow("abc"), .ucs2));
    try testing.expectEqualSlices(u8, "a\x00b\x00", buf[0..4]);
    try testing.expectEqual(@as(usize, 4), node_string_bytes.write(rt, buf[1..6], wide(&.{ 0x20ac, 'z' }), .ucs2));
    try testing.expectEqualSlices(u8, "\xac\x20z\x00", buf[1..5]);
    try testing.expectEqual(@as(usize, 0), node_string_bytes.write(rt, buf[0..1], narrow("abc"), .ucs2));
    try testing.expectEqual(@as(usize, 5), node_string_bytes.write(rt, &buf, narrow("aGVsbG8="), .base64));
    try testing.expectEqualSlices(u8, "hello", buf[0..5]);
    try testing.expectEqual(@as(usize, 5), node_string_bytes.write(rt, &buf, narrow("aGVs bG8*"), .base64));
    try testing.expectEqual(@as(usize, 2), node_string_bytes.write(rt, &buf, wide(&.{ '-', '_', '8' }), .base64url));
    try testing.expectEqualSlices(u8, "\xfb\xff", buf[0..2]);
    try testing.expectEqual(@as(usize, 2), node_string_bytes.write(rt, &buf, wide(&.{ 'a', 'G', 0x161, 'k' }), .base64));
    try testing.expectEqual(@as(usize, 5), node_string_bytes.write(rt, &buf, wide(&.{ 'a', 'G', 'V', 's', 'b', 'G', '8' }), .base64url));
    try testing.expectEqual(@as(usize, 2), node_string_bytes.write(rt, &buf, narrow("abcdz"), .hex));
    try testing.expectEqualSlices(u8, "\xab\xcd", buf[0..2]);
    try testing.expectEqual(@as(usize, 1), node_string_bytes.write(rt, &buf, wide(&.{ 'f', 'f', 0x161 }), .hex));
}

test "storage_size and size give node's counts for each encoding" {
    try testing.expectEqual(@as(usize, 9), node_string_bytes.storage_size(narrow("abc"), .utf8));
    try testing.expectEqual(@as(usize, 6), node_string_bytes.storage_size(narrow("abc"), .ucs2));
    try testing.expectEqual(@as(usize, 3), node_string_bytes.storage_size(narrow("abc"), .latin1));
    try testing.expectEqual(@as(usize, 1), node_string_bytes.storage_size(narrow("abc"), .hex));
    try testing.expectEqual(@as(usize, 4), node_string_bytes.storage_size(narrow("abc"), .base64));
    try testing.expectEqual(@as(usize, 4), node_string_bytes.storage_size(narrow("abc"), .base64url));
    try testing.expectEqual(@as(usize, 4), node_string_bytes.size(narrow("a\xe9b"), .utf8));
    try testing.expectEqual(@as(usize, 1 + 3 + 3), node_string_bytes.size(wide(&.{ 'a', 0xd800, 0x20ac }), .buffer));
    try testing.expectEqual(@as(usize, 3), node_string_bytes.size(narrow("abc"), .ascii));
    try testing.expectEqual(@as(usize, 6), node_string_bytes.size(narrow("abc"), .ucs2));
    try testing.expectEqual(@as(usize, 1), node_string_bytes.size(narrow("abc"), .hex));
    try testing.expectEqual(@as(usize, 4), node_string_bytes.size(narrow("abc"), .base64));
    try testing.expectEqual(@as(usize, 4), node_string_bytes.size(narrow("abc"), .base64url));
    try testing.expectEqual(@as(usize, std.math.maxInt(i32)), node_string_bytes.keep_buflen_in_range(1 << 40));
}

//
// Encodes `bytes` and checks the result is the UTF-8 text `expected`.
//
fn expect_encoded(rt: *runtime_state.Runtime, bytes: []const u8, encoding: Encoding, expected: []const u8) !void {
    try test_runtime.expect_unicode_text(rt, test_runtime.outcome_of(rt, node_string_bytes.encode(rt, bytes, encoding)), expected);
}

test "encode makes the string of the bytes in each encoding" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_encoded(rt, "", .utf8, "");
    try expect_encoded(rt, "plain", .ascii, "plain");
    try expect_encoded(rt, "\xe1\xe2", .ascii, "ab");
    try expect_encoded(rt, "\xe9", .latin1, "\xc3\xa9");
    try expect_encoded(rt, "hello", .base64, "aGVsbG8=");
    try expect_encoded(rt, "\xfb\xff", .base64url, "-_8");
    try expect_encoded(rt, "\x00\xff\x7a", .hex, "00ff7a");
    try expect_encoded(rt, "a\x00\xac\x20z", .ucs2, "a\xe2\x82\xac");
    try expect_encoded(rt, "a\xc3", .utf8, "a\xef\xbf\xbd");
    try expect_encoded(rt, "\xe2\x82\xac in a line that is longer than thirty-two bytes", .utf8, "\xe2\x82\xac in a line that is longer than thirty-two bytes");
    try expect_encoded(rt, "\xe2\x82 cut short in a line that is longer than thirty-two bytes", .utf8, "\xef\xbf\xbd cut short in a line that is longer than thirty-two bytes");
    var latin: [300]u8 = undefined;
    for (&latin, 0..) |*byte, index| byte.* = if (index % 2 == 0) 0xc3 else 0xa9;
    var expected: [300]u8 = undefined;
    @memcpy(&expected, &latin);
    try expect_encoded(rt, &latin, .utf8, &expected);
    latin[299] = 0x80;
    latin[298] = 'a';
    const outcome = test_runtime.outcome_of(rt, node_string_bytes.encode(rt, &latin, .utf8));
    try testing.expectEqual(@as(usize, 151), string.length_of(outcome.value));
    try test_runtime.expect_unicode_text(rt, test_runtime.outcome_of(rt, node_string_bytes.encode_valid_utf8(rt, "caf\xc3\xa9")), "caf\xc3\xa9");
    try test_runtime.expect_unicode_text(rt, test_runtime.outcome_of(rt, node_string_bytes.encode_valid_utf8(rt, "plain")), "plain");
    try test_runtime.expect_unicode_text(rt, test_runtime.outcome_of(rt, node_string_bytes.encode_valid_utf8(rt, "\xe2\x82\xac in a line that is longer than thirty-two bytes")), "\xe2\x82\xac in a line that is longer than thirty-two bytes");
    try test_runtime.expect_unicode_text(rt, test_runtime.outcome_of(rt, node_string_bytes.encode_valid_utf8(rt, "")), "");
    try test_runtime.expect_unicode_text(rt, test_runtime.outcome_of(rt, node_string_bytes.encode_units(rt, &.{ 'h', 0x20ac })), "h\xe2\x82\xac");
    try test_runtime.expect_unicode_text(rt, test_runtime.outcome_of(rt, node_string_bytes.encode_units(rt, &.{})), "");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, node_string_bytes.throw_string_too_long(rt)), "Error");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, node_string_bytes.throw_buffer_too_large(rt)), "Error");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, node_string_bytes.throw_allocation_failed(rt)), "RangeError");
}

test "parse_encoding, utf8_value and two_byte_value read a string's units" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(Encoding.hex, node_string_bytes.parse_encoding(rt, test_runtime.text(rt, "Hex"), .utf8));
    try testing.expectEqual(Encoding.utf8, node_string_bytes.parse_encoding(rt, value_module.from_number(3), .utf8));
    const bytes = try node_string_bytes.utf8_value(testing.allocator, wide(&.{ 'a', 0xd800, 0x20ac }));
    defer testing.allocator.free(bytes);
    try testing.expectEqualSlices(u8, "a\xef\xbf\xbd\xe2\x82\xac", bytes);
    const latin = try node_string_bytes.utf8_value(testing.allocator, narrow("\xe9"));
    defer testing.allocator.free(latin);
    try testing.expectEqualSlices(u8, "\xc3\xa9", latin);
    const units = try node_string_bytes.two_byte_value(testing.allocator, narrow("ab"));
    defer testing.allocator.free(units);
    try testing.expectEqualSlices(u16, &.{ 'a', 'b' }, units);
}
