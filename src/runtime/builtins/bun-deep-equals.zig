//
// Implements Bun.deepEquals and Bun.deepMatch: a port of Bun__deepEquals, specialObjectsDequal
// and Bun__deepMatch in Bun 1.4.5's src/jsc/bindings/bindings.cpp for the modes the two functions
// use, which are without asymmetric matchers and without the prototype check. JavaScriptCore's
// cell types are jsn's object classes here. The pairs being compared are a linked list in the
// native frames, where the collector sees them.
//

const std = @import("std");
const array = @import("../array.zig");
const collection_table = @import("../collection-table.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const temporal = @import("temporal.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const KeyList = object.KeyList;
const NativeCall = define.NativeCall;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const descriptor_field = object.descriptor_field;
const empty_value = value_module.empty_value;
const undefined_value = value_module.undefined_value;

//
// How two values are compared: strictly or loosely, and for the strict mode whether the class
// names are left out, as deepEquals' undocumented fourth argument asks.
//
pub const Mode = struct {
    is_strict: bool,
    skip_prototype_identity: bool,
};

//
// A pair of objects whose comparison is under way, and the pair that led to it.
//
pub const Pair = struct {
    first: Value,
    second: Value,
    previous: ?*const Pair,
};

//
// What the comparison of two objects of special classes says: they are equal, they are not, or
// their properties decide.
//
pub const Special = enum {
    equal,
    different,
    undecided,
};

//
// Defines deepEquals and deepMatch on the Bun object.
//
pub fn define_deep_equals(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    assert(value_module.is_object(bun));
    _ = node_shared.define_method_on(rt, bun, "deepEquals", deep_equals_body, 2, state, true);
    _ = node_shared.define_method_on(rt, bun, "deepMatch", deep_match_body, 2, state, true);
}

//
// Bun.deepEquals(a, b, strict), as functionBunDeepEquals reads its arguments.
//
pub fn deep_equals_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.arguments.len < 2) {
        return errors.throw_type_error(rt, "Expected 2 values to compare");
    }
    const is_strict = argument(call, 2) == value_module.true_value;
    const mode: Mode = .{
        .is_strict = is_strict,
        .skip_prototype_identity = is_strict and argument(call, 3) == value_module.true_value,
    };
    const first = argument(call, 0);
    const second = argument(call, 1);
    return value_module.from_boolean(try deep_equals(rt, mode, first, second, null, true));
}

//
// Bun.deepMatch(subset, object), as functionBunDeepMatch reads its arguments. The values seen are
// the keys of two Maps, which the collector keeps alive.
//
pub fn deep_match_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.arguments.len < 2) {
        return errors.throw_type_error(rt, "Expected 2 values to compare");
    }
    const subset = argument(call, 0);
    const target = argument(call, 1);
    if (!value_module.is_object(subset) or !value_module.is_object(target)) {
        return errors.throw_type_error(rt, "Expected 2 objects to match");
    }
    const seen_target = try node_shared.make_map(rt);
    const seen_subset = try node_shared.make_map(rt);
    const matched = try deep_match(rt, target, seen_target, subset, seen_subset);
    return value_module.from_boolean(matched);
}

//
// Throws Bun's RangeError when the native stack is used up.
//
pub inline fn check_recursion(rt: *Runtime) Thrown!void {
    if (stack_limit.is_exhausted(rt, @frameAddress())) {
        return errors.throw_range_error(rt, "Maximum call stack size exceeded.");
    }
}

//
// Bun__deepEquals: whether two values are deeply equal. An absent element is empty_value, equal
// only to another one. `add_to_stack` is off for the members of sets and maps.
//
pub fn deep_equals(
    rt: *Runtime,
    mode: Mode,
    first: Value,
    second: Value,
    previous: ?*const Pair,
    add_to_stack: bool,
) Thrown!bool {
    try check_recursion(rt);
    if (first == empty_value or second == empty_value) {
        return first == second;
    }
    if (conversions.same_value(rt, first, second)) {
        return true;
    }
    if (!value_module.is_object(first) or !value_module.is_object(second)) {
        return false;
    }
    var walked = previous;
    while (walked) |pair| : (walked = pair.previous) {
        if (pair.first == first) {
            return pair.second == second;
        }
        if (pair.second == second) {
            return false;
        }
    }
    const held: Pair = .{ .first = first, .second = second, .previous = previous };
    var pairs = previous;
    if (add_to_stack) {
        pairs = &held;
    }
    const forward = try special_objects_equal(rt, mode, first, second, pairs);
    if (forward != .undecided) {
        return forward == .equal;
    }
    const backward = try special_objects_equal(rt, mode, second, first, pairs);
    if (backward != .undecided) {
        return backward == .equal;
    }
    const first_is_array = try object.is_array_or_throw(rt, first);
    const second_is_array = try object.is_array_or_throw(rt, second);
    if (first_is_array != second_is_array) {
        return false;
    }
    const both_plain_arrays = object_layout.is_class(first, .array) and
        object_layout.is_class(second, .array);
    if (first_is_array and both_plain_arrays) {
        return arrays_equal(rt, mode, first, second, pairs);
    }
    if (mode.is_strict and !mode.skip_prototype_identity) {
        const first_name = try calculated_class_name(rt, first);
        const second_name = try calculated_class_name(rt, second);
        if (!string.equals(rt, first_name, second_name)) {
            return false;
        }
    }
    if (can_enumerate_fast(rt, first) and can_enumerate_fast(rt, second)) {
        return own_properties_equal(rt, mode, first, second, pairs);
    }
    return all_properties_equal(rt, mode, first, second, pairs);
}

