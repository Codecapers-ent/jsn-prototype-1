//
// Built-in area: typed-arrays (ECMA-262 2025 clauses 25.1 and 25.2). Installs ArrayBuffer and
// SharedArrayBuffer: constructors, isView, the length getters, slice, resize/grow and transfer.
// The storage lives in typed-array-buffer.zig and the element conversions in
// typed-array-elements.zig. Typed arrays, DataView and Atomics are not installed yet.
//

const std = @import("std");
const buffer_module = @import("../typed-array-buffer.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const ArrayBufferObject = buffer_module.ArrayBufferObject;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const buffer_flag = buffer_module.buffer_flag;
const undefined_value = value_module.undefined_value;

//
// Installs this area's built-ins on the realm and the global object.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const global = runtime_state.intrinsic(rt, .global_object);

    const prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .array_buffer_prototype, prototype);
    const constructor = define.create_constructor(rt, array_buffer_constructor, "ArrayBuffer", 1, prototype, 0);
    _ = define.define_method(rt, constructor, "isView", is_view, 1);
    define.define_getter(rt, prototype, define.key_of(rt, "byteLength"), byte_length_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "maxByteLength"), max_byte_length_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "resizable"), resizable_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "detached"), detached_getter, null);
    _ = define.define_method(rt, prototype, "slice", slice, 2);
    _ = define.define_method(rt, prototype, "resize", resize, 1);
    _ = define.define_method(rt, prototype, "transfer", transfer, 0);
    _ = define.define_method(rt, prototype, "transferToFixedLength", transfer_to_fixed_length, 0);
    define.define_string_tag(rt, prototype, "ArrayBuffer");
    define.define_value(rt, global, "ArrayBuffer", constructor, property_attributes);

    const shared_prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .shared_array_buffer_prototype, shared_prototype);
    const shared = define.create_constructor(rt, shared_constructor, "SharedArrayBuffer", 1, shared_prototype, 0);
    define.define_getter(rt, shared_prototype, define.key_of(rt, "byteLength"), shared_byte_length_getter, null);
    define.define_getter(rt, shared_prototype, define.key_of(rt, "maxByteLength"), shared_max_byte_length_getter, null);
    define.define_getter(rt, shared_prototype, define.key_of(rt, "growable"), growable_getter, null);
    _ = define.define_method(rt, shared_prototype, "slice", shared_slice, 2);
    _ = define.define_method(rt, shared_prototype, "grow", grow, 1);
    define.define_string_tag(rt, shared_prototype, "SharedArrayBuffer");
    define.define_value(rt, global, "SharedArrayBuffer", shared, property_attributes);
}

//
// The attributes of a global constructor property: writable and configurable.
//
pub const property_attributes: u64 = @import("../property-table.zig").attribute.writable |
    @import("../property-table.zig").attribute.configurable;

//
// ToIndex(value): an integer in 0 to 2^53 - 1, else RangeError.
//
pub fn to_index(rt: *Runtime, value: Value) Thrown!u64 {
    if (value == undefined_value) {
        return 0;
    }
    const integer = try conversions.to_integer_or_infinity(rt, value);
    if (integer < 0 or integer > 9007199254740991.0) {
        return errors.throw_range_error(rt, "Invalid array buffer length");
    }
    return @intFromFloat(integer);
}

//
// Shared steps of both constructors: requires new, reads maxByteLength from the options and
// allocates the buffer with the prototype from new.target.
//
pub fn construct_buffer(rt: *Runtime, call: *const NativeCall, shared: bool) Thrown!Value {
    var name: []const u8 = "Constructor ArrayBuffer requires 'new'";
    var default: runtime_state.Intrinsic = .array_buffer_prototype;
    var flags: u64 = 0;
    if (shared) {
        name = "Constructor SharedArrayBuffer requires 'new'";
        default = .shared_array_buffer_prototype;
        flags = buffer_flag.shared;
    }
    if (call.new_target == undefined_value) {
        return errors.throw_type_error(rt, name);
    }
    const byte_length = try to_index(rt, argument(call, 0));
    var max_byte_length = byte_length;
    const options = argument(call, 1);
    if (value_module.is_object(options)) {
        const max_value = try object.get_property(rt, options, define.key_of(rt, "maxByteLength"));
        if (max_value != undefined_value) {
            max_byte_length = try to_index(rt, max_value);
            if (byte_length > max_byte_length) {
                return errors.throw_range_error(rt, "Invalid array buffer max length");
            }
            flags |= buffer_flag.resizable;
        }
    }
    const prototype = try function.prototype_from_constructor(rt, call.new_target, default);
    return buffer_module.create_buffer(rt, prototype, byte_length, max_byte_length, flags);
}

