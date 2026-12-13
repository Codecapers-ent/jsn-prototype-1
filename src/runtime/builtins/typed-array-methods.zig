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

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const TypedArrayObject = typed_array_object.TypedArrayObject;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// Installs this area's built-ins on %TypedArray%.prototype (typed-arrays.zig installs it first).
//
pub fn install(rt: *Runtime) void {
    install_methods(rt, runtime_state.intrinsic(rt, .typed_array_prototype));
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
    _ = define.define_method(rt, prototype, "join", join, 1);
    _ = define.define_method(rt, prototype, "keys", keys, 0);
    _ = define.define_method(rt, prototype, "entries", entries, 0);
    const values_function = define.define_method(rt, prototype, "values", values, 0);
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_builtin_property(rt, prototype, iterator_key, values_function);
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    const to_string_function = object.get(rt, array_prototype, define.key_of(rt, "toString"), array_prototype) catch {
        return;
    };
    object.define_builtin_property(rt, prototype, define.key_of(rt, "toString"), to_string_function);
}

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
