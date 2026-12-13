//
// Tests typed-array-buffer.zig.
//

const std = @import("std");
const buffer_module = @import("typed-array-buffer.zig");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const value_array_test = @import("value-array.test.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const buffer_flag = buffer_module.buffer_flag;

test "create_buffer zeroes its bytes and records the lengths" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const value = try buffer_module.create_buffer(rt, value_module.null_value, 4, 4, 0);
    const buffer = buffer_module.buffer_of(value);
    try testing.expectEqual(@as(usize, 4), buffer_module.bytes_of(buffer).len);
    for (buffer_module.bytes_of(buffer)) |byte| {
        try testing.expectEqual(@as(u8, 0), byte);
    }
    try testing.expect(!buffer_module.is_resizable(buffer));
    try testing.expect(!buffer_module.is_shared(buffer));
    try testing.expect(!buffer_module.is_detached(buffer));
}

test "create_buffer of length 0 has no data block" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const value = try buffer_module.create_buffer(rt, value_module.null_value, 0, 0, buffer_flag.shared);
    const buffer = buffer_module.buffer_of(value);
    try testing.expectEqual(@as(usize, 0), buffer_module.bytes_of(buffer).len);
    try testing.expect(buffer_module.is_shared(buffer));
}

test "create_buffer throws RangeError above byte_length_max" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const too_long = buffer_module.byte_length_max + 1;
    const result = buffer_module.create_buffer(rt, value_module.null_value, 0, too_long, 0);
    try testing.expectError(error.Thrown, result);
}

test "set_byte_length grows and shrinks a resizable buffer with zeroed bytes" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const value = try buffer_module.create_buffer(rt, value_module.null_value, 2, 8, buffer_flag.resizable);
    const buffer = buffer_module.buffer_of(value);
    buffer_module.set_byte_length(buffer, 8);
    buffer_module.bytes_of(buffer)[7] = 42;
    buffer_module.set_byte_length(buffer, 1);
    try testing.expectEqual(@as(usize, 1), buffer_module.bytes_of(buffer).len);
    buffer_module.set_byte_length(buffer, 8);
    try testing.expectEqual(@as(u8, 0), buffer_module.bytes_of(buffer)[7]);
}

test "detach drops the data and the lengths" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const value = try buffer_module.create_buffer(rt, value_module.null_value, 4, 4, 0);
    const buffer = buffer_module.buffer_of(value);
    buffer_module.detach(buffer);
    try testing.expect(buffer_module.is_detached(buffer));
    try testing.expectEqual(@as(usize, 0), buffer_module.bytes_of(buffer).len);
    try testing.expectEqual(@as(u64, 0), buffer.max_byte_length);
}
