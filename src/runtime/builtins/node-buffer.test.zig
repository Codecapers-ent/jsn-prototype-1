//
// Tests node-buffer.zig: the codecs, searches and checks the native buffer modules call
// directly, as native functions on the shared test runtime.
//

const std = @import("std");
const define = @import("define.zig");
const data_view = @import("data-view.zig");
const node_buffer = @import("node-buffer.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const typed_array_object = @import("../typed-array-object.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;

//
// Makes an ArrayBuffer holding `bytes`.
//
fn make_buffer(rt: *Runtime, bytes: []const u8) !Value {
    const prototype = runtime_state.intrinsic(rt, .object_prototype);
    const buffer = try buffer_module.create_buffer(rt, prototype, bytes.len, bytes.len, 0);
    @memcpy(buffer_module.bytes_of(buffer_module.buffer_of(buffer)), bytes);
    return buffer;
}

//
// Makes a Uint8Array over a new buffer holding `bytes`.
//
fn make_bytes(rt: *Runtime, bytes: []const u8) !Value {
    const prototype = runtime_state.intrinsic(rt, .object_prototype);
    const buffer = try make_buffer(rt, bytes);
    return typed_array_object.create_typed_array(rt, prototype, .uint8, buffer, 0, bytes.len, false);
}

//
// Returns the bytes a Uint8Array made by make_bytes holds.
//
fn bytes_in(value: Value) []u8 {
    const typed_array = typed_array_object.typed_array_of(value);
    return buffer_module.bytes_of(typed_array_object.viewed_buffer(typed_array));
}

//
// Calls a native with arguments.
//
fn call_native(rt: *Runtime, native: anytype, arguments: []const Value) test_runtime.Outcome {
    const native_call: NativeCall = .{ .callee = undefined_value, .this = undefined_value, .arguments = arguments, .new_target = undefined_value };
    return test_runtime.outcome_of(rt, native(rt, &native_call));
}

//
// Checks a slice of `bytes` in an encoding gives `expected`, as UTF-8 text.
//
fn expect_slice(rt: *Runtime, bytes: []const u8, encoding: node_buffer.Encoding, expected: []const u8) !void {
    const view = try make_bytes(rt, bytes);
    const outcome = call_native(rt, node_buffer.buffer_slice, &.{ view, number(@floatFromInt(@intFromEnum(encoding))), number(0), number(@floatFromInt(bytes.len)) });
    try test_runtime.expect_unicode_text(rt, outcome, expected);
}

//
// Checks writing `text` in an encoding into `room` bytes writes `expected`.
//
fn expect_write(rt: *Runtime, text: Value, encoding: node_buffer.Encoding, room: usize, expected: []const u8) !void {
    var zeros: [64]u8 = @splat(0);
    const view = try make_bytes(rt, zeros[0..room]);
    const outcome = call_native(rt, node_buffer.buffer_write, &.{ view, text, number(@floatFromInt(@intFromEnum(encoding))), number(0), number(@floatFromInt(room)) });
    try test_runtime.expect_number(outcome, @floatFromInt(expected.len));
    try testing.expectEqualSlices(u8, expected, bytes_in(view)[0..expected.len]);
}

test "bytes_argument reads typed arrays, DataViews and ArrayBuffers and rejects anything else" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const prototype = runtime_state.intrinsic(rt, .object_prototype);
    const buffer = try make_buffer(rt, "abcdef");
    try testing.expectEqualStrings("abcdef", try node_buffer.bytes_argument(rt, buffer));
    const view = data_view.create_data_view(rt, prototype, buffer, 1, 3, false);
    try testing.expectEqualStrings("bcd", try node_buffer.bytes_argument(rt, view));
    const array = typed_array_object.create_typed_array(rt, prototype, .uint16, buffer, 2, 2, false);
    try testing.expectEqualStrings("cdef", try node_buffer.bytes_argument(rt, array));
    const tracking = data_view.create_data_view(rt, prototype, buffer, 4, 0, true);
    try testing.expectEqualStrings("ef", try node_buffer.bytes_argument(rt, tracking));
    buffer_module.detach(buffer_module.buffer_of(buffer));
    try testing.expectEqual(@as(usize, 0), (try node_buffer.bytes_argument(rt, array)).len);
    try testing.expectEqual(@as(usize, 0), (try node_buffer.bytes_argument(rt, view)).len);
    try testing.expectError(error.Thrown, node_buffer.bytes_argument(rt, number(1)));
    rt.pending_exception = undefined_value;
    try testing.expectError(error.Thrown, node_buffer.bytes_argument(rt, object.create_object(rt, prototype)));
    rt.pending_exception = undefined_value;
}

