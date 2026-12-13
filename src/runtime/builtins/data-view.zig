//
// Built-in area: data-view (ECMA-262 2025 clause 25.3). Installs the DataView constructor and
// prototype: the buffer, byteLength and byteOffset getters, get/set for every element type with
// an optional littleEndian flag, and @@toStringTag. A view made on a resizable buffer without a
// byteLength tracks the buffer's length. The storage and the raw-byte conversions come from
// typed-array-buffer.zig and typed-array-elements.zig.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const elements = @import("../typed-array-elements.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const primitive = @import("primitive.zig");
const runtime_state = @import("../runtime-state.zig");
const typed_arrays = @import("typed-arrays.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const ArrayBufferObject = buffer_module.ArrayBufferObject;
const ElementType = elements.ElementType;
const NativeCall = define.NativeCall;
const Object = object_layout.Object;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// The bits of a DataViewObject's flags.
//
pub const data_view_flag = struct {
    //
    // [[ByteLength]] is auto: the view tracks the length of its resizable buffer.
    //
    pub const length_tracking: u64 = 1 << 0;
};

//
// A DataView object.
//
pub const DataViewObject = extern struct {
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
    // [[ByteLength]]; unused when the view is length-tracking.
    //
    byte_length: u64,

    //
    // The data_view_flag bits.
    //
    flags: u64,
};

//
// Installs this area's built-ins on the realm and the global object.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const global = runtime_state.intrinsic(rt, .global_object);

    const prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .data_view_prototype, prototype);
    const constructor = define.create_constructor(rt, data_view_constructor, "DataView", 1, prototype, 0);
    define.define_getter(rt, prototype, define.key_of(rt, "buffer"), buffer_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "byteLength"), byte_length_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "byteOffset"), byte_offset_getter, null);
    inline for (accessors) |accessor| {
        _ = define.define_method(rt, prototype, "get" ++ accessor.name, view_getter(accessor.element_type), 1);
        _ = define.define_method(rt, prototype, "set" ++ accessor.name, view_setter(accessor.element_type), 2);
    }
    define.define_string_tag(rt, prototype, "DataView");
    define.define_value(rt, global, "DataView", constructor, typed_arrays.property_attributes);
}

//
// The get/set method pairs in the order of the specification: the name after get/set and the
// element type.
//
const Accessor = struct { name: []const u8, element_type: ElementType };
const accessors = [_]Accessor{
    .{ .name = "BigInt64", .element_type = .big_int64 },
    .{ .name = "BigUint64", .element_type = .big_uint64 },
    .{ .name = "Float16", .element_type = .float16 },
    .{ .name = "Float32", .element_type = .float32 },
    .{ .name = "Float64", .element_type = .float64 },
    .{ .name = "Int8", .element_type = .int8 },
    .{ .name = "Int16", .element_type = .int16 },
    .{ .name = "Int32", .element_type = .int32 },
    .{ .name = "Uint8", .element_type = .uint8 },
    .{ .name = "Uint16", .element_type = .uint16 },
    .{ .name = "Uint32", .element_type = .uint32 },
};

//
// Returns the DataView object of a value whose class is data_view.
//
pub fn data_view_of(value: Value) *DataViewObject {
    assert(object_layout.class_of(value) == .data_view);
    return @ptrCast(@alignCast(object_layout.object_of(value)));
}

//
// Returns the buffer object a DataView views.
//
pub fn viewed_buffer(view: *const DataViewObject) *ArrayBufferObject {
    return buffer_module.buffer_of(view.buffer);
}

//
// Returns whether a DataView tracks its buffer's length.
//
pub fn is_length_tracking(view: *const DataViewObject) bool {
    return view.flags & data_view_flag.length_tracking != 0;
}

//
// IsViewOutOfBounds: the buffer is detached, or the view no longer fits in it.
//
pub fn is_out_of_bounds(view: *const DataViewObject) bool {
    const buffer = viewed_buffer(view);
    if (buffer_module.is_detached(buffer)) {
        return true;
    }
    const buffer_length = buffer.byte_length;
    if (view.byte_offset > buffer_length) {
        return true;
    }
    if (is_length_tracking(view)) {
        return false;
    }
    return view.byte_offset + view.byte_length > buffer_length;
}

