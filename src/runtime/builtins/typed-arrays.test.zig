//
// Tests typed-arrays.zig.
//

const std = @import("std");
const buffer_module = @import("../typed-array-buffer.zig");
const define = @import("define.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const realm = @import("../realm.zig");
const runtime_state = @import("../runtime-state.zig");
const typed_arrays = @import("typed-arrays.zig");
const value_array_test = @import("../value-array.test.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns a NativeCall with `this`, the arguments and new.target.
//
pub fn make_call(this: Value, arguments: []const Value, new_target: Value) NativeCall {
    return .{ .callee = undefined_value, .this = this, .arguments = arguments, .new_target = new_target };
}

//
// Returns the global constructor `name`.
//
pub fn global_constructor(rt: *Runtime, name: []const u8) !Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    return object.get_property(rt, global, define.key_of(rt, name));
}

test "ArrayBuffer constructs, slices, resizes and transfers" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const constructor = try global_constructor(rt, "ArrayBuffer");
    const plain_call = make_call(undefined_value, &.{value_module.from_number(8)}, undefined_value);
    try testing.expectError(error.Thrown, typed_arrays.array_buffer_constructor(rt, &plain_call));

    const new_call = make_call(undefined_value, &.{value_module.from_number(8)}, constructor);
    const buffer = try typed_arrays.array_buffer_constructor(rt, &new_call);
    const bytes = buffer_module.bytes_of(buffer_module.buffer_of(buffer));
    for (bytes, 0..) |*byte, index| {
        byte.* = @intCast(index + 1);
    }
    const slice_call = make_call(buffer, &.{ value_module.from_number(2), value_module.from_number(-3) }, undefined_value);
    const part = try typed_arrays.slice(rt, &slice_call);
    try testing.expectEqualSlices(u8, &.{ 3, 4, 5 }, buffer_module.bytes_of(buffer_module.buffer_of(part)));

    const getter_call = make_call(buffer, &.{}, undefined_value);
    try testing.expectEqual(value_module.from_number(8), try typed_arrays.byte_length_getter(rt, &getter_call));
    try testing.expectEqual(value_module.from_boolean(false), try typed_arrays.resizable_getter(rt, &getter_call));
    try testing.expectError(error.Thrown, typed_arrays.resize(rt, &make_call(buffer, &.{value_module.from_number(1)}, undefined_value)));

    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, define.key_of(rt, "maxByteLength"), value_module.from_number(16));
    const resizable_call = make_call(undefined_value, &.{ value_module.from_number(4), options }, constructor);
    const resizable = try typed_arrays.array_buffer_constructor(rt, &resizable_call);
    _ = try typed_arrays.resize(rt, &make_call(resizable, &.{value_module.from_number(12)}, undefined_value));
    const resizable_getter = make_call(resizable, &.{}, undefined_value);
    try testing.expectEqual(value_module.from_number(12), try typed_arrays.byte_length_getter(rt, &resizable_getter));
    try testing.expectEqual(value_module.from_number(16), try typed_arrays.max_byte_length_getter(rt, &resizable_getter));
    try testing.expectError(error.Thrown, typed_arrays.resize(rt, &make_call(resizable, &.{value_module.from_number(17)}, undefined_value)));

    const moved = try typed_arrays.transfer(rt, &getter_call);
    try testing.expectEqual(value_module.from_boolean(true), try typed_arrays.detached_getter(rt, &getter_call));
    try testing.expectEqual(value_module.from_number(0), try typed_arrays.byte_length_getter(rt, &getter_call));
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 5, 6, 7, 8 }, buffer_module.bytes_of(buffer_module.buffer_of(moved)));
    try testing.expectError(error.Thrown, typed_arrays.slice(rt, &getter_call));

    const fixed = try typed_arrays.transfer_to_fixed_length(rt, &make_call(resizable, &.{value_module.from_number(2)}, undefined_value));
    try testing.expect(!buffer_module.is_resizable(buffer_module.buffer_of(fixed)));
    try testing.expectEqual(value_module.from_boolean(false), try typed_arrays.is_view(rt, &make_call(undefined_value, &.{fixed}, undefined_value)));
}

test "SharedArrayBuffer grows and refuses ArrayBuffer methods" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const constructor = try global_constructor(rt, "SharedArrayBuffer");
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, define.key_of(rt, "maxByteLength"), value_module.from_number(8));
    const shared = try typed_arrays.shared_constructor(rt, &make_call(undefined_value, &.{ value_module.from_number(2), options }, constructor));
    const getter_call = make_call(shared, &.{}, undefined_value);
    try testing.expectEqual(value_module.from_boolean(true), try typed_arrays.growable_getter(rt, &getter_call));
    _ = try typed_arrays.grow(rt, &make_call(shared, &.{value_module.from_number(6)}, undefined_value));
    try testing.expectEqual(value_module.from_number(6), try typed_arrays.shared_byte_length_getter(rt, &getter_call));
    try testing.expectEqual(value_module.from_number(8), try typed_arrays.shared_max_byte_length_getter(rt, &getter_call));
    try testing.expectError(error.Thrown, typed_arrays.grow(rt, &make_call(shared, &.{value_module.from_number(1)}, undefined_value)));
    try testing.expectError(error.Thrown, typed_arrays.byte_length_getter(rt, &getter_call));
    const part = try typed_arrays.shared_slice(rt, &make_call(shared, &.{value_module.from_number(1)}, undefined_value));
    try testing.expect(buffer_module.is_shared(buffer_module.buffer_of(part)));
    try testing.expectError(error.Thrown, typed_arrays.to_index(rt, value_module.from_number(-1)));
}