test "index_argument and encoding_argument clamp what they read" {
    try testing.expectEqual(@as(usize, 0), node_buffer.index_argument(undefined_value, 10));
    try testing.expectEqual(@as(usize, 0), node_buffer.index_argument(number(std.math.nan(f64)), 10));
    try testing.expectEqual(@as(usize, 0), node_buffer.index_argument(number(-3), 10));
    try testing.expectEqual(@as(usize, 4), node_buffer.index_argument(number(4.7), 10));
    try testing.expectEqual(@as(usize, 10), node_buffer.index_argument(number(11), 10));
    try testing.expectEqual(@as(usize, 10), node_buffer.index_argument(number(std.math.inf(f64)), 10));
    try testing.expectEqual(node_buffer.Encoding.utf8, node_buffer.encoding_argument(undefined_value));
    try testing.expectEqual(node_buffer.Encoding.hex, node_buffer.encoding_argument(number(6)));
    try testing.expectEqual(node_buffer.Encoding.hex, node_buffer.encoding_argument(number(99)));
    try testing.expectEqual(node_buffer.Encoding.base64, node_buffer.encoding_argument(number(4)));
}

test "bufferSlice decodes each encoding" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_slice(rt, "h\xc3\xa9llo \xf0\x9f\x98\x80", .utf8, "héllo 😀");
    try expect_slice(rt, "\xed\xa0\x80x\xc3", .utf8, "\u{FFFD}\u{FFFD}\u{FFFD}x\u{FFFD}");
    try expect_slice(rt, "plain", .utf8, "plain");
    try expect_slice(rt, "a\x00\xe9\x00=\x26\x00", .ucs2, "aé☽");
    try expect_slice(rt, "\xe9\xff", .latin1, "éÿ");
    try expect_slice(rt, "\xe9a", .ascii, "ia");
    try expect_slice(rt, "\x00\xab\xff", .hex, "00abff");
    try expect_slice(rt, "\xfa\xfb\xfc\xfd", .base64, "+vv8/Q==");
    try expect_slice(rt, "\xfa\xfb\xfc\xfd", .base64url, "-vv8_Q");

    // A start past the end gives the empty string, and the range is clamped to the bytes.
    const view = try make_bytes(rt, "abcdef");
    try test_runtime.expect_text(rt, call_native(rt, node_buffer.buffer_slice, &.{ view, number(2), number(4), number(2) }), "");
    try test_runtime.expect_text(rt, call_native(rt, node_buffer.buffer_slice, &.{ view, number(2), number(-1), number(100) }), "abcdef");
    try test_runtime.expect_text(rt, call_native(rt, node_buffer.buffer_slice, &.{ view, number(2), number(1), number(3) }), "bc");
    // An end that is undefined reads to the end of the buffer, and a start that is
    // undefined from its start.
    try test_runtime.expect_text(rt, call_native(rt, node_buffer.buffer_slice, &.{ view, number(2), number(1), value_module.undefined_value }), "bcdef");
    try test_runtime.expect_text(rt, call_native(rt, node_buffer.buffer_slice, &.{ view, number(2) }), "abcdef");
    try test_runtime.expect_thrown(rt, call_native(rt, node_buffer.buffer_slice, &.{ number(1), number(0), number(0), number(0) }), "TypeError");
}