//
// GetViewByteLength of a view that is not out of bounds.
//
pub fn view_byte_length(view: *const DataViewObject) u64 {
    assert(!is_out_of_bounds(view));
    if (is_length_tracking(view)) {
        return viewed_buffer(view).byte_length - view.byte_offset;
    }
    return view.byte_length;
}

//
// Allocates a DataView over `buffer` (an array_buffer value) with no checks; when
// `length_tracking` is set, `byte_length` is ignored.
//
pub fn create_data_view(
    rt: *Runtime,
    prototype: Value,
    buffer: Value,
    byte_offset: u64,
    byte_length: u64,
    length_tracking: bool,
) Value {
    assert(object_layout.class_of(buffer) == .array_buffer);
    const view = object.allocate_object(rt, DataViewObject, .data_view, prototype);
    view.buffer = buffer;
    view.byte_offset = byte_offset;
    view.byte_length = byte_length;
    view.flags = 0;
    if (length_tracking) {
        view.flags = data_view_flag.length_tracking;
        view.byte_length = 0;
    }
    return value_module.from_pointer(value_module.tag_object, @intFromPtr(view));
}

//
// ToIndex(value) with the RangeError message `message`.
//
fn to_index(rt: *Runtime, value: Value, message: []const u8) Thrown!u64 {
    if (value == undefined_value) {
        return 0;
    }
    const integer = try conversions.to_integer_or_infinity(rt, value);
    if (integer < 0 or integer > 9007199254740991.0) {
        return errors.throw_range_error(rt, message);
    }
    return @intFromFloat(integer);
}

//
// new DataView(buffer, byteOffset, byteLength) (25.3.2.1).
//
pub fn data_view_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return errors.throw_type_error(rt, "Constructor DataView requires 'new'");
    }
    const buffer_value = argument(call, 0);
    if (!value_module.is_object(buffer_value) or object_layout.class_of(buffer_value) != .array_buffer) {
        return errors.throw_type_error(rt, "First argument to DataView constructor must be an ArrayBuffer");
    }
    const buffer = buffer_module.buffer_of(buffer_value);
    const offset = try to_index(rt, argument(call, 1), "Start offset is outside the bounds of the buffer");
    if (buffer_module.is_detached(buffer)) {
        return errors.throw_type_error(rt, "Cannot perform DataView constructor on a detached ArrayBuffer");
    }
    if (offset > buffer.byte_length) {
        return errors.throw_range_error(rt, "Start offset is outside the bounds of the buffer");
    }
    const length_value = argument(call, 2);
    var length_tracking = false;
    var view_length: u64 = 0;
    if (length_value == undefined_value) {
        if (buffer_module.is_resizable(buffer)) {
            length_tracking = true;
        } else {
            view_length = buffer.byte_length - offset;
        }
    } else {
        view_length = try to_index(rt, length_value, "Invalid DataView length");
        if (offset + view_length > buffer.byte_length) {
            return errors.throw_range_error(rt, "Invalid DataView length");
        }
    }
    const prototype = try function.prototype_from_constructor(rt, call.new_target, .data_view_prototype);
    // Reading the prototype may have run JavaScript that detached or shrank the buffer.
    if (buffer_module.is_detached(buffer)) {
        return errors.throw_type_error(rt, "Cannot perform DataView constructor on a detached ArrayBuffer");
    }
    if (offset > buffer.byte_length) {
        return errors.throw_range_error(rt, "Start offset is outside the bounds of the buffer");
    }
    if (length_value != undefined_value and offset + view_length > buffer.byte_length) {
        return errors.throw_range_error(rt, "Invalid DataView length");
    }
    return create_data_view(rt, prototype, buffer_value, offset, view_length, length_tracking);
}

//
// Returns `this` as a DataView, else throws TypeError naming the method.
//
fn this_view(rt: *Runtime, this: Value) Thrown!*DataViewObject {
    if (value_module.is_object(this) and object_layout.class_of(this) == .data_view) {
        return data_view_of(this);
    }
    return errors.throw_type_error(rt, "Receiver is not a DataView");
}

//
// get DataView.prototype.buffer.
//
pub fn buffer_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const view = try this_view(rt, call.this);
    return view.buffer;
}

