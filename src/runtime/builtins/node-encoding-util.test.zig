//
// Tests node-encoding-util.zig, node:internal/encoding/util: unfinishedBytesUtf8's count of
// the bytes at the end of a buffer that could still start a character, mergePrefixUtf8's
// joining of a streamed tail with the next chunk, and the byte readers jsn adds.
//

const std = @import("std");
const function = @import("../function.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Makes a Uint8Array holding `bytes`.
//
pub fn uint8_array_of(rt: *Runtime, bytes: []const u8) !Value {
    const state = try node_encoding_util.make_util_state(rt);
    const made = try node_encoding_util.new_uint8_array(rt, state, bytes.len);
    @memcpy(node_encoding_util.view_bytes(made), bytes);
    return made;
}

test "unfinishedBytesUtf8 counts a lead and the continuations that may still finish it" {
    try testing.expectEqual(@as(u64, 0), node_encoding_util.unfinished_bytes_utf8("abc", 3));
    try testing.expectEqual(@as(u64, 1), node_encoding_util.unfinished_bytes_utf8("a\xc3", 2));
    try testing.expectEqual(@as(u64, 1), node_encoding_util.unfinished_bytes_utf8("\xe2", 1));
    try testing.expectEqual(@as(u64, 2), node_encoding_util.unfinished_bytes_utf8("\xe2\x82", 2));
    try testing.expectEqual(@as(u64, 3), node_encoding_util.unfinished_bytes_utf8("\xf0\x9f\x98", 3));
    // A finished two-byte character and a lead that cannot start a sequence leave nothing.
    try testing.expectEqual(@as(u64, 0), node_encoding_util.unfinished_bytes_utf8("\xc3\xa9", 2));
    try testing.expectEqual(@as(u64, 0), node_encoding_util.unfinished_bytes_utf8("\xc0", 1));
    try testing.expectEqual(@as(u64, 0), node_encoding_util.unfinished_bytes_utf8("\xf5", 1));
    // A second byte outside the range its lead allows, and continuations with no lead.
    try testing.expectEqual(@as(u64, 0), node_encoding_util.unfinished_bytes_utf8("\xe0\x80", 2));
    try testing.expectEqual(@as(u64, 0), node_encoding_util.unfinished_bytes_utf8("\xed\xa0", 2));
    try testing.expectEqual(@as(u64, 0), node_encoding_util.unfinished_bytes_utf8("\xf4\x90", 2));
    try testing.expectEqual(@as(u64, 0), node_encoding_util.unfinished_bytes_utf8("\x80\x80", 2));
    try testing.expectEqual(@as(u64, 0), node_encoding_util.unfinished_bytes_utf8("\xe2\x82\xac", 3));
    // Only the bytes before `len` count.
    try testing.expectEqual(@as(u64, 1), node_encoding_util.unfinished_bytes_utf8("\xe2\x82\xac", 1));
}

test "the module exports unfinishedBytesUtf8 and mergePrefixUtf8, which joins a tail with the next bytes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const unfinished = modules.export_of("node:internal/encoding/util", "unfinishedBytesUtf8");
    const merge = modules.export_of("node:internal/encoding/util", "mergePrefixUtf8");
    const tail = try uint8_array_of(rt, "\xe2\x82");
    const count = try function.call(rt, unfinished, undefined_value, &.{ tail, value_module.from_number(2) });
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(count));
    // No new bytes give the tail back as it is.
    const none = try uint8_array_of(rt, "");
    try testing.expectEqual(tail, try function.call(rt, merge, undefined_value, &.{ none, tail }));
    // Fewer than three new bytes are all joined on.
    const short = try uint8_array_of(rt, "\xac");
    const joined = try function.call(rt, merge, undefined_value, &.{ short, tail });
    try testing.expectEqualSlices(u8, "\xe2\x82\xac", node_encoding_util.view_bytes(joined));
    // Of longer input, only the bytes that finish the character are taken.
    const long = try uint8_array_of(rt, "\xacabc");
    const finished = try function.call(rt, merge, undefined_value, &.{ long, tail });
    try testing.expectEqualSlices(u8, "\xe2\x82\xac", node_encoding_util.view_bytes(finished));
    // A byte that cannot finish it is still taken, as the first offset with nothing left
    // unfinished, so the tail decodes as U+FFFD before it.
    const lead = try uint8_array_of(rt, "\xe2");
    const plain = try uint8_array_of(rt, "abc");
    const cut = try function.call(rt, merge, undefined_value, &.{ plain, lead });
    try testing.expectEqualSlices(u8, "\xe2a", node_encoding_util.view_bytes(cut));
    // When the next byte starts a character of its own, no byte is taken and the tail
    // comes back as it is.
    const second = try uint8_array_of(rt, "\xe2bc");
    try testing.expectEqual(lead, try function.call(rt, merge, undefined_value, &.{ second, lead }));
}

test "buffer_bytes reads ArrayBuffers and views and refuses other values" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bytes = try uint8_array_of(rt, "abcd");
    try testing.expectEqualSlices(u8, "abcd", node_encoding_util.buffer_bytes(bytes).?);
    const buffer = try node_shared.property(rt, bytes, "buffer");
    try testing.expectEqualSlices(u8, "abcd", node_encoding_util.buffer_bytes(buffer).?);
    const part = try node_shared.call_method(rt, bytes, "subarray", &.{ value_module.from_number(1), value_module.from_number(3) });
    try testing.expectEqualSlices(u8, "bc", node_encoding_util.buffer_bytes(part).?);
    try testing.expect(node_encoding_util.is_typed_array(part));
    try testing.expect(node_encoding_util.buffer_bytes(test_runtime.text(rt, "abcd")) == null);
    try testing.expect(node_encoding_util.buffer_bytes(node_shared.make_array(rt)) == null);
    const empty = try uint8_array_of(rt, "");
    try testing.expectEqual(@as(usize, 0), node_encoding_util.view_bytes(empty).len);
}
