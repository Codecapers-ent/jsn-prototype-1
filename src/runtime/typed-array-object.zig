//
// TypedArray objects (ECMA-262 2025 clause 23.2 and the integer-indexed exotic object of 10.4.5):
// the object layout, creation over a buffer, IsTypedArrayOutOfBounds and TypedArrayLength for views
// on resizable buffers, and reading and writing elements as raw bits or Numbers. A length-tracking
// view (created on a resizable buffer without a length) follows the buffer's byte length.
//

const std = @import("std");
const bigint = @import("bigint.zig");
const buffer_module = @import("typed-array-buffer.zig");
const elements = @import("typed-array-elements.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const conversions = @import("conversions.zig");
const number_format = @import("number-format.zig");
const primitive = @import("builtins/primitive.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const ArrayBufferObject = buffer_module.ArrayBufferObject;
const ElementType = elements.ElementType;
const KeyList = object.KeyList;
const Object = object_layout.Object;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// The bits of a TypedArrayObject's flags.
//
pub const typed_array_flag = struct {
    //
    // [[ArrayLength]] is auto: the view tracks the length of its resizable buffer.
    //
    pub const length_tracking: u64 = 1 << 0;
};

//
// A TypedArray object.
//
pub const TypedArrayObject = extern struct {
    object: Object,

    //
    // [[ViewedArrayBuffer]]: an ArrayBuffer or SharedArrayBuffer object value.
    //
    buffer: Value,

    //
    // [[ByteOffset]].
    //
    byte_offset: u64,

    //
    // [[ArrayLength]] in elements; unused when the view is length-tracking.
    //
    array_length: u64,

    //
    // The typed_array_flag bits.
    //
    flags: u64,

    //
    // [[TypedArrayName]] as an ElementType.
    //
    element_type: u64,
};

//
// Returns the TypedArray object of a value whose class is typed_array.
//
pub fn typed_array_of(value: Value) *TypedArrayObject {
    assert(object_layout.class_of(value) == .typed_array);
    return @ptrCast(@alignCast(object_layout.object_of(value)));
}

//
// Allocates a TypedArray over `buffer` (an array_buffer value). When `length_tracking` is set,
// `array_length` is ignored.
//
pub fn create_typed_array(
    rt: *Runtime,
    prototype: Value,
    element_type: ElementType,
    buffer: Value,
    byte_offset: u64,
    array_length: u64,
    length_tracking: bool,
) Value {
    assert(object_layout.class_of(buffer) == .array_buffer);
    assert(byte_offset % elements.element_size(element_type) == 0);
    const typed_array = object.allocate_object(rt, TypedArrayObject, .typed_array, prototype);
    typed_array.buffer = buffer;
    typed_array.byte_offset = byte_offset;
    typed_array.array_length = array_length;
    typed_array.flags = 0;
    if (length_tracking) {
        typed_array.flags = typed_array_flag.length_tracking;
        typed_array.array_length = 0;
    }
    typed_array.element_type = @intFromEnum(element_type);
    return value_module.from_pointer(value_module.tag_object, @intFromPtr(typed_array));
}

//
// Returns the element type of a TypedArray.
//
pub fn element_type_of(typed_array: *const TypedArrayObject) ElementType {
    return @enumFromInt(typed_array.element_type);
}

//
// Returns the buffer object a TypedArray views.
//
pub fn viewed_buffer(typed_array: *const TypedArrayObject) *ArrayBufferObject {
    return buffer_module.buffer_of(typed_array.buffer);
}

//
// Returns whether a TypedArray tracks its buffer's length.
//
pub fn is_length_tracking(typed_array: *const TypedArrayObject) bool {
    return typed_array.flags & typed_array_flag.length_tracking != 0;
}

//
// IsTypedArrayFixedLength: the view has a set length over a buffer that can't shrink, which is
// a fixed-length or a shared one.
//
pub fn is_fixed_length(typed_array: *const TypedArrayObject) bool {
    if (is_length_tracking(typed_array)) {
        return false;
    }
    const buffer = viewed_buffer(typed_array);
    return !buffer_module.is_resizable(buffer) or buffer_module.is_shared(buffer);
}

//
// IsTypedArrayOutOfBounds: the buffer is detached, or the view no longer fits in its bytes.
//
pub fn is_out_of_bounds(typed_array: *const TypedArrayObject) bool {
    const buffer = viewed_buffer(typed_array);
    if (buffer_module.is_detached(buffer)) {
        return true;
    }
    const buffer_length = buffer.byte_length;
    const start = typed_array.byte_offset;
    if (start > buffer_length) {
        return true;
    }
    if (is_length_tracking(typed_array)) {
        return false;
    }
    const size = elements.element_size(element_type_of(typed_array));
    return start + typed_array.array_length * size > buffer_length;
}

//
// TypedArrayLength, or 0 when the view is out of bounds (as the length getter answers).
//
pub fn length_of(typed_array: *const TypedArrayObject) u64 {
    if (is_out_of_bounds(typed_array)) {
        return 0;
    }
    if (!is_length_tracking(typed_array)) {
        return typed_array.array_length;
    }
    const size = elements.element_size(element_type_of(typed_array));
    return (viewed_buffer(typed_array).byte_length - typed_array.byte_offset) / size;
}

//
// TypedArrayByteLength, or 0 when the view is out of bounds.
//
pub fn byte_length_of(typed_array: *const TypedArrayObject) u64 {
    return length_of(typed_array) * elements.element_size(element_type_of(typed_array));
}

//
// The byteOffset getter: [[ByteOffset]], or 0 when the view is out of bounds.
//
pub fn byte_offset_of(typed_array: *const TypedArrayObject) u64 {
    if (is_out_of_bounds(typed_array)) {
        return 0;
    }
    return typed_array.byte_offset;
}

//
// IsValidIntegerIndex: `index` is an integral Number other than -0 below the current length.
//
pub fn is_valid_integer_index(typed_array: *const TypedArrayObject, index: f64) bool {
    if (std.math.isNan(index) or std.math.isInf(index)) {
        return false;
    }
    if (@trunc(index) != index) {
        return false;
    }
    if (index == 0 and std.math.signbit(index)) {
        return false;
    }
    if (index < 0) {
        return false;
    }
    return index < @as(f64, @floatFromInt(length_of(typed_array)));
}

//
// Returns the bytes of element `index`, which must be a valid integer index.
//
fn element_bytes(typed_array: *const TypedArrayObject, index: u64) []u8 {
    assert(index < length_of(typed_array));
    const size = elements.element_size(element_type_of(typed_array));
    const bytes = buffer_module.bytes_of(viewed_buffer(typed_array));
    const start = typed_array.byte_offset + index * size;
    return bytes[start .. start + size];
}

//
// Reads element `index` as raw bits in little-endian order (GetValueFromBuffer before
// RawBytesToNumeric).
//
pub fn load_element_bits(typed_array: *const TypedArrayObject, index: u64) u64 {
    return elements.load_bits(element_type_of(typed_array), element_bytes(typed_array, index), true);
}

//
// Writes raw bits to element `index` (SetValueInBuffer after NumericToRawBytes).
//
pub fn store_element_bits(typed_array: *const TypedArrayObject, index: u64, bits: u64) void {
    elements.store_bits(element_type_of(typed_array), element_bytes(typed_array, index), bits, true);
}

//
// Reads element `index` of a TypedArray of a Number element type as a Number.
//
pub fn load_element_number(typed_array: *const TypedArrayObject, index: u64) f64 {
    const element_type = element_type_of(typed_array);
    assert(!elements.is_bigint_type(element_type));
    return elements.bits_to_number(element_type, load_element_bits(typed_array, index));
}

//
// Writes Number `number` (already converted with ToNumber) to element `index` of a TypedArray of a
// Number element type.
//
pub fn store_element_number(typed_array: *const TypedArrayObject, index: u64, number: f64) void {
    const element_type = element_type_of(typed_array);
    assert(!elements.is_bigint_type(element_type));
    store_element_bits(typed_array, index, elements.number_to_bits(element_type, number));
}

//
// CanonicalNumericIndexString applied to a property key: the Number of an index key, or of a string
// key that is "-0" or the ToString of its own ToNumber; null for other strings and for symbols.
//
pub fn canonical_numeric_index(rt: *Runtime, key: Value) ?f64 {
    if (value_module.is_number(key)) {
        return value_module.to_number_unchecked(key);
    }
    if (!value_module.is_string(key)) {
        return null;
    }
    if (string.equals_latin1(rt, key, "-0")) {
        return -0.0;
    }
    const number = number_format.string_to_number(rt, key);
    if (!string.equals(rt, number_format.number_to_string(rt, number), key)) {
        return null;
    }
    return number;
}

//
// TypedArrayGetElement: the element at `index` as a Number or BigInt, or undefined when `index` is
// not a valid integer index.
//
pub fn get_element(rt: *Runtime, typed_array: *const TypedArrayObject, index: f64) Value {
    if (!is_valid_integer_index(typed_array, index)) {
        return value_module.undefined_value;
    }
    const position: u64 = @intFromFloat(index);
    const bits = load_element_bits(typed_array, position);
    switch (element_type_of(typed_array)) {
        .big_int64 => return bigint.from_integer(rt, elements.bits_to_int64(bits)),
        .big_uint64 => {
            if (bits <= std.math.maxInt(i64)) {
                return bigint.from_integer(rt, @intCast(bits));
            }
            const limbs = [_]std.math.big.Limb{@intCast(bits)};
            return bigint.create_from_const(rt, .{ .limbs = &limbs, .positive = true });
        },
        else => return value_module.from_number(load_element_number(typed_array, position)),
    }
}

//
// Converts `value` to an element of `typed_array` (ToBigInt then BigInt::asUintN(64), or ToNumber
// then NumericToRawBytes) and returns its raw bits; this may call into JavaScript.
//
pub fn convert_element(rt: *Runtime, typed_array: *const TypedArrayObject, value: Value) Thrown!u64 {
    const element_type = element_type_of(typed_array);
    if (!elements.is_bigint_type(element_type)) {
        const number = try conversions.to_number(rt, value);
        return elements.number_to_bits(element_type, number);
    }
    const big_value = try primitive.to_bigint(rt, value);
    const number = bigint.const_of(big_value);
    var low: u64 = 0;
    if (number.limbs.len > 0) {
        low = @truncate(number.limbs[0]);
    }
    if (!number.positive) {
        low = 0 -% low;
    }
    return low;
}

//
// TypedArraySetElement: converts `value`, then stores it when `index` is still a valid integer
// index (the conversion may have shrunk or detached the buffer).
//
pub fn set_element(rt: *Runtime, typed_array: *const TypedArrayObject, index: f64, value: Value) Thrown!void {
    const bits = try convert_element(rt, typed_array, value);
    if (!is_valid_integer_index(typed_array, index)) {
        return;
    }
    store_element_bits(typed_array, @intFromFloat(index), bits);
}

//
// The integer-indexed exotic object's internal methods (10.4.5) for numeric keys. Each returns null
// when the key is not a canonical numeric string, so the caller goes on with the ordinary method.
//

//
// [[GetOwnProperty]]: a valid index is a writable, enumerable, configurable data property.
//
pub fn get_own_property(rt: *Runtime, value: Value, key: Value, descriptor: *PropertyDescriptor) ?bool {
    const index = canonical_numeric_index(rt, key) orelse return null;
    const typed_array = typed_array_of(value);
    if (!is_valid_integer_index(typed_array, index)) {
        return false;
    }
    const attributes = property_table.attribute.writable | property_table.attribute.enumerable |
        property_table.attribute.configurable;
    descriptor.* = object.data_descriptor(get_element(rt, typed_array, index), attributes);
    return true;
}

//
// [[HasProperty]]: a numeric key never reaches the prototype chain.
//
pub fn has_property(rt: *Runtime, value: Value, key: Value) ?bool {
    const index = canonical_numeric_index(rt, key) orelse return null;
    return is_valid_integer_index(typed_array_of(value), index);
}

//
// [[DefineOwnProperty]]: only a writable, enumerable, configurable data property at a valid index.
//
pub fn define_own_property(rt: *Runtime, value: Value, key: Value, descriptor: *const PropertyDescriptor) Thrown!?bool {
    const index = canonical_numeric_index(rt, key) orelse return null;
    const typed_array = typed_array_of(value);
    if (!is_valid_integer_index(typed_array, index)) {
        return false;
    }
    const field = object.descriptor_field;
    const fields = descriptor.fields;
    if (fields & field.has_configurable != 0 and fields & field.configurable == 0) {
        return false;
    }
    if (fields & field.has_enumerable != 0 and fields & field.enumerable == 0) {
        return false;
    }
    if (object.is_accessor_descriptor(descriptor)) {
        return false;
    }
    if (fields & field.has_writable != 0 and fields & field.writable == 0) {
        return false;
    }
    if (fields & field.has_value != 0) {
        try set_element(rt, typed_array, index, descriptor.value);
    }
    return true;
}

//
// [[Get]]: the element, or undefined for an invalid numeric key.
//
pub fn get(rt: *Runtime, value: Value, key: Value) ?Value {
    const index = canonical_numeric_index(rt, key) orelse return null;
    return get_element(rt, typed_array_of(value), index);
}

//
// [[Set]]: writes the element when the receiver is the typed array itself; an invalid numeric key
// succeeds without writing. Null also when the ordinary [[Set]] must run for another receiver.
//
pub fn set(rt: *Runtime, value: Value, key: Value, element: Value, receiver: Value) Thrown!?bool {
    const index = canonical_numeric_index(rt, key) orelse return null;
    const typed_array = typed_array_of(value);
    if (value == receiver) {
        try set_element(rt, typed_array, index, element);
        return true;
    }
    if (!is_valid_integer_index(typed_array, index)) {
        return true;
    }
    return null;
}

//
// [[Delete]]: a valid index cannot be deleted; an invalid numeric key can.
//
pub fn delete(rt: *Runtime, value: Value, key: Value) ?bool {
    const index = canonical_numeric_index(rt, key) orelse return null;
    return !is_valid_integer_index(typed_array_of(value), index);
}

//
// [[OwnPropertyKeys]] first part: the index keys of every element in ascending order.
//
pub fn append_element_keys(rt: *Runtime, value: Value, list: *KeyList) void {
    const length = length_of(typed_array_of(value));
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        object.append_key(rt, list, object.key_from_number(rt, @floatFromInt(index)));
    }
}

test {
    _ = @import("typed-array-object.test.zig");
}
