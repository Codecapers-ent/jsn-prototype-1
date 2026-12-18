//
// Tests typed-array-object.zig.
//

const std = @import("std");
const test_runtime = @import("test-runtime.zig");
const bigint = @import("bigint.zig");
const buffer_module = @import("typed-array-buffer.zig");
const object = @import("object.zig");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const typed_array_module = @import("typed-array-object.zig");
const value_array_test = @import("value-array.test.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const buffer_flag = buffer_module.buffer_flag;

test "a fixed-length view reads and writes Numbers within its bounds" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, 8, 8, 0);
    const value = typed_array_module.create_typed_array(rt, value_module.null_value, .int16, buffer, 2, 3, false);
    const view = typed_array_module.typed_array_of(value);
    try testing.expectEqual(@import("typed-array-elements.zig").ElementType.int16, typed_array_module.element_type_of(view));
    try testing.expect(!typed_array_module.is_length_tracking(view));
    try testing.expectEqual(@as(u64, 3), typed_array_module.length_of(view));
    try testing.expectEqual(@as(u64, 6), typed_array_module.byte_length_of(view));
    try testing.expectEqual(@as(u64, 2), typed_array_module.byte_offset_of(view));
    typed_array_module.store_element_number(view, 1, -2);
    try testing.expectEqual(@as(f64, -2), typed_array_module.load_element_number(view, 1));
    try testing.expectEqual(@as(u64, 0xfffe), typed_array_module.load_element_bits(view, 1));
    const bytes = buffer_module.bytes_of(buffer_module.buffer_of(buffer));
    try testing.expectEqual(@as(u8, 0xfe), bytes[4]);
    try testing.expectEqual(@as(u8, 0xff), bytes[5]);
}

test "is_valid_integer_index rejects non-integers, -0 and indexes past the length" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, 4, 4, 0);
    const value = typed_array_module.create_typed_array(rt, value_module.null_value, .uint8, buffer, 0, 4, false);
    const view = typed_array_module.typed_array_of(value);
    try testing.expect(typed_array_module.is_valid_integer_index(view, 0));
    try testing.expect(typed_array_module.is_valid_integer_index(view, 3));
    try testing.expect(!typed_array_module.is_valid_integer_index(view, 4));
    try testing.expect(!typed_array_module.is_valid_integer_index(view, -1));
    try testing.expect(!typed_array_module.is_valid_integer_index(view, -0.0));
    try testing.expect(!typed_array_module.is_valid_integer_index(view, 1.5));
    try testing.expect(!typed_array_module.is_valid_integer_index(view, std.math.nan(f64)));
    try testing.expect(!typed_array_module.is_valid_integer_index(view, std.math.inf(f64)));
}

test "a length-tracking view follows its resizable buffer" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, 8, 16, buffer_flag.resizable);
    const value = typed_array_module.create_typed_array(rt, value_module.null_value, .float32, buffer, 4, 99, true);
    const view = typed_array_module.typed_array_of(value);
    try testing.expect(typed_array_module.is_length_tracking(view));
    try testing.expectEqual(@as(u64, 1), typed_array_module.length_of(view));
    buffer_module.set_byte_length(buffer_module.buffer_of(buffer), 16);
    try testing.expectEqual(@as(u64, 3), typed_array_module.length_of(view));
    typed_array_module.store_element_number(view, 2, 1.5);
    try testing.expectEqual(@as(f64, 1.5), typed_array_module.load_element_number(view, 2));
    buffer_module.set_byte_length(buffer_module.buffer_of(buffer), 2);
    try testing.expect(typed_array_module.is_out_of_bounds(view));
    try testing.expectEqual(@as(u64, 0), typed_array_module.length_of(view));
    try testing.expectEqual(@as(u64, 0), typed_array_module.byte_offset_of(view));
}

test "a fixed-length view goes out of bounds when its buffer shrinks or detaches" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, 8, 8, buffer_flag.resizable);
    const value = typed_array_module.create_typed_array(rt, value_module.null_value, .uint32, buffer, 0, 2, false);
    const view = typed_array_module.typed_array_of(value);
    try testing.expect(!typed_array_module.is_out_of_bounds(view));
    buffer_module.set_byte_length(buffer_module.buffer_of(buffer), 6);
    try testing.expect(typed_array_module.is_out_of_bounds(view));
    try testing.expectEqual(@as(u64, 0), typed_array_module.byte_length_of(view));
    buffer_module.set_byte_length(buffer_module.buffer_of(buffer), 8);
    try testing.expectEqual(@as(u64, 2), typed_array_module.length_of(view));
    buffer_module.detach(buffer_module.buffer_of(buffer));
    try testing.expect(typed_array_module.is_out_of_bounds(view));
}

