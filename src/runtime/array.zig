//
// Implements Array exotic objects: the length property and its ArraySetLength rules, and the
// elements. While every element is a plain writable, enumerable, configurable data property,
// the elements live in a dense value array, with the empty marker for holes. Defining an element
// with other attributes, an accessor element or an index far past the end moves every element
// into the property table as an index key, after which the ordinary algorithms handle them.
//

const std = @import("std");
const conversions = @import("conversions.zig");
const errors = @import("errors.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const ArrayObject = object_layout.ArrayObject;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const descriptor_field = object.descriptor_field;
const object_flag = object_layout.object_flag;

//
// The largest gap past the dense elements' capacity an element may be added at before the
// array moves its elements to the property table, so `a[1e9] = 1` allocates no billion values.
//
pub const dense_gap_max: u64 = 1024;

//
// The largest length a dense array may be given by setting its length, as in `a.length = n` or
// `new Array(n)`, with holes up to it, before it moves its elements to the property table: the
// largest V8 keeps fast elements for in `new Array(n)` (JSArray::kInitialMaxFastElementArray).
// Kept dense, filling such an array writes each element in place instead of adding an index
// key to the property table for each.
//
pub const dense_length_max: u64 = 100000;

//
// Makes an empty array with room for `capacity` elements.
//
pub fn create_array(rt: *Runtime, capacity: u64) Value {
    const made = object.allocate_object(rt, ArrayObject, .array, runtime_state.intrinsic(rt, .array_prototype));
    made.object.header.flags |= object_flag.dense_elements;
    if (capacity > 0) {
        made.object.elements = value_array.allocate_value_array(rt, capacity);
    }
    return object_layout.value_of_object(&made.object);
}

//
// Makes an empty array with no prototype, for a list the runtime keeps for itself and never hands
// to a program, such as the queue of async destroy hooks: it needs no Array.prototype, so the
// runtime code that keeps one keeps no Array built-ins (docs/tree-shaking.md).
//
pub fn create_internal_array(rt: *Runtime) Value {
    const made = object.allocate_object(rt, ArrayObject, .array, value_module.null_value);
    made.object.header.flags |= object_flag.dense_elements;
    return object_layout.value_of_object(&made.object);
}

//
// Makes an array holding a copy of `values`.
//
pub fn create_array_from(rt: *Runtime, values: []const Value) Value {
    const made = create_array(rt, values.len);
    const layout = object_layout.layout_of(ArrayObject, made);
    if (values.len > 0) {
        @memcpy(value_array.values_of(layout.object.elements)[0..values.len], values);
    }
    layout.length = values.len;
    return made;
}

//
// Returns an array's length.
//
pub fn length_of(array: Value) u64 {
    const layout = object_layout.layout_of(ArrayObject, array);
    assert(layout.length <= std.math.maxInt(u32));
    return layout.length;
}

//
// Returns whether an array keeps its elements dense.
//
pub fn is_dense(array: Value) bool {
    return object_layout.object_of(array).header.flags & object_flag.dense_elements != 0;
}

//
// Returns the dense elements of an array, up to its length.
//
pub fn dense_elements_of(array: Value) []Value {
    assert(is_dense(array));
    const layout = object_layout.layout_of(ArrayObject, array);
    if (layout.length == 0) {
        return &.{};
    }
    return value_array.values_of(layout.object.elements)[0..layout.length];
}

//
// Appends a value as the next element of a dense array, as array literals and internal list
// building do.
//
pub fn append(rt: *Runtime, array: Value, value: Value) void {
    const layout = object_layout.layout_of(ArrayObject, array);
    if (!is_dense(array)) {
        const key = object.index_key(@intCast(layout.length));
        object.add_property(rt, array, key, value, value_module.undefined_value, attribute.default_data);
        layout.length += 1;
        return;
    }
    const count = layout.length;
    layout.object.elements = value_array.grow_value_array(rt, layout.object.elements, count, count + 1);
    value_array.values_of(layout.object.elements)[count] = value;
    layout.length = count + 1;
}

//
// Returns an element's or the length's descriptor, or null for a key the ordinary algorithm
// handles: a string key other than length, a symbol, or any index of a sparse array.
//
pub fn get_own_element(rt: *Runtime, array: Value, key: Value, descriptor: *PropertyDescriptor) ?bool {
    const layout = object_layout.layout_of(ArrayObject, array);
    if (key == runtime_state.name_value(rt, .length)) {
        var attributes: u64 = 0;
        if (layout.object.header.flags & object_flag.length_read_only == 0) {
            attributes = attribute.writable;
        }
        descriptor.* = object.data_descriptor(value_module.from_number(@floatFromInt(layout.length)), attributes);
        return true;
    }
    const index = object.index_of_key(key) orelse return null;
    if (!is_dense(array)) {
        return null;
    }
    if (index >= layout.length) {
        return false;
    }
    const element = value_array.values_of(layout.object.elements)[index];
    if (element == value_module.empty_value) {
        return false;
    }
    descriptor.* = object.data_descriptor(element, attribute.default_data);
    return true;
}

//
// Writes an element of a dense array in place when that is all an assignment does: an existing
// element, or the element just past the end when the array is extensible, its length writable
// and no prototype of it has that index. Returns false when the assignment needs the full
// [[Set]].
//
pub fn set_element_fast(rt: *Runtime, array: Value, key: Value, value: Value) bool {
    if (!is_dense(array)) {
        return false;
    }
    const index = object.index_of_key(key) orelse return false;
    const layout = object_layout.layout_of(ArrayObject, array);
    if (index < layout.length) {
        const elements = value_array.values_of(layout.object.elements);
        if (elements[index] == value_module.empty_value) {
            // A hole: OrdinarySet finds no own property, then no index on Array.prototype and
            // Object.prototype, so it defines a data property with the default attributes on
            // the extensible array, which is the element itself, since the index is below the
            // length. Array.prototype.fill on `new Array(n)` takes this path for each element.
            if (layout.object.header.flags & object_flag.extensible == 0) {
                return false;
            }
            if (__is_index_on_prototypes(rt, layout.object.prototype, key)) {
                return false;
            }
        }
        elements[index] = value;
        return true;
    }
    if (index != layout.length) {
        return false;
    }
    const flags = layout.object.header.flags;
    if (flags & object_flag.extensible == 0) {
        return false;
    }
    if (flags & object_flag.length_read_only != 0) {
        return false;
    }
    if (__is_index_on_prototypes(rt, layout.object.prototype, key)) {
        return false;
    }
    append(rt, array, value);
    return true;
}

//
// Returns whether any object on a prototype chain may have an index property: true unless the
// chain is Array.prototype then Object.prototype and neither has that index. It only compares
// the chain with Array.prototype, so it keeps no Array built-ins: where the executable holds
// none, no chain is Array.prototype's and the answer is the safe true (docs/tree-shaking.md).
//
pub fn __is_index_on_prototypes(rt: *Runtime, prototype: Value, key: Value) bool {
    if (prototype != runtime_state.intrinsic_if_present(rt, .array_prototype)) {
        return true;
    }
    const array_prototype = object_layout.object_of(prototype);
    if (property_table.find_entry(rt, array_prototype.properties, key) != null) {
        return true;
    }
    if (array_prototype.prototype != runtime_state.intrinsic(rt, .object_prototype)) {
        return true;
    }
    const object_prototype = object_layout.object_of(array_prototype.prototype);
    return property_table.find_entry(rt, object_prototype.properties, key) != null;
}

//
// The array's [[DefineOwnProperty]].
//
pub fn define_own_property(rt: *Runtime, array: Value, key: Value, descriptor: *const PropertyDescriptor) Thrown!bool {
    if (key == runtime_state.name_value(rt, .length)) {
        return set_length(rt, array, descriptor);
    }
    const index = object.index_of_key(key) orelse {
        return object.ordinary_define_own_property(rt, array, key, descriptor);
    };
    const layout = object_layout.layout_of(ArrayObject, array);
    if (index >= layout.length and layout.object.header.flags & object_flag.length_read_only != 0) {
        return false;
    }
    if (is_dense(array)) {
        if (__define_dense_element(rt, array, index, descriptor)) {
            return true;
        }
        move_elements_to_table(rt, array);
    }
    if (!object.ordinary_define_own_property(rt, array, key, descriptor)) {
        return false;
    }
    if (index >= layout.length) {
        layout.length = @as(u64, index) + 1;
    }
    return true;
}

//
// Defines an element of a dense array when the result stays a plain data property within reach
// of the dense elements. Returns false when the array must move its elements to the table.
//
pub fn __define_dense_element(rt: *Runtime, array: Value, index: u32, descriptor: *const PropertyDescriptor) bool {
    const layout = object_layout.layout_of(ArrayObject, array);
    if (object.is_accessor_descriptor(descriptor)) {
        return false;
    }
    const fields = descriptor.fields;
    var exists = false;
    if (index < layout.length) {
        exists = value_array.values_of(layout.object.elements)[index] != value_module.empty_value;
    }
    const attribute_fields = [_][2]u32{
        .{ descriptor_field.has_writable, descriptor_field.writable },
        .{ descriptor_field.has_enumerable, descriptor_field.enumerable },
        .{ descriptor_field.has_configurable, descriptor_field.configurable },
    };
    for (attribute_fields) |pair| {
        if (fields & pair[0] != 0) {
            if (fields & pair[1] == 0) {
                return false;
            }
        } else {
            if (!exists) {
                return false;
            }
        }
    }
    if (exists) {
        if (fields & descriptor_field.has_value != 0) {
            value_array.values_of(layout.object.elements)[index] = descriptor.value;
        }
        return true;
    }
    if (layout.object.header.flags & object_flag.extensible == 0) {
        return false;
    }
    const capacity = value_array.capacity_of(layout.object.elements);
    if (index > capacity + dense_gap_max) {
        return false;
    }
    if (index >= layout.length) {
        const old_length = layout.length;
        layout.object.elements = value_array.grow_value_array(rt, layout.object.elements, old_length, @as(u64, index) + 1);
        const elements = value_array.values_of(layout.object.elements);
        @memset(elements[old_length..index], value_module.empty_value);
        layout.length = @as(u64, index) + 1;
    }
    value_array.values_of(layout.object.elements)[index] = descriptor.value;
    return true;
}

//
// Moves a dense array's elements into its property table as index keys and marks it sparse.
//
pub fn move_elements_to_table(rt: *Runtime, array: Value) void {
    assert(is_dense(array));
    const layout = object_layout.layout_of(ArrayObject, array);
    var index: u64 = 0;
    while (index < layout.length) : (index += 1) {
        const element = value_array.values_of(layout.object.elements)[index];
        if (element == value_module.empty_value) {
            continue;
        }
        object.add_property(rt, array, object.index_key(@intCast(index)), element, value_module.undefined_value, attribute.default_data);
    }
    layout.object.elements = 0;
    layout.object.header.flags &= ~object_flag.dense_elements;
}

//
// ArraySetLength: defines the length property, deleting the elements past a smaller length.
// Throws a RangeError for a length that is not a valid array length.
//
pub fn set_length(rt: *Runtime, array: Value, descriptor: *const PropertyDescriptor) Thrown!bool {
    const layout = object_layout.layout_of(ArrayObject, array);
    // The value is coerced first, so a bad length throws a RangeError before the descriptor is
    // checked, and valueOf may change the array before the check reads it.
    var new_length = layout.length;
    if (descriptor.fields & descriptor_field.has_value != 0) {
        const as_uint32 = try conversions.to_uint32(rt, descriptor.value);
        const as_number = try conversions.to_number(rt, descriptor.value);
        if (@as(f64, @floatFromInt(as_uint32)) != as_number) {
            return errors.throw_range_error(rt, "Invalid array length");
        }
        new_length = as_uint32;
    }
    var current: PropertyDescriptor = .{};
    _ = get_own_element(rt, array, runtime_state.name_value(rt, .length), &current);
    var check = descriptor.*;
    check.fields &= ~descriptor_field.has_value;
    if (!object.is_compatible_descriptor(rt, false, &check, &current)) {
        return false;
    }
    const read_only = layout.object.header.flags & object_flag.length_read_only != 0;
    if (new_length != layout.length and read_only) {
        return false;
    }
    const made_read_only = descriptor.fields & descriptor_field.has_writable != 0 and
        descriptor.fields & descriptor_field.writable == 0;
    const succeeded = truncate(rt, array, new_length);
    if (made_read_only) {
        layout.object.header.flags |= object_flag.length_read_only;
    }
    return succeeded;
}

//
// Sets an array's length, deleting every element at or past it from the highest down. Returns
// false when a non-configurable element stops the deletion, leaving the length just past it.
//
pub fn truncate(rt: *Runtime, array: Value, new_length: u64) bool {
    const layout = object_layout.layout_of(ArrayObject, array);
    if (new_length >= layout.length) {
        if (is_dense(array) and new_length > layout.length) {
            const capacity = value_array.capacity_of(layout.object.elements);
            if (new_length > capacity + dense_gap_max and new_length > dense_length_max) {
                move_elements_to_table(rt, array);
            } else {
                const old_length = layout.length;
                layout.object.elements = value_array.grow_value_array(rt, layout.object.elements, old_length, new_length);
                @memset(value_array.values_of(layout.object.elements)[old_length..new_length], value_module.empty_value);
            }
        }
        layout.length = new_length;
        return true;
    }
    if (is_dense(array)) {
        @memset(value_array.values_of(layout.object.elements)[new_length..layout.length], value_module.undefined_value);
        layout.length = new_length;
        return true;
    }
    var list: object.KeyList = .{
        .cell = 0,
        .count = 0,
    };
    const table = layout.object.properties;
    if (table != 0) {
        object.append_index_keys(rt, table, &list);
    }
    const keys = object.keys_of(list);
    var position = keys.len;
    while (position > 0) {
        position -= 1;
        const index = object.index_of_key(keys[position]).?;
        if (index < new_length) {
            break;
        }
        if (!object.ordinary_delete(rt, array, keys[position])) {
            layout.length = @as(u64, index) + 1;
            return false;
        }
    }
    layout.length = new_length;
    return true;
}

//
// The array's [[Delete]] for its elements and length: null for a key the ordinary algorithm
// handles.
//
pub fn delete_element(rt: *Runtime, array: Value, key: Value) ?bool {
    if (key == runtime_state.name_value(rt, .length)) {
        return false;
    }
    const index = object.index_of_key(key) orelse return null;
    if (!is_dense(array)) {
        return null;
    }
    const layout = object_layout.layout_of(ArrayObject, array);
    if (index < layout.length) {
        value_array.values_of(layout.object.elements)[index] = value_module.empty_value;
    }
    return true;
}

//
// Appends an array's index keys in ascending order and then `length` to a key list.
//
pub fn append_element_keys(rt: *Runtime, array: Value, list: *object.KeyList) void {
    const layout = object_layout.layout_of(ArrayObject, array);
    if (is_dense(array)) {
        var index: u64 = 0;
        while (index < layout.length) : (index += 1) {
            if (value_array.values_of(layout.object.elements)[index] != value_module.empty_value) {
                object.append_key(rt, list, object.index_key(@intCast(index)));
            }
        }
    } else {
        if (layout.object.properties != 0) {
            object.append_index_keys(rt, layout.object.properties, list);
        }
    }
    object.append_key(rt, list, runtime_state.name_value(rt, .length));
}

test {
    _ = @import("array.test.zig");
}