//
// new ArrayBuffer(length, options).
//
pub fn array_buffer_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return construct_buffer(rt, call, false);
}

//
// new SharedArrayBuffer(length, options).
//
pub fn shared_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return construct_buffer(rt, call, true);
}

//
// ArrayBuffer.isView(argument): whether it is a typed array or a DataView.
//
pub fn is_view(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const candidate = argument(call, 0);
    if (!value_module.is_object(candidate)) {
        return value_module.from_boolean(false);
    }
    const class = object_layout.class_of(candidate);
    return value_module.from_boolean(class == .typed_array or class == .data_view);
}

//
// Returns `this` as a buffer of the wanted kind (shared or not), else throws TypeError naming
// the method.
//
pub fn this_buffer(rt: *Runtime, this: Value, shared: bool, method: []const u8) Thrown!*ArrayBufferObject {
    if (value_module.is_object(this) and object_layout.class_of(this) == .array_buffer) {
        const buffer = buffer_module.buffer_of(this);
        if (buffer_module.is_shared(buffer) == shared) {
            return buffer;
        }
    }
    _ = method;
    if (shared) {
        return errors.throw_type_error(rt, "Receiver is not a SharedArrayBuffer");
    }
    return errors.throw_type_error(rt, "Receiver is not an ArrayBuffer");
}

//
// get ArrayBuffer.prototype.byteLength.
//
pub fn byte_length_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, false, "byteLength");
    return value_module.from_number(@floatFromInt(buffer.byte_length));
}

//
// get ArrayBuffer.prototype.maxByteLength.
//
pub fn max_byte_length_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, false, "maxByteLength");
    return value_module.from_number(@floatFromInt(buffer.max_byte_length));
}

//
// get ArrayBuffer.prototype.resizable.
//
pub fn resizable_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, false, "resizable");
    return value_module.from_boolean(buffer_module.is_resizable(buffer));
}

//
// get ArrayBuffer.prototype.detached.
//
pub fn detached_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, false, "detached");
    return value_module.from_boolean(buffer_module.is_detached(buffer));
}

//
// get SharedArrayBuffer.prototype.byteLength.
//
pub fn shared_byte_length_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, true, "byteLength");
    return value_module.from_number(@floatFromInt(buffer.byte_length));
}

//
// get SharedArrayBuffer.prototype.maxByteLength.
//
pub fn shared_max_byte_length_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, true, "maxByteLength");
    return value_module.from_number(@floatFromInt(buffer.max_byte_length));
}

//
// get SharedArrayBuffer.prototype.growable.
//
pub fn growable_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, true, "growable");
    return value_module.from_boolean(buffer_module.is_resizable(buffer));
}

//
// Returns the relative index `value` (ToIntegerOrInfinity, negative counts from the end) clamped
// to 0..length; undefined gives `default`.
//
pub fn relative_index(rt: *Runtime, value: Value, length: u64, default: u64) Thrown!u64 {
    if (value == undefined_value) {
        return default;
    }
    const integer = try conversions.to_integer_or_infinity(rt, value);
    const size: f64 = @floatFromInt(length);
    if (integer < 0) {
        return @intFromFloat(@max(size + integer, 0));
    }
    return @intFromFloat(@min(integer, size));
}