test "decode_utf8 replaces what is not UTF-8 as the WHATWG decoder does" {
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(testing.allocator);
    try node_buffer.decode_utf8(testing.allocator, &units, "\xe0\x80\xf4\x90\x80\x80\xf0\x90\x80\x80\xc0\xff");
    try testing.expectEqualSlices(u16, &.{ 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xD800, 0xDC00, 0xFFFD, 0xFFFD }, units.items);
    units.clearRetainingCapacity();
    try node_buffer.decode_utf8(testing.allocator, &units, "\xe2\x82");
    try testing.expectEqualSlices(u16, &.{0xFFFD}, units.items);
}

test "bufferWrite encodes each encoding and writes only whole characters" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const wide = string.string_from_utf16(rt, &.{ 'a', 0xE9, 0xD83D, 0xDE00, 0xD800, 0x161 });
    try expect_write(rt, wide, .utf8, 32, "a\xc3\xa9\xf0\x9f\x98\x80\xef\xbf\xbd\xc5\xa1");
    try expect_write(rt, wide, .utf8, 5, "a\xc3\xa9");
    try expect_write(rt, wide, .ucs2, 5, "a\x00\xe9\x00");
    try expect_write(rt, wide, .latin1, 32, "a\xe9\x3d\x00\x00\x61");
    try expect_write(rt, wide, .ascii, 2, "a\xe9");
    try expect_write(rt, test_runtime.text(rt, "abZZ12"), .hex, 32, "\xab");
    try expect_write(rt, test_runtime.text(rt, "0aFf1"), .hex, 32, "\x0a\xff");
    try expect_write(rt, test_runtime.text(rt, "YW Jj\nZA==x"), .base64, 32, "abcd");
    try expect_write(rt, test_runtime.text(rt, "_-8"), .base64url, 32, "\xff\xef");
    try expect_write(rt, test_runtime.text(rt, "YW=Jj"), .base64, 32, "a");
    try expect_write(rt, test_runtime.text(rt, "Y"), .base64, 32, "");
    try expect_write(rt, test_runtime.text(rt, "YWJjZA"), .base64, 2, "ab");

    // The offset and length keep the write inside the bytes.
    const view = try make_bytes(rt, "......");
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_write, &.{ view, test_runtime.text(rt, "xyz"), number(0), number(4) }), 2);
    try testing.expectEqualStrings("....xy", bytes_in(view));
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_write, &.{ view, test_runtime.text(rt, "xyz"), number(0), number(0), number(1) }), 1);
    try testing.expectEqualStrings("x...xy", bytes_in(view));
    try test_runtime.expect_thrown(rt, call_native(rt, node_buffer.buffer_write, &.{ view, number(1), number(0) }), "TypeError");
}

test "byteLengthUtf8, stringLengthUtf8 and utf8_byte_length count as node does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const wide = string.string_from_utf16(rt, &.{ 'a', 0xE9, 0xD83D, 0xDE00, 0xDC00, 0x800 });
    try test_runtime.expect_number(call_native(rt, node_buffer.byte_length_utf8, &.{wide}), 1 + 2 + 4 + 3 + 3);
    try test_runtime.expect_number(call_native(rt, node_buffer.byte_length_utf8, &.{test_runtime.text(rt, "\xff")}), 2);
    try test_runtime.expect_thrown(rt, call_native(rt, node_buffer.byte_length_utf8, &.{number(1)}), "TypeError");
    const view = try make_bytes(rt, "h\xc3\xa9\xf0\x9f\x98\x80\xff");
    try test_runtime.expect_number(call_native(rt, node_buffer.string_length_utf8, &.{view}), 5);
}

test "bufferCompare orders byte ranges" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const first = try make_bytes(rt, "abcd");
    const second = try make_bytes(rt, "abce");
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_compare, &.{ first, second }), -1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_compare, &.{ second, first }), 1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_compare, &.{ first, second, number(0), number(3), number(0), number(3) }), 0);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_compare, &.{ first, second, number(1), number(2), number(0), number(1) }), 1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_compare, &.{ first, first, number(3), number(1), number(9), number(9) }), 0);
}

