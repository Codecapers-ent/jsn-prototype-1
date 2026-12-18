//
// Tests of atomics.zig.
//

const std = @import("std");
const atomics = @import("atomics.zig");
const bigint = @import("../bigint.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const array_module = @import("../array.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const realm = @import("../realm.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_module = @import("../typed-array-object.zig");
const value_array_test = @import("../value-array.test.zig");
const value_module = @import("../value.zig");
const ElementType = @import("../typed-array-elements.zig").ElementType;

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = value_module.from_number;
const undefined_value = value_module.undefined_value;

//
// Returns a NativeCall with the arguments.
//
pub fn make_call(arguments: []const Value) NativeCall {
    return .{ .callee = undefined_value, .this = undefined_value, .arguments = arguments, .new_target = undefined_value };
}

//
// Returns a new typed array of `length` elements of `element_type`, over a shared buffer when
// `shared`.
//
pub fn make_array(rt: *Runtime, element_type: ElementType, length: u64, shared: bool) !Value {
    const prototype = runtime_state.intrinsic(rt, .object_prototype);
    var flags: u64 = 0;
    if (shared) {
        flags = buffer_module.buffer_flag.shared;
    }
    const size = @import("../typed-array-elements.zig").element_size(element_type);
    const buffer = try buffer_module.create_buffer(rt, prototype, length * size, length * size, flags);
    return typed_array_module.create_typed_array(rt, prototype, element_type, buffer, 0, length, false);
}

//
// Returns whether `value` is the string `text`.
//
pub fn is_string(rt: *Runtime, value: Value, text: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, text);
}

test "Atomics read-modify-write functions return the old value and wrap to the element type" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const array = try make_array(rt, .int32, 4, false);
    try testing.expectEqual(number(5), try atomics.store(rt, &make_call(&.{ array, number(0), number(5.7) })));
    try testing.expectEqual(number(5), try atomics.load(rt, &make_call(&.{ array, number(0) })));
    try testing.expectEqual(number(5), try atomics.read_modify_write(.add)(rt, &make_call(&.{ array, number(0), number(3) })));
    try testing.expectEqual(number(8), try atomics.read_modify_write(.sub)(rt, &make_call(&.{ array, number(0), number(1) })));
    try testing.expectEqual(number(7), try atomics.read_modify_write(.and_bits)(rt, &make_call(&.{ array, number(0), number(6) })));
    try testing.expectEqual(number(6), try atomics.read_modify_write(.or_bits)(rt, &make_call(&.{ array, number(0), number(9) })));
    try testing.expectEqual(number(15), try atomics.read_modify_write(.xor_bits)(rt, &make_call(&.{ array, number(0), number(15) })));
    try testing.expectEqual(number(0), try atomics.read_modify_write(.exchange)(rt, &make_call(&.{ array, number(0), number(100) })));
    try testing.expectEqual(number(100), try atomics.compare_exchange(rt, &make_call(&.{ array, number(0), number(100), number(200) })));
    try testing.expectEqual(number(200), try atomics.compare_exchange(rt, &make_call(&.{ array, number(0), number(999), number(300) })));
    try testing.expectEqual(number(200), try atomics.load(rt, &make_call(&.{ array, number(0) })));
    try testing.expectEqual(number(200), try atomics.read_modify_write(.sub)(rt, &make_call(&.{ array, undefined_value, number(201) })));
    try testing.expectEqual(number(-1), try atomics.load(rt, &make_call(&.{ array, number(0) })));

    const small = try make_array(rt, .uint8, 1, false);
    try testing.expectEqual(number(0), try atomics.read_modify_write(.add)(rt, &make_call(&.{ small, number(0), number(300) })));
    try testing.expectEqual(number(44), try atomics.read_modify_write(.sub)(rt, &make_call(&.{ small, number(0), number(50) })));
    try testing.expectEqual(number(250), try atomics.load(rt, &make_call(&.{ small, number(0) })));

    const big = try make_array(rt, .big_int64, 1, false);
    const old = try atomics.read_modify_write(.add)(rt, &make_call(&.{ big, number(0), bigint.from_integer(rt, -5) }));
    try testing.expect(bigint.const_of(old).eqlZero());
    const stored = try atomics.store(rt, &make_call(&.{ big, number(0), bigint.from_integer(rt, 7) }));
    try testing.expectEqual(@as(i64, 7), try bigint.const_of(stored).toInt(i64));
    const loaded = try atomics.load(rt, &make_call(&.{ big, number(0) }));
    try testing.expectEqual(@as(i64, 7), try bigint.const_of(loaded).toInt(i64));
}

