//
// The Array constructor (Array, Array.isArray, Array.of, Array.from, Array.fromAsync,
// Array[Symbol.species]) and every Array.prototype method of ECMA-262 2025 clause 23.1, with
// Symbol.unscopables. Each works on any array-like `this` through property gets and sets, as
// ECMA-262 writes them, and keeps holes.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const iterator_builtins = @import("iterator.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const iteration_kind = object_layout.iteration_kind;
const undefined_value = value_module.undefined_value;

//
// The largest length an array may have, 2^32 - 1.
//
pub const length_max: f64 = 4294967295;

//
// The largest length of an array-like a method may produce, 2^53 - 1.
//
pub const safe_length_max: f64 = 9007199254740991;

//
// Installs Array and Array.prototype.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype_layout = object.allocate_object(rt, object_layout.ArrayObject, .array, object_prototype);
    prototype_layout.object.header.flags |= object_layout.object_flag.dense_elements;
    prototype_layout.length = 0;
    const prototype = object_layout.value_of_object(&prototype_layout.object);
    define.set_intrinsic(rt, .array_prototype, prototype);
    const constructor = define.create_constructor(rt, array_constructor, "Array", 1, prototype, 0);
    define.set_intrinsic(rt, .array_constructor, constructor);
    _ = define.define_method(rt, constructor, "isArray", is_array, 1);
    _ = define.define_method(rt, constructor, "of", array_of, 0);
    _ = define.define_method(rt, constructor, "from", array_from, 1);
    _ = define.define_method(rt, constructor, "fromAsync", array_from_async, 1);
    define.define_getter(rt, constructor, runtime_state.well_known_symbol(rt, .species), species_getter, null);
    _ = define.define_method(rt, prototype, "at", at, 1);
    _ = define.define_method(rt, prototype, "concat", concat, 1);
    _ = define.define_method(rt, prototype, "entries", entries, 0);
    _ = define.define_method(rt, prototype, "every", every, 1);
    _ = define.define_method(rt, prototype, "fill", fill, 1);
    _ = define.define_method(rt, prototype, "filter", filter, 1);
    _ = define.define_method(rt, prototype, "find", find, 1);
    _ = define.define_method(rt, prototype, "findIndex", find_index, 1);
    _ = define.define_method(rt, prototype, "findLast", find_last, 1);
    _ = define.define_method(rt, prototype, "findLastIndex", find_last_index, 1);
    _ = define.define_method(rt, prototype, "flat", flat, 0);
    _ = define.define_method(rt, prototype, "forEach", for_each, 1);
    _ = define.define_method(rt, prototype, "includes", includes, 1);
    _ = define.define_method(rt, prototype, "indexOf", index_of, 1);
    _ = define.define_method(rt, prototype, "join", join, 1);
    _ = define.define_method(rt, prototype, "keys", keys, 0);
    _ = define.define_method(rt, prototype, "lastIndexOf", last_index_of, 1);
    _ = define.define_method(rt, prototype, "map", map, 1);
    _ = define.define_method(rt, prototype, "pop", pop, 0);
    _ = define.define_method(rt, prototype, "push", push, 1);
    _ = define.define_method(rt, prototype, "reduce", reduce, 1);
    _ = define.define_method(rt, prototype, "reduceRight", reduce_right, 1);
    _ = define.define_method(rt, prototype, "reverse", reverse, 0);
    _ = define.define_method(rt, prototype, "shift", shift, 0);
    _ = define.define_method(rt, prototype, "slice", slice, 2);
    _ = define.define_method(rt, prototype, "some", some, 1);
    _ = define.define_method(rt, prototype, "sort", sort, 1);
    _ = define.define_method(rt, prototype, "splice", splice, 2);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_method(rt, prototype, "unshift", unshift, 1);
    _ = define.define_method(rt, prototype, "copyWithin", copy_within, 2);
    _ = define.define_method(rt, prototype, "flatMap", flat_map, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", to_locale_string, 0);
    _ = define.define_method(rt, prototype, "toReversed", to_reversed, 0);
    _ = define.define_method(rt, prototype, "toSorted", to_sorted, 1);
    _ = define.define_method(rt, prototype, "toSpliced", to_spliced, 2);
    _ = define.define_method(rt, prototype, "with", with, 2);
    const values_function = define.define_method(rt, prototype, "values", values, 0);
    define.set_intrinsic(rt, .array_prototype_values, values_function);
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_builtin_property(rt, prototype, iterator_key, values_function);
    const unscopables_key = runtime_state.well_known_symbol(rt, .unscopables);
    const unscopables = unscopables_list(rt);
    object.define_property_with_attributes(rt, prototype, unscopables_key, unscopables, attribute.configurable);
}

//
// The names Array.prototype[Symbol.unscopables] hides from `with` scopes.
//
pub const unscopable_names = [_][]const u8{
    "at",       "copyWithin", "entries",  "fill",      "find",       "findIndex",
    "findLast", "findLastIndex", "flat",  "flatMap",   "includes",   "keys",
    "toReversed", "toSorted",  "toSpliced", "values",
};

//
// Builds the null-prototype object of Array.prototype[Symbol.unscopables].
//
pub fn unscopables_list(rt: *Runtime) Value {
    const list = object.create_object(rt, value_module.null_value);
    for (unscopable_names) |name| {
        define.define_value(rt, list, name, value_module.true_value, attribute.default_data);
    }
    return list;
}

//
// Returns the property key of an index below 2^53.
//
pub fn key_at(rt: *Runtime, index: f64) Value {
    return object.key_from_number(rt, index);
}

//
// Get(O, ToString(index)).
//
pub fn get_at(rt: *Runtime, target: Value, index: f64) Thrown!Value {
    return object.get(rt, target, key_at(rt, index), target);
}

//
// Set(O, ToString(index), value, true).
//
pub fn set_at(rt: *Runtime, target: Value, index: f64, value: Value) Thrown!void {
    try object.set_property(rt, target, key_at(rt, index), value);
}

//
// HasProperty(O, ToString(index)).
//
pub fn has_at(rt: *Runtime, target: Value, index: f64) Thrown!bool {
    return object.has_property(rt, target, key_at(rt, index));
}

//
// DeletePropertyOrThrow(O, ToString(index)).
//
pub fn delete_at(rt: *Runtime, target: Value, index: f64) Thrown!void {
    const key = key_at(rt, index);
    if (!try object.delete(rt, target, key)) {
        return errors.throw_type_error_key(rt, "Cannot delete property '", key, "' of [object Array]");
    }
}

//
// Set(O, "length", length, true).
//
pub fn set_length(rt: *Runtime, target: Value, length: f64) Thrown!void {
    try object.set_property(rt, target, runtime_state.name_value(rt, .length), value_module.from_number(length));
}