//
// Compares two arrays that are not proxies: their elements, with accessors read as holes, and
// their enumerable symbol properties.
//
pub fn arrays_equal(
    rt: *Runtime,
    mode: Mode,
    first: Value,
    second: Value,
    pairs: ?*const Pair,
) Thrown!bool {
    const first_length = array.length_of(first);
    const second_length = array.length_of(second);
    if (mode.is_strict and first_length != second_length) {
        return false;
    }
    var index: u64 = 0;
    while (index < first_length) : (index += 1) {
        const left = try index_without_accessors(rt, first, index);
        const right = try index_without_accessors(rt, second, index);
        const one_empty = left == empty_value or right == empty_value;
        const one_undefined = left == undefined_value or right == undefined_value;
        if (!mode.is_strict and one_empty and one_undefined) {
            continue;
        }
        if (!try deep_equals(rt, mode, left, right, pairs, true)) {
            return false;
        }
    }
    while (index < second_length) : (index += 1) {
        const right = try index_without_accessors(rt, second, index);
        if (right != empty_value and right != undefined_value) {
            return false;
        }
    }
    const first_symbols = try own_enumerable_symbols(rt, first);
    const second_symbols = try own_enumerable_symbols(rt, second);
    if (mode.is_strict and first_symbols.count != second_symbols.count) {
        return false;
    }
    var position: u64 = 0;
    while (position < first_symbols.count) : (position += 1) {
        const key = object.keys_of(first_symbols)[position];
        const left = try object.get_property(rt, first, key);
        const right = try property_if_exists(rt, second, key);
        if (!mode.is_strict and left == undefined_value and right == empty_value) {
            continue;
        }
        if (right == empty_value) {
            return false;
        }
        if (!try deep_equals(rt, mode, left, right, pairs, true)) {
            return false;
        }
    }
    return true;
}

//
// getIndexWithoutAccessors: the element of an array at `index`, or empty_value for a hole or an
// accessor.
//
pub fn index_without_accessors(rt: *Runtime, target: Value, index: u64) Thrown!Value {
    var descriptor: PropertyDescriptor = .{};
    const key = object.key_from_number(rt, @floatFromInt(index));
    if (!try object.get_own_property(rt, target, key, &descriptor)) {
        return empty_value;
    }
    if (object.is_accessor_descriptor(&descriptor)) {
        return empty_value;
    }
    return descriptor.value;
}

//
// JavaScriptCore's getIfPropertyExists: a property of an object or its prototypes, or empty_value
// when there is none.
//
pub fn property_if_exists(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    if (!try object.has_property(rt, target, key)) {
        return empty_value;
    }
    return object.get_property(rt, target, key);
}

//
// Returns the own enumerable symbol keys of an object.
//
pub fn own_enumerable_symbols(rt: *Runtime, target: Value) Thrown!KeyList {
    var found: KeyList = .{ .cell = 0, .count = 0 };
    const keys = try object.own_property_keys(rt, target);
    var position: u64 = 0;
    while (position < keys.count) : (position += 1) {
        const key = object.keys_of(keys)[position];
        if (value_module.is_symbol(key) and try is_enumerable(rt, target, key)) {
            object.append_key(rt, &found, key);
        }
    }
    return found;
}

//
// Returns whether an object has an own enumerable property under `key`.
//
pub fn is_enumerable(rt: *Runtime, target: Value, key: Value) Thrown!bool {
    var descriptor: PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, target, key, &descriptor)) {
        return false;
    }
    return descriptor.fields & descriptor_field.enumerable != 0;
}

//
// JavaScriptCore's getPropertyNames without the properties that are not enumerable: the keys of
// an object and of its prototypes, strings and symbols, each once.
//
pub fn property_names(rt: *Runtime, target: Value) Thrown!KeyList {
    var found: KeyList = .{ .cell = 0, .count = 0 };
    var current = target;
    while (value_module.is_object(current)) {
        const keys = try object.own_property_keys(rt, current);
        var position: u64 = 0;
        while (position < keys.count) : (position += 1) {
            const key = object.keys_of(keys)[position];
            if (!try is_enumerable(rt, current, key)) {
                continue;
            }
            if (current != target and holds_key(found, key)) {
                continue;
            }
            object.append_key(rt, &found, key);
        }
        current = try object.get_prototype_of(rt, current);
    }
    return found;
}

