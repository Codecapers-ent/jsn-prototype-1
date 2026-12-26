//
// Tests node-encoding-binding.zig: encodeInto with node's findBestFit, which stops where
// node stops, encodeUtf8String on its short and long paths, decodeUTF8, and the simdutf
// and V8 helpers they use.
//

const std = @import("std");
const binding = @import("node-encoding-binding.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_encoding_util_test = @import("node-encoding-util.test.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Makes Uint8Arrays for encode_utf8_string in the tests.
//
const Maker = struct {
    state: Value,

    //
    // Makes the array.
    //
    pub fn make(self: Maker, rt: *Runtime, length: usize) runtime_state.Thrown!Value {
        return node_encoding_util.new_uint8_array(rt, self.state, length);
    }
};

//
// Returns a string of `count` copies of the unit `unit` after one 'a'.
//
fn repeated(rt: *Runtime, unit: u16, count: usize) Value {
    var units: [80]u16 = undefined;
    units[0] = 'a';
    for (1..count + 1) |at| {
        units[at] = unit;
    }
    return string.string_from_utf16(rt, units[0 .. count + 1]);
}

test "encodeInto stops where node's findBestFit stops, counting 0x400 to 0x7ff as three bytes near the end" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // 'a' and 40 copies of U+0410, measured against node v26.
    const cases = [_][3]usize{ .{ 5, 2, 3 }, .{ 9, 4, 7 }, .{ 41, 20, 39 }, .{ 67, 33, 65 }, .{ 79, 39, 77 }, .{ 81, 41, 81 } };
    const source = repeated(rt, 0x410, 40);
    for (cases) |case| {
        const zeros = [_]u8{0} ** 81;
        const dest = try node_encoding_util_test.uint8_array_of(rt, zeros[0..case[0]]);
        const result = try binding.encode_into(rt, source, dest);
        try testing.expectEqual(case[1], result.read);
        try testing.expectEqual(case[2], result.written);
    }
    // A string of at most 32 units goes through V8's writer, which fills the buffer.
    const short = repeated(rt, 0x410, 10);
    const dest = try node_encoding_util_test.uint8_array_of(rt, &([_]u8{0} ** 5));
    const result = try binding.encode_into(rt, short, dest);
    try testing.expectEqual(@as(usize, 3), result.read);
    try testing.expectEqual(@as(usize, 5), result.written);
}

test "encodeInto keeps pairs whole and writes a lone surrogate as U+FFFD" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var units: [40]u16 = undefined;
    for (&units, 0..) |*unit, at| {
        unit.* = if (at % 2 == 0) 0xd83d else 0xde00;
    }
    units[39] = 0xd800;
    const source = string.string_from_utf16(rt, &units);
    const dest = try node_encoding_util_test.uint8_array_of(rt, &([_]u8{0} ** 10));
    const result = try binding.encode_into(rt, source, dest);
    try testing.expectEqual(@as(usize, 4), result.read);
    try testing.expectEqual(@as(usize, 8), result.written);
    // node stops before a Latin-1 byte from 0x80 on that would fill the last two bytes,
    // where `char` is signed, as on the machines the tests run on.
    const latin = try binding.encode_into(rt, test_runtime.text(rt, "a" ** 30 ++ "\xe9" ** 10), try node_encoding_util_test.uint8_array_of(rt, &([_]u8{0} ** 32)));
    const signed = binding.char_is_signed(rt);
    try testing.expectEqual(@as(usize, if (signed) 30 else 31), latin.read);
    try testing.expectEqual(@as(usize, if (signed) 30 else 32), latin.written);
}

test "encodeUtf8String writes the same bytes on its short and long paths" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const maker: Maker = .{ .state = try node_encoding_util.make_util_state(rt) };
    const short = try binding.encode_utf8_string(rt, string.string_from_utf16(rt, &.{ 'h', 0xd800 }), maker);
    try testing.expectEqualSlices(u8, "h\xef\xbf\xbd", node_encoding_util.view_bytes(short));
    const ascii = try binding.encode_utf8_string(rt, test_runtime.text(rt, "a" ** 40), maker);
    try testing.expectEqual(@as(usize, 40), node_encoding_util.view_bytes(ascii).len);
    const latin = try binding.encode_utf8_string(rt, test_runtime.text(rt, "\xe9" ** 40), maker);
    try testing.expectEqual(@as(usize, 80), node_encoding_util.view_bytes(latin).len);
    const lone = try binding.encode_utf8_string(rt, repeated(rt, 0xdc00, 40), maker);
    try testing.expectEqual(@as(usize, 121), node_encoding_util.view_bytes(lone).len);
    const wide = try binding.encode_utf8_string(rt, repeated(rt, 0x410, 40), maker);
    try testing.expectEqual(@as(usize, 81), node_encoding_util.view_bytes(wide).len);
}

