//
// Built-in area: typed-arrays (ECMA-262 2025 clauses 25.1 and 25.2). Installs ArrayBuffer and
// SharedArrayBuffer: constructors, isView, the length getters, slice, resize/grow and transfer.
// The storage lives in typed-array-buffer.zig and the element conversions in
// typed-array-elements.zig. Also installs %TypedArray% (its constructor, @@species and the
// prototype's buffer, byteLength, byteOffset, length and @@toStringTag getters) and the twelve
// typed array constructors with every overload of 23.2.5.1. The prototype methods live in
// typed-array-methods.zig.
//

const std = @import("std");
const uint8_base64 = @import("uint8-base64.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const elements = @import("../typed-array-elements.zig");
const array_module = @import("../array.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const string = @import("../string.zig");
const typed_array_module = @import("../typed-array-object.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise_builtins = @import("promise.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const ArrayBufferObject = buffer_module.ArrayBufferObject;
const ElementType = elements.ElementType;
const TypedArrayObject = typed_array_module.TypedArrayObject;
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
    define.set_intrinsic(rt, .array_buffer_constructor, constructor);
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
    define.set_intrinsic(rt, .shared_array_buffer_constructor, shared);
    define.define_getter(rt, shared_prototype, define.key_of(rt, "byteLength"), shared_byte_length_getter, null);
    define.define_getter(rt, shared_prototype, define.key_of(rt, "maxByteLength"), shared_max_byte_length_getter, null);
    define.define_getter(rt, shared_prototype, define.key_of(rt, "growable"), growable_getter, null);
    _ = define.define_method(rt, shared_prototype, "slice", shared_slice, 2);
    _ = define.define_method(rt, shared_prototype, "grow", grow, 1);
    define.define_string_tag(rt, shared_prototype, "SharedArrayBuffer");
    define.define_value(rt, global, "SharedArrayBuffer", shared, property_attributes);
    define.define_getter(rt, constructor, runtime_state.well_known_symbol(rt, .species), species_getter, null);
    define.define_getter(rt, shared, runtime_state.well_known_symbol(rt, .species), species_getter, null);
    install_typed_arrays(rt);
}

//
// get [Symbol.species]: returns `this`.
//
pub fn species_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return call.this;
}

//
// Installs %TypedArray%, its prototype getters and the twelve typed array constructors on the
// global object.
//
pub fn install_typed_arrays(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const global = runtime_state.intrinsic(rt, .global_object);

    const prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .typed_array_prototype, prototype);
    const abstract = define.create_constructor(rt, abstract_constructor, "TypedArray", 0, prototype, 0);
    define.set_intrinsic(rt, .typed_array_constructor, abstract);
    define.define_getter(rt, abstract, runtime_state.well_known_symbol(rt, .species), species_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "buffer"), buffer_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "byteLength"), view_byte_length_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "byteOffset"), byte_offset_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "length"), length_getter, null);
    define.define_getter(rt, prototype, runtime_state.well_known_symbol(rt, .to_string_tag), string_tag_getter, null);

    inline for (@typeInfo(ElementType).@"enum".fields) |field| {
        const element_type: ElementType = @enumFromInt(field.value);
        const own_prototype = object.create_object(rt, prototype);
        define.set_intrinsic(rt, prototype_intrinsic(element_type), own_prototype);
        const name = elements.constructor_name(element_type);
        const made = define.create_constructor(rt, constructor_body(element_type), name, 3, own_prototype, abstract);
        const size = value_module.from_number(@floatFromInt(elements.element_size(element_type)));
        define.define_value(rt, made, "BYTES_PER_ELEMENT", size, 0);
        define.define_value(rt, own_prototype, "BYTES_PER_ELEMENT", size, 0);
        if (element_type == .uint8) uint8_base64.install(rt, made, own_prototype);
        define.define_value(rt, global, name, made, property_attributes);
    }
}

//
// The intrinsic holding the prototype of `element_type`'s constructor.
//
pub fn prototype_intrinsic(element_type: ElementType) runtime_state.Intrinsic {
    const first = @intFromEnum(runtime_state.Intrinsic.int8_array_prototype);
    return @enumFromInt(first + @intFromEnum(element_type));
}

//
// %TypedArray%(): always throws TypeError.
//
pub fn abstract_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "Abstract class TypedArray not directly constructable");
}

//
// Returns `this` as a typed array, else throws TypeError.
//
pub fn this_typed_array(rt: *Runtime, this: Value) Thrown!*TypedArrayObject {
    if (value_module.is_object(this) and object_layout.class_of(this) == .typed_array) {
        return typed_array_module.typed_array_of(this);
    }
    return errors.throw_type_error(rt, "this is not a typed array.");
}

//
// get %TypedArray%.prototype.buffer.
//
pub fn buffer_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try this_typed_array(rt, call.this);
    return typed_array.buffer;
}

//
// get %TypedArray%.prototype.byteLength.
//
pub fn view_byte_length_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try this_typed_array(rt, call.this);
    return value_module.from_number(@floatFromInt(typed_array_module.byte_length_of(typed_array)));
}