test "search_start and find follow node's offsets" {
    try testing.expectEqual(@as(i64, 7), node_buffer.search_start(10, -3, 1, true));
    try testing.expectEqual(@as(i64, 0), node_buffer.search_start(10, -30, 1, true));
    try testing.expectEqual(@as(i64, 0), node_buffer.search_start(10, -30, 0, false));
    try testing.expectEqual(@as(i64, -1), node_buffer.search_start(10, -30, 1, false));
    try testing.expectEqual(@as(i64, 4), node_buffer.search_start(10, 4, 2, true));
    try testing.expectEqual(@as(i64, 10), node_buffer.search_start(10, 40, 0, true));
    try testing.expectEqual(@as(i64, -1), node_buffer.search_start(10, 40, 1, true));
    try testing.expectEqual(@as(i64, 9), node_buffer.search_start(10, 40, 1, false));
    try testing.expectEqual(@as(?usize, 3), node_buffer.find("abcabc", "ab", 1, true, 1));
    try testing.expectEqual(@as(?usize, 0), node_buffer.find("abcabc", "ab", 2, false, 1));
    try testing.expectEqual(@as(?usize, null), node_buffer.find("abcabc", "ab", 4, true, 1));
    try testing.expectEqual(@as(?usize, null), node_buffer.find("ab", "abc", 0, true, 1));
    try testing.expectEqual(@as(?usize, 2), node_buffer.find("xaax", "ax", 0, true, 2));
    try testing.expectEqual(@as(?usize, null), node_buffer.find("xaxa", "ax", 3, false, 2));
}

test "bufferIndexOf and bufferIndexOfByte search forwards and backwards" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const haystack = try make_bytes(rt, "abcabc");
    const needle = try make_bytes(rt, "bc");
    const empty = try make_bytes(rt, "");
    const yes = value_module.true_value;
    const no = value_module.false_value;
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ haystack, needle, number(0), no, yes }), 1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ haystack, needle, number(2), no, yes }), 4);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ haystack, needle, number(6), no, no }), 4);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ haystack, needle, number(3), no, no }), 1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ haystack, needle, number(5), no, yes }), -1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ haystack, empty, number(3), no, yes }), 3);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ empty, needle, number(0), no, yes }), -1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ needle, haystack, number(0), no, no }), -1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ haystack, needle, number(-100), no, no }), -1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ haystack, needle, number(1e300), no, no }), 4);

    // By UTF-16 units, a match must start on an even byte.
    const units = try make_bytes(rt, "b\x00a\x00");
    const unit = try make_bytes(rt, "a\x00");
    const split = try make_bytes(rt, "\x00a");
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ units, unit, number(0), yes, yes }), 2);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ units, unit, number(3), yes, no }), 2);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ units, split, number(0), yes, yes }), -1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ units, split, number(0), no, yes }), 1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of, &.{ units, try make_bytes(rt, "a"), number(0), yes, yes }), -1);

    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of_byte, &.{ haystack, number(99), number(0), yes }), 2);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of_byte, &.{ haystack, number(99 + 256), number(-1), no }), 5);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of_byte, &.{ haystack, number(100), number(0), yes }), -1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of_byte, &.{ empty, number(97), number(0), yes }), -1);
    try test_runtime.expect_number(call_native(rt, node_buffer.buffer_index_of_byte, &.{ haystack, number(97), undefined_value, yes }), 0);
}

