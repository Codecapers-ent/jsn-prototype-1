//
// Tests typed-arrays.zig.
//

const std = @import("std");
const buffer_module = @import("../typed-array-buffer.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const realm = @import("../realm.zig");
const runtime_state = @import("../runtime-state.zig");
const typed_arrays = @import("typed-arrays.zig");
const value_array_test = @import("../value-array.test.zig");
const value_module = @import("../value.zig");
const test_runtime = @import("../test-runtime.zig");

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

//
// Slices a new 8-byte buffer, shared or not, from 0 to `end`, after giving it a constructor
// property whose [Symbol.species] is `species`, or, for null, Object bound to the buffer itself, a
// constructor that returns the buffer.
//
fn slice_with_species(rt: *Runtime, shared: bool, species: ?Value, end: f64) !runtime_state.Thrown!Value {
    const kind = try global_constructor(rt, if (shared) "SharedArrayBuffer" else "ArrayBuffer");
    const buffer = try function.construct(rt, kind, &.{number(8)}, kind);
    const returns_buffer = try test_runtime.call_value(rt, "Function.prototype.bind", try global_constructor(rt, "Object"), &.{ undefined_value, buffer });
    const holder = object.create_plain_object(rt);
    try object.set_property(rt, holder, runtime_state.well_known_symbol(rt, .species), species orelse returns_buffer);
    try object.set_property(rt, buffer, runtime_state.name_value(rt, .constructor), holder);
    const call = make_call(buffer, &.{ number(0), number(end) }, undefined_value);
    if (shared) {
        return typed_arrays.shared_slice(rt, &call);
    }
    return typed_arrays.slice(rt, &call);
}

test "slice makes its result with the species constructor and checks it" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const buffer_constructor = try global_constructor(rt, "ArrayBuffer");
    const shared_constructor = try global_constructor(rt, "SharedArrayBuffer");
    const object_constructor = try global_constructor(rt, "Object");
    // The species constructor makes the result.
    const made = try try slice_with_species(rt, false, buffer_constructor, 4);
    try testing.expectEqual(number(4), try typed_arrays.byte_length_getter(rt, &make_call(made, &.{}, undefined_value)));
    const shared_made = try try slice_with_species(rt, true, shared_constructor, 4);
    try testing.expectEqual(number(4), try typed_arrays.shared_byte_length_getter(rt, &make_call(shared_made, &.{}, undefined_value)));
    // It must make a buffer of the same kind.
    try testing.expectError(error.Thrown, try slice_with_species(rt, false, object_constructor, 4));
    try testing.expectError(error.Thrown, try slice_with_species(rt, false, shared_constructor, 4));
    try testing.expectError(error.Thrown, try slice_with_species(rt, true, buffer_constructor, 4));
    // It must not return the buffer sliced.
    try testing.expectError(error.Thrown, try slice_with_species(rt, false, null, 4));
    try testing.expectError(error.Thrown, try slice_with_species(rt, true, null, 4));
    // It must return a buffer at least as long as the slice.
    const short = try test_runtime.call_value(rt, "Function.prototype.bind", buffer_constructor, &.{ undefined_value, number(1) });
    try testing.expectError(error.Thrown, try slice_with_species(rt, false, short, 4));
    // It must not return a detached buffer.
    const detached = try function.construct(rt, buffer_constructor, &.{number(8)}, buffer_constructor);
    _ = try typed_arrays.transfer(rt, &make_call(detached, &.{}, undefined_value));
    const returns_detached = try test_runtime.call_value(rt, "Function.prototype.bind", object_constructor, &.{ undefined_value, detached });
    try testing.expectError(error.Thrown, try slice_with_species(rt, false, returns_detached, 4));
    // The buffer sliced must not be detached by the species constructor. A Proxy of ArrayBuffer
    // whose handler is the buffer, with ArrayBuffer.prototype.transfer as its construct trap,
    // transfers the buffer when it constructs, and returns a new empty buffer for a slice of 0.
    const source = try function.construct(rt, buffer_constructor, &.{number(8)}, buffer_constructor);
    try object.set_property(rt, source, define.key_of(rt, "construct"), test_runtime.lookup(rt, "ArrayBuffer.prototype.transfer"));
    const proxy_constructor = try global_constructor(rt, "Proxy");
    const detaching = try function.construct(rt, proxy_constructor, &.{ buffer_constructor, source }, proxy_constructor);
    const holder = object.create_plain_object(rt);
    try object.set_property(rt, holder, runtime_state.well_known_symbol(rt, .species), detaching);
    try object.set_property(rt, source, runtime_state.name_value(rt, .constructor), holder);
    try testing.expectError(error.Thrown, typed_arrays.slice(rt, &make_call(source, &.{ number(0), number(0) }, undefined_value)));
    try testing.expectEqual(value_module.from_boolean(true), try typed_arrays.detached_getter(rt, &make_call(source, &.{}, undefined_value)));
}