test "canonical_numeric_index accepts index keys, -0 and canonical number strings only" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expectEqual(@as(?f64, 3), typed_array_module.canonical_numeric_index(rt, object.index_key(3)));
    const minus_zero = typed_array_module.canonical_numeric_index(rt, object.key_from_bytes(rt, "-0")).?;
    try testing.expect(minus_zero == 0 and std.math.signbit(minus_zero));
    try testing.expectEqual(@as(?f64, 1.5), typed_array_module.canonical_numeric_index(rt, object.key_from_bytes(rt, "1.5")));
    try testing.expectEqual(@as(?f64, -1), typed_array_module.canonical_numeric_index(rt, object.key_from_bytes(rt, "-1")));
    try testing.expect(std.math.isNan(typed_array_module.canonical_numeric_index(rt, object.key_from_bytes(rt, "NaN")).?));
    try testing.expectEqual(@as(?f64, null), typed_array_module.canonical_numeric_index(rt, object.key_from_bytes(rt, "1.50")));
    try testing.expectEqual(@as(?f64, null), typed_array_module.canonical_numeric_index(rt, object.key_from_bytes(rt, "length")));
    try testing.expectEqual(@as(?f64, null), typed_array_module.canonical_numeric_index(rt, value_module.undefined_value));
}

test "get_element and set_element convert Numbers and answer undefined out of range" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, 2, 2, 0);
    const value = typed_array_module.create_typed_array(rt, value_module.null_value, .uint8_clamped, buffer, 0, 2, false);
    const view = typed_array_module.typed_array_of(value);
    try typed_array_module.set_element(rt, view, 0, value_module.from_number(300));
    try typed_array_module.set_element(rt, view, 5, value_module.from_number(1));
    try testing.expectEqual(@as(f64, 255), value_module.to_number_unchecked(typed_array_module.get_element(rt, view, 0)));
    try testing.expectEqual(value_module.undefined_value, typed_array_module.get_element(rt, view, 2));
}

test "get_element and set_element wrap BigInts to 64 bits" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, 16, 16, 0);
    const signed_value = typed_array_module.create_typed_array(rt, value_module.null_value, .big_int64, buffer, 0, 2, false);
    const unsigned_value = typed_array_module.create_typed_array(rt, value_module.null_value, .big_uint64, buffer, 0, 2, false);
    const signed = typed_array_module.typed_array_of(signed_value);
    const unsigned = typed_array_module.typed_array_of(unsigned_value);
    try typed_array_module.set_element(rt, signed, 0, bigint.from_integer(rt, -1));
    try typed_array_module.set_element(rt, signed, 1, bigint.from_integer(rt, 7));
    try testing.expectEqual(std.math.Order.eq, bigint.compare(typed_array_module.get_element(rt, signed, 0), bigint.from_integer(rt, -1)));
    try testing.expectEqual(std.math.Order.eq, bigint.compare(typed_array_module.get_element(rt, unsigned, 1), bigint.from_integer(rt, 7)));
    const large = typed_array_module.get_element(rt, unsigned, 0);
    try testing.expectEqual(@as(f64, 18446744073709551616.0), bigint.to_number(large));
}

