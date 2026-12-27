//
// Built-in area: typed-array-methods (ECMA-262 2025 clause 23.2.3). The %TypedArray%.prototype
// methods that read and write elements in place: at, copyWithin, every, fill, find, findIndex,
// findLast, findLastIndex, forEach, includes, indexOf, lastIndexOf, reduce, reduceRight, reverse
// and some. They are installed once %TypedArray%.prototype exists (typed-arrays.zig makes it).
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iterator_builtins = @import("iterator.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const elements = @import("../typed-array-elements.zig");
const array_module = @import("../array.zig");
const typed_arrays = @import("typed-arrays.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const TypedArrayObject = typed_array_object.TypedArrayObject;
const Value = value_module.Value;
const ElementType = elements.ElementType;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// Installs this area's built-ins on %TypedArray%.prototype (typed-arrays.zig installs it first).
//
pub fn install(rt: *Runtime) void {
    install_methods(rt, runtime_state.intrinsic(rt, .typed_array_prototype));
    const constructor = runtime_state.intrinsic(rt, .typed_array_constructor);
    _ = define.define_method(rt, constructor, "from", typed_array_from, 1);
    _ = define.define_method(rt, constructor, "of", typed_array_of_items, 0);
}

//
// Defines the methods of this area on `prototype`.
//
pub fn install_methods(rt: *Runtime, prototype: Value) void {
    _ = define.define_method(rt, prototype, "at", at, 1);
    _ = define.define_method(rt, prototype, "copyWithin", copy_within, 2);
    _ = define.define_method(rt, prototype, "every", every, 1);
    _ = define.define_method(rt, prototype, "fill", fill, 1);
    _ = define.define_method(rt, prototype, "find", find, 1);
    _ = define.define_method(rt, prototype, "findIndex", find_index, 1);
    _ = define.define_method(rt, prototype, "findLast", find_last, 1);
    _ = define.define_method(rt, prototype, "findLastIndex", find_last_index, 1);
    _ = define.define_method(rt, prototype, "forEach", for_each, 1);
    _ = define.define_method(rt, prototype, "includes", includes, 1);
    _ = define.define_method(rt, prototype, "indexOf", index_of, 1);
    _ = define.define_method(rt, prototype, "lastIndexOf", last_index_of, 1);
    _ = define.define_method(rt, prototype, "reduce", reduce, 1);
    _ = define.define_method(rt, prototype, "reduceRight", reduce_right, 1);
    _ = define.define_method(rt, prototype, "reverse", reverse, 0);
    _ = define.define_method(rt, prototype, "some", some, 1);
    _ = define.define_method(rt, prototype, "map", map, 1);
    _ = define.define_method(rt, prototype, "filter", filter, 1);
    _ = define.define_method(rt, prototype, "slice", slice, 2);
    _ = define.define_method(rt, prototype, "subarray", subarray, 2);
    _ = define.define_method(rt, prototype, "with", with, 2);
    _ = define.define_method(rt, prototype, "toReversed", to_reversed, 0);
    _ = define.define_method(rt, prototype, "join", join, 1);
    _ = define.define_method(rt, prototype, "keys", keys, 0);
    _ = define.define_method(rt, prototype, "entries", entries, 0);
    _ = define.define_method(rt, prototype, "set", set, 1);
    _ = define.define_method(rt, prototype, "sort", sort, 1);
    _ = define.define_method(rt, prototype, "toSorted", to_sorted, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", to_locale_string, 0);
    const values_function = define.define_method(rt, prototype, "values", values, 0);
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_builtin_property(rt, prototype, iterator_key, values_function);
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    const to_string_function = object.get(rt, array_prototype, define.key_of(rt, "toString"), array_prototype) catch {
        return;
    };
    object.define_builtin_property(rt, prototype, define.key_of(rt, "toString"), to_string_function);
}

// ---- typed-array-methods part A: species creation, map, filter, slice, subarray, with,
// ---- toReversed (ECMA-262 2025 23.2.3 and 23.2.4).

//
// The arguments of a typed array creation: one length, or a view (buffer, byte offset and a
// length, or no length for a length-tracking view).
//
pub const CreateArguments = union(enum) {
    length: u64,
    view: struct { buffer: Value, byte_offset: u64, length: ?u64 },
};

//
// SpeciesConstructor(exemplar, %TypedArray of exemplar's type%): the species constructor, or null
// when the default (the intrinsic constructor of the exemplar's type) applies.
//
pub fn typed_array_species_constructor(rt: *Runtime, exemplar: Value) Thrown!?Value {
    const constructor = try object.get_named(rt, exemplar, .constructor);
    if (constructor == undefined_value) {
        return null;
    }
    if (!value_module.is_object(constructor)) {
        return errors.throw_type_error(rt, "The .constructor property is not an object");
    }
    const species = try object.get(rt, constructor, runtime_state.well_known_symbol(rt, .species), constructor);
    if (value_module.is_nullish(species)) {
        return null;
    }
    if (!object.is_constructor(species)) {
        return errors.throw_type_error(rt, "object.constructor[Symbol.species] is not a constructor");
    }
    const intrinsic_constructor = try intrinsic_constructor_of(rt, typed_array_object.typed_array_of(exemplar));
    if (species == intrinsic_constructor) {
        return null;
    }
    return species;
}

//
// The intrinsic constructor of `typed_array`'s element type (its prototype's "constructor").
//
pub fn intrinsic_constructor_of(rt: *Runtime, typed_array: *const TypedArrayObject) Thrown!Value {
    const element_type = typed_array_object.element_type_of(typed_array);
    const prototype = runtime_state.intrinsic_in(rt, .typed_arrays, typed_arrays.prototype_intrinsic(element_type));
    return object.get_named(rt, prototype, .constructor);
}

//
// Creates a typed array of `element_type` with its intrinsic prototype, as its intrinsic
// constructor would for `arguments`.
//
pub fn create_intrinsic(rt: *Runtime, element_type: ElementType, arguments: CreateArguments) Thrown!Value {
    const prototype = runtime_state.intrinsic_in(rt, .typed_arrays, typed_arrays.prototype_intrinsic(element_type));
    switch (arguments) {
        .length => |length| return typed_arrays.allocate_typed_array(rt, prototype, element_type, length),
        .view => |view| {
            var length_value = undefined_value;
            if (view.length) |length| {
                length_value = value_module.from_number(@floatFromInt(length));
            }
            const offset_value = value_module.from_number(@floatFromInt(view.byte_offset));
            return typed_arrays.from_array_buffer(rt, prototype, element_type, view.buffer, offset_value, length_value);
        },
    }
}

//
// TypedArrayCreateFromConstructor(constructor, argumentList): constructs, validates the result
// and, for a single length argument, checks it is in bounds and long enough.
//
pub fn create_from_constructor(rt: *Runtime, constructor: Value, arguments: CreateArguments) Thrown!*TypedArrayObject {
    var created: Value = undefined;
    switch (arguments) {
        .length => |length| {
            const length_value = value_module.from_number(@floatFromInt(length));
            created = try function.construct(rt, constructor, &.{length_value}, constructor);
        },
        .view => |view| {
            const offset_value = value_module.from_number(@floatFromInt(view.byte_offset));
            if (view.length) |length| {
                const length_value = value_module.from_number(@floatFromInt(length));
                created = try function.construct(rt, constructor, &.{ view.buffer, offset_value, length_value }, constructor);
            } else {
                created = try function.construct(rt, constructor, &.{ view.buffer, offset_value }, constructor);
            }
        },
    }
    const typed_array = try validate(rt, created);
    switch (arguments) {
        .length => |length| {
            if (typed_array_object.length_of(typed_array) < length) {
                return errors.throw_type_error(rt, "Derived TypedArray constructor created an array which was too small");
            }
        },
        .view => {},
    }
    return typed_array;
}

//
// TypedArraySpeciesCreate(exemplar, argumentList): a new typed array from the exemplar's species
// constructor; its content type (Number or BigInt) must match the exemplar's.
//
pub fn species_create(rt: *Runtime, exemplar: Value, arguments: CreateArguments) Thrown!*TypedArrayObject {
    const element_type = typed_array_object.element_type_of(typed_array_object.typed_array_of(exemplar));
    const constructor = try typed_array_species_constructor(rt, exemplar) orelse {
        return typed_array_object.typed_array_of(try create_intrinsic(rt, element_type, arguments));
    };
    const result = try create_from_constructor(rt, constructor, arguments);
    const result_type = typed_array_object.element_type_of(result);
    if (elements.is_bigint_type(result_type) != elements.is_bigint_type(element_type)) {
        return errors.throw_type_error(rt, "Content types of the source and target typed arrays differ");
    }
    return result;
}

//
// TypedArrayCreateSameType(exemplar, length): a new typed array of the exemplar's element type.
//
pub fn create_same_type(rt: *Runtime, exemplar: *const TypedArrayObject, length: u64) Thrown!*TypedArrayObject {
    const element_type = typed_array_object.element_type_of(exemplar);
    return typed_array_object.typed_array_of(try create_intrinsic(rt, element_type, .{ .length = length }));
}

//
// The value of a TypedArrayObject.
//
pub fn value_of_typed_array(typed_array: *const TypedArrayObject) Value {
    return value_module.from_pointer(value_module.tag_object, @intFromPtr(typed_array));
}

//
// %TypedArray%.prototype.map(callback, thisArg).
//
pub fn map(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const callback = argument(call, 0);
    if (!object.is_callable(callback)) {
        return errors.throw_not_callable(rt, callback, "callback");
    }
    const result = try species_create(rt, call.this, .{ .length = length });
    const this_argument = argument(call, 1);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const position: f64 = @floatFromInt(index);
        const element = typed_array_object.get_element(rt, typed_array, position);
        const index_value = value_module.from_number(position);
        const mapped = try function.call(rt, callback, this_argument, &.{ element, index_value, call.this });
        try typed_array_object.set_element(rt, result, position, mapped);
    }
    return value_of_typed_array(result);
}

//
// %TypedArray%.prototype.filter(callback, thisArg).
//
pub fn filter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const callback = argument(call, 0);
    if (!object.is_callable(callback)) {
        return errors.throw_not_callable(rt, callback, "callback");
    }
    const this_argument = argument(call, 1);
    const kept = array_module.create_array(rt, 0);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const position: f64 = @floatFromInt(index);
        const element = typed_array_object.get_element(rt, typed_array, position);
        const index_value = value_module.from_number(position);
        const selected = try function.call(rt, callback, this_argument, &.{ element, index_value, call.this });
        if (conversions.to_boolean(selected)) {
            array_module.append(rt, kept, element);
        }
    }
    const count = array_module.length_of(kept);
    const result = try species_create(rt, call.this, .{ .length = count });
    var position: u64 = 0;
    while (position < count) : (position += 1) {
        const element = array_module.dense_elements_of(kept)[position];
        try typed_array_object.set_element(rt, result, @floatFromInt(position), element);
    }
    return value_of_typed_array(result);
}