test "isUtf8, isAscii and isLatin1 check bytes and strings" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_value(call_native(rt, node_buffer.is_utf8, &.{try make_bytes(rt, "h\xc3\xa9")}), value_module.true_value);
    try test_runtime.expect_value(call_native(rt, node_buffer.is_utf8, &.{try make_bytes(rt, "\xed\xa0\x80")}), value_module.false_value);
    try test_runtime.expect_value(call_native(rt, node_buffer.is_ascii, &.{try make_bytes(rt, "plain")}), value_module.true_value);
    try test_runtime.expect_value(call_native(rt, node_buffer.is_ascii, &.{try make_buffer(rt, "\x80")}), value_module.false_value);
    try test_runtime.expect_value(call_native(rt, node_buffer.is_latin1, &.{test_runtime.text(rt, "\xe9")}), value_module.true_value);
    try test_runtime.expect_value(call_native(rt, node_buffer.is_latin1, &.{string.string_from_utf16(rt, &.{ 'a', 0x100 })}), value_module.false_value);
    try test_runtime.expect_value(call_native(rt, node_buffer.is_latin1, &.{string.string_from_utf16(rt, &.{ 'a', 0xFF })}), value_module.true_value);
    try test_runtime.expect_thrown(rt, call_native(rt, node_buffer.is_latin1, &.{number(1)}), "TypeError");
}

//
// Transcodes `source` and checks the bytes, or the ICU error code when `expected` is null.
//
fn expect_transcoded(
    source: []const u8,
    from: ?node_buffer.Encoding,
    to: ?node_buffer.Encoding,
    expected: ?[]const u8,
    status: ?i32,
) !void {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const failure = try node_buffer.transcode(gpa, source, from, to, &out);
    try testing.expectEqual(status, failure);
    if (expected) |bytes| {
        try testing.expectEqualSlices(u8, bytes, out.items);
    }
}

test "transcode gives what node's ICU binding gives for each pair of encodings" {
    // ASCII reads a high byte as U+FFFD except when widening to UTF-16, where it is kept.
    const ascii = [_]u8{ 0x41, 0x80, 0xff, 0x7f };
    try expect_transcoded(&ascii, .ascii, .ascii, "A??\x7f", null);
    try expect_transcoded(&ascii, .ascii, .utf8, "A\xef\xbf\xbd\xef\xbf\xbd\x7f", null);
    try expect_transcoded(&ascii, .ascii, .ucs2, "A\x00\x80\x00\xff\x00\x7f\x00", null);
    const latin1 = [_]u8{ 0x41, 0xe9, 0xff, 0x80 };
    try expect_transcoded(&latin1, .latin1, .ascii, "A???", null);
    try expect_transcoded(&latin1, .latin1, .utf8, "A\xc3\xa9\xc3\xbf\xc2\x80", null);
    // UTF-8 with an emoji: one "?" for the whole character in Latin-1.
    const text = "a\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80";
    try expect_transcoded(text, .utf8, .latin1, "a\xe9??", null);
    try expect_transcoded(text, .utf8, .ucs2, "a\x00\xe9\x00\xac\x20\x3d\xd8\x00\xde", null);
    // Invalid UTF-8 is replaced for ICU's routes and refused on the way to UTF-16.
    try expect_transcoded("\xed\xa0\x80", .utf8, .utf8, "\xef\xbf\xbd" ** 3, null);
    try expect_transcoded("A\xc3", .utf8, .ascii, "A?", null);
    try expect_transcoded("A\xc3", .utf8, .ucs2, null, 10);
    // A lone surrogate: "?" in ASCII, U+FFFD in UTF-16, refused for UTF-8.
    const lone = [_]u8{ 0x41, 0x00, 0x00, 0xd8, 0x42, 0x00 };
    try expect_transcoded(&lone, .ucs2, .latin1, "A?B", null);
    try expect_transcoded(&lone, .ucs2, .ucs2, "A\x00\xfd\xffB\x00", null);
    try expect_transcoded(&lone, .ucs2, .utf8, null, 10);
    // A trailing odd byte is dropped, except UTF-16 to UTF-16 makes it U+FFFD.
    try expect_transcoded("A\x00B", .ucs2, .ascii, "A", null);
    try expect_transcoded("A\x00B", .ucs2, .ucs2, "A\x00\xfd\xff", null);
    try expect_transcoded("A", .ucs2, .utf8, null, 10);
    try expect_transcoded("A", .ucs2, .latin1, "", null);
    try expect_transcoded("ab", .hex, .utf8, null, 1);
    try expect_transcoded("ab", .utf8, null, null, 1);
}
