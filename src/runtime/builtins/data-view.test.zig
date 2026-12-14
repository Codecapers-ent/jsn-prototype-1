//
// Tests of data-view.zig.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const data_view = @import("data-view.zig");
const define = @import("define.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const realm = @import("../realm.zig");
const runtime_state = @import("../runtime-state.zig");
const typed_arrays = @import("typed-arrays.zig");
const typed_arrays_test = @import("typed-arrays.test.zig");
const value_array_test = @import("../value-array.test.zig");
const value_module = @import("../value.zig");
const test_runtime = @import("../test-runtime.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const make_call = typed_arrays_test.make_call;
const number = value_module.from_number;
const undefined_value = value_module.undefined_value;

//
// Makes a fixed-length buffer of `length` bytes, or a resizable one when `max` is set.
//
fn make_buffer(rt: *Runtime, length: u64, max: ?u64) !Value {
    var flags: u64 = 0;
    var max_length = length;
    if (max) |value| {
        flags = buffer_module.buffer_flag.resizable;
        max_length = value;
    }
    return buffer_module.create_buffer(rt, runtime_state.intrinsic(rt, .array_buffer_prototype), length, max_length, flags);
}

//
// new DataView(buffer, offset, length) through the constructor.
//
fn make_view(rt: *Runtime, arguments: []const Value) !Value {
    const constructor = try typed_arrays_test.global_constructor(rt, "DataView");
    return data_view.data_view_constructor(rt, &make_call(undefined_value, arguments, constructor));
}

test "DataView constructor checks its arguments and tracks resizable buffers" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const buffer = try make_buffer(rt, 16, null);
    try testing.expectError(error.Thrown, data_view.data_view_constructor(rt, &make_call(undefined_value, &.{buffer}, undefined_value)));
    try testing.expectError(error.Thrown, make_view(rt, &.{number(1)}));
    try testing.expectError(error.Thrown, make_view(rt, &.{ buffer, number(17) }));
    try testing.expectError(error.Thrown, make_view(rt, &.{ buffer, number(-1) }));
    try testing.expectError(error.Thrown, make_view(rt, &.{ buffer, number(4), number(13) }));

    const window = try make_view(rt, &.{ buffer, number(4), number(8) });
    const getter = make_call(window, &.{}, undefined_value);
    try testing.expectEqual(number(4), try data_view.byte_offset_getter(rt, &getter));
    try testing.expectEqual(number(8), try data_view.byte_length_getter(rt, &getter));
    try testing.expectEqual(buffer, try data_view.buffer_getter(rt, &getter));
    const whole = try make_view(rt, &.{ buffer, number(16) });
    try testing.expectEqual(number(0), try data_view.byte_length_getter(rt, &make_call(whole, &.{}, undefined_value)));
    try testing.expectError(error.Thrown, data_view.buffer_getter(rt, &make_call(buffer, &.{}, undefined_value)));
    try testing.expectEqual(value_module.from_boolean(true), try typed_arrays.is_view(rt, &make_call(undefined_value, &.{window}, undefined_value)));

    const resizable = try make_buffer(rt, 8, 16);
    const tracking = try make_view(rt, &.{ resizable, number(2) });
    const fixed = try make_view(rt, &.{ resizable, number(2), number(4) });
    const tracking_call = make_call(tracking, &.{}, undefined_value);
    const fixed_call = make_call(fixed, &.{}, undefined_value);
    try testing.expectEqual(number(6), try data_view.byte_length_getter(rt, &tracking_call));
    buffer_module.set_byte_length(buffer_module.buffer_of(resizable), 12);
    try testing.expectEqual(number(10), try data_view.byte_length_getter(rt, &tracking_call));
    try testing.expectEqual(number(4), try data_view.byte_length_getter(rt, &fixed_call));
    buffer_module.set_byte_length(buffer_module.buffer_of(resizable), 4);
    try testing.expectError(error.Thrown, data_view.byte_length_getter(rt, &fixed_call));
    try testing.expectError(error.Thrown, data_view.byte_offset_getter(rt, &fixed_call));
    try testing.expectEqual(number(2), try data_view.byte_length_getter(rt, &tracking_call));
    buffer_module.set_byte_length(buffer_module.buffer_of(resizable), 1);
    try testing.expectError(error.Thrown, data_view.byte_length_getter(rt, &tracking_call));
    buffer_module.detach(buffer_module.buffer_of(resizable));
    try testing.expectError(error.Thrown, data_view.get_view_value(rt, &make_call(tracking, &.{number(0)}, undefined_value), .uint8));
    try testing.expectError(error.Thrown, make_view(rt, &.{resizable}));
}

test "DataView get and set every type in both byte orders" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    rt.stack_base = test_runtime.stack_base_of_test();
    const buffer = try make_buffer(rt, 16, null);
    const view = try make_view(rt, &.{buffer});
    const bytes = buffer_module.bytes_of(buffer_module.buffer_of(view_buffer(view)));
    const yes = value_module.from_boolean(true);

    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(0), number(0x1234) }, undefined_value), .uint16);
    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(2), number(0x1234), yes }, undefined_value), .uint16);
    try testing.expectEqualSlices(u8, &.{ 0x12, 0x34, 0x34, 0x12 }, bytes[0..4]);
    try testing.expectEqual(number(0x1234), try data_view.get_view_value(rt, &make_call(view, &.{number(0)}, undefined_value), .uint16));
    try testing.expectEqual(number(0x1234), try data_view.get_view_value(rt, &make_call(view, &.{ number(2), yes }, undefined_value), .int16));

    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(4), number(-2) }, undefined_value), .int32);
    try testing.expectEqual(number(4294967294), try data_view.get_view_value(rt, &make_call(view, &.{number(4)}, undefined_value), .uint32));
    try testing.expectEqual(number(-16777217), try data_view.get_view_value(rt, &make_call(view, &.{ number(4), yes }, undefined_value), .int32));

    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(8), number(std.math.pi) }, undefined_value), .float64);
    try testing.expectEqualSlices(u8, &.{ 0x40, 0x09, 0x21, 0xfb, 0x54, 0x44, 0x2d, 0x18 }, bytes[8..16]);
    try testing.expectEqual(number(std.math.pi), try data_view.get_view_value(rt, &make_call(view, &.{number(8)}, undefined_value), .float64));
    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(0), number(1.5) }, undefined_value), .float32);
    try testing.expectEqual(number(1.5), try data_view.get_view_value(rt, &make_call(view, &.{number(0)}, undefined_value), .float32));
    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(0), number(-2.5), yes }, undefined_value), .float16);
    try testing.expectEqualSlices(u8, &.{ 0x00, 0xc1 }, bytes[0..2]);
    try testing.expectEqual(number(-2.5), try data_view.get_view_value(rt, &make_call(view, &.{ number(0), yes }, undefined_value), .float16));

    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(0), number(-1) }, undefined_value), .int8);
    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(1), number(300) }, undefined_value), .uint8);
    try testing.expectEqual(number(-1), try data_view.get_view_value(rt, &make_call(view, &.{number(0)}, undefined_value), .int8));
    try testing.expectEqual(number(255), try data_view.get_view_value(rt, &make_call(view, &.{number(0)}, undefined_value), .uint8));
    try testing.expectEqual(number(44), try data_view.get_view_value(rt, &make_call(view, &.{number(1)}, undefined_value), .uint8));

    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(8), bigint.from_integer(rt, -2) }, undefined_value), .big_int64);
    try testing.expectEqualSlices(u8, &.{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe }, bytes[8..16]);
    const signed = try data_view.get_view_value(rt, &make_call(view, &.{number(8)}, undefined_value), .big_int64);
    try testing.expect(bigint.const_of(signed).eql(bigint.const_of(bigint.from_integer(rt, -2))));
    const unsigned = try data_view.get_view_value(rt, &make_call(view, &.{number(8)}, undefined_value), .big_uint64);
    try testing.expectEqual(@as(u64, 0xfffffffffffffffe), try bigint.const_of(unsigned).toInt(u64));
    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(8), bigint.from_integer(rt, 0x0102030405060708), yes }, undefined_value), .big_uint64);
    try testing.expectEqualSlices(u8, &.{ 8, 7, 6, 5, 4, 3, 2, 1 }, bytes[8..16]);
    const small = try data_view.get_view_value(rt, &make_call(view, &.{ number(8), yes }, undefined_value), .big_uint64);
    try testing.expectEqual(@as(u64, 0x0102030405060708), try bigint.const_of(small).toInt(u64));
    _ = try data_view.set_view_value(rt, &make_call(view, &.{ number(8), bigint.from_integer(rt, 0) }, undefined_value), .big_uint64);
    try testing.expectError(error.Thrown, data_view.set_view_value(rt, &make_call(view, &.{ number(8), number(1) }, undefined_value), .big_int64));

    try testing.expectError(error.Thrown, data_view.get_view_value(rt, &make_call(view, &.{number(14)}, undefined_value), .uint32));
    try testing.expectError(error.Thrown, data_view.get_view_value(rt, &make_call(view, &.{number(17)}, undefined_value), .uint8));
    try testing.expectError(error.Thrown, data_view.set_view_value(rt, &make_call(view, &.{ number(-1), number(0) }, undefined_value), .uint8));
    try testing.expectError(error.Thrown, data_view.get_view_value(rt, &make_call(buffer, &.{number(0)}, undefined_value), .uint8));
}