//
// get DataView.prototype.byteLength: TypeError when the view is out of bounds.
//
pub fn byte_length_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const view = try this_view(rt, call.this);
    if (is_out_of_bounds(view)) {
        return errors.throw_type_error(rt, "Cannot perform DataView.prototype.byteLength on a detached or out-of-bounds DataView");
    }
    return value_module.from_number(@floatFromInt(view_byte_length(view)));
}

//
// get DataView.prototype.byteOffset: TypeError when the view is out of bounds.
//
pub fn byte_offset_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const view = try this_view(rt, call.this);
    if (is_out_of_bounds(view)) {
        return errors.throw_type_error(rt, "Cannot perform DataView.prototype.byteOffset on a detached or out-of-bounds DataView");
    }
    return value_module.from_number(@floatFromInt(view.byte_offset));
}

//
// The checks shared by GetViewValue and SetViewValue after the conversions: the bytes of the
// element at `index`, TypeError when the view is out of bounds, RangeError when the element does
// not fit in the view.
//
fn element_bytes(rt: *Runtime, view: *const DataViewObject, index: u64, element_type: ElementType) Thrown![]u8 {
    if (is_out_of_bounds(view)) {
        return errors.throw_type_error(rt, "Cannot perform DataView access on a detached or out-of-bounds DataView");
    }
    const size = elements.element_size(element_type);
    if (index > view_byte_length(view) or view_byte_length(view) - index < size) {
        return errors.throw_range_error(rt, "Offset is outside the bounds of the DataView");
    }
    const start = view.byte_offset + index;
    return buffer_module.bytes_of(viewed_buffer(view))[start .. start + size];
}

//
// RawBytesToNumeric for raw bits of `element_type`: a Number, or a BigInt for the BigInt types.
//
pub fn bits_to_value(rt: *Runtime, element_type: ElementType, bits: u64) Value {
    switch (element_type) {
        .big_int64 => return bigint.from_integer(rt, elements.bits_to_int64(bits)),
        .big_uint64 => {
            if (bits <= std.math.maxInt(i64)) {
                return bigint.from_integer(rt, @intCast(bits));
            }
            const limbs = [_]std.math.big.Limb{@intCast(bits)};
            return bigint.create_from_const(rt, .{ .limbs = &limbs, .positive = true });
        },
        else => return value_module.from_number(elements.bits_to_number(element_type, bits)),
    }
}

//
// ToBigInt or ToNumber of `value` followed by NumericToRawBytes for `element_type`; may call into
// JavaScript.
//
pub fn value_to_bits(rt: *Runtime, element_type: ElementType, value: Value) Thrown!u64 {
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
// GetViewValue (25.3.1.5).
//
pub fn get_view_value(rt: *Runtime, call: *const NativeCall, element_type: ElementType) Thrown!Value {
    const view = try this_view(rt, call.this);
    const index = try to_index(rt, argument(call, 0), "Offset is outside the bounds of the DataView");
    const little_endian = conversions.to_boolean(argument(call, 1));
    const bytes = try element_bytes(rt, view, index, element_type);
    return bits_to_value(rt, element_type, elements.load_bits(element_type, bytes, little_endian));
}

//
// SetViewValue (25.3.1.6).
//
pub fn set_view_value(rt: *Runtime, call: *const NativeCall, element_type: ElementType) Thrown!Value {
    const view = try this_view(rt, call.this);
    const index = try to_index(rt, argument(call, 0), "Offset is outside the bounds of the DataView");
    const bits = try value_to_bits(rt, element_type, argument(call, 1));
    const little_endian = conversions.to_boolean(argument(call, 2));
    const bytes = try element_bytes(rt, view, index, element_type);
    elements.store_bits(element_type, bytes, bits, little_endian);
    return undefined_value;
}

//
// The native function of DataView.prototype.get<Type>.
//
fn view_getter(comptime element_type: ElementType) define.NativeBody {
    return struct {
        fn call(rt: *Runtime, native_call: *const NativeCall) Thrown!Value {
            return get_view_value(rt, native_call, element_type);
        }
    }.call;
}

//
// The native function of DataView.prototype.set<Type>.
//
fn view_setter(comptime element_type: ElementType) define.NativeBody {
    return struct {
        fn call(rt: *Runtime, native_call: *const NativeCall) Thrown!Value {
            return set_view_value(rt, native_call, element_type);
        }
    }.call;
}

test {
    _ = @import("data-view.test.zig");
}