//
// Throws V8's TypeError for a callback argument that is not a function.
//
pub fn require_callable(rt: *Runtime, callback: Value) Thrown!void {
    if (!object.is_callable(callback)) {
        var message: errors.MessageText = .empty;
        errors.append_value(rt, &message, callback);
        errors.append_text(rt, &message, " is not a function");
        return errors.throw_built(rt, .type_error, &message);
    }
}

//
// Resolves a relative index argument (negative counts from the end) against a length.
//
pub fn relative_index(rt: *Runtime, value: Value, length: f64, default: f64) Thrown!f64 {
    if (value == undefined_value) {
        return default;
    }
    const relative = try conversions.to_integer_or_infinity(rt, value);
    if (relative < 0) {
        return @max(length + relative, 0);
    }
    return @min(relative, length);
}

//
// ArrayCreate(length): a new array of a length, throwing a RangeError above 2^32 - 1.
//
pub fn array_create(rt: *Runtime, length: f64) Thrown!Value {
    if (length > length_max) {
        return errors.throw_range_error(rt, "Invalid array length");
    }
    const made = array.create_array(rt, 0);
    if (length > 0) {
        try set_length(rt, made, length);
    }
    return made;
}

//
// ArraySpeciesCreate(originalArray, length): an array made by originalArray's
// constructor[Symbol.species], or a plain array.
//
pub fn array_species_create(rt: *Runtime, original: Value, length: f64) Thrown!Value {
    if (!try object.is_array_or_throw(rt, original)) {
        return array_create(rt, length);
    }
    var constructor = try object.get_named(rt, original, .constructor);
    if (value_module.is_object(constructor)) {
        constructor = try object.get(rt, constructor, runtime_state.well_known_symbol(rt, .species), constructor);
        if (constructor == value_module.null_value) {
            constructor = undefined_value;
        }
    }
    if (constructor == undefined_value or constructor == runtime_state.intrinsic(rt, .array_constructor)) {
        return array_create(rt, length);
    }
    if (!object.is_constructor(constructor)) {
        return errors.throw_type_error(rt, "object.constructor[Symbol.species] is not a constructor");
    }
    const arguments = [_]Value{value_module.from_number(length)};
    return function.construct(rt, constructor, &arguments, constructor);
}

//
// Array(...items) and new Array(length).
//
pub fn array_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var new_target = call.new_target;
    if (new_target == undefined_value) {
        new_target = call.callee;
    }
    const prototype = try function.prototype_from_constructor(rt, new_target, .array_prototype);
    var made: Value = undefined;
    if (call.arguments.len == 1 and value_module.is_number(call.arguments[0])) {
        const length = value_module.to_number_unchecked(call.arguments[0]);
        if (length != @trunc(length) or length < 0 or length > length_max) {
            return errors.throw_range_error(rt, "Invalid array length");
        }
        made = try array_create(rt, length);
    } else {
        made = array.create_array_from(rt, call.arguments);
    }
    object_layout.object_of(made).prototype = prototype;
    return made;
}

//
// Array.isArray(value).
//
pub fn is_array(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_boolean(try object.is_array_or_throw(rt, argument(call, 0)));
}

//
// Array.of(...items).
//
pub fn array_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return adopt_into_constructor(rt, call.this, array.create_array_from(rt, call.arguments), true);
}

//
// For Array.of and Array.from called on another constructor C (a subclass): new C(length) (or
// new C() for an iterable), then each element of `plain` defined on it and its length set.
//
pub fn adopt_into_constructor(rt: *Runtime, constructor: Value, plain: Value, pass_length: bool) Thrown!Value {
    if (!object.is_constructor(constructor) or constructor == runtime_state.intrinsic(rt, .array_constructor)) {
        return plain;
    }
    const length = try conversions.length_of_array_like(rt, plain);
    const arguments = [_]Value{value_module.from_number(length)};
    const made = try function.construct(rt, constructor, if (pass_length) &arguments else &.{}, constructor);
    var index: f64 = 0;
    while (index < length) : (index += 1) {
        try object.create_data_property_or_throw(rt, made, key_at(rt, index), try get_at(rt, plain, index));
    }
    try set_length(rt, made, length);
    return made;
}

//
// get Array[Symbol.species]: `this`.
//
pub fn species_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return call.this;
}

//
// Array.from(items, mapFn, thisArg): from an iterable, else from an array-like.
//
pub fn array_from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const constructor = call.this;
    const items = argument(call, 0);
    const map_function = argument(call, 1);
    const this_argument = argument(call, 2);
    if (map_function != undefined_value) {
        try require_callable(rt, map_function);
    }
    if (value_module.is_nullish(items)) {
        var message: errors.MessageText = .empty;
        errors.append_value(rt, &message, items);
        errors.append_text(rt, &message, " is not iterable (cannot read property Symbol(Symbol.iterator))");
        return errors.throw_built(rt, .type_error, &message);
    }
    const use_constructor = object.is_constructor(constructor) and
        constructor != runtime_state.intrinsic(rt, .array_constructor);
    const method = try conversions.get_method(rt, items, runtime_state.well_known_symbol(rt, .iterator));
    if (method != undefined_value) {
        const result = if (use_constructor) try function.construct(rt, constructor, &.{}, constructor) else array.create_array(rt, 0);
        const record = try iteration.get_iterator_with_method(rt, items, method);
        var index: f64 = 0;
        while (true) {
            var next = try iteration.step(rt, record);
            if (next == value_module.empty_value) {
                try set_length(rt, result, index);
                return result;
            }
            if (map_function != undefined_value) {
                const arguments = [_]Value{ next, value_module.from_number(index) };
                next = function.call(rt, map_function, this_argument, &arguments) catch |thrown| {
                    iteration.close_on_throw(rt, record);
                    return thrown;
                };
            }
            if (use_constructor) {
                object.create_data_property_or_throw(rt, result, key_at(rt, index), next) catch |thrown| {
                    iteration.close_on_throw(rt, record);
                    return thrown;
                };
            } else {
                array.append(rt, result, next);
            }
            index += 1;
        }
    }
    const source = try conversions.to_object(rt, items);
    const length = try conversions.length_of_array_like(rt, source);
    var result: Value = undefined;
    if (use_constructor) {
        const arguments = [_]Value{value_module.from_number(length)};
        result = try function.construct(rt, constructor, &arguments, constructor);
    } else {
        result = try array_create(rt, length);
    }
    var index: f64 = 0;
    while (index < length) : (index += 1) {
        var element = try get_at(rt, source, index);
        if (map_function != undefined_value) {
            const arguments = [_]Value{ element, value_module.from_number(index) };
            element = try function.call(rt, map_function, this_argument, &arguments);
        }
        try object.create_data_property_or_throw(rt, result, key_at(rt, index), element);
    }
    try set_length(rt, result, length);
    return result;
}