//
// %TypedArray%.prototype.slice(start, end): copies bytes when the element types match, else
// converts element by element.
//
pub fn slice(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const source_length = typed_array_object.length_of(typed_array);
    const start = try relative_index(rt, argument(call, 0), source_length, 0);
    var end = try relative_index(rt, argument(call, 1), source_length, source_length);
    var count: u64 = 0;
    if (end > start) {
        count = end - start;
    }
    const result = try species_create(rt, call.this, .{ .length = count });
    if (count == 0) {
        return value_of_typed_array(result);
    }
    if (typed_array_object.is_out_of_bounds(typed_array)) {
        return errors.throw_type_error(rt, "Cannot perform %TypedArray%.prototype.slice on a detached ArrayBuffer");
    }
    end = @min(end, typed_array_object.length_of(typed_array));
    count = 0;
    if (end > start) {
        count = end - start;
    }
    const source_type = typed_array_object.element_type_of(typed_array);
    if (source_type == typed_array_object.element_type_of(result)) {
        const size = elements.element_size(source_type);
        const source_bytes = buffer_module.bytes_of(typed_array_object.viewed_buffer(typed_array));
        const target_bytes = buffer_module.bytes_of(typed_array_object.viewed_buffer(result));
        var source_index = start * size + typed_array.byte_offset;
        var target_index = result.byte_offset;
        const end_index = target_index + count * size;
        while (target_index < end_index) : (target_index += 1) {
            target_bytes[target_index] = source_bytes[source_index];
            source_index += 1;
        }
        return value_of_typed_array(result);
    }
    var target: u64 = 0;
    var index = start;
    while (index < end) : (index += 1) {
        const element = typed_array_object.get_element(rt, typed_array, @floatFromInt(index));
        try typed_array_object.set_element(rt, result, @floatFromInt(target), element);
        target += 1;
    }
    return value_of_typed_array(result);
}