test "object.zig internal methods treat numeric keys of a typed array as its elements" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, 2, 2, 0);
    const value = typed_array_module.create_typed_array(rt, value_module.null_value, .int8, buffer, 0, 2, false);
    const one = object.index_key(1);
    const far = object.index_key(9);
    const minus_zero = object.key_from_bytes(rt, "-0");
    try testing.expect(try object.set(rt, value, one, value_module.from_number(129), value));
    try testing.expectEqual(@as(f64, -127), value_module.to_number_unchecked(try object.get(rt, value, one, value)));
    try testing.expect(try object.set(rt, value, far, value_module.from_number(1), value));
    try testing.expectEqual(value_module.undefined_value, try object.get(rt, value, far, value));
    try testing.expect(try object.has_property(rt, value, one));
    try testing.expect(!try object.has_property(rt, value, minus_zero));
    try testing.expect(!try object.delete(rt, value, one));
    try testing.expect(try object.delete(rt, value, far));
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, value, one, &descriptor));
    try testing.expect(!try object.get_own_property(rt, value, far, &descriptor));
    const plain = object.data_descriptor(value_module.from_number(5), 0x7);
    try testing.expect(try object.define_own_property(rt, value, object.index_key(0), &plain));
    try testing.expectEqual(@as(f64, 5), value_module.to_number_unchecked(try object.get(rt, value, object.index_key(0), value)));
    const frozen = object.data_descriptor(value_module.from_number(5), 0);
    try testing.expect(!try object.define_own_property(rt, value, object.index_key(0), &frozen));
    try testing.expect(!try object.define_own_property(rt, value, far, &plain));
    const keys = try object.own_property_keys(rt, value);
    try testing.expectEqual(@as(u64, 2), keys.count);
}

test "define_own_property refuses each non-element attribute and set defers for another receiver" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    rt.stack_base = test_runtime.stack_base_of_test();
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, 2, 2, 0);
    const value = typed_array_module.create_typed_array(rt, value_module.null_value, .uint8, buffer, 0, 2, false);
    const field = object.descriptor_field;
    const key = object.index_key(0);
    var hidden: object.PropertyDescriptor = .{ .fields = field.has_configurable | field.configurable | field.has_enumerable };
    try testing.expect(!try object.define_own_property(rt, value, key, &hidden));
    var accessor: object.PropertyDescriptor = .{ .fields = field.has_get };
    try testing.expect(!try object.define_own_property(rt, value, key, &accessor));
    var fixed: object.PropertyDescriptor = .{ .fields = field.has_writable };
    try testing.expect(!try object.define_own_property(rt, value, key, &fixed));
    var nothing: object.PropertyDescriptor = .{};
    try testing.expect(try object.define_own_property(rt, value, key, &nothing));
    // Another receiver: a valid index leaves [[Set]] to the ordinary algorithm, an invalid one is a no-op.
    const receiver = object.create_plain_object(rt);
    try testing.expectEqual(@as(?bool, null), try typed_array_module.set(rt, value, key, value_module.from_number(1), receiver));
    try testing.expectEqual(@as(?bool, true), try typed_array_module.set(rt, value, object.index_key(5), value_module.from_number(1), receiver));
    try testing.expectEqual(@as(?bool, null), try typed_array_module.set(rt, value, object.key_from_bytes(rt, "name"), value_module.from_number(1), receiver));
}

test "is_fixed_length and prevent_extensions refuse a view whose length can change" {
    var platform: platform_module.Platform = undefined;
    const rt = value_array_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const fixed_buffer = try buffer_module.create_buffer(rt, value_module.null_value, 8, 8, 0);
    const fixed = typed_array_module.create_typed_array(rt, value_module.null_value, .uint8, fixed_buffer, 0, 8, false);
    try testing.expect(typed_array_module.is_fixed_length(typed_array_module.typed_array_of(fixed)));
    try testing.expect(try object.prevent_extensions(rt, fixed));
    const resizable = try buffer_module.create_buffer(rt, value_module.null_value, 8, 16, buffer_flag.resizable);
    const set_length = typed_array_module.create_typed_array(rt, value_module.null_value, .uint8, resizable, 0, 0, false);
    try testing.expect(!typed_array_module.is_fixed_length(typed_array_module.typed_array_of(set_length)));
    try testing.expect(!try object.prevent_extensions(rt, set_length));
    try testing.expect(try object.is_extensible(rt, set_length));
    const tracking = typed_array_module.create_typed_array(rt, value_module.null_value, .uint8, resizable, 0, 0, true);
    try testing.expect(!typed_array_module.is_fixed_length(typed_array_module.typed_array_of(tracking)));
    const growable = try buffer_module.create_buffer(rt, value_module.null_value, 8, 16, buffer_flag.resizable | buffer_flag.shared);
    const shared_view = typed_array_module.create_typed_array(rt, value_module.null_value, .uint8, growable, 0, 4, false);
    try testing.expect(typed_array_module.is_fixed_length(typed_array_module.typed_array_of(shared_view)));
}