test "decodeUTF8 drops a BOM unless told not to, checks fatal input and refuses other values" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const marked = try node_encoding_util_test.uint8_array_of(rt, "\xef\xbb\xbfA");
    try testing.expect(string.equals_latin1(rt, try binding.decode_utf8(rt, marked, false, false), "A"));
    try testing.expectEqual(@as(u32, 2), string.length_of(try binding.decode_utf8(rt, marked, true, false)));
    const bad = try node_encoding_util_test.uint8_array_of(rt, "A\xff");
    try testing.expectEqual(@as(u16, 0xfffd), string.unit_at(string.units_of(rt, try binding.decode_utf8(rt, bad, false, false)), 1));
    const fatal = test_runtime.outcome_of(rt, binding.decode_utf8(rt, bad, false, true));
    try testing.expect(fatal == .thrown);
    const ascii = try node_encoding_util_test.uint8_array_of(rt, "hi");
    try testing.expect(string.equals_latin1(rt, try binding.decode_utf8(rt, ascii, false, true), "hi"));
    const wrong = test_runtime.outcome_of(rt, binding.decode_utf8(rt, test_runtime.text(rt, "x"), false, false));
    try testing.expect(wrong == .thrown);
    const message = try node_shared.property(rt, wrong.thrown, "message");
    try testing.expect(string.equals_latin1(rt, message, "The \"list\" argument must be an instance of SharedArrayBuffer, ArrayBuffer or ArrayBufferView."));
}

test "the simdutf and V8 helpers count and convert as those libraries do" {
    try testing.expectEqual(@as(usize, 1), binding.simple_utf_encoding_length(0x7f));
    try testing.expectEqual(@as(usize, 2), binding.simple_utf_encoding_length(0x3ff));
    try testing.expectEqual(@as(usize, 3), binding.simple_utf_encoding_length(0x400));
    try testing.expectEqual(@as(usize, 6), binding.utf8_length_from_latin1("ab\xe9\xff"));
    try testing.expectEqual(@as(usize, 10), binding.utf8_length_from_utf16(&.{ 'a', 0x410, 0x800, 0xd83d, 0xde00 }));
    try testing.expect(binding.is_surrogate_pair(0xd800, 0xdc00));
    try testing.expect(!binding.is_surrogate_pair(0xdc00, 0xd800));
    try testing.expect(binding.is_well_formed_utf16(&.{ 0xd83d, 0xde00 }));
    try testing.expect(!binding.is_well_formed_utf16(&.{0xdc00}));
    var fixed: [3]u16 = undefined;
    binding.to_well_formed_utf16(&.{ 0xd800, 'a', 0xdc00 }, &fixed);
    try testing.expectEqualSlices(u16, &.{ 0xfffd, 'a', 0xfffd }, &fixed);
    try testing.expectEqual(@as(usize, 2), binding.ascii_prefix("ab\xe9"));
    var out: [8]u8 = undefined;
    try testing.expectEqual(@as(usize, 3), binding.convert_latin1_to_utf8("a\xe9", &out));
    try testing.expectEqual(@as(usize, 4), binding.convert_utf16_to_utf8(&.{ 0xd83d, 0xde00 }, &out));
    try testing.expectEqual(@as(usize, 4), binding.utf8_length(0x10000));
    try testing.expectEqual(@as(usize, 3), binding.float_to_size(3.9));
    try testing.expectEqual(@as(usize, 7), binding.find_best_fit(u8, "abcdefg", 100, true));
    // Near the end, a Latin-1 byte from 0x80 on counts three bytes where `char` is signed
    // and two where it is not.
    try testing.expectEqual(@as(usize, 0), binding.find_best_fit(u8, "\xe9\xe9", 2, true));
    try testing.expectEqual(@as(usize, 1), binding.find_best_fit(u8, "\xe9\xe9", 2, false));
    try testing.expectEqual(@as(u16, 0xffe9), binding.unit_of_char(u8, 0xe9, true));
    try testing.expectEqual(@as(u16, 0xe9), binding.unit_of_char(u8, 0xe9, false));
}