//
// Returns whether a key list holds a key. Property keys are interned, so equal keys are the same
// value.
//
pub fn holds_key(list: KeyList, key: Value) bool {
    return std.mem.indexOfScalar(Value, object.keys_of(list), key) != null;
}

//
// Structure::canPerformFastPropertyEnumeration: whether every own property is a writable data
// property under a name that is no index and is not __proto__, on an object whose class adds no
// properties of its own.
//
pub fn can_enumerate_fast(rt: *Runtime, target: Value) bool {
    switch (object_layout.class_of(target)) {
        .array, .string_wrapper, .module_namespace, .typed_array, .proxy, .web_storage => {
            return false;
        },
        .arguments => {
            return false;
        },
        else => {},
    }
    const table = object_layout.object_of(target).properties;
    if (table == 0) {
        return true;
    }
    const used = property_table.header_of(table).used;
    for (property_table.entries_of(table)[0..used]) |*entry| {
        if (value_module.is_number(entry.key)) {
            return false;
        }
        if (!is_visible_key(entry.key)) {
            continue;
        }
        if (entry.attributes & property_table.attribute.accessor != 0) {
            return false;
        }
        if (entry.attributes & property_table.attribute.writable == 0) {
            return false;
        }
        if (value_module.is_string(entry.key) and
            string.equals_latin1(rt, entry.key, "__proto__"))
        {
            return false;
        }
    }
    return true;
}

//
// Returns whether a property table key is a name or a symbol a program sees, rather than a free
// entry or the name of a private element.
//
pub fn is_visible_key(key: Value) bool {
    if (value_module.is_string(key)) {
        return true;
    }
    return value_module.is_symbol(key) and !symbol.is_private(key);
}

//
// Compares the own properties of two objects that can_enumerate_fast accepts, which runs no
// program code before the values themselves are compared.
//
pub fn own_properties_equal(
    rt: *Runtime,
    mode: Mode,
    first: Value,
    second: Value,
    pairs: ?*const Pair,
) Thrown!bool {
    const first_keys = try object.own_property_keys(rt, first);
    const second_keys = try object.own_property_keys(rt, second);
    const values = array.create_internal_array(rt);
    var remaining: u64 = 0;
    var position: u64 = 0;
    while (position < first_keys.count) : (position += 1) {
        const key = object.keys_of(first_keys)[position];
        if (!try is_enumerable(rt, first, key)) {
            continue;
        }
        remaining += 1;
        var right: PropertyDescriptor = .{};
        var has_right = try object.get_own_property(rt, second, key, &right);
        if (mode.is_strict and right.fields & descriptor_field.enumerable == 0) {
            has_right = false;
        }
        const left = try object.get_property(rt, first, key);
        if (!mode.is_strict and left == undefined_value and !has_right) {
            continue;
        }
        if (!has_right) {
            return false;
        }
        array.append(rt, values, left);
        array.append(rt, values, right.value);
    }
    position = 0;
    while (position < second_keys.count) : (position += 1) {
        const key = object.keys_of(second_keys)[position];
        if (!try is_enumerable(rt, second, key)) {
            continue;
        }
        if (!mode.is_strict and try object.get_property(rt, second, key) == undefined_value) {
            continue;
        }
        var left: PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, first, key, &left)) {
            return false;
        }
        if (remaining == 0) {
            return false;
        }
        remaining -= 1;
    }
    var index: u64 = 0;
    while (index < array.length_of(values)) : (index += 2) {
        const left = array.dense_elements_of(values)[index];
        const right = array.dense_elements_of(values)[index + 1];
        if (!try deep_equals(rt, mode, left, right, pairs, true)) {
            return false;
        }
    }
    return true;
}

//
// Compares the enumerable properties of two objects, those of their prototypes included.
//
pub fn all_properties_equal(
    rt: *Runtime,
    mode: Mode,
    first: Value,
    second: Value,
    pairs: ?*const Pair,
) Thrown!bool {
    return named_properties_equal(rt, mode, first, second, pairs, false);
}

//
// Compares the properties that property_names gives for two objects, leaving out `stack` for
// errors when `skip_stack` is set.
//
pub fn named_properties_equal(
    rt: *Runtime,
    mode: Mode,
    first: Value,
    second: Value,
    pairs: ?*const Pair,
    skip_stack: bool,
) Thrown!bool {
    const first_keys = try property_names(rt, first);
    const second_keys = try property_names(rt, second);
    if (mode.is_strict and first_keys.count != second_keys.count) {
        return false;
    }
    const stack_key = define.key_of(rt, "stack");
    var position: u64 = 0;
    while (position < first_keys.count) : (position += 1) {
        const key = object.keys_of(first_keys)[position];
        if (skip_stack and key == stack_key) {
            continue;
        }
        const left = try object.get_property(rt, first, key);
        const right = try property_if_exists(rt, second, key);
        if (!mode.is_strict and left == undefined_value and right == empty_value) {
            continue;
        }
        if (right == empty_value) {
            return false;
        }
        if (!try deep_equals(rt, mode, left, right, pairs, true)) {
            return false;
        }
    }
    while (position < second_keys.count) : (position += 1) {
        const key = object.keys_of(second_keys)[position];
        if (skip_stack and key == stack_key) {
            continue;
        }
        if (try property_if_exists(rt, second, key) != undefined_value) {
            return false;
        }
    }
    return true;
}

