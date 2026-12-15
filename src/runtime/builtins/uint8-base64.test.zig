//
// Tests of uint8-base64.zig: the encoders and decoders directly, and the six methods through the
// shared test runtime.
//

const std = @import("std");
const base64 = @import("uint8-base64.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const call = test_runtime.call;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;

fn expect_decoded(input: []const u8, last_chunk: base64.LastChunk, max_length: usize, expected: []const u8, read: usize, failure: ?base64.DecodeError) !void {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(testing.allocator);
    const result = try base64.decode_base64(testing.allocator, &output, input, .base64, last_chunk, max_length);
    try testing.expectEqualSlices(u8, expected, output.items);
    try testing.expectEqual(read, result.read);
    try testing.expectEqual(failure, result.error_kind);
}

test "encode_base64 pads, omits padding and uses either alphabet" {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(testing.allocator);
    try base64.encode_base64(testing.allocator, &output, &.{ 0, 1, 2, 250, 251, 252, 253, 254, 255 }, .base64, false);
    try testing.expectEqualStrings("AAEC+vv8/f7/", output.items);
    output.clearRetainingCapacity();
    try base64.encode_base64(testing.allocator, &output, &.{ 250, 251, 252, 253, 254, 255 }, .base64url, false);
    try testing.expectEqualStrings("-vv8_f7_", output.items);
    output.clearRetainingCapacity();
    try base64.encode_base64(testing.allocator, &output, "A", .base64, false);
    try testing.expectEqualStrings("QQ==", output.items);
    output.clearRetainingCapacity();
    try base64.encode_base64(testing.allocator, &output, "AB", .base64, true);
    try testing.expectEqualStrings("QUI", output.items);
    output.clearRetainingCapacity();
    try base64.encode_hex(testing.allocator, &output, &.{ 0, 171, 255 });
    try testing.expectEqualStrings("00abff", output.items);
}

test "decode_base64 follows the spec's FromBase64 for each lastChunkHandling" {
    const max = std.math.maxInt(usize);
    try expect_decoded("QUJD", .loose, max, "ABC", 4, null);
    try expect_decoded("Q Q = =", .loose, max, "A", 7, null);
    try expect_decoded("QR", .loose, max, "A", 2, null);
    try expect_decoded("QR==", .strict, max, "", 0, .nonzero_bits);
    try expect_decoded("QUJ", .strict, max, "", 0, .single_character);
    try expect_decoded("Q", .loose, max, "", 0, .single_character);
    try expect_decoded("QQ=", .loose, max, "", 0, .bad_character);
    try expect_decoded("QQ=", .strict, max, "", 0, .single_character);
    try expect_decoded("QQ=", .stop_before_partial, max, "", 0, null);
    try expect_decoded("QUJDRA", .stop_before_partial, max, "ABC", 4, null);
    try expect_decoded("QQ===", .loose, max, "", 0, .bad_character);
    try expect_decoded("=", .loose, max, "", 0, .bad_character);
    try expect_decoded("QUJD!A==", .loose, max, "ABC", 4, .bad_character);
    try expect_decoded("QUJDREVG", .loose, 4, "ABC", 4, null);
    try expect_decoded("QUJDREVG", .loose, 2, "", 0, null);
    try expect_decoded("QQ==", .loose, 1, "A", 4, null);
    try expect_decoded("QUJD", .loose, 0, "", 0, null);
}

test "decode_base64 reads the URL alphabet and two-byte units" {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(testing.allocator);
    const units = [_]u16{ '-', 'v', 'v', '8' };
    const result = try base64.decode_base64(testing.allocator, &output, @as([]const u16, &units), .base64url, .loose, 10);
    try testing.expectEqualSlices(u8, &.{ 250, 251, 252 }, output.items);
    try testing.expectEqual(null, result.error_kind);
    output.clearRetainingCapacity();
    const wide = [_]u16{ 0x20AC, 'Q' };
    const bad = try base64.decode_base64(testing.allocator, &output, @as([]const u16, &wide), .base64, .loose, 10);
    try testing.expectEqual(base64.DecodeError.bad_character, bad.error_kind.?);
    const standard_only = try base64.decode_base64(testing.allocator, &output, "+A==", .base64url, .loose, 10);
    try testing.expectEqual(base64.DecodeError.bad_character, standard_only.error_kind.?);
}

test "decode_hex stops at the limit and fails on odd lengths and bad digits" {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(testing.allocator);
    const result = try base64.decode_hex(testing.allocator, &output, "aaBBcc", 2);
    try testing.expectEqualSlices(u8, &.{ 170, 187 }, output.items);
    try testing.expectEqual(4, result.read);
    output.clearRetainingCapacity();
    try testing.expectEqual(base64.DecodeError.bad_hex, (try base64.decode_hex(testing.allocator, &output, "aab", 9)).error_kind.?);
    const partial = try base64.decode_hex(testing.allocator, &output, "aazz", 9);
    try testing.expectEqual(base64.DecodeError.bad_hex, partial.error_kind.?);
    try testing.expectEqualSlices(u8, &.{170}, output.items);
}

test "the Uint8Array methods encode, decode and check their arguments" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bytes = test_runtime.call(rt, "Uint8Array.fromHex", undefined_value, &.{test_runtime.text(rt, "41ff")}).value;
    try test_runtime.expect_text(rt, call(rt, "Uint8Array.prototype.toHex", bytes, &.{}), "41ff");
    try test_runtime.expect_text(rt, call(rt, "Uint8Array.prototype.toBase64", bytes, &.{}), "Qf8=");
    const decoded = call(rt, "Uint8Array.fromBase64", undefined_value, &.{test_runtime.text(rt, "Qf8=")}).value;
    try test_runtime.expect_text(rt, call(rt, "Uint8Array.prototype.toHex", decoded, &.{}), "41ff");
    const target = test_runtime.construct(rt, "Uint8Array", &.{number(1)}).value;
    _ = call(rt, "Uint8Array.prototype.setFromHex", target, &.{test_runtime.text(rt, "0102")});
    try test_runtime.expect_text(rt, call(rt, "Uint8Array.prototype.toHex", target, &.{}), "01");
    _ = call(rt, "Uint8Array.prototype.setFromBase64", target, &.{test_runtime.text(rt, "Qf8=")});
    try test_runtime.expect_text(rt, call(rt, "Uint8Array.prototype.toHex", target, &.{}), "01");
    _ = call(rt, "Uint8Array.prototype.setFromBase64", target, &.{test_runtime.text(rt, "QQ==")});
    try test_runtime.expect_text(rt, call(rt, "Uint8Array.prototype.toHex", target, &.{}), "41");
    try test_runtime.expect_thrown(rt, call(rt, "Uint8Array.fromHex", undefined_value, &.{test_runtime.text(rt, "4")}), "SyntaxError");
    try test_runtime.expect_thrown(rt, call(rt, "Uint8Array.fromBase64", undefined_value, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Uint8Array.fromBase64", undefined_value, &.{test_runtime.text(rt, "Q")}), "SyntaxError");
    try test_runtime.expect_thrown(rt, call(rt, "Uint8Array.prototype.toHex", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Uint8Array.prototype.toBase64", bytes, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Uint8Array.prototype.setFromHex", target, &.{test_runtime.text(rt, "zz")}), "SyntaxError");
}