//
// The receiver of an Array.prototype method: ToObject(this) and its length.
//
pub const Receiver = struct {
    target: Value,
    length: f64,
};

//
// Converts `this` to an object and reads its length.
//
pub fn receiver_of(rt: *Runtime, call: *const NativeCall) Thrown!Receiver {
    const target = try conversions.to_object(rt, call.this);
    const length = try conversions.length_of_array_like(rt, target);
    return .{
        .target = target,
        .length = length,
    };
}

//
// Array.prototype.values() and [Symbol.iterator]().
//
pub fn values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, call.this);
    return iterator_builtins.create_array_iterator(rt, target, iteration_kind.values);
}

//
// Array.prototype.keys().
//
pub fn keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, call.this);
    return iterator_builtins.create_array_iterator(rt, target, iteration_kind.keys);
}

//
// Array.prototype.entries().
//
pub fn entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, call.this);
    return iterator_builtins.create_array_iterator(rt, target, iteration_kind.entries);
}

//
// Array.prototype.at(index).
//
pub fn at(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const relative = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    var index = relative;
    if (relative < 0) {
        index = receiver.length + relative;
    }
    if (index < 0 or index >= receiver.length) {
        return undefined_value;
    }
    return get_at(rt, receiver.target, index);
}

//
// Array.prototype.push(...items): returns the new length.
//
pub fn push(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const count: f64 = @floatFromInt(call.arguments.len);
    if (receiver.length + count > safe_length_max) {
        return errors.throw_type_error(rt, "Pushing elements past 2^53-1 length");
    }
    var length = receiver.length;
    var pushed: usize = 0;
    if (object_layout.class_of(receiver.target) == .array and call.arguments.len > 0) {
        // set_element_fast appends only when the array is dense and extensible, its length
        // writable and no prototype has the index, as a setter there must run. With no items
        // the length is still set below, which throws on a frozen array.
        while (pushed < call.arguments.len) : (pushed += 1) {
            if (!array.set_element_fast(rt, receiver.target, key_at(rt, length), call.arguments[pushed])) {
                break;
            }
            length += 1;
        }
        if (pushed == call.arguments.len) {
            return value_module.from_number(length);
        }
    }
    for (call.arguments[pushed..]) |item| {
        try set_at(rt, receiver.target, length, item);
        length += 1;
    }
    try set_length(rt, receiver.target, length);
    return value_module.from_number(length);
}

//
// Array.prototype.pop(): removes and returns the last element.
//
pub fn pop(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    if (receiver.length == 0) {
        try set_length(rt, receiver.target, 0);
        return undefined_value;
    }
    const index = receiver.length - 1;
    const element = try get_at(rt, receiver.target, index);
    try delete_at(rt, receiver.target, index);
    try set_length(rt, receiver.target, index);
    return element;
}

//
// Array.prototype.shift(): removes and returns the first element.
//
pub fn shift(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    if (receiver.length == 0) {
        try set_length(rt, receiver.target, 0);
        return undefined_value;
    }
    const first = try get_at(rt, receiver.target, 0);
    try move_elements(rt, receiver.target, 1, 0, receiver.length - 1);
    try delete_at(rt, receiver.target, receiver.length - 1);
    try set_length(rt, receiver.target, receiver.length - 1);
    return first;
}

//
// Moves `count` elements from index `from` to index `to`, deleting where the source has a hole;
// copies upward or downward so no element is overwritten before it moves.
//
pub fn move_elements(rt: *Runtime, target: Value, from: f64, to: f64, count: f64) Thrown!void {
    if (count <= 0) {
        return;
    }
    if (from > to) {
        var offset: f64 = 0;
        while (offset < count) : (offset += 1) {
            try move_element(rt, target, from + offset, to + offset);
        }
        return;
    }
    var offset = count;
    while (offset > 0) {
        offset -= 1;
        try move_element(rt, target, from + offset, to + offset);
    }
}

//
// Moves one element, or deletes the destination when the source is a hole.
//
pub fn move_element(rt: *Runtime, target: Value, from: f64, to: f64) Thrown!void {
    if (try has_at(rt, target, from)) {
        try set_at(rt, target, to, try get_at(rt, target, from));
    } else {
        try delete_at(rt, target, to);
    }
}

//
// Array.prototype.unshift(...items): returns the new length.
//
pub fn unshift(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const count: f64 = @floatFromInt(call.arguments.len);
    if (count > 0) {
        if (receiver.length + count > safe_length_max) {
            return errors.throw_type_error(rt, "Invalid array length");
        }
        try move_elements(rt, receiver.target, 0, count, receiver.length);
        for (call.arguments, 0..) |item, position| {
            try set_at(rt, receiver.target, @floatFromInt(position), item);
        }
    }
    try set_length(rt, receiver.target, receiver.length + count);
    return value_module.from_number(receiver.length + count);
}

//
// Array.prototype.slice(start, end).
//
pub fn slice(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const start = try relative_index(rt, argument(call, 0), receiver.length, 0);
    const end = try relative_index(rt, argument(call, 1), receiver.length, receiver.length);
    const result = try array_species_create(rt, receiver.target, @max(end - start, 0));
    var index = start;
    var written: f64 = 0;
    while (index < end) : (index += 1) {
        if (try has_at(rt, receiver.target, index)) {
            try object.create_data_property_or_throw(rt, result, key_at(rt, written), try get_at(rt, receiver.target, index));
        }
        written += 1;
    }
    try set_length(rt, result, written);
    return result;
}

//
// Array.prototype.splice(start, deleteCount, ...items): returns the removed elements.
//
pub fn splice(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const length = receiver.length;
    const start = try relative_index(rt, argument(call, 0), length, 0);
    var delete_count: f64 = 0;
    if (call.arguments.len == 1) {
        delete_count = length - start;
    } else if (call.arguments.len > 1) {
        const requested = try conversions.to_integer_or_infinity(rt, call.arguments[1]);
        delete_count = @min(@max(requested, 0), length - start);
    }
    var items: []const Value = &.{};
    if (call.arguments.len > 2) {
        items = call.arguments[2..];
    }
    const item_count: f64 = @floatFromInt(items.len);
    if (length + item_count - delete_count > safe_length_max) {
        return errors.throw_type_error(rt, "Invalid array length");
    }
    const removed = try array_species_create(rt, receiver.target, delete_count);
    var offset: f64 = 0;
    while (offset < delete_count) : (offset += 1) {
        if (try has_at(rt, receiver.target, start + offset)) {
            const element = try get_at(rt, receiver.target, start + offset);
            try object.create_data_property_or_throw(rt, removed, key_at(rt, offset), element);
        }
    }
    try set_length(rt, removed, delete_count);
    const tail = length - start - delete_count;
    if (item_count < delete_count) {
        try move_elements(rt, receiver.target, start + delete_count, start + item_count, tail);
        var index = length;
        while (index > length - delete_count + item_count) {
            index -= 1;
            try delete_at(rt, receiver.target, index);
        }
    } else if (item_count > delete_count) {
        try move_elements(rt, receiver.target, start + delete_count, start + item_count, tail);
    }
    for (items, 0..) |item, position| {
        try set_at(rt, receiver.target, start + @as(f64, @floatFromInt(position)), item);
    }
    try set_length(rt, receiver.target, length - delete_count + item_count);
    return removed;
}