test "Atomics validation throws for wrong arrays, indices and detached buffers" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const array = try make_array(rt, .int32, 2, false);
    const floats = try make_array(rt, .float64, 1, false);
    const bytes = try make_array(rt, .uint8, 1, true);
    try testing.expectError(error.Thrown, atomics.load(rt, &make_call(&.{ number(1), number(0) })));
    try testing.expectError(error.Thrown, atomics.load(rt, &make_call(&.{ floats, number(0) })));
    try testing.expectError(error.Thrown, atomics.load(rt, &make_call(&.{ array, number(2) })));
    try testing.expectError(error.Thrown, atomics.load(rt, &make_call(&.{ array, number(-1) })));
    try testing.expectError(error.Thrown, atomics.notify(rt, &make_call(&.{ bytes, number(0) })));
    try testing.expectError(error.Thrown, atomics.wait(rt, &make_call(&.{ bytes, number(0), number(0) })));
    try testing.expectError(error.Thrown, atomics.wait(rt, &make_call(&.{ array, number(0), number(0) })));
    try testing.expect(atomics.is_atomic_type(.big_uint64, false));
    try testing.expect(!atomics.is_atomic_type(.uint8_clamped, false));
    try testing.expect(!atomics.is_atomic_type(.uint32, true));
    try testing.expectEqual(@as(u64, 0xFFFF), atomics.element_mask(.int16));
    try testing.expectEqual(std.math.maxInt(u64), atomics.element_mask(.big_uint64));

    buffer_module.detach(typed_array_module.viewed_buffer(typed_array_module.typed_array_of(array)));
    try testing.expectError(error.Thrown, atomics.load(rt, &make_call(&.{ array, number(0) })));
    try testing.expectError(error.Thrown, atomics.revalidate(rt, typed_array_module.typed_array_of(array), 0));
    try testing.expectError(error.Thrown, atomics.revalidate(rt, typed_array_module.typed_array_of(bytes), 1));
}

