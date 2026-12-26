//
// Tests node-i18n.zig: the UTF-16 converters ported from ICU, through ucnv_toUnicode as
// node calls it, flushed and streamed, with the substitute callback and the stop callback a
// fatal decoder sets, and the converter objects getConverter makes.
//

const std = @import("std");
const node_encoding_util_test = @import("node-encoding-util.test.zig");
const node_i18n = @import("node-i18n.zig");
const node_shared = @import("node-shared.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

//
// Converts `bytes` with `converter` as Decode does, into a target four units for each
// byte, and checks the units and the error code.
//
fn expect_convert(converter: *node_i18n.Converter, bytes: []const u8, flush: bool, expected: []const u16, code: node_i18n.ErrorCode) !void {
    var target: [64]u16 = undefined;
    var error_code: node_i18n.ErrorCode = .zero_error;
    const limit = 4 * @max(bytes.len, if (flush) node_i18n.count_pending(converter) else 0);
    const written = node_i18n.convert(converter, target[0..limit], bytes, flush, &error_code);
    try testing.expectEqual(code, error_code);
    try testing.expectEqualSlices(u16, expected, target[0..written]);
}

test "open gives the UTF-16 converters only, marked as Unicode and stopping when fatal" {
    const little = node_i18n.open("utf-16le", 0).?;
    try testing.expect(!little.big_endian);
    try testing.expect(!little.stop_on_error);
    try testing.expect(little.flags & node_i18n.flags_unicode != 0);
    const big = node_i18n.open("utf-16be", node_i18n.flags_fatal).?;
    try testing.expect(big.big_endian);
    try testing.expect(big.stop_on_error);
    try testing.expect(node_i18n.open("gb18030", 0) == null);
    try testing.expect(node_i18n.open("replacement", 0) == null);
}

test "the converters read units and pairs, and substitute U+FFFD for unmatched surrogates" {
    var little = node_i18n.open("utf-16le", 0).?;
    try expect_convert(&little, "A\x00=\xd8\x00\xde", true, &.{ 'A', 0xd83d, 0xde00 }, .zero_error);
    try expect_convert(&little, "\x00\xdcA\x00", true, &.{ 0xfffd, 'A' }, .zero_error);
    try expect_convert(&little, "\x00\xd8A\x00", true, &.{ 0xfffd, 'A' }, .zero_error);
    // A lead and one more byte cut off at the end make one U+FFFD.
    try expect_convert(&little, "\x00\xd8A", true, &.{0xfffd}, .zero_error);
    try expect_convert(&little, "A", true, &.{0xfffd}, .zero_error);
    var big = node_i18n.open("utf-16be", 0).?;
    try expect_convert(&big, "\x00A\xd8\x3d\xde\x00", true, &.{ 'A', 0xd83d, 0xde00 }, .zero_error);
}

test "a streamed converter keeps a split unit or pair for the next call" {
    var little = node_i18n.open("utf-16le", 0).?;
    try expect_convert(&little, "A", false, &.{}, .zero_error);
    try testing.expectEqual(@as(usize, 1), node_i18n.count_pending(&little));
    try expect_convert(&little, "\x00=\xd8", false, &.{'A'}, .zero_error);
    try expect_convert(&little, "\x00", false, &.{}, .zero_error);
    try expect_convert(&little, "\xde", true, &.{ 0xd83d, 0xde00 }, .zero_error);
    // An unmatched lead whose next unit started in the earlier buffer.
    try expect_convert(&little, "\x00\xd8B", false, &.{}, .zero_error);
    try expect_convert(&little, "\x00", true, &.{ 0xfffd, 'B' }, .zero_error);
}

test "a fatal converter stops at the first error" {
    var big = node_i18n.open("utf-16be", node_i18n.flags_fatal).?;
    try expect_convert(&big, "\x00A\xdc\x00", true, &.{'A'}, .illegal_char_found);
    node_i18n.reset(&big);
    try expect_convert(&big, "\x00A\xd8", true, &.{'A'}, .truncated_char_found);
    try testing.expect(node_i18n.failed(.illegal_char_found));
    try testing.expect(!node_i18n.failed(.zero_error));
}

test "write_uchars keeps what does not fit for the next call" {
    var little = node_i18n.open("utf-16le", 0).?;
    var target: [1]u16 = undefined;
    var args: node_i18n.ToUnicodeArgs = .{ .converter = &little, .flush = false, .bytes = "", .source = 0, .target = &target, .written = 0 };
    var error_code: node_i18n.ErrorCode = .zero_error;
    node_i18n.write_uchars(&args, &.{ 'a', 'b' }, &error_code);
    try testing.expectEqual(node_i18n.ErrorCode.buffer_overflow_error, error_code);
    try testing.expectEqual(@as(u32, 1), little.uchar_error_length);
    var next: [4]u16 = undefined;
    error_code = .zero_error;
    const written = node_i18n.convert(&little, &next, "", false, &error_code);
    try testing.expectEqualSlices(u16, &.{'b'}, next[0..written]);
}

test "decode drops a starting BOM once, resets on a flush and throws node's C++ errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const converters = try node_shared.make_weak_map(rt);
    const prototype = node_i18n.create_converter_prototype(rt);
    try testing.expectEqual(value_module.undefined_value, try node_i18n.get_converter(rt, converters, prototype, "big5", 0));
    const handle = try node_i18n.get_converter(rt, converters, prototype, "utf-16le", 0);
    const first = try node_encoding_util_test.uint8_array_of(rt, "\xff\xfeA\x00");
    const decoded = try node_i18n.decode(rt, converters, handle, first, 0, "utf-16le");
    try testing.expect(string.equals_latin1(rt, decoded, "A"));
    const again = try node_encoding_util_test.uint8_array_of(rt, "\xff\xfeB\x00");
    const kept = try node_i18n.decode(rt, converters, handle, again, node_i18n.flags_flush, "utf-16le");
    try testing.expectEqual(@as(u32, 2), string.length_of(kept));
    const after = try node_i18n.decode(rt, converters, handle, again, node_i18n.flags_flush, "utf-16le");
    try testing.expect(string.equals_latin1(rt, after, "B"));
    const wrong = test_runtime.outcome_of(rt, node_i18n.decode(rt, converters, handle, test_runtime.text(rt, "x"), 0, "utf-16le"));
    try testing.expect(wrong == .thrown);
    const code = try node_shared.property(rt, wrong.thrown, "code");
    try testing.expect(string.equals_latin1(rt, code, "ERR_INVALID_ARG_TYPE"));
    const fatal = try node_i18n.get_converter(rt, converters, prototype, "utf-16be", node_i18n.flags_fatal);
    const bad = try node_encoding_util_test.uint8_array_of(rt, "\xdc\x00");
    const thrown = test_runtime.outcome_of(rt, node_i18n.decode(rt, converters, fatal, bad, node_i18n.flags_flush, "utf-16be"));
    try testing.expect(thrown == .thrown);
    const message = try node_shared.property(rt, thrown.thrown, "message");
    try testing.expect(string.equals_latin1(rt, message, "The encoded data was not valid for encoding utf-16be"));
    try testing.expect(node_i18n.is_single('A'));
    try testing.expect(node_i18n.is_lead(0xd800));
    try testing.expect(node_i18n.is_trail(0xdc00));
}