//
// IsConcatSpreadable(O): Symbol.isConcatSpreadable when defined, else IsArray.
//
pub fn is_concat_spreadable(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const key = runtime_state.well_known_symbol(rt, .is_concat_spreadable);
    const spreadable = try object.get(rt, value, key, value);
    if (spreadable != undefined_value) {
        return conversions.to_boolean(spreadable);
    }
    return object.is_array_or_throw(rt, value);
}

//
// Array.prototype.concat(...items).
//
pub fn concat(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const first = try conversions.to_object(rt, call.this);
    const result = try array_species_create(rt, first, 0);
    var written: f64 = 0;
    var position: usize = 0;
    while (position <= call.arguments.len) : (position += 1) {
        var item = first;
        if (position > 0) {
            item = call.arguments[position - 1];
        }
        if (try is_concat_spreadable(rt, item)) {
            const length = try conversions.length_of_array_like(rt, item);
            if (written + length > safe_length_max) {
                return errors.throw_type_error(rt, "Invalid array length");
            }
            var index: f64 = 0;
            while (index < length) : (index += 1) {
                if (try has_at(rt, item, index)) {
                    try object.create_data_property_or_throw(rt, result, key_at(rt, written), try get_at(rt, item, index));
                }
                written += 1;
            }
        } else {
            try object.create_data_property_or_throw(rt, result, key_at(rt, written), item);
            written += 1;
        }
    }
    try set_length(rt, result, written);
    return result;
}

//
// Array.prototype.join(separator): elements as strings, undefined and null as "", between
// separators ("," by default). An array already being joined joins as "" (cycles).
//
pub fn join(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    var separator = string.string_from_latin1(rt, ",");
    const separator_argument = argument(call, 0);
    if (separator_argument != undefined_value) {
        separator = try conversions.to_string(rt, separator_argument);
    }
    for (rt.join_stack.items) |active| {
        if (active == receiver.target) {
            return runtime_state.name_value(rt, .empty);
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    rt.join_stack.append(gpa, receiver.target) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer _ = rt.join_stack.pop();

    var result = runtime_state.name_value(rt, .empty);
    var index: f64 = 0;
    while (index < receiver.length) : (index += 1) {
        if (index > 0) {
            result = try string.concat(rt, result, separator);
        }
        const element = try get_at(rt, receiver.target, index);
        if (!value_module.is_nullish(element)) {
            result = try string.concat(rt, result, try conversions.to_string(rt, element));
        }
    }
    return result;
}

//
// Array.prototype.toString(): this.join(), or Object.prototype.toString when join is not
// callable.
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, call.this);
    const join_function = try object.get(rt, target, define.key_of(rt, "join"), target);
    if (object.is_callable(join_function)) {
        return function.call(rt, join_function, target, &.{});
    }
    const fallback = runtime_state.intrinsic(rt, .object_prototype_to_string);
    return function.call(rt, fallback, target, &.{});
}

//
// Array.prototype.reverse().
//
pub fn reverse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    var lower: f64 = 0;
    const middle = @floor(receiver.length / 2);
    while (lower < middle) : (lower += 1) {
        const upper = receiver.length - lower - 1;
        const lower_exists = try has_at(rt, receiver.target, lower);
        var lower_value = undefined_value;
        if (lower_exists) {
            lower_value = try get_at(rt, receiver.target, lower);
        }
        const upper_exists = try has_at(rt, receiver.target, upper);
        var upper_value = undefined_value;
        if (upper_exists) {
            upper_value = try get_at(rt, receiver.target, upper);
        }
        if (upper_exists) {
            try set_at(rt, receiver.target, lower, upper_value);
        } else if (lower_exists) {
            try delete_at(rt, receiver.target, lower);
        }
        if (lower_exists) {
            try set_at(rt, receiver.target, upper, lower_value);
        } else if (upper_exists) {
            try delete_at(rt, receiver.target, upper);
        }
    }
    return receiver.target;
}

//
// Array.prototype.fill(value, start, end).
//
pub fn fill(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const start = try relative_index(rt, argument(call, 1), receiver.length, 0);
    const end = try relative_index(rt, argument(call, 2), receiver.length, receiver.length);
    var index = start;
    while (index < end) : (index += 1) {
        try set_at(rt, receiver.target, index, argument(call, 0));
    }
    return receiver.target;
}

//
// Array.prototype.indexOf(search, fromIndex): strict equality, skipping holes.
//
pub fn index_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    if (receiver.length == 0) {
        return value_module.from_number(-1);
    }
    var index = try relative_index(rt, argument(call, 1), receiver.length, 0);
    while (index < receiver.length) : (index += 1) {
        if (try has_at(rt, receiver.target, index)) {
            const element = try get_at(rt, receiver.target, index);
            if (operators.strictly_equal(rt, element, argument(call, 0))) {
                return value_module.from_number(index);
            }
        }
    }
    return value_module.from_number(-1);
}

//
// Array.prototype.lastIndexOf(search, fromIndex).
//
pub fn last_index_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    if (receiver.length == 0) {
        return value_module.from_number(-1);
    }
    var index = receiver.length - 1;
    if (call.arguments.len > 1) {
        const relative = try conversions.to_integer_or_infinity(rt, call.arguments[1]);
        if (relative >= 0) {
            index = @min(relative, receiver.length - 1);
        } else {
            index = receiver.length + relative;
        }
    }
    while (index >= 0) : (index -= 1) {
        if (try has_at(rt, receiver.target, index)) {
            const element = try get_at(rt, receiver.target, index);
            if (operators.strictly_equal(rt, element, argument(call, 0))) {
                return value_module.from_number(index);
            }
        }
    }
    return value_module.from_number(-1);
}

//
// Array.prototype.includes(search, fromIndex): SameValueZero, holes read as undefined.
//
pub fn includes(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    if (receiver.length == 0) {
        return value_module.false_value;
    }
    var index = try relative_index(rt, argument(call, 1), receiver.length, 0);
    while (index < receiver.length) : (index += 1) {
        const element = try get_at(rt, receiver.target, index);
        if (conversions.same_value_zero(rt, element, argument(call, 0))) {
            return value_module.true_value;
        }
    }
    return value_module.false_value;
}