//
// JSObject::calculatedClassName: the name of the constructor an object holds or inherits, or its
// Symbol.toStringTag or class when that name is "Object" or there is none. It runs no getter and
// no proxy trap.
//
pub fn calculated_class_name(rt: *Runtime, target: Value) Thrown!Value {
    const constructor_key = define.key_of(rt, "constructor");
    var name = constructor_name(rt, own_data_value(rt, target, constructor_key));
    if (name == undefined_value and !object_layout.is_class(target, .proxy)) {
        const prototype = object_layout.object_of(target).prototype;
        if (value_module.is_object(prototype)) {
            name = constructor_name(rt, chain_data_value(rt, prototype, constructor_key));
        }
    }
    if (name != undefined_value and !string.equals_latin1(rt, name, "Object")) {
        return name;
    }
    const tag_key = runtime_state.well_known_symbol(rt, .to_string_tag);
    const tag = chain_data_value(rt, target, tag_key);
    if (value_module.is_string(tag)) {
        return tag;
    }
    return string.string_from_latin1(rt, class_label(target));
}

//
// The class name JavaScriptCore gives an object that no constructor names.
//
pub fn class_label(target: Value) []const u8 {
    switch (object_layout.class_of(target)) {
        .ordinary => {
            return "Object";
        },
        .arguments => {
            return "Arguments";
        },
        .proxy => {
            return "ProxyObject";
        },
        else => |class| {
            return @tagName(class);
        },
    }
}

//
// The name of a constructor value, or undefined when the value is no function.
//
pub fn constructor_name(rt: *Runtime, constructor: Value) Value {
    if (!is_function(constructor)) {
        return undefined_value;
    }
    const name = own_data_value(rt, constructor, define.key_of(rt, "name"));
    if (!value_module.is_string(name)) {
        return string.string_from_latin1(rt, "");
    }
    return name;
}

//
// Returns whether a value is a function object, bound ones included and proxies not.
//
pub fn is_function(value: Value) bool {
    return object_layout.is_class(value, .function) or
        object_layout.is_class(value, .bound_function);
}

//
// The value of an own data property, read without running program code, or undefined.
//
pub fn own_data_value(rt: *Runtime, target: Value, key: Value) Value {
    if (object_layout.is_class(target, .proxy)) {
        return undefined_value;
    }
    var descriptor: PropertyDescriptor = .{};
    if (!object.ordinary_get_own_property(rt, target, key, &descriptor)) {
        return undefined_value;
    }
    if (object.is_accessor_descriptor(&descriptor)) {
        return undefined_value;
    }
    return descriptor.value;
}

//
// The value of the nearest data property under `key` on an object or its prototypes, read
// without running program code, or undefined. A nearer accessor hides the rest.
//
pub fn chain_data_value(rt: *Runtime, target: Value, key: Value) Value {
    const descriptor = chain_descriptor(rt, target, key) orelse {
        return undefined_value;
    };
    if (object.is_accessor_descriptor(&descriptor)) {
        return undefined_value;
    }
    return descriptor.value;
}

//
// The nearest property under `key` on an object or its prototypes, stopping at a proxy.
//
pub fn chain_descriptor(rt: *Runtime, target: Value, key: Value) ?PropertyDescriptor {
    var current = target;
    while (value_module.is_object(current)) {
        if (object_layout.is_class(current, .proxy)) {
            return null;
        }
        var descriptor: PropertyDescriptor = .{};
        if (object.ordinary_get_own_property(rt, current, key, &descriptor)) {
            return descriptor;
        }
        current = object_layout.object_of(current).prototype;
    }
    return null;
}