//
// The buffer a DataView value views.
//
fn view_buffer(view: Value) Value {
    return data_view.data_view_of(view).buffer;
}

test "DataView methods and constructor through their installed functions" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.stack_base = test_runtime.stack_base_of_test();
    const n = test_runtime.number;
    const yes = value_module.from_boolean(true);
    const buffer = test_runtime.construct(rt, "ArrayBuffer", &.{n(8)}).value;
    const view = test_runtime.construct(rt, "DataView", &.{ buffer, n(2) }).value;
    try test_runtime.expect_value(test_runtime.call(rt, "DataView.prototype.setUint16", view, &.{ n(0), n(0x1234) }), undefined_value);
    try test_runtime.expect_number(test_runtime.call(rt, "DataView.prototype.getUint16", view, &.{n(0)}), 0x1234);
    try test_runtime.expect_number(test_runtime.call(rt, "DataView.prototype.getUint16", view, &.{ n(0), yes }), 0x3412);
    try test_runtime.expect_number(test_runtime.call_getter(rt, "DataView.prototype.byteOffset", view), 2);
    try test_runtime.expect_number(test_runtime.call_getter(rt, "DataView.prototype.byteLength", view), 6);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "DataView", undefined_value, &.{buffer}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "DataView", &.{n(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "DataView.prototype.getInt8", view, &.{n(6)}), "RangeError");
}