//
// What a callback loop of find, some, every and the others does with each result.
//
pub const Search = enum {
    find,
    find_index,
    find_last,
    find_last_index,
};

//
// FindViaPredicate: calls the predicate on every index, holes included, from either end.
//
pub fn find_via_predicate(rt: *Runtime, call: *const NativeCall, search: Search) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const predicate = argument(call, 0);
    try require_callable(rt, predicate);
    const backwards = search == .find_last or search == .find_last_index;
    var step: f64 = 0;
    while (step < receiver.length) : (step += 1) {
        var index = step;
        if (backwards) {
            index = receiver.length - 1 - step;
        }
        const element = try get_at(rt, receiver.target, index);
        const arguments = [_]Value{ element, value_module.from_number(index), receiver.target };
        const result = try function.call(rt, predicate, argument(call, 1), &arguments);
        if (conversions.to_boolean(result)) {
            if (search == .find or search == .find_last) {
                return element;
            }
            return value_module.from_number(index);
        }
    }
    if (search == .find or search == .find_last) {
        return undefined_value;
    }
    return value_module.from_number(-1);
}

//
// Array.prototype.find(predicate, thisArg).
//
pub fn find(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return find_via_predicate(rt, call, .find);
}

//
// Array.prototype.findIndex(predicate, thisArg).
//
pub fn find_index(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return find_via_predicate(rt, call, .find_index);
}

//
// Array.prototype.findLast(predicate, thisArg).
//
pub fn find_last(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return find_via_predicate(rt, call, .find_last);
}

//
// Array.prototype.findLastIndex(predicate, thisArg).
//
pub fn find_last_index(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return find_via_predicate(rt, call, .find_last_index);
}

//
// What forEach, map, filter, some and every build from the callback's results.
//
pub const Each = enum {
    for_each,
    map,
    filter,
    some,
    every,
};

//
// The callback loop of forEach, map, filter, some and every: skips holes, passes (element,
// index, array) with thisArg.
//
pub fn each_element(rt: *Runtime, call: *const NativeCall, each: Each) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const callback = argument(call, 0);
    try require_callable(rt, callback);
    var result = undefined_value;
    if (each == .map) {
        result = try array_species_create(rt, receiver.target, receiver.length);
    } else if (each == .filter) {
        result = try array_species_create(rt, receiver.target, 0);
    }
    var written: f64 = 0;
    var index: f64 = 0;
    while (index < receiver.length) : (index += 1) {
        if (!try has_at(rt, receiver.target, index)) {
            continue;
        }
        const element = try get_at(rt, receiver.target, index);
        const arguments = [_]Value{ element, value_module.from_number(index), receiver.target };
        const returned = try function.call(rt, callback, argument(call, 1), &arguments);
        switch (each) {
            .for_each => {},
            .map => {
                try object.create_data_property_or_throw(rt, result, key_at(rt, index), returned);
            },
            .filter => {
                if (conversions.to_boolean(returned)) {
                    try object.create_data_property_or_throw(rt, result, key_at(rt, written), element);
                    written += 1;
                }
            },
            .some => {
                if (conversions.to_boolean(returned)) {
                    return value_module.true_value;
                }
            },
            .every => {
                if (!conversions.to_boolean(returned)) {
                    return value_module.false_value;
                }
            },
        }
    }
    if (each == .some) {
        return value_module.false_value;
    }
    if (each == .every) {
        return value_module.true_value;
    }
    return result;
}

//
// Array.prototype.forEach(callback, thisArg).
//
pub fn for_each(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return each_element(rt, call, .for_each);
}

//
// Array.prototype.map(callback, thisArg).
//
pub fn map(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return each_element(rt, call, .map);
}

//
// Array.prototype.filter(callback, thisArg).
//
pub fn filter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return each_element(rt, call, .filter);
}

//
// Array.prototype.some(callback, thisArg).
//
pub fn some(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return each_element(rt, call, .some);
}

//
// Array.prototype.every(callback, thisArg).
//
pub fn every(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return each_element(rt, call, .every);
}

//
// The fold of reduce and reduceRight: skips holes; with no initial value starts from the first
// present element, and throws when there is none.
//
pub fn fold(rt: *Runtime, call: *const NativeCall, backwards: bool) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const callback = argument(call, 0);
    try require_callable(rt, callback);
    var step: f64 = 0;
    var accumulator = undefined_value;
    var has_accumulator = call.arguments.len > 1;
    if (has_accumulator) {
        accumulator = call.arguments[1];
    }
    while (step < receiver.length) : (step += 1) {
        var index = step;
        if (backwards) {
            index = receiver.length - 1 - step;
        }
        if (!try has_at(rt, receiver.target, index)) {
            continue;
        }
        const element = try get_at(rt, receiver.target, index);
        if (!has_accumulator) {
            accumulator = element;
            has_accumulator = true;
            continue;
        }
        const arguments = [_]Value{ accumulator, element, value_module.from_number(index), receiver.target };
        accumulator = try function.call(rt, callback, undefined_value, &arguments);
    }
    if (!has_accumulator) {
        return errors.throw_type_error(rt, "Reduce of empty array with no initial value");
    }
    return accumulator;
}

//
// Array.prototype.reduce(callback, initialValue).
//
pub fn reduce(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return fold(rt, call, false);
}

//
// Array.prototype.reduceRight(callback, initialValue).
//
pub fn reduce_right(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return fold(rt, call, true);
}

//
// Array.prototype.flat(depth): FlattenIntoArray to a depth (1 by default).
//
pub fn flat(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    var depth: f64 = 1;
    if (argument(call, 0) != undefined_value) {
        depth = @max(try conversions.to_integer_or_infinity(rt, argument(call, 0)), 0);
    }
    const result = try array_species_create(rt, receiver.target, 0);
    _ = try flatten_into(rt, result, receiver.target, receiver.length, 0, depth);
    return result;
}

//
// FlattenIntoArray: defines the present elements of a source on the result from index start,
// descending into arrays while depth is left. Returns the index after the last one written.
//
pub fn flatten_into(rt: *Runtime, result: Value, source: Value, length: f64, start: f64, depth: f64) Thrown!f64 {
    std.debug.assert(start >= 0);
    std.debug.assert(depth >= 0);
    var written = start;
    var index: f64 = 0;
    while (index < length) : (index += 1) {
        if (!try has_at(rt, source, index)) {
            continue;
        }
        const element = try get_at(rt, source, index);
        if (depth > 0 and try object.is_array_or_throw(rt, element)) {
            try object.enter_native(rt);
            defer object.leave_native(rt);

            const inner_length = try conversions.length_of_array_like(rt, element);
            written = try flatten_into(rt, result, element, inner_length, written, depth - 1);
            continue;
        }
        written = try flatten_write(rt, result, written, element);
    }
    return written;
}