//
// specialObjectsDequal: compares two objects by the class of the first.
//
pub fn special_objects_equal(
    rt: *Runtime,
    mode: Mode,
    first: Value,
    second: Value,
    pairs: ?*const Pair,
) Thrown!Special {
    const first_class = object_layout.class_of(first);
    const second_class = object_layout.class_of(second);
    switch (first_class) {
        .set, .map => {
            if (second_class != first_class) {
                return .different;
            }
            if (first_class == .set) {
                return special_of(try sets_equal(rt, mode, first, second, pairs));
            }
            return special_of(try maps_equal(rt, mode, first, second, pairs));
        },
        .array_buffer => {
            if (second_class != .array_buffer) {
                return .different;
            }
            return special_of(try array_buffers_equal(rt, first, second));
        },
        .date => {
            if (second_class != .date) {
                return .different;
            }
            const first_time = value_module.to_number_unchecked(primitive_of(first));
            const second_time = value_module.to_number_unchecked(primitive_of(second));
            return special_of(first_time == second_time);
        },
        .regexp => {
            if (second_class != .regexp) {
                return .different;
            }
            return special_of(regexps_equal(rt, first, second));
        },
        .@"error" => {
            if (second_class != .@"error") {
                return .different;
            }
            return special_of(try errors_equal(rt, mode, first, second, pairs));
        },
        .typed_array => {
            if (second_class != .typed_array) {
                return .different;
            }
            return typed_arrays_equal(mode, first, second);
        },
        .string_wrapper => {
            return strings_equal(rt, mode, first, second);
        },
        .function, .bound_function => {
            return functions_equal(first);
        },
        .ordinary => {
            if (first == runtime_state.intrinsic(rt, .global_object)) {
                return .different;
            }
            return web_objects_equal(rt, first, second);
        },
        .number_wrapper, .boolean_wrapper, .symbol_wrapper, .bigint_wrapper => {
            if (second_class != first_class) {
                return .different;
            }
            if (!conversions.same_value(rt, primitive_of(first), primitive_of(second))) {
                return .different;
            }
            return .undecided;
        },
        .temporal_duration,
        .temporal_instant,
        .temporal_plain_date,
        .temporal_plain_time,
        .temporal_plain_date_time,
        .temporal_plain_year_month,
        .temporal_plain_month_day,
        .temporal_zoned_date_time,
        => {
            return special_of(temporal_objects_equal(first, second));
        },
        else => {
            return .undecided;
        },
    }
}

//
// Returns the outcome of a comparison that decides.
//
pub fn special_of(is_equal: bool) Special {
    if (is_equal) {
        return .equal;
    }
    return .different;
}

//
// Returns the value a wrapper object or a Date holds.
//
pub fn primitive_of(target: Value) Value {
    return object_layout.layout_of(object_layout.WrapperObject, target).primitive;
}

//
// Functions are equal only to themselves. JavaScriptCore's built-in constructors are not of its
// function type, so their properties decide.
//
pub fn functions_equal(first: Value) Special {
    const flags = object_layout.object_of(first).header.flags;
    const built_in = object_layout.object_flag.native | object_layout.object_flag.constructor;
    if (object_layout.is_class(first, .function) and flags & built_in == built_in) {
        return .undecided;
    }
    return .different;
}

//
// Compares two Sets: every key of the first is a key of the second or deeply equals one. The
// tables are marked as being iterated, so entries keep their places while program code runs.
//
pub fn sets_equal(
    rt: *Runtime,
    mode: Mode,
    first: Value,
    second: Value,
    pairs: ?*const Pair,
) Thrown!bool {
    const first_table = collection_table.table_of(first);
    const second_table = collection_table.table_of(second);
    if (first_table.collection.size != second_table.collection.size) {
        return false;
    }
    first_table.active_iterators += 1;
    defer first_table.active_iterators -= 1;
    second_table.active_iterators += 1;
    defer second_table.active_iterators -= 1;
    var position: u64 = 0;
    while (position < first_table.collection.used) : (position += 1) {
        const key = collection_table.pairs_of(first_table)[position * 2];
        if (key == empty_value or collection_table.find(rt, second_table, key) != null) {
            continue;
        }
        if (try find_equal_key(rt, mode, key, second_table, pairs) == null) {
            return false;
        }
    }
    return true;
}

//
// Compares two Maps: every entry of the first has an entry with the same key, or else a deeply
// equal one, and a deeply equal value in the second.
//
pub fn maps_equal(
    rt: *Runtime,
    mode: Mode,
    first: Value,
    second: Value,
    pairs: ?*const Pair,
) Thrown!bool {
    const first_table = collection_table.table_of(first);
    const second_table = collection_table.table_of(second);
    if (first_table.collection.size != second_table.collection.size) {
        return false;
    }
    first_table.active_iterators += 1;
    defer first_table.active_iterators -= 1;
    second_table.active_iterators += 1;
    defer second_table.active_iterators -= 1;
    var position: u64 = 0;
    while (position < first_table.collection.used) : (position += 1) {
        const key = collection_table.pairs_of(first_table)[position * 2];
        const value = collection_table.pairs_of(first_table)[position * 2 + 1];
        if (key == empty_value) {
            continue;
        }
        var other = collection_table.get(rt, second_table, key) orelse undefined_value;
        if (other == undefined_value) {
            const found = try find_equal_key(rt, mode, key, second_table, pairs) orelse {
                return false;
            };
            other = collection_table.pairs_of(second_table)[found * 2 + 1];
        }
        if (!try deep_equals(rt, mode, value, other, pairs, false)) {
            return false;
        }
    }
    return true;
}