//
// %TypedArray%.prototype.subarray(start, end): a new view on the same buffer; length-tracking
// when the source tracks its buffer's length and `end` is undefined.
//
pub fn subarray(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try typed_arrays.this_typed_array(rt, call.this);
    var source_length: u64 = 0;
    if (!typed_array_object.is_out_of_bounds(typed_array)) {
        source_length = typed_array_object.length_of(typed_array);
    }
    const start = try relative_index(rt, argument(call, 0), source_length, 0);
    const end_argument = argument(call, 1);
    const size = elements.element_size(typed_array_object.element_type_of(typed_array));
    const begin_byte_offset = typed_array.byte_offset + start * size;
    var length: ?u64 = null;
    if (!typed_array_object.is_length_tracking(typed_array) or end_argument != undefined_value) {
        const end = try relative_index(rt, end_argument, source_length, source_length);
        length = 0;
        if (end > start) {
            length = end - start;
        }
    }
    const arguments: CreateArguments = .{ .view = .{ .buffer = typed_array.buffer, .byte_offset = begin_byte_offset, .length = length } };
    return value_of_typed_array(try species_create(rt, call.this, arguments));
}

//
// %TypedArray%.prototype.with(index, value): a copy with one element replaced.
//
pub fn with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const relative = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    var actual = relative;
    if (relative < 0) {
        actual = @as(f64, @floatFromInt(length)) + relative;
    }
    const bits = try typed_array_object.convert_element(rt, typed_array, argument(call, 1));
    if (!typed_array_object.is_valid_integer_index(typed_array, actual)) {
        return errors.throw_range_error(rt, "Invalid typed array index");
    }
    const result = try create_same_type(rt, typed_array, length);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const position: f64 = @floatFromInt(index);
        if (position == actual) {
            typed_array_object.store_element_bits(result, index, bits);
        } else {
            try typed_array_object.set_element(rt, result, position, typed_array_object.get_element(rt, typed_array, position));
        }
    }
    return value_of_typed_array(result);
}