//
// Defines one flattened element at index written and returns the next index, throwing when the
// index passes the largest safe length.
//
fn flatten_write(rt: *Runtime, result: Value, written: f64, element: Value) Thrown!f64 {
    std.debug.assert(written >= 0);
    std.debug.assert(written == @trunc(written));
    if (written >= safe_length_max) {
        return errors.throw_type_error(rt, "Array length exceeds the largest safe integer");
    }
    try object.create_data_property_or_throw(rt, result, key_at(rt, written), element);
    return written + 1;
}

//
// Array.prototype.sort(comparator): a stable merge sort of the present elements (undefined
// last, holes after), by the comparator or by string order.
//
pub fn sort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const comparator = argument(call, 0);
    if (comparator != undefined_value and !object.is_callable(comparator)) {
        return errors.throw_type_error(rt, "The comparison function must be either a function or undefined");
    }
    const receiver = try receiver_of(rt, call);
    if (receiver.length <= 1) {
        return receiver.target;
    }
    const items = array.create_array(rt, 0);
    var undefined_count: f64 = 0;
    var index: f64 = 0;
    while (index < receiver.length) : (index += 1) {
        if (!try has_at(rt, receiver.target, index)) {
            continue;
        }
        const element = try get_at(rt, receiver.target, index);
        if (element == undefined_value) {
            undefined_count += 1;
        } else {
            array.append(rt, items, element);
        }
    }
    const scratch = array.create_array(rt, 0);
    for (array.dense_elements_of(items)) |element| {
        array.append(rt, scratch, element);
    }
    try merge_sort(rt, array.dense_elements_of(items), array.dense_elements_of(scratch), comparator);
    var written: f64 = 0;
    for (array.dense_elements_of(items)) |element| {
        try set_at(rt, receiver.target, written, element);
        written += 1;
    }
    var remaining = undefined_count;
    while (remaining > 0) : (remaining -= 1) {
        try set_at(rt, receiver.target, written, undefined_value);
        written += 1;
    }
    while (written < receiver.length) : (written += 1) {
        try delete_at(rt, receiver.target, written);
    }
    return receiver.target;
}

//
// Sorts `items` stably with `scratch` (a copy of the same length) as merge space.
//
pub fn merge_sort(rt: *Runtime, items: []Value, scratch: []Value, comparator: Value) Thrown!void {
    assert(items.len == scratch.len);
    if (items.len < 2) {
        return;
    }
    const middle = items.len / 2;
    try merge_sort(rt, scratch[0..middle], items[0..middle], comparator);
    try merge_sort(rt, scratch[middle..], items[middle..], comparator);
    var left: usize = 0;
    var right: usize = middle;
    var output: usize = 0;
    while (output < items.len) : (output += 1) {
        var take_left = right >= items.len;
        if (left < middle and right < items.len) {
            take_left = !try sorts_before(rt, scratch[right], scratch[left], comparator);
        } else if (left >= middle) {
            take_left = false;
        }
        if (take_left) {
            items[output] = scratch[left];
            left += 1;
        } else {
            items[output] = scratch[right];
            right += 1;
        }
    }
}

//
// SortCompare: whether `left` goes strictly before `right`.
//
pub fn sorts_before(rt: *Runtime, left: Value, right: Value, comparator: Value) Thrown!bool {
    if (comparator != undefined_value) {
        const result = try function.call(rt, comparator, undefined_value, &.{ left, right });
        const number = try conversions.to_number(rt, result);
        return number < 0;
    }
    const left_text = try conversions.to_string(rt, left);
    const right_text = try conversions.to_string(rt, right);
    return string.compare(rt, left_text, right_text) == .lt;
}

//
// Array.prototype.copyWithin(target, start, end): moves a range inside the array, holes kept.
//
pub fn copy_within(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const length = receiver.length;
    const to = try relative_index(rt, argument(call, 0), length, 0);
    const from = try relative_index(rt, argument(call, 1), length, 0);
    const end = try relative_index(rt, argument(call, 2), length, length);
    const count = @min(end - from, length - to);
    if (count <= 0) {
        return receiver.target;
    }
    if (from < to and to < from + count) {
        var offset = count;
        while (offset > 0) {
            offset -= 1;
            try move_element(rt, receiver.target, from + offset, to + offset);
        }
    } else {
        var offset: f64 = 0;
        while (offset < count) : (offset += 1) {
            try move_element(rt, receiver.target, from + offset, to + offset);
        }
    }
    return receiver.target;
}

//
// Array.prototype.flatMap(callback, thisArg): maps, then flattens one level.
//
pub fn flat_map(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const callback = argument(call, 0);
    try require_callable(rt, callback);
    const result = try array_species_create(rt, receiver.target, 0);
    var written: f64 = 0;
    var index: f64 = 0;
    while (index < receiver.length) : (index += 1) {
        if (!try has_at(rt, receiver.target, index)) {
            continue;
        }
        const element = try get_at(rt, receiver.target, index);
        const arguments = [_]Value{ element, value_module.from_number(index), receiver.target };
        const mapped = try function.call(rt, callback, argument(call, 1), &arguments);
        if (try object.is_array_or_throw(rt, mapped)) {
            const inner_length = try conversions.length_of_array_like(rt, mapped);
            written = try flatten_into(rt, result, mapped, inner_length, written, 0);
        } else {
            written = try flatten_write(rt, result, written, mapped);
        }
    }
    return result;
}

//
// Array.prototype.toLocaleString(): each element's toLocaleString(), joined by ",".
//
pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    for (rt.join_stack.items) |active| {
        if (active == receiver.target) {
            return runtime_state.name_value(rt, .empty);
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    rt.join_stack.append(gpa, receiver.target) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer _ = rt.join_stack.pop();

    const separator = string.string_from_latin1(rt, ",");
    var result = runtime_state.name_value(rt, .empty);
    var index: f64 = 0;
    while (index < receiver.length) : (index += 1) {
        if (index > 0) {
            result = try string.concat(rt, result, separator);
        }
        const element = try get_at(rt, receiver.target, index);
        if (!value_module.is_nullish(element)) {
            const holder = try conversions.to_object(rt, element);
            const method = try object.get(rt, holder, define.key_of(rt, "toLocaleString"), element);
            try require_callable(rt, method);
            const text = try function.call(rt, method, element, &.{});
            result = try string.concat(rt, result, try conversions.to_string(rt, text));
        }
    }
    return result;
}

//
// A new array of a length for the copying methods, throwing above 2^32 - 1.
//
pub fn copy_target(rt: *Runtime, length: f64) Thrown!Value {
    if (length > length_max) {
        return errors.throw_range_error(rt, "Invalid array length");
    }
    return array.create_array(rt, 0);
}

//
// Array.prototype.toReversed(): a reversed copy, holes read as undefined.
//
pub fn to_reversed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const result = try copy_target(rt, receiver.length);
    var index = receiver.length;
    while (index > 0) {
        index -= 1;
        array.append(rt, result, try get_at(rt, receiver.target, index));
    }
    return result;
}