//
// Returns the position of the first key of a collection that deeply equals `key`, or null.
//
pub fn find_equal_key(
    rt: *Runtime,
    mode: Mode,
    key: Value,
    table: *const collection_table.TableObject,
    pairs: ?*const Pair,
) Thrown!?u64 {
    var position: u64 = 0;
    while (position < table.collection.used) : (position += 1) {
        const other = collection_table.pairs_of(table)[position * 2];
        if (other == empty_value) {
            continue;
        }
        if (try deep_equals(rt, mode, key, other, pairs, false)) {
            return position;
        }
    }
    return null;
}

//
// Compares two ArrayBuffers or SharedArrayBuffers by their bytes.
//
pub fn array_buffers_equal(rt: *Runtime, first: Value, second: Value) Thrown!bool {
    const left = typed_array_buffer.buffer_of(first);
    const right = typed_array_buffer.buffer_of(second);
    if (left.byte_length != right.byte_length) {
        return false;
    }
    if (typed_array_buffer.is_shared(left) != typed_array_buffer.is_shared(right)) {
        return false;
    }
    if (typed_array_buffer.is_detached(left) or typed_array_buffer.is_detached(right)) {
        return errors.throw_type_error(
            rt,
            "Cannot perform Construct on a detached ArrayBuffer",
        );
    }
    return std.mem.eql(
        u8,
        typed_array_buffer.bytes_of(left),
        typed_array_buffer.bytes_of(right),
    );
}

//
// Compares two regular expressions by their source and flags.
//
pub fn regexps_equal(rt: *Runtime, first: Value, second: Value) bool {
    const left = object_layout.layout_of(object_layout.RegExpObject, first);
    const right = object_layout.layout_of(object_layout.RegExpObject, second);
    return string.equals(rt, left.source, right.source) and
        string.equals(rt, left.flags, right.flags);
}

//
// Compares two errors: their types, names, messages, causes and enumerable properties but for
// the stack.
//
pub fn errors_equal(
    rt: *Runtime,
    mode: Mode,
    first: Value,
    second: Value,
    pairs: ?*const Pair,
) Thrown!bool {
    if (error_type_of(rt, first) != error_type_of(rt, second)) {
        return false;
    }
    const first_name = try sanitized_name(rt, first);
    const second_name = try sanitized_name(rt, second);
    if (!string.equals(rt, first_name, second_name)) {
        return false;
    }
    const message_key = define.key_of(rt, "message");
    const first_message = try sanitized_text(rt, own_data_value(rt, first, message_key));
    const second_message = try sanitized_text(rt, own_data_value(rt, second, message_key));
    if (!string.equals(rt, first_message, second_message)) {
        return false;
    }
    const cause_key = define.key_of(rt, "cause");
    if (mode.is_strict) {
        const first_has_cause = try object.has_property(rt, first, cause_key);
        if (first_has_cause != try object.has_property(rt, second, cause_key)) {
            return false;
        }
    }
    const first_cause = try object.get_property(rt, first, cause_key);
    const second_cause = try object.get_property(rt, second, cause_key);
    if (!try deep_equals(rt, mode, first_cause, second_cause, pairs, true)) {
        return false;
    }
    return named_properties_equal(rt, mode, first, second, pairs, true);
}

//
// Returns the built-in error prototype an error inherits from, which stands for the type
// JavaScriptCore keeps in each error.
//
pub fn error_type_of(rt: *Runtime, target: Value) Value {
    const prototypes = [_]runtime_state.Intrinsic{
        .error_prototype,
        .type_error_prototype,
        .range_error_prototype,
        .reference_error_prototype,
        .syntax_error_prototype,
        .eval_error_prototype,
        .uri_error_prototype,
        .aggregate_error_prototype,
        .suppressed_error_prototype,
    };
    var current = target;
    while (value_module.is_object(current)) {
        inline for (prototypes) |prototype| {
            if (current == runtime_state.intrinsic(rt, prototype)) {
                return current;
            }
        }
        current = object_layout.object_of(current).prototype;
    }
    return runtime_state.intrinsic(rt, .error_prototype);
}

//
// ErrorInstance::sanitizedNameString: the name an error or its prototype owns, without running a
// getter, or "Error".
//
pub fn sanitized_name(rt: *Runtime, target: Value) Thrown!Value {
    const key = define.key_of(rt, "name");
    var current = target;
    for (0..2) |_| {
        if (!value_module.is_object(current)) {
            break;
        }
        const name = own_data_value(rt, current, key);
        if (name != undefined_value) {
            return conversions.to_string(rt, name);
        }
        current = object_layout.object_of(current).prototype;
    }
    return string.string_from_latin1(rt, "Error");
}

//
// The text of an error's own message, or the empty string when it has none.
//
pub fn sanitized_text(rt: *Runtime, value: Value) Thrown!Value {
    if (value == undefined_value) {
        return string.string_from_latin1(rt, "");
    }
    return conversions.to_string(rt, value);
}