//
// %TypedArray%.prototype.toReversed(): a reversed copy of the same type.
//
pub fn to_reversed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const result = try create_same_type(rt, typed_array, length);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const bits = typed_array_object.load_element_bits(typed_array, length - 1 - index);
        typed_array_object.store_element_bits(result, index, bits);
    }
    return value_of_typed_array(result);
}

// ---- end of typed-array-methods part A.

//
// %TypedArray%.prototype.join(separator): the elements' strings joined by the separator (",").
//
pub fn join(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    var separator = string.string_from_latin1(rt, ",");
    const separator_argument = argument(call, 0);
    if (separator_argument != undefined_value) {
        separator = try conversions.to_string(rt, separator_argument);
    }
    var result = runtime_state.name_value(rt, .empty);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        if (index > 0) {
            result = try string.concat(rt, result, separator);
        }
        const element = typed_array_object.get_element(rt, typed_array, @floatFromInt(index));
        if (element != undefined_value) {
            result = try string.concat(rt, result, try conversions.to_string(rt, element));
        }
    }
    return result;
}

//
// %TypedArray%.prototype.keys().
//
pub fn keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try validate(rt, call.this);
    return iterator_builtins.create_array_iterator(rt, call.this, object_layout.iteration_kind.keys);
}

//
// %TypedArray%.prototype.values() and [@@iterator]().
//
pub fn values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try validate(rt, call.this);
    return iterator_builtins.create_array_iterator(rt, call.this, object_layout.iteration_kind.values);
}

//
// %TypedArray%.prototype.entries().
//
pub fn entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try validate(rt, call.this);
    return iterator_builtins.create_array_iterator(rt, call.this, object_layout.iteration_kind.entries);
}

//
// ValidateTypedArray(O, seq-cst): the typed array of `this`, else TypeError when it is not a
// typed array or is out of bounds (a detached buffer counts as out of bounds).
//
pub fn validate(rt: *Runtime, this: Value) Thrown!*TypedArrayObject {
    if (!value_module.is_object(this) or object_layout.class_of(this) != .typed_array) {
        return errors.throw_type_error(rt, "this is not a typed array.");
    }
    const typed_array = typed_array_object.typed_array_of(this);
    if (typed_array_object.is_out_of_bounds(typed_array)) {
        return errors.throw_type_error(rt, "Cannot perform this operation on a detached or out-of-bounds TypedArray");
    }
    return typed_array;
}

//
// The relative-index rule of the spec's start/end arguments: a negative integer counts back from
// `length`, then the result is clamped to 0..length. Undefined gives `default`.
//
pub fn relative_index(rt: *Runtime, value: Value, length: u64, default: u64) Thrown!u64 {
    if (value == undefined_value) {
        return default;
    }
    const relative = try conversions.to_integer_or_infinity(rt, value);
    const size: f64 = @floatFromInt(length);
    if (relative < 0) {
        return @intFromFloat(@max(size + relative, 0));
    }
    return @intFromFloat(@min(relative, size));
}

//
// %TypedArray%.prototype.at(index).
//
pub fn at(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length: f64 = @floatFromInt(typed_array_object.length_of(typed_array));
    const relative = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    var index = relative;
    if (relative < 0) {
        index = length + relative;
    }
    if (index < 0 or index >= length) {
        return undefined_value;
    }
    return typed_array_object.get_element(rt, typed_array, index);
}

//
// %TypedArray%.prototype.fill(value, start, end): converts the value once, then stores its bits.
//
pub fn fill(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const bits = try typed_array_object.convert_element(rt, typed_array, argument(call, 0));
    const start = try relative_index(rt, argument(call, 1), length, 0);
    var end = try relative_index(rt, argument(call, 2), length, length);
    _ = try validate(rt, call.this);
    end = @min(end, typed_array_object.length_of(typed_array));
    var index = start;
    while (index < end) : (index += 1) {
        typed_array_object.store_element_bits(typed_array, index, bits);
    }
    return call.this;
}

//
// %TypedArray%.prototype.copyWithin(target, start, end).
//
pub fn copy_within(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const target = try relative_index(rt, argument(call, 0), length, 0);
    const start = try relative_index(rt, argument(call, 1), length, 0);
    const end = try relative_index(rt, argument(call, 2), length, length);
    if (end <= start or target >= length) {
        return call.this;
    }
    _ = try validate(rt, call.this);
    const current = typed_array_object.length_of(typed_array);
    var count = @min(end - start, length - target);
    if (start >= current or target >= current) {
        return call.this;
    }
    count = @min(count, current - start, current - target);
    if (start < target and target < start + count) {
        var offset = count;
        while (offset > 0) {
            offset -= 1;
            const bits = typed_array_object.load_element_bits(typed_array, start + offset);
            typed_array_object.store_element_bits(typed_array, target + offset, bits);
        }
        return call.this;
    }
    var offset: u64 = 0;
    while (offset < count) : (offset += 1) {
        const bits = typed_array_object.load_element_bits(typed_array, start + offset);
        typed_array_object.store_element_bits(typed_array, target + offset, bits);
    }
    return call.this;
}