//
// Array.prototype.toSorted(comparator): a sorted copy, holes read as undefined.
//
pub fn to_sorted(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const comparator = argument(call, 0);
    if (comparator != undefined_value and !object.is_callable(comparator)) {
        return errors.throw_type_error(rt, "The comparison function must be either a function or undefined");
    }
    const receiver = try receiver_of(rt, call);
    const result = try copy_target(rt, receiver.length);
    var undefined_count: f64 = 0;
    var index: f64 = 0;
    while (index < receiver.length) : (index += 1) {
        const element = try get_at(rt, receiver.target, index);
        if (element == undefined_value) {
            undefined_count += 1;
        } else {
            array.append(rt, result, element);
        }
    }
    const scratch = array.create_array(rt, 0);
    for (array.dense_elements_of(result)) |element| {
        array.append(rt, scratch, element);
    }
    try merge_sort(rt, array.dense_elements_of(result), array.dense_elements_of(scratch), comparator);
    while (undefined_count > 0) : (undefined_count -= 1) {
        array.append(rt, result, undefined_value);
    }
    return result;
}

//
// Array.prototype.toSpliced(start, skipCount, ...items): a copy with a range replaced.
//
pub fn to_spliced(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const length = receiver.length;
    const start = try relative_index(rt, argument(call, 0), length, 0);
    var skip_count: f64 = 0;
    if (call.arguments.len == 1) {
        skip_count = length - start;
    } else if (call.arguments.len > 1) {
        const requested = try conversions.to_integer_or_infinity(rt, call.arguments[1]);
        skip_count = @min(@max(requested, 0), length - start);
    }
    var items: []const Value = &.{};
    if (call.arguments.len > 2) {
        items = call.arguments[2..];
    }
    const new_length = length + @as(f64, @floatFromInt(items.len)) - skip_count;
    if (new_length > safe_length_max) {
        return errors.throw_type_error(rt, "Invalid array length");
    }
    const result = try copy_target(rt, new_length);
    var index: f64 = 0;
    while (index < start) : (index += 1) {
        array.append(rt, result, try get_at(rt, receiver.target, index));
    }
    for (items) |item| {
        array.append(rt, result, item);
    }
    index = start + skip_count;
    while (index < length) : (index += 1) {
        array.append(rt, result, try get_at(rt, receiver.target, index));
    }
    return result;
}

//
// Array.prototype.with(index, value): a copy with one element replaced.
//
pub fn with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const receiver = try receiver_of(rt, call);
    const relative = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    var actual = relative;
    if (relative < 0) {
        actual = receiver.length + relative;
    }
    if (actual >= receiver.length or actual < 0) {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "Invalid index : ");
        errors.append_value(rt, &message, value_module.from_number(relative));
        return errors.throw_built(rt, .range_error, &message);
    }
    const result = try copy_target(rt, receiver.length);
    var index: f64 = 0;
    while (index < receiver.length) : (index += 1) {
        if (index == actual) {
            array.append(rt, result, argument(call, 1));
        } else {
            array.append(rt, result, try get_at(rt, receiver.target, index));
        }
    }
    return result;
}

//
// The slots of Array.fromAsync's state array, which its native closures share.
//
pub const from_async_slot = struct {
    pub const result: f64 = 0;
    pub const promise: f64 = 1;
    pub const map_function: f64 = 2;
    pub const this_argument: f64 = 3;
    pub const mode: f64 = 4;
    pub const iterator: f64 = 5;
    pub const next_method: f64 = 6;
    pub const length: f64 = 7;
    pub const index: f64 = 8;
};

//
// The ways Array.fromAsync reads its input.
//
pub const from_async_mode = struct {
    pub const async_iterator: f64 = 0;
    pub const sync_iterator: f64 = 1;
    pub const array_like: f64 = 2;
};

//
// Reads a number slot of a fromAsync state.
//
pub fn state_number(rt: *Runtime, state: Value, slot: f64) Thrown!f64 {
    return value_module.to_number_unchecked(try get_at(rt, state, slot));
}

//
// Array.fromAsync(items, mapFn, thisArg): a promise of the array of the awaited elements of an
// async iterable, a sync iterable or an array-like.
//
pub fn array_from_async(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = promise.create_intrinsic_promise(rt);
    const state = array.create_array(rt, 0);
    from_async_start(rt, call, state, made) catch {
        promise.reject_promise(rt, made, promise.take_exception(rt));
    };
    return made;
}

//
// Sets up a fromAsync state and reads the first element.
//
pub fn from_async_start(rt: *Runtime, call: *const NativeCall, state: Value, made: Value) Thrown!void {
    const items = argument(call, 0);
    const map_function = argument(call, 1);
    try set_at(rt, state, from_async_slot.result, array.create_array(rt, 0));
    try set_at(rt, state, from_async_slot.promise, made);
    try set_at(rt, state, from_async_slot.map_function, map_function);
    try set_at(rt, state, from_async_slot.this_argument, argument(call, 2));
    try set_at(rt, state, from_async_slot.index, value_module.from_number(0));
    try set_at(rt, state, from_async_slot.mode, value_module.from_number(from_async_mode.array_like));
    if (map_function != undefined_value) {
        try require_callable(rt, map_function);
    }
    var mode = from_async_mode.array_like;
    var method = undefined_value;
    if (!value_module.is_nullish(items)) {
        method = try conversions.get_method(rt, items, runtime_state.well_known_symbol(rt, .async_iterator));
        mode = from_async_mode.async_iterator;
        if (method == undefined_value) {
            method = try conversions.get_method(rt, items, runtime_state.well_known_symbol(rt, .iterator));
            mode = from_async_mode.sync_iterator;
        }
    }
    if (method == undefined_value) {
        const source = try conversions.to_object(rt, items);
        try set_at(rt, state, from_async_slot.iterator, source);
        const length = try conversions.length_of_array_like(rt, source);
        try set_at(rt, state, from_async_slot.length, value_module.from_number(length));
        return from_async_step(rt, state);
    }
    const iterator = try function.call(rt, method, items, &.{});
    if (!value_module.is_object(iterator)) {
        return errors.throw_type_error(rt, "Result of the Symbol.asyncIterator method is not an object");
    }
    const next_method = try object.get(rt, iterator, define.key_of(rt, "next"), iterator);
    try set_at(rt, state, from_async_slot.mode, value_module.from_number(mode));
    try set_at(rt, state, from_async_slot.iterator, iterator);
    try set_at(rt, state, from_async_slot.next_method, next_method);
    return from_async_step(rt, state);
}