//
// get %TypedArray%.prototype.byteOffset.
//
pub fn byte_offset_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try this_typed_array(rt, call.this);
    return value_module.from_number(@floatFromInt(typed_array_module.byte_offset_of(typed_array)));
}

//
// get %TypedArray%.prototype.length.
//
pub fn length_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try this_typed_array(rt, call.this);
    return value_module.from_number(@floatFromInt(typed_array_module.length_of(typed_array)));
}

//
// get %TypedArray%.prototype[@@toStringTag]: the constructor name, undefined for other values.
//
pub fn string_tag_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_object(call.this) or object_layout.class_of(call.this) != .typed_array) {
        return undefined_value;
    }
    const element_type = typed_array_module.element_type_of(typed_array_module.typed_array_of(call.this));
    return string.string_from_latin1(rt, elements.constructor_name(element_type));
}

//
// The native body of `element_type`'s constructor.
//
pub fn constructor_body(comptime element_type: ElementType) define.NativeBody {
    const Body = struct {
        pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return construct_typed_array(rt, call, element_type);
        }
    };
    return Body.construct;
}

//
// AllocateTypedArrayBuffer: a typed array of `length` zeroed elements over a new ArrayBuffer.
//
pub fn allocate_typed_array(rt: *Runtime, prototype: Value, element_type: ElementType, length: u64) Thrown!Value {
    const size = elements.element_size(element_type);
    if (length > buffer_module.byte_length_max / size) {
        return errors.throw_range_error(rt, "Invalid typed array length");
    }
    const buffer_prototype = runtime_state.intrinsic(rt, .array_buffer_prototype);
    const buffer = try buffer_module.create_buffer(rt, buffer_prototype, length * size, length * size, 0);
    return typed_array_module.create_typed_array(rt, prototype, element_type, buffer, 0, length, false);
}

//
// TypedArray(...args) (23.2.5.1): no argument or a length, a typed array, a buffer with offset
// and length, an iterable or an array-like object.
//
pub fn construct_typed_array(rt: *Runtime, call: *const NativeCall, element_type: ElementType) Thrown!Value {
    if (call.new_target == undefined_value) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Constructor ");
        errors.append_text(rt, &message, elements.constructor_name(element_type));
        errors.append_text(rt, &message, " requires 'new'");
        return errors.throw_built(rt, .type_error, &message);
    }
    const default = prototype_intrinsic(element_type);
    const first = argument(call, 0);
    if (!value_module.is_object(first)) {
        const length = try to_index(rt, first);
        const prototype = try function.prototype_from_constructor_in(rt, call.new_target, .typed_arrays, default);
        return allocate_typed_array(rt, prototype, element_type, length);
    }
    const prototype = try function.prototype_from_constructor_in(rt, call.new_target, .typed_arrays, default);
    const class = object_layout.class_of(first);
    if (class == .typed_array) {
        return from_typed_array(rt, prototype, element_type, first);
    }
    if (class == .array_buffer) {
        return from_array_buffer(rt, prototype, element_type, first, argument(call, 1), argument(call, 2));
    }
    const method = try conversions.get_method(rt, first, runtime_state.well_known_symbol(rt, .iterator));
    if (method != undefined_value) {
        const record = try iteration.get_iterator(rt, first, false);
        const list = array_module.create_array(rt, 0);
        while (true) {
            const next = try iteration.step(rt, record);
            if (next == value_module.empty_value) {
                break;
            }
            array_module.append(rt, list, next);
        }
        return from_array_like(rt, prototype, element_type, list);
    }
    return from_array_like(rt, prototype, element_type, first);
}

//
// InitializeTypedArrayFromTypedArray: copies the elements of `source`, converting between
// Number types; mixing BigInt and Number content throws TypeError.
//
pub fn from_typed_array(rt: *Runtime, prototype: Value, element_type: ElementType, source_value: Value) Thrown!Value {
    const source = typed_array_module.typed_array_of(source_value);
    if (typed_array_module.is_out_of_bounds(source)) {
        return errors.throw_type_error(rt, "Cannot perform Construct on a detached ArrayBuffer");
    }
    const source_type = typed_array_module.element_type_of(source);
    if (elements.is_bigint_type(source_type) != elements.is_bigint_type(element_type)) {
        return errors.throw_type_error(rt, "Content types of the source and target typed arrays differ");
    }
    const length = typed_array_module.length_of(source);
    const result = try allocate_typed_array(rt, prototype, element_type, length);
    const target = typed_array_module.typed_array_of(result);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        if (elements.is_bigint_type(element_type) or source_type == element_type) {
            typed_array_module.store_element_bits(target, index, typed_array_module.load_element_bits(source, index));
        } else {
            typed_array_module.store_element_number(target, index, typed_array_module.load_element_number(source, index));
        }
    }
    return result;
}

