//
// Tests node-buffer.zig: bytes_argument, the legacy UTF-8 decoder transcode uses, and
// transcode.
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

test "decode_utf8 replaces what is not UTF-8 as the WHATWG decoder does" {
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(testing.allocator);
    try node_buffer.decode_utf8(testing.allocator, &units, "\xe0\x80\xf4\x90\x80\x80\xf0\x90\x80\x80\xc0\xff");
    try testing.expectEqualSlices(u16, &.{ 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xD800, 0xDC00, 0xFFFD, 0xFFFD }, units.items);
    units.clearRetainingCapacity();
    try node_buffer.decode_utf8(testing.allocator, &units, "\xe2\x82");
    try testing.expectEqualSlices(u16, &.{0xFFFD}, units.items);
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