//
// Returns `number` as a Value.
//
pub fn number(value: f64) Value {
    return value_module.from_number(value);
}

test "typed array constructors cover every overload" {
    const array_module = @import("../array.zig");
    const elements = @import("../typed-array-elements.zig");
    const typed_array_module = @import("../typed-array-object.zig");
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const uint8 = try global_constructor(rt, "Uint8Array");
    const int16 = try global_constructor(rt, "Int16Array");
    const big = try global_constructor(rt, "BigInt64Array");
    try testing.expectEqual(number(1), try object.get_property(rt, uint8, define.key_of(rt, "BYTES_PER_ELEMENT")));
    try testing.expectEqual(number(8), try object.get_property(rt, big, define.key_of(rt, "BYTES_PER_ELEMENT")));

    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{}, undefined_value), .uint8));
    try testing.expectError(error.Thrown, typed_arrays.abstract_constructor(rt, &make_call(undefined_value, &.{}, uint8)));
    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{number(-1)}, uint8), .uint8));
    try testing.expectError(error.Thrown, typed_arrays.allocate_typed_array(rt, uint8, .float64, 1 << 40));

    const empty = try typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{}, uint8), .uint8);
    try testing.expectEqual(@as(u64, 0), typed_array_module.length_of(typed_array_module.typed_array_of(empty)));

    const list = array_module.create_array_from(rt, &.{ number(1), number(300), number(-1) });
    const from_list = try typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{list}, uint8), .uint8);
    const view = typed_array_module.typed_array_of(from_list);
    try testing.expectEqual(@as(u64, 3), typed_array_module.length_of(view));
    try testing.expectEqual(@as(f64, 44), typed_array_module.load_element_number(view, 1));
    try testing.expectEqual(@as(f64, 255), typed_array_module.load_element_number(view, 2));

    const getter = make_call(from_list, &.{}, undefined_value);
    try testing.expectEqual(number(3), try typed_arrays.length_getter(rt, &getter));
    try testing.expectEqual(number(3), try typed_arrays.view_byte_length_getter(rt, &getter));
    try testing.expectEqual(number(0), try typed_arrays.byte_offset_getter(rt, &getter));
    try testing.expectEqual(view.buffer, try typed_arrays.buffer_getter(rt, &getter));
    try testing.expect(try typed_arrays.string_tag_getter(rt, &getter) != undefined_value);
    try testing.expectEqual(undefined_value, try typed_arrays.string_tag_getter(rt, &make_call(number(1), &.{}, undefined_value)));
    try testing.expectError(error.Thrown, typed_arrays.length_getter(rt, &make_call(list, &.{}, undefined_value)));
    try testing.expectEqual(list, try typed_arrays.species_getter(rt, &make_call(list, &.{}, undefined_value)));

    const widened = try typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{from_list}, int16), .int16);
    try testing.expectEqual(@as(f64, 255), typed_array_module.load_element_number(typed_array_module.typed_array_of(widened), 2));
    const copied = try typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{from_list}, uint8), .uint8);
    try testing.expectEqual(@as(f64, 44), typed_array_module.load_element_number(typed_array_module.typed_array_of(copied), 1));
    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{from_list}, big), .big_int64));
    const bigs = try typed_arrays.allocate_typed_array(rt, big, .big_int64, 2);
    typed_array_module.store_element_bits(typed_array_module.typed_array_of(bigs), 1, 7);
    const big_copy = try typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{bigs}, big), .big_uint64);
    try testing.expectEqual(@as(u64, 7), typed_array_module.load_element_bits(typed_array_module.typed_array_of(big_copy), 1));

    const like = object.create_plain_object(rt);
    object.define_builtin_property(rt, like, define.key_of(rt, "length"), number(2));
    object.define_builtin_property(rt, like, define.key_of(rt, "1"), number(9));
    const from_like = try typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{like}, int16), .int16);
    try testing.expectEqual(@as(f64, 9), typed_array_module.load_element_number(typed_array_module.typed_array_of(from_like), 1));

    const buffer_constructor = try global_constructor(rt, "ArrayBuffer");
    const buffer = try typed_arrays.array_buffer_constructor(rt, &make_call(undefined_value, &.{number(8)}, buffer_constructor));
    const whole = try typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{ buffer, number(2) }, int16), .int16);
    try testing.expectEqual(@as(u64, 3), typed_array_module.length_of(typed_array_module.typed_array_of(whole)));
    const part = try typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{ buffer, number(2), number(1) }, int16), .int16);
    try testing.expectEqual(@as(u64, 1), typed_array_module.length_of(typed_array_module.typed_array_of(part)));
    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{ buffer, number(1) }, int16), .int16));
    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{ buffer, number(10) }, int16), .int16));
    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{ buffer, number(2), number(4) }, int16), .int16));
    const odd = try typed_arrays.array_buffer_constructor(rt, &make_call(undefined_value, &.{number(3)}, buffer_constructor));
    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{odd}, int16), .int16));

    const options = object.create_plain_object(rt);
    object.define_builtin_property(rt, options, define.key_of(rt, "maxByteLength"), number(16));
    const resizable = try typed_arrays.array_buffer_constructor(rt, &make_call(undefined_value, &.{ number(4), options }, buffer_constructor));
    const tracking = try typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{resizable}, uint8), .uint8);
    try testing.expect(typed_array_module.is_length_tracking(typed_array_module.typed_array_of(tracking)));
    buffer_module.set_byte_length(buffer_module.buffer_of(resizable), 12);
    try testing.expectEqual(@as(u64, 12), typed_array_module.length_of(typed_array_module.typed_array_of(tracking)));
    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{ resizable, number(13) }, uint8), .uint8));
    buffer_module.detach(buffer_module.buffer_of(resizable));
    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{resizable}, uint8), .uint8));
    try testing.expectError(error.Thrown, typed_arrays.construct_typed_array(rt, &make_call(undefined_value, &.{tracking}, uint8), .uint8));
    try testing.expectEqual(runtime_state.Intrinsic.big_uint64_array_prototype, typed_arrays.prototype_intrinsic(elements.ElementType.big_uint64));
}

test "transfer keeps a resizable buffer resizable and checks its maximum" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.stack_base = test_runtime.stack_base_of_test();
    const n = test_runtime.number;
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, define.key_of(rt, "maxByteLength"), n(8));
    const resizable = test_runtime.construct(rt, "ArrayBuffer", &.{ n(4), options }).value;
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "ArrayBuffer.prototype.transfer", resizable, &.{n(9)}), "RangeError");
    const moved = try test_runtime.call_value(rt, "ArrayBuffer.prototype.transfer", resizable, &.{n(6)});
    try testing.expect(buffer_module.is_resizable(buffer_module.buffer_of(moved)));
    try test_runtime.expect_number(test_runtime.call_getter(rt, "ArrayBuffer.prototype.maxByteLength", moved), 8);
    try test_runtime.expect_number(test_runtime.call_getter(rt, "ArrayBuffer.prototype.byteLength", moved), 6);
    // A typed array constructor through its installed native body.
    const view = test_runtime.construct(rt, "Uint8Array", &.{moved}).value;
    try testing.expectEqual(n(6), try object.get_property(rt, view, define.key_of(rt, "length")));
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Uint8Array", undefined_value, &.{}), "TypeError");
}