//
// Awaits a value, continuing with native closures that capture the state.
//
pub fn from_async_await(
    rt: *Runtime,
    state: Value,
    awaited: Value,
    comptime on_fulfilled: define.NativeBody,
    comptime on_rejected: define.NativeBody,
) Thrown!void {
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const settled = try promise.promise_resolve(rt, constructor, awaited);
    const fulfilled = define.create_function(rt, on_fulfilled, runtime_state.name_value(rt, .empty), 1);
    define.slots_of(fulfilled)[0] = state;
    const rejected = define.create_function(rt, on_rejected, runtime_state.name_value(rt, .empty), 1);
    define.slots_of(rejected)[0] = state;
    promise.perform_then(rt, settled, fulfilled, rejected, null, undefined_value);
}

//
// Reads the next element of a fromAsync input, or settles its promise at the end.
//
pub fn from_async_step(rt: *Runtime, state: Value) Thrown!void {
    const mode = try state_number(rt, state, from_async_slot.mode);
    const index = try state_number(rt, state, from_async_slot.index);
    const source = try get_at(rt, state, from_async_slot.iterator);
    if (mode == from_async_mode.array_like) {
        const length = try state_number(rt, state, from_async_slot.length);
        if (index >= length) {
            return from_async_finish(rt, state);
        }
        const element = try get_at(rt, source, index);
        return from_async_await(rt, state, element, from_async_value_body, from_async_rejected_body);
    }
    const next_method = try get_at(rt, state, from_async_slot.next_method);
    const result = try function.call(rt, next_method, source, &.{});
    if (mode == from_async_mode.async_iterator) {
        return from_async_await(rt, state, result, from_async_result_body, from_async_plain_rejected_body);
    }
    try from_async_result(rt, state, result, true);
}

//
// Handles an iterator result: settles at done, else awaits (sync) or uses (async) its value.
//
pub fn from_async_result(rt: *Runtime, state: Value, result: Value, await_value: bool) Thrown!void {
    if (!value_module.is_object(result)) {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "Iterator result ");
        errors.append_value(rt, &message, result);
        errors.append_text(rt, &message, " is not an object");
        return errors.throw_built(rt, .type_error, &message);
    }
    const done = try object.get(rt, result, define.key_of(rt, "done"), result);
    if (conversions.to_boolean(done)) {
        return from_async_finish(rt, state);
    }
    const element = try object.get(rt, result, define.key_of(rt, "value"), result);
    if (await_value) {
        return from_async_await(rt, state, element, from_async_value_body, from_async_rejected_body);
    }
    try from_async_value(rt, state, element);
}

//
// Maps an element (awaiting the mapped value) or stores it.
//
pub fn from_async_value(rt: *Runtime, state: Value, element: Value) Thrown!void {
    const map_function = try get_at(rt, state, from_async_slot.map_function);
    if (map_function == undefined_value) {
        return from_async_store(rt, state, element);
    }
    const index = try get_at(rt, state, from_async_slot.index);
    const this_argument = try get_at(rt, state, from_async_slot.this_argument);
    const mapped = try function.call(rt, map_function, this_argument, &.{ element, index });
    try from_async_await(rt, state, mapped, from_async_store_body, from_async_rejected_body);
}

//
// Stores an element at the next index and reads the one after.
//
pub fn from_async_store(rt: *Runtime, state: Value, element: Value) Thrown!void {
    const index = try state_number(rt, state, from_async_slot.index);
    const result = try get_at(rt, state, from_async_slot.result);
    if (!try object.create_data_property(rt, result, key_at(rt, index), element)) {
        return errors.throw_type_error_key(rt, "Cannot add property ", key_at(rt, index), ", object is not extensible");
    }
    try set_at(rt, state, from_async_slot.index, value_module.from_number(index + 1));
    try from_async_step(rt, state);
}

//
// Sets the result's length and fulfills the promise with it.
//
pub fn from_async_finish(rt: *Runtime, state: Value) Thrown!void {
    const result = try get_at(rt, state, from_async_slot.result);
    try set_length(rt, result, try state_number(rt, state, from_async_slot.index));
    promise.fulfill_promise(rt, try get_at(rt, state, from_async_slot.promise), result);
}

//
// Rejects the promise, first calling the iterator's return method when `close` (its outcome
// ignored).
//
pub fn from_async_fail(rt: *Runtime, state: Value, reason: Value, close: bool) Value {
    const mode = state_number(rt, state, from_async_slot.mode) catch from_async_mode.array_like;
    if (close and mode != from_async_mode.array_like) {
        if (get_at(rt, state, from_async_slot.iterator)) |iterator| {
            const return_key = define.key_of(rt, "return");
            if (conversions.get_method(rt, iterator, return_key)) |method| {
                if (method != undefined_value) {
                    _ = function.call(rt, method, iterator, &.{}) catch {
                        _ = promise.take_exception(rt);
                    };
                }
            } else |_| {
                _ = promise.take_exception(rt);
            }
        } else |_| {
            _ = promise.take_exception(rt);
        }
    }
    const made = get_at(rt, state, from_async_slot.promise) catch {
        return undefined_value;
    };
    promise.reject_promise(rt, made, reason);
    return undefined_value;
}

//
// The continuation after an awaited element: map or store it.
//
pub fn from_async_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    from_async_value(rt, state, argument(call, 0)) catch {
        return from_async_fail(rt, state, promise.take_exception(rt), true);
    };
    return undefined_value;
}

//
// The continuation after an awaited mapped value: store it.
//
pub fn from_async_store_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    from_async_store(rt, state, argument(call, 0)) catch {
        return from_async_fail(rt, state, promise.take_exception(rt), false);
    };
    return undefined_value;
}

//
// The continuation after an async iterator's awaited next() result.
//
pub fn from_async_result_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    from_async_result(rt, state, argument(call, 0), false) catch {
        return from_async_fail(rt, state, promise.take_exception(rt), false);
    };
    return undefined_value;
}

//
// A rejected element or mapped value: close the iterator and reject.
//
pub fn from_async_rejected_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return from_async_fail(rt, define.slots_of(call.callee)[0], argument(call, 0), true);
}

//
// A rejected next() result: reject without closing.
//
pub fn from_async_plain_rejected_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return from_async_fail(rt, define.slots_of(call.callee)[0], argument(call, 0), false);
}

test {
    _ = @import("array.test.zig");
}