//
// Shared steps of both slice methods: a new buffer of the same kind holding bytes start..end.
// The species constructor is not consulted yet: the result always has the intrinsic prototype.
//
pub fn slice_buffer(rt: *Runtime, call: *const NativeCall, shared: bool) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, shared, "slice");
    if (buffer_module.is_detached(buffer)) {
        return errors.throw_type_error(rt, "Cannot perform ArrayBuffer.prototype.slice on a detached ArrayBuffer");
    }
    const length = buffer.byte_length;
    const first = try relative_index(rt, argument(call, 0), length, 0);
    const final = try relative_index(rt, argument(call, 1), length, length);
    var count: u64 = 0;
    if (final > first) {
        count = final - first;
    }
    var default: runtime_state.Intrinsic = .array_buffer_prototype;
    var flags: u64 = 0;
    if (shared) {
        default = .shared_array_buffer_prototype;
        flags = buffer_flag.shared;
    }
    const result = try buffer_module.create_buffer(rt, runtime_state.intrinsic(rt, default), count, count, flags);
    if (buffer_module.is_detached(buffer)) {
        return errors.throw_type_error(rt, "Cannot perform ArrayBuffer.prototype.slice on a detached ArrayBuffer");
    }
    const source = buffer_module.bytes_of(buffer);
    const available = @min(first + count, source.len) -| first;
    @memcpy(buffer_module.bytes_of(buffer_module.buffer_of(result))[0..available], source[first .. first + available]);
    return result;
}

//
// ArrayBuffer.prototype.slice(start, end).
//
pub fn slice(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return slice_buffer(rt, call, false);
}

//
// SharedArrayBuffer.prototype.slice(start, end).
//
pub fn shared_slice(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return slice_buffer(rt, call, true);
}

//
// ArrayBuffer.prototype.resize(newLength).
//
pub fn resize(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, false, "resize");
    if (!buffer_module.is_resizable(buffer)) {
        return errors.throw_type_error(rt, "Method ArrayBuffer.prototype.resize called on incompatible receiver");
    }
    const new_length = try to_index(rt, argument(call, 0));
    if (buffer_module.is_detached(buffer)) {
        return errors.throw_type_error(rt, "Cannot perform ArrayBuffer.prototype.resize on a detached ArrayBuffer");
    }
    if (new_length > buffer.max_byte_length) {
        return errors.throw_range_error(rt, "ArrayBuffer.prototype.resize: Invalid length parameter");
    }
    buffer_module.set_byte_length(buffer, new_length);
    return undefined_value;
}

//
// SharedArrayBuffer.prototype.grow(newLength): only grows.
//
pub fn grow(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, true, "grow");
    if (!buffer_module.is_resizable(buffer)) {
        return errors.throw_type_error(rt, "Method SharedArrayBuffer.prototype.grow called on incompatible receiver");
    }
    const new_length = try to_index(rt, argument(call, 0));
    if (new_length > buffer.max_byte_length or new_length < buffer.byte_length) {
        return errors.throw_range_error(rt, "SharedArrayBuffer.prototype.grow: Invalid length parameter");
    }
    buffer_module.set_byte_length(buffer, new_length);
    return undefined_value;
}

//
// ArrayBufferCopyAndDetach: a new buffer with the bytes of `this` (up to newLength), keeping
// resizability when `preserve`, then detaches `this`.
//
pub fn copy_and_detach(rt: *Runtime, call: *const NativeCall, preserve: bool) Thrown!Value {
    const buffer = try this_buffer(rt, call.this, false, "transfer");
    var new_length = buffer.byte_length;
    const length_value = argument(call, 0);
    if (length_value != undefined_value) {
        new_length = try to_index(rt, length_value);
    }
    if (buffer_module.is_detached(buffer)) {
        return errors.throw_type_error(rt, "Cannot perform ArrayBuffer.prototype.transfer on a detached ArrayBuffer");
    }
    var max_length = new_length;
    var flags: u64 = 0;
    if (preserve and buffer_module.is_resizable(buffer)) {
        max_length = buffer.max_byte_length;
        flags = buffer_flag.resizable;
        if (new_length > max_length) {
            return errors.throw_range_error(rt, "ArrayBuffer.prototype.transfer: Invalid length parameter");
        }
    }
    const prototype = runtime_state.intrinsic(rt, .array_buffer_prototype);
    const result = try buffer_module.create_buffer(rt, prototype, new_length, max_length, flags);
    const source = buffer_module.bytes_of(buffer);
    const count = @min(source.len, new_length);
    @memcpy(buffer_module.bytes_of(buffer_module.buffer_of(result))[0..count], source[0..count]);
    buffer_module.detach(buffer);
    return result;
}

//
// ArrayBuffer.prototype.transfer(newLength).
//
pub fn transfer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return copy_and_detach(rt, call, true);
}

//
// ArrayBuffer.prototype.transferToFixedLength(newLength).
//
pub fn transfer_to_fixed_length(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return copy_and_detach(rt, call, false);
}

test {
    _ = @import("typed-arrays.test.zig");
}