test "Atomics.wait, waitAsync, notify, isLockFree and pause on one agent" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const shared = try make_array(rt, .int32, 2, true);
    try testing.expect(is_string(rt, try atomics.wait(rt, &make_call(&.{ shared, number(0), number(1) })), "not-equal"));
    try testing.expect(is_string(rt, try atomics.wait(rt, &make_call(&.{ shared, number(0), number(0), number(0) })), "timed-out"));
    try testing.expect(is_string(rt, try atomics.wait(rt, &make_call(&.{ shared, number(0), number(0), number(std.math.nan(f64)) })), "timed-out"));
    const big = try make_array(rt, .big_int64, 1, true);
    try testing.expect(is_string(rt, try atomics.wait(rt, &make_call(&.{ big, number(0), bigint.from_integer(rt, 1) })), "not-equal"));

    const async_key = define.key_of(rt, "async");
    const value_key = define.key_of(rt, "value");
    const unequal = try atomics.wait_async(rt, &make_call(&.{ shared, number(0), number(1) }));
    try testing.expectEqual(value_module.from_boolean(false), try object.get_property(rt, unequal, async_key));
    try testing.expect(is_string(rt, try object.get_property(rt, unequal, value_key), "not-equal"));
    const immediate = try atomics.wait_async(rt, &make_call(&.{ shared, number(0), number(0), number(0) }));
    try testing.expect(is_string(rt, try object.get_property(rt, immediate, value_key), "timed-out"));
    const timed = try atomics.wait_async(rt, &make_call(&.{ shared, number(0), number(0), number(10) }));
    try testing.expectEqual(value_module.from_boolean(true), try object.get_property(rt, timed, async_key));
    const timed_promise = try object.get_property(rt, timed, value_key);
    try testing.expect(promise.is_promise(timed_promise));
    // The timed waiter stays pending until its timer fires, which then takes it off the list.
    try testing.expectEqual(@as(u64, 0), promise.promise_of(timed_promise).state);
    const timer_arguments = [_]Value{timed_promise};
    _ = atomics.wait_timed_out(rt, undefined_value, undefined_value, 1, &timer_arguments, undefined_value);
    try testing.expectEqual(@as(u64, 1), promise.promise_of(timed_promise).state);
    try testing.expect(is_string(rt, promise.promise_of(timed_promise).result, "timed-out"));
    _ = atomics.wait_timed_out(rt, undefined_value, undefined_value, 1, &timer_arguments, undefined_value);
    const forever = try atomics.wait_async(rt, &make_call(&.{ shared, number(0), number(0) }));
    try testing.expect(promise.is_promise(try object.get_property(rt, forever, value_key)));

    const forever_promise = try object.get_property(rt, forever, value_key);
    const second = try atomics.wait_async(rt, &make_call(&.{ shared, number(0), number(0) }));
    const other = try atomics.wait_async(rt, &make_call(&.{ shared, number(1), number(0) }));
    try testing.expectEqual(number(1), try atomics.notify(rt, &make_call(&.{ shared, number(0), number(1) })));
    try testing.expectEqual(@as(u64, 1), promise.promise_of(forever_promise).state);
    try testing.expectEqual(@as(u64, 0), promise.promise_of(try object.get_property(rt, second, value_key)).state);
    try testing.expectEqual(number(0), try atomics.notify(rt, &make_call(&.{ shared, number(0), number(-3) })));
    try testing.expectEqual(number(1), try atomics.notify(rt, &make_call(&.{ shared, number(0) })));
    try testing.expectEqual(number(0), try atomics.notify(rt, &make_call(&.{ shared, number(0), number(1) })));
    try testing.expectEqual(number(1), try atomics.notify(rt, &make_call(&.{ shared, number(1) })));
    try testing.expectEqual(@as(u64, 1), promise.promise_of(try object.get_property(rt, other, value_key)).state);
    const unshared = try make_array(rt, .int32, 2, false);
    try testing.expectEqual(number(0), try atomics.notify(rt, &make_call(&.{ unshared, number(0), number(1) })));
    try testing.expectEqual(value_module.from_boolean(true), try atomics.is_lock_free(rt, &make_call(&.{number(4)})));
    try testing.expectEqual(value_module.from_boolean(false), try atomics.is_lock_free(rt, &make_call(&.{number(3)})));
    try testing.expectEqual(undefined_value, try atomics.pause(rt, &make_call(&.{})));
    try testing.expectEqual(undefined_value, try atomics.pause(rt, &make_call(&.{number(10)})));
    try testing.expectError(error.Thrown, atomics.pause(rt, &make_call(&.{number(1.5)})));
    try testing.expectError(error.Thrown, atomics.pause(rt, &make_call(&.{number(std.math.inf(f64))})));
    try testing.expectError(error.Thrown, atomics.pause(rt, &make_call(&.{value_module.from_boolean(true)})));
}

test "Atomics.notify stops the timer of a waitAsync it wakes" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const shared = try make_array(rt, .int32, 1, true);
    const before = rt.referenced_timer_count;
    const timed = try atomics.wait_async(rt, &make_call(&.{ shared, number(0), number(0), number(1000) }));
    // The timer does not keep the program running, and notify stops it.
    try testing.expectEqual(before, rt.referenced_timer_count);
    const waiters = array_module.dense_elements_of(runtime_state.intrinsic(rt, .atomics_waiter_list));
    const timer = waiters[waiters.len - 1];
    try testing.expect(event_loop.find_timer(rt, timer) != null);
    try testing.expectEqual(number(1), try atomics.notify(rt, &make_call(&.{ shared, number(0) })));
    try testing.expect(event_loop.find_timer(rt, timer) == null);
    const timed_promise = try object.get_property(rt, timed, define.key_of(rt, "value"));
    try testing.expect(is_string(rt, promise.promise_of(timed_promise).result, "ok"));
}

test "Atomics is installed with its functions and tag" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const global = runtime_state.intrinsic(rt, .global_object);
    const atomics_object = try object.get_property(rt, global, define.key_of(rt, "Atomics"));
    try testing.expect(value_module.is_object(atomics_object));
    const add = try object.get_property(rt, atomics_object, define.key_of(rt, "add"));
    try testing.expect(value_module.is_object(add));
    const xor = try object.get_property(rt, atomics_object, define.key_of(rt, "xor"));
    try testing.expect(value_module.is_object(xor));
}
