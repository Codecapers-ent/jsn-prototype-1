//
// The arguments exotic object of ECMA-262 (10.4.4): the mapped arguments object of a non-strict
// function with a simple parameter list, whose indexes read and write the function's parameters.
// jsn_arguments_create_mapped in exports-elements.zig makes one, with an ArgumentsObject's
// environment, the function's environment where the parameters live, and map, which gives for
// each index the environment index of the parameter it maps, or undefined once it maps none.
// object.zig sends [[GetOwnProperty]], [[DefineOwnProperty]] and [[Delete]] of an arguments
// object here; [[Get]] and [[Set]] reach the parameters through them. An unmapped arguments
// object, whose environment is 0, behaves as an ordinary object.
//

const std = @import("std");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const runtime_state = @import("runtime-state.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const descriptor_field = object.descriptor_field;

//
// Returns the map entry of `key` in the arguments object `arguments`: the place in the map that
// holds the environment index of the parameter the key maps, or null when the key maps none,
// which is always so for an unmapped arguments object.
//
pub fn map_entry(arguments: Value, key: Value) ?*Value {
    const layout = object_layout.layout_of(object_layout.ArgumentsObject, arguments);
    if (layout.environment == 0) {
        return null;
    }
    const index = object.index_of_key(key) orelse return null;
    if (index >= layout.map_length) {
        return null;
    }
    const entry = &value_array.values_of(layout.map)[index];
    if (!value_module.is_number(entry.*)) {
        return null;
    }
    return entry;
}

//
// Returns the place in the function's environment of the parameter `entry`, a map entry, names.
//
pub fn parameter_of(arguments: Value, entry: *const Value) *Value {
    const layout = object_layout.layout_of(object_layout.ArgumentsObject, arguments);
    const slot: u64 = @intFromFloat(value_module.to_number_unchecked(entry.*));
    const words: [*]Value = @ptrFromInt(layout.environment);
    return &words[2 + slot];
}

//
// [[GetOwnProperty]] (10.4.4.1): the ordinary property, with the parameter's value as its value
// when the key maps one.
//
pub fn get_own_property(rt: *Runtime, arguments: Value, key: Value, descriptor: *PropertyDescriptor) bool {
    if (!object.ordinary_get_own_property(rt, arguments, key, descriptor)) {
        return false;
    }
    if (map_entry(arguments, key)) |entry| {
        descriptor.value = parameter_of(arguments, entry).*;
    }
    return true;
}

//
// [[DefineOwnProperty]] (10.4.4.2): a mapped index defined as a non-writable data property with
// no value keeps the parameter's value; once the ordinary definition is allowed, an accessor ends
// the mapping, a value is written to the parameter, and a non-writable property ends the mapping.
//
pub fn define_own_property(rt: *Runtime, arguments: Value, key: Value, descriptor: *const PropertyDescriptor) Thrown!bool {
    const entry = map_entry(arguments, key);
    var new_descriptor = descriptor.*;
    if (entry) |mapped| {
        const is_data = !object.is_accessor_descriptor(descriptor);
        const has_value = descriptor.fields & descriptor_field.has_value != 0;
        const sets_writable = descriptor.fields & descriptor_field.has_writable != 0;
        const is_writable = descriptor.fields & descriptor_field.writable != 0;
        if (is_data and !has_value and sets_writable and !is_writable) {
            new_descriptor.value = parameter_of(arguments, mapped).*;
            new_descriptor.fields |= descriptor_field.has_value;
        }
    }
    if (!object.ordinary_define_own_property(rt, arguments, key, &new_descriptor)) {
        return false;
    }
    if (entry) |mapped| {
        if (object.is_accessor_descriptor(descriptor)) {
            mapped.* = value_module.undefined_value;
        } else {
            if (descriptor.fields & descriptor_field.has_value != 0) {
                parameter_of(arguments, mapped).* = descriptor.value;
            }
            const sets_writable = descriptor.fields & descriptor_field.has_writable != 0;
            if (sets_writable and descriptor.fields & descriptor_field.writable == 0) {
                mapped.* = value_module.undefined_value;
            }
        }
    }
    return true;
}

//
// [[Delete]] (10.4.4.5): the ordinary delete, which ends the mapping of an index it removes.
//
pub fn delete(rt: *Runtime, arguments: Value, key: Value) bool {
    const entry = map_entry(arguments, key);
    const deleted = object.ordinary_delete(rt, arguments, key);
    if (deleted) {
        if (entry) |mapped| {
            mapped.* = value_module.undefined_value;
        }
    }
    return deleted;
}

test {
    _ = @import("arguments-object.test.zig");
}