//
// What a callback walk answers: forEach, every, some and the four find methods.
//
pub const Walk = enum { for_each, every, some, find, find_index, find_last, find_last_index };

//
// Calls `callback(element, index, typed array)` for each index, forwards or backwards, with the
// length read once before the walk (elements past a shrink read as undefined).
//
pub fn walk(rt: *Runtime, call: *const NativeCall, comptime kind: Walk) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const callback = argument(call, 0);
    if (!object.is_callable(callback)) {
        return errors.throw_not_callable(rt, callback, "callback");
    }
    const this_argument = argument(call, 1);
    const backwards = kind == .find_last or kind == .find_last_index;
    var step: u64 = 0;
    while (step < length) : (step += 1) {
        var position = step;
        if (backwards) {
            position = length - 1 - step;
        }
        const index: f64 = @floatFromInt(position);
        const element = typed_array_object.get_element(rt, typed_array, index);
        const index_value = value_module.from_number(index);
        const result = try function.call(rt, callback, this_argument, &.{ element, index_value, call.this });
        const truthy = conversions.to_boolean(result);
        switch (kind) {
            .for_each => {},
            .every => {
                if (!truthy) {
                    return value_module.false_value;
                }
            },
            .some => {
                if (truthy) {
                    return value_module.true_value;
                }
            },
            .find, .find_last => {
                if (truthy) {
                    return element;
                }
            },
            .find_index, .find_last_index => {
                if (truthy) {
                    return index_value;
                }
            },
        }
    }
    switch (kind) {
        .for_each, .find, .find_last => return undefined_value,
        .every => return value_module.true_value,
        .some => return value_module.false_value,
        .find_index, .find_last_index => return value_module.from_number(-1),
    }
}

//
// %TypedArray%.prototype.forEach(callback, thisArg).
//
pub fn for_each(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return walk(rt, call, .for_each);
}

//
// %TypedArray%.prototype.every(callback, thisArg).
//
pub fn every(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return walk(rt, call, .every);
}

//
// %TypedArray%.prototype.some(callback, thisArg).
//
pub fn some(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return walk(rt, call, .some);
}

//
// %TypedArray%.prototype.find(predicate, thisArg).
//
pub fn find(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return walk(rt, call, .find);
}

//
// %TypedArray%.prototype.findIndex(predicate, thisArg).
//
pub fn find_index(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return walk(rt, call, .find_index);
}

//
// %TypedArray%.prototype.findLast(predicate, thisArg).
//
pub fn find_last(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return walk(rt, call, .find_last);
}

//
// %TypedArray%.prototype.findLastIndex(predicate, thisArg).
//
pub fn find_last_index(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return walk(rt, call, .find_last_index);
}

//
// The three searches: includes (SameValueZero, reads past a shrink as undefined), indexOf and
// lastIndexOf (IsStrictlyEqual, valid indices only).
//
pub const Search = enum { includes, index_of, last_index_of };

//
// Runs one search from the fromIndex argument and answers its result.
//
pub fn search(rt: *Runtime, call: *const NativeCall, comptime kind: Search) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const not_found = not_found_value(kind);
    if (length == 0) {
        return not_found;
    }
    const size: f64 = @floatFromInt(length);
    const wanted = argument(call, 0);
    if (kind == .last_index_of) {
        var from = size - 1;
        if (call.arguments.len > 1) {
            from = try conversions.to_integer_or_infinity(rt, call.arguments[1]);
        }
        if (from == -std.math.inf(f64)) {
            return not_found;
        }
        var index = @min(from, size - 1);
        if (from < 0) {
            index = size + from;
        }
        while (index >= 0) : (index -= 1) {
            if (typed_array_object.is_valid_integer_index(typed_array, index)) {
                const element = typed_array_object.get_element(rt, typed_array, index);
                if (operators.strictly_equal(rt, element, wanted)) {
                    return value_module.from_number(index);
                }
            }
        }
        return not_found;
    }
    const from = try conversions.to_integer_or_infinity(rt, argument(call, 1));
    if (from == std.math.inf(f64)) {
        return not_found;
    }
    var index = from;
    if (from < 0) {
        index = @max(size + from, 0);
    }
    while (index < size) : (index += 1) {
        const element = typed_array_object.get_element(rt, typed_array, index);
        if (kind == .includes) {
            if (conversions.same_value_zero(rt, element, wanted)) {
                return value_module.true_value;
            }
        } else if (typed_array_object.is_valid_integer_index(typed_array, index)) {
            if (operators.strictly_equal(rt, element, wanted)) {
                return value_module.from_number(index);
            }
        }
    }
    return not_found;
}