//
// Compares two typed arrays by their element type and contents, floats as numbers in the loose
// mode, and leaves own properties to the property comparison in the strict one.
//
pub fn typed_arrays_equal(mode: Mode, first: Value, second: Value) Special {
    const left = typed_array_object.typed_array_of(first);
    const right = typed_array_object.typed_array_of(second);
    const element = typed_array_object.element_type_of(left);
    if (element != typed_array_object.element_type_of(right)) {
        return .different;
    }
    const byte_length = typed_array_object.byte_length_of(left);
    if (byte_length != typed_array_object.byte_length_of(right)) {
        return .different;
    }
    if (byte_length > 0 and !typed_contents_equal(mode, first, second)) {
        return .different;
    }
    if (mode.is_strict and (has_own_properties(first) or has_own_properties(second))) {
        return .undecided;
    }
    return .equal;
}

//
// Compares the contents of two typed arrays of one element type and length.
//
pub fn typed_contents_equal(mode: Mode, first: Value, second: Value) bool {
    const left = typed_array_object.typed_array_of(first);
    const right = typed_array_object.typed_array_of(second);
    const element = typed_array_object.element_type_of(left);
    const is_float = element == .float16 or element == .float32 or element == .float64;
    if (!mode.is_strict and is_float) {
        for (0..typed_array_object.length_of(left)) |index| {
            const left_number = typed_array_object.load_element_number(left, index);
            if (left_number != typed_array_object.load_element_number(right, index)) {
                return false;
            }
        }
        return true;
    }
    return std.mem.eql(u8, viewed_bytes(left), viewed_bytes(right));
}

//
// Returns the bytes a typed array that is in bounds views.
//
pub fn viewed_bytes(view: *const typed_array_object.TypedArrayObject) []const u8 {
    const bytes = typed_array_buffer.bytes_of(typed_array_object.viewed_buffer(view));
    const start = typed_array_object.byte_offset_of(view);
    return bytes[start..][0..typed_array_object.byte_length_of(view)];
}

//
// Returns whether an object has properties of its own beside those its class gives it.
//
pub fn has_own_properties(target: Value) bool {
    const table = object_layout.object_of(target).properties;
    if (table == 0) {
        return false;
    }
    const used = property_table.header_of(table).used;
    for (property_table.entries_of(table)[0..used]) |*entry| {
        if (value_module.is_number(entry.key) or is_visible_key(entry.key)) {
            return true;
        }
    }
    return false;
}

//
// Compares two String objects, the first not of a subclass: a subclass' instances are of another
// type in JavaScriptCore, whose properties decide.
//
pub fn strings_equal(rt: *Runtime, mode: Mode, first: Value, second: Value) Thrown!Special {
    if (is_derived_string(rt, first)) {
        return .undecided;
    }
    if (!object_layout.is_class(second, .string_wrapper)) {
        return .different;
    }
    if (is_derived_string(rt, second) and !mode.skip_prototype_identity) {
        return .different;
    }
    if (!mode.skip_prototype_identity) {
        const first_name = try calculated_class_name(rt, first);
        if (!string.equals(rt, first_name, try calculated_class_name(rt, second))) {
            return .different;
        }
    }
    const first_text = try conversions.to_string(rt, first);
    const second_text = try conversions.to_string(rt, second);
    if (!string.equals(rt, first_text, second_text)) {
        return .different;
    }
    if (mode.is_strict and (has_own_properties(first) or has_own_properties(second))) {
        return .undecided;
    }
    return .equal;
}

//
// Returns whether a String object is an instance of a class that extends String.
//
pub fn is_derived_string(rt: *Runtime, target: Value) bool {
    const prototype = object_layout.object_of(target).prototype;
    return prototype != runtime_state.intrinsic(rt, .string_prototype);
}

//
// temporalObjectsDequal: compares two Temporal objects of one class by what they hold.
//
pub fn temporal_objects_equal(first: Value, second: Value) bool {
    if (object_layout.class_of(first) != object_layout.class_of(second)) {
        return false;
    }
    const left = object_layout.layout_of(temporal.TemporalObject, first);
    const right = object_layout.layout_of(temporal.TemporalObject, second);
    return std.mem.eql(u64, &left.words, &right.words);
}

//
// Compares two URL, URLSearchParams or Headers objects of one class by their contents; equal
// contents leave their properties to decide, as other objects' do.
//
pub fn web_objects_equal(rt: *Runtime, first: Value, second: Value) Thrown!Special {
    const first_is_url = try is_instance(rt, first, "href", "urls");
    if (first_is_url and try is_instance(rt, second, "href", "urls")) {
        const first_href = try node_shared.property(rt, first, "href");
        const second_href = try node_shared.property(rt, second, "href");
        if (!string.equals(rt, first_href, second_href)) {
            return .different;
        }
        return .undecided;
    }
    const maps = [_][2][]const u8{ .{ "getAll", "params" }, .{ "getSetCookie", "headers" } };
    for (maps) |map| {
        if (!try is_instance(rt, first, map[0], map[1])) {
            continue;
        }
        if (!try is_instance(rt, second, map[0], map[1])) {
            continue;
        }
        if (!try entries_equal(rt, first, second)) {
            return .different;
        }
    }
    return .undecided;
}