//
// InitializeTypedArrayFromArrayBuffer: a view of `buffer_value` from `offset_value`, of
// `length_value` elements or up to the end (length-tracking for a resizable buffer).
//
pub fn from_array_buffer(
    rt: *Runtime,
    prototype: Value,
    element_type: ElementType,
    buffer_value: Value,
    offset_value: Value,
    length_value: Value,
) Thrown!Value {
    const size = elements.element_size(element_type);
    const name = elements.constructor_name(element_type);
    const offset = try to_index(rt, offset_value);
    if (offset % size != 0) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "start offset of ");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, " should be a multiple of ");
        errors.append_value(rt, &message, value_module.from_number(@floatFromInt(size)));
        return errors.throw_built(rt, .range_error, &message);
    }
    var new_length: u64 = 0;
    if (length_value != undefined_value) {
        new_length = try to_index(rt, length_value);
    }
    const buffer = buffer_module.buffer_of(buffer_value);
    if (buffer_module.is_detached(buffer)) {
        return errors.throw_type_error(rt, "Cannot perform Construct on a detached ArrayBuffer");
    }
    const byte_length = buffer.byte_length;
    if (length_value == undefined_value and buffer_module.is_resizable(buffer)) {
        if (offset > byte_length) {
            return throw_invalid_offset(rt, offset);
        }
        return typed_array_module.create_typed_array(rt, prototype, element_type, buffer_value, offset, 0, true);
    }
    if (length_value == undefined_value) {
        if (byte_length % size != 0) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "byte length of ");
            errors.append_text(rt, &message, name);
            errors.append_text(rt, &message, " should be a multiple of ");
            errors.append_value(rt, &message, value_module.from_number(@floatFromInt(size)));
            return errors.throw_built(rt, .range_error, &message);
        }
        if (offset > byte_length) {
            return throw_invalid_offset(rt, offset);
        }
        return typed_array_module.create_typed_array(rt, prototype, element_type, buffer_value, offset, (byte_length - offset) / size, false);
    }
    if (new_length > (buffer_module.byte_length_max + 1) / size or offset + new_length * size > byte_length) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid typed array length: ");
        errors.append_value(rt, &message, value_module.from_number(@floatFromInt(new_length)));
        return errors.throw_built(rt, .range_error, &message);
    }
    return typed_array_module.create_typed_array(rt, prototype, element_type, buffer_value, offset, new_length, false);
}

//
// Throws the RangeError for a byte offset past the end of the buffer.
//
pub fn throw_invalid_offset(rt: *Runtime, offset: u64) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Start offset ");
    errors.append_value(rt, &message, value_module.from_number(@floatFromInt(offset)));
    errors.append_text(rt, &message, " is outside the bounds of the buffer");
    return errors.throw_built(rt, .range_error, &message);
}

//
// InitializeTypedArrayFromArrayLike (also used for an iterable's collected values): reads
// `length` and each index, converting with the element type.
//
pub fn from_array_like(rt: *Runtime, prototype: Value, element_type: ElementType, source: Value) Thrown!Value {
    const length_number = try conversions.length_of_array_like(rt, source);
    const length: u64 = @intFromFloat(length_number);
    const result = try allocate_typed_array(rt, prototype, element_type, length);
    const target = typed_array_module.typed_array_of(result);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const position: f64 = @floatFromInt(index);
        const element = try object.get_property(rt, source, object.key_from_number(rt, position));
        try typed_array_module.set_element(rt, target, position, element);
    }
    return result;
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
    const prototype = try function.prototype_from_constructor_in(rt, call.new_target, .typed_arrays, default);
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
// Shared steps of both slice methods (25.1.6.7 and 25.2.5.6): a new buffer of the same kind
// holding bytes start..end, made by the species constructor of the buffer. A buffer that the
// species constructor makes must be of the same kind, not the buffer sliced, and long enough.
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
    var default: runtime_state.Intrinsic = .array_buffer_constructor;
    if (shared) {
        default = .shared_array_buffer_constructor;
    }
    const constructor = try promise_builtins.species_constructor_in(rt, call.this, .typed_arrays, default);
    const result = try function.construct(rt, constructor, &.{value_module.from_number(@floatFromInt(count))}, constructor);
    var kind: []const u8 = "ArrayBuffer";
    if (shared) {
        kind = "SharedArrayBuffer";
    }
    const made = this_buffer(rt, result, shared, "slice") catch {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Method ");
        errors.append_text(rt, &message, kind);
        errors.append_text(rt, &message, ".prototype.slice called on incompatible receiver ");
        errors.append_value(rt, &message, result);
        return errors.throw_built(rt, .type_error, &message);
    };
    if (buffer_module.is_detached(made)) {
        return errors.throw_type_error(rt, "Cannot perform ArrayBuffer.prototype.slice on a detached ArrayBuffer");
    }
    if (made == buffer) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, kind);
        errors.append_text(rt, &message, " subclass returned this from species constructor");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (made.byte_length < count) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Derived ");
        errors.append_text(rt, &message, kind);
        errors.append_text(rt, &message, " constructor created a buffer which was too small");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (buffer_module.is_detached(buffer)) {
        return errors.throw_type_error(rt, "Cannot perform ArrayBuffer.prototype.slice on a detached ArrayBuffer");
    }
    const source = buffer_module.bytes_of(buffer);
    const available = @min(first + count, source.len) -| first;
    @memcpy(buffer_module.bytes_of(made)[0..available], source[first .. first + available]);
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