//
// The answer of a search that finds nothing.
//
pub fn not_found_value(comptime kind: Search) Value {
    if (kind == .includes) {
        return value_module.false_value;
    }
    return value_module.from_number(-1);
}

//
// %TypedArray%.prototype.includes(searchElement, fromIndex).
//
pub fn includes(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return search(rt, call, .includes);
}

//
// %TypedArray%.prototype.indexOf(searchElement, fromIndex).
//
pub fn index_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return search(rt, call, .index_of);
}

//
// %TypedArray%.prototype.lastIndexOf(searchElement, fromIndex).
//
pub fn last_index_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return search(rt, call, .last_index_of);
}

//
// reduce and reduceRight: folds `callback(accumulator, element, index, typed array)` over the
// elements; TypeError on an empty array without an initial value.
//
pub fn fold(rt: *Runtime, call: *const NativeCall, comptime backwards: bool) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const callback = argument(call, 0);
    if (!object.is_callable(callback)) {
        return errors.throw_not_callable(rt, callback, "callback");
    }
    var step: u64 = 0;
    var accumulator = undefined_value;
    if (call.arguments.len > 1) {
        accumulator = call.arguments[1];
    } else {
        if (length == 0) {
            return errors.throw_type_error(rt, "Reduce of empty array with no initial value");
        }
        accumulator = typed_array_object.get_element(rt, typed_array, fold_index(0, length, backwards));
        step = 1;
    }
    while (step < length) : (step += 1) {
        const index = fold_index(step, length, backwards);
        const element = typed_array_object.get_element(rt, typed_array, index);
        const arguments = [_]Value{ accumulator, element, value_module.from_number(index), call.this };
        accumulator = try function.call(rt, callback, undefined_value, &arguments);
    }
    return accumulator;
}

//
// The index of walk step `step` of `length`, from the front or from the back.
//
pub fn fold_index(step: u64, length: u64, backwards: bool) f64 {
    if (backwards) {
        return @floatFromInt(length - 1 - step);
    }
    return @floatFromInt(step);
}

//
// %TypedArray%.prototype.reduce(callback, initialValue).
//
pub fn reduce(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return fold(rt, call, false);
}

//
// %TypedArray%.prototype.reduceRight(callback, initialValue).
//
pub fn reduce_right(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return fold(rt, call, true);
}

//
// %TypedArray%.prototype.reverse(): swaps the raw element bits in place.
//
pub fn reverse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    if (length < 2) {
        return call.this;
    }
    var lower: u64 = 0;
    var upper: u64 = length - 1;
    while (lower < upper) : ({
        lower += 1;
        upper -= 1;
    }) {
        const lower_bits = typed_array_object.load_element_bits(typed_array, lower);
        const upper_bits = typed_array_object.load_element_bits(typed_array, upper);
        typed_array_object.store_element_bits(typed_array, lower, upper_bits);
        typed_array_object.store_element_bits(typed_array, upper, lower_bits);
    }
    return call.this;
}

test {
    _ = @import("typed-array-methods.test.zig");
}

// ---------------------------------------------------------------------------------------------
// Part B: sort, toSorted, set, toLocaleString, %TypedArray%.from and %TypedArray%.of.
// ---------------------------------------------------------------------------------------------

const bigint_module = @import("../bigint.zig");
const elements_module = elements;
const iteration = @import("../iteration.zig");

//
// The element `bits` of a typed array of `element_type` as a Number or BigInt value.
//
pub fn value_of_bits(rt: *Runtime, element_type: ElementType, bits: u64) Value {
    switch (element_type) {
        .big_int64 => return bigint_module.from_integer(rt, elements_module.bits_to_int64(bits)),
        .big_uint64 => {
            if (bits <= std.math.maxInt(i64)) {
                return bigint_module.from_integer(rt, @intCast(bits));
            }
            const limbs = [_]std.math.big.Limb{@intCast(bits)};
            return bigint_module.create_from_const(rt, .{ .limbs = &limbs, .positive = true });
        },
        else => return value_module.from_number(elements_module.bits_to_number(element_type, bits)),
    }
}

//
// The default order of 23.2.4.7 CompareTypedArrayElements without a comparator: numeric order,
// -0 before +0, NaN last; BigInt elements compare as 64-bit integers.
//
pub fn default_less_than(element_type: ElementType, left: u64, right: u64) bool {
    switch (element_type) {
        .big_int64 => return elements_module.bits_to_int64(left) < elements_module.bits_to_int64(right),
        .big_uint64 => return left < right,
        else => {
            const x = elements_module.bits_to_number(element_type, left);
            const y = elements_module.bits_to_number(element_type, right);
            if (std.math.isNan(x)) {
                return false;
            }
            if (std.math.isNan(y)) {
                return true;
            }
            if (x == 0 and y == 0) {
                return std.math.signbit(x) and !std.math.signbit(y);
            }
            return x < y;
        },
    }
}