//
// Returns whether an object is an instance of a built-in class that keeps its instances in the
// WeakMap `map_name` of its module's state: the class' own `member` on the prototype chain is a
// native function that holds the state.
//
pub fn is_instance(
    rt: *Runtime,
    target: Value,
    member: []const u8,
    map_name: []const u8,
) Thrown!bool {
    const descriptor = chain_descriptor(rt, target, define.key_of(rt, member)) orelse {
        return false;
    };
    var member_function = descriptor.value;
    if (object.is_accessor_descriptor(&descriptor)) {
        member_function = descriptor.getter;
    }
    if (!object_layout.is_class(member_function, .function)) {
        return false;
    }
    const flags = object_layout.object_of(member_function).header.flags;
    if (flags & object_layout.object_flag.native == 0) {
        return false;
    }
    const state = define.slots_of(member_function)[0];
    if (!value_module.is_object(state)) {
        return false;
    }
    const map = own_data_value(rt, state, define.key_of(rt, map_name));
    if (!object_layout.is_class(map, .weak_map)) {
        return false;
    }
    return conversions.to_boolean(try node_shared.call_weak_map(rt, map, "has", &.{target}));
}

//
// Compares two URLSearchParams or Headers objects: as many entries, and for each entry of the
// first the value the second's get gives.
//
pub fn entries_equal(rt: *Runtime, first: Value, second: Value) Thrown!bool {
    const first_entries = try entries_of(rt, first);
    const second_entries = try entries_of(rt, second);
    if (array.length_of(first_entries) != array.length_of(second_entries)) {
        return false;
    }
    var index: u64 = 0;
    while (index < array.length_of(first_entries)) : (index += 1) {
        const entry = array.dense_elements_of(first_entries)[index];
        const name = try object.get_property(rt, entry, object.index_key(0));
        const value = try object.get_property(rt, entry, object.index_key(1));
        const other = try node_shared.call_method(rt, second, "get", &.{name});
        if (!conversions.same_value(rt, value, other)) {
            return false;
        }
    }
    return true;
}

//
// Returns an internal array of the [name, value] entries of a URLSearchParams or Headers object.
//
pub fn entries_of(rt: *Runtime, target: Value) Thrown!Value {
    const found = array.create_internal_array(rt);
    const iterator = try node_shared.call_method(rt, target, "entries", &.{});
    while (true) {
        const step = try node_shared.call_method(rt, iterator, "next", &.{});
        if (conversions.to_boolean(try node_shared.property(rt, step, "done"))) {
            return found;
        }
        array.append(rt, found, try node_shared.property(rt, step, "value"));
    }
}

//
// Bun__deepMatch: whether every enumerable property of `subset` is in `target` with a matching
// value. A pair of objects with one seen before counts as matching.
//
pub fn deep_match(
    rt: *Runtime,
    target: Value,
    seen_target: Value,
    subset: Value,
    seen_subset: Value,
) Thrown!bool {
    try check_recursion(rt);
    if (target == subset) {
        return true;
    }
    const subset_keys = try property_names(rt, subset);
    if (try object.is_array_or_throw(rt, target) and try object.is_array_or_throw(rt, subset)) {
        const target_length = try conversions.length_of_array_like(rt, target);
        if (target_length != try conversions.length_of_array_like(rt, subset)) {
            return false;
        }
        const target_keys = try property_names(rt, target);
        if (target_keys.count != subset_keys.count) {
            return false;
        }
    }
    var position: u64 = 0;
    while (position < subset_keys.count) : (position += 1) {
        const key = object.keys_of(subset_keys)[position];
        const held = try property_if_exists(rt, target, key);
        if (held == empty_value) {
            return false;
        }
        const wanted = try object.get_property(rt, subset, key);
        if (!value_module.is_object(held) or !value_module.is_object(wanted)) {
            if (!conversions.same_value(rt, held, wanted)) {
                return false;
            }
            continue;
        }
        const held_is_new = insert_seen(rt, seen_target, held);
        const wanted_is_new = insert_seen(rt, seen_subset, wanted);
        if (!held_is_new or !wanted_is_new) {
            continue;
        }
        if (!try deep_match(rt, held, seen_target, wanted, seen_subset)) {
            return false;
        }
    }
    return true;
}

//
// Adds an object to a Map of those seen, and returns whether it was not there.
//
pub fn insert_seen(rt: *Runtime, seen: Value, target: Value) bool {
    if (collection_table.find(rt, collection_table.table_of(seen), target) != null) {
        return false;
    }
    collection_table.put(rt, seen, target, value_module.true_value);
    return true;
}

test {
    _ = @import("bun-deep-equals.test.zig");
}