//
// The comparison of 23.2.4.7: calls `comparator(x, y)` and answers whether y goes before x.
//
pub fn comparator_greater(rt: *Runtime, comparator: Value, element_type: ElementType, left: u64, right: u64) Thrown!bool {
    if (comparator == undefined_value) {
        return default_less_than(element_type, right, left);
    }
    const arguments = [_]Value{ value_of_bits(rt, element_type, left), value_of_bits(rt, element_type, right) };
    const result = try conversions.to_number(rt, try function.call(rt, comparator, undefined_value, &arguments));
    return result > 0;
}

//
// A stable merge sort of raw element bits, with comparator calls that may throw.
//
pub fn merge_sort(rt: *Runtime, comparator: Value, element_type: ElementType, items: []u64, scratch: []u64) Thrown!void {
    if (items.len < 2) {
        return;
    }
    const middle = items.len / 2;
    try merge_sort(rt, comparator, element_type, items[0..middle], scratch[0..middle]);
    try merge_sort(rt, comparator, element_type, items[middle..], scratch[middle..]);
    @memcpy(scratch, items);
    var left: usize = 0;
    var right: usize = middle;
    var out: usize = 0;
    while (left < middle and right < items.len) : (out += 1) {
        if (try comparator_greater(rt, comparator, element_type, scratch[left], scratch[right])) {
            items[out] = scratch[right];
            right += 1;
        } else {
            items[out] = scratch[left];
            left += 1;
        }
    }
    while (left < middle) : (left += 1) {
        items[out] = scratch[left];
        out += 1;
    }
    while (right < items.len) : (right += 1) {
        items[out] = scratch[right];
        out += 1;
    }
}

//
// The comparator argument of sort/toSorted: undefined or a callable, else TypeError.
//
pub fn sort_comparator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const comparator = argument(call, 0);
    if (comparator != undefined_value and !object.is_callable(comparator)) {
        return errors.throw_type_error(rt, "The comparison function must be either a function or undefined");
    }
    return comparator;
}

//
// Sorts the first `length` elements of `source` and writes them to `target` (the same typed array
// for sort, a new one for toSorted); elements past a shrink are not written back.
//
pub fn sort_into(rt: *Runtime, comparator: Value, source: *TypedArrayObject, target: *TypedArrayObject, length: u64) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    const count: usize = @intCast(length);
    const buffer = gpa.alloc(u64, count * 2) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(buffer);
    const items = buffer[0..count];
    for (items, 0..) |*item, index| {
        item.* = typed_array_object.load_element_bits(source, index);
    }
    try merge_sort(rt, comparator, typed_array_object.element_type_of(source), items, buffer[count..]);
    for (items, 0..) |item, index| {
        if (typed_array_object.is_valid_integer_index(target, @floatFromInt(index))) {
            typed_array_object.store_element_bits(target, index, item);
        }
    }
}

//
// %TypedArray%.prototype.sort(comparator).
//
pub fn sort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const comparator = try sort_comparator(rt, call);
    const typed_array = try validate(rt, call.this);
    try sort_into(rt, comparator, typed_array, typed_array, typed_array_object.length_of(typed_array));
    return call.this;
}

//
// %TypedArray%.prototype.toSorted(comparator).
//
pub fn to_sorted(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const comparator = try sort_comparator(rt, call);
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const result = try create_same_type(rt, typed_array, length);
    try sort_into(rt, comparator, typed_array, result, length);
    return value_of_typed_array(result);
}

//
// %TypedArray%.prototype.set(source, offset): from a typed array (overlap-safe through a copy of
// the source elements) or from an array-like.
//
pub fn set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try validate_set_target(rt, call.this);
    const offset = try conversions.to_integer_or_infinity(rt, argument(call, 1));
    if (offset < 0) {
        return errors.throw_range_error(rt, "offset is out of bounds");
    }
    _ = try validate(rt, call.this);
    const source = argument(call, 0);
    if (value_module.is_object(source) and object_layout.class_of(source) == .typed_array) {
        try set_from_typed_array(rt, target, offset, typed_array_object.typed_array_of(source));
        return undefined_value;
    }
    const target_length: f64 = @floatFromInt(typed_array_object.length_of(target));
    const array_like = try conversions.to_object(rt, source);
    const source_length = try conversions.length_of_array_like(rt, array_like);
    if (source_length + offset > target_length) {
        return errors.throw_range_error(rt, "offset is out of bounds");
    }
    var index: f64 = 0;
    while (index < source_length) : (index += 1) {
        const element = try object.get_property(rt, array_like, object.key_from_number(rt, index));
        try typed_array_object.set_element(rt, target, offset + index, element);
    }
    return undefined_value;
}

//
// The `this` check of set: a typed array (bounds are checked after ToIntegerOrInfinity(offset)).
//
pub fn validate_set_target(rt: *Runtime, this: Value) Thrown!*TypedArrayObject {
    if (!value_module.is_object(this) or object_layout.class_of(this) != .typed_array) {
        return errors.throw_type_error(rt, "this is not a typed array.");
    }
    return typed_array_object.typed_array_of(this);
}

//
// SetTypedArrayFromTypedArray (23.2.3.26.1).
//
pub fn set_from_typed_array(rt: *Runtime, target: *TypedArrayObject, offset: f64, source: *TypedArrayObject) Thrown!void {
    if (typed_array_object.is_out_of_bounds(source)) {
        return errors.throw_type_error(rt, "Cannot perform this operation on a detached or out-of-bounds TypedArray");
    }
    const target_type = typed_array_object.element_type_of(target);
    const source_type = typed_array_object.element_type_of(source);
    if (elements_module.is_bigint_type(target_type) != elements_module.is_bigint_type(source_type)) {
        return errors.throw_type_error(rt, "Cannot mix BigInt and other types, use explicit conversions");
    }
    const source_length = typed_array_object.length_of(source);
    const target_length: f64 = @floatFromInt(typed_array_object.length_of(target));
    if (@as(f64, @floatFromInt(source_length)) + offset > target_length) {
        return errors.throw_range_error(rt, "offset is out of bounds");
    }
    const gpa = runtime_state.system_allocator(rt);
    const count: usize = @intCast(source_length);
    const bits = gpa.alloc(u64, count) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(bits);
    for (bits, 0..) |*item, index| {
        item.* = typed_array_object.load_element_bits(source, index);
    }
    const start: u64 = @intFromFloat(offset);
    const same_bits = source_type == target_type or elements_module.is_bigint_type(target_type);
    for (bits, 0..) |item, index| {
        var stored = item;
        if (!same_bits) {
            stored = elements_module.number_to_bits(target_type, elements_module.bits_to_number(source_type, item));
        }
        typed_array_object.store_element_bits(target, start + index, stored);
    }
}

//
// %TypedArray%.prototype.toLocaleString(): each element's toLocaleString(), joined with ",".
//
pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate(rt, call.this);
    const length = typed_array_object.length_of(typed_array);
    const separator = string.string_from_latin1(rt, ",");
    var result = runtime_state.name_value(rt, .empty);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        if (index > 0) {
            result = try string.concat(rt, result, separator);
        }
        const element = typed_array_object.get_element(rt, typed_array, @floatFromInt(index));
        if (element != undefined_value) {
            const method = try object.get_property(rt, try conversions.to_object(rt, element), define.key_of(rt, "toLocaleString"));
            if (!object.is_callable(method)) {
                return errors.throw_type_error(rt, "toLocaleString is not a function");
            }
            const text = try function.call(rt, method, element, &.{});
            result = try string.concat(rt, result, try conversions.to_string(rt, text));
        }
    }
    return result;
}

//
// %TypedArray%.of(...items).
//
pub fn typed_array_of_items(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const items = call.arguments;
    if (!object.is_constructor(call.this)) {
        return errors.throw_type_error(rt, "this is not a constructor");
    }
    const typed_array = try create_from_constructor(rt, call.this, .{ .length = items.len });
    for (items, 0..) |item, index| {
        try typed_array_object.set_element(rt, typed_array, @floatFromInt(index), item);
    }
    return value_of_typed_array(typed_array);
}

//
// %TypedArray%.from(source, mapFn, thisArg): the iterator path collects the values first, the
// array-like path reads them one by one.
//
pub fn typed_array_from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const constructor = call.this;
    if (!object.is_constructor(constructor)) {
        return errors.throw_type_error(rt, "this is not a constructor");
    }
    const map_function = argument(call, 1);
    if (map_function != undefined_value and !object.is_callable(map_function)) {
        return errors.throw_type_error(rt, "mapFn is not a function");
    }
    const this_argument = argument(call, 2);
    var source = argument(call, 0);
    const iterator_method = try conversions.get_method(rt, source, runtime_state.well_known_symbol(rt, .iterator));
    if (iterator_method != undefined_value) {
        const record = try iteration.get_iterator(rt, source, false);
        const list = array_module.create_array(rt, 0);
        while (true) {
            const next = try iteration.step(rt, record);
            if (next == value_module.empty_value) {
                break;
            }
            array_module.append(rt, list, next);
        }
        source = list;
    } else {
        source = try conversions.to_object(rt, source);
    }
    const length_number = try conversions.length_of_array_like(rt, source);
    const length: u64 = @intFromFloat(length_number);
    const typed_array = try create_from_constructor(rt, constructor, .{ .length = length });
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const position: f64 = @floatFromInt(index);
        var element = try object.get_property(rt, source, object.key_from_number(rt, position));
        if (map_function != undefined_value) {
            const arguments = [_]Value{ element, value_module.from_number(position) };
            element = try function.call(rt, map_function, this_argument, &arguments);
        }
        try typed_array_object.set_element(rt, typed_array, position, element);
    }
    return value_of_typed_array(typed_array);
}
