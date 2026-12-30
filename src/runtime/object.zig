//
// Implements the object model: creating objects, property keys, property descriptors and the
// essential internal methods ([[GetPrototypeOf]], [[SetPrototypeOf]], [[IsExtensible]],
// [[PreventExtensions]], [[GetOwnProperty]], [[DefineOwnProperty]], [[HasProperty]], [[Get]],
// [[Set]], [[Delete]], [[OwnPropertyKeys]]). Each internal method runs the ordinary algorithm of
// ECMA-262 section 10.1 unless the object's class is exotic, in which case it calls that class's
// version: arrays (array.zig), string wrappers (below) and module namespaces
// (module-namespace.zig). A new exotic class (Proxy, typed arrays) adds a case to the switch of
// each internal method it overrides. [[Call]] and [[Construct]] are in function.zig.
//

const std = @import("std");
const arguments_object = @import("arguments-object.zig");
const array = @import("array.zig");
const conversions = @import("conversions.zig");
const errors = @import("errors.zig");
const stack_limit = @import("stack-limit.zig");
const function = @import("function.zig");
const heap_module = @import("heap.zig");
const intern = @import("intern.zig");
const module_namespace = @import("module-namespace.zig");
const number_format = @import("number-format.zig");
const object_layout = @import("object-layout.zig");
const property_table = @import("property-table.zig");
const proxy = @import("proxy.zig");
const node_webstorage = @import("builtins/node-webstorage.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const typed_array_object = @import("typed-array-object.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Object = object_layout.Object;
const ObjectClass = object_layout.ObjectClass;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const object_flag = object_layout.object_flag;

//
// The most nested property lookups and calls the runtime makes on its own behalf (getters,
// proxies, toString) before throwing a RangeError, well inside the native stack.
//
pub const native_depth_max: u64 = 4000;

//
// The bits of PropertyDescriptor.fields: which fields are present and the boolean attributes.
//
pub const descriptor_field = struct {
    pub const has_value: u32 = 1 << 0;
    pub const has_get: u32 = 1 << 1;
    pub const has_set: u32 = 1 << 2;
    pub const has_writable: u32 = 1 << 3;
    pub const has_enumerable: u32 = 1 << 4;
    pub const has_configurable: u32 = 1 << 5;
    pub const writable: u32 = 1 << 6;
    pub const enumerable: u32 = 1 << 7;
    pub const configurable: u32 = 1 << 8;

    //
    // A complete data descriptor with every attribute true, as CreateDataProperty makes.
    //
    pub const default_data: u32 = has_value | has_writable | has_enumerable | has_configurable |
        writable | enumerable | configurable;
};

//
// A property descriptor: a property's fields as [[GetOwnProperty]] returns them or
// [[DefineOwnProperty]] takes them.
//
pub const PropertyDescriptor = struct {
    //
    // The [[Value]] field.
    //
    value: Value = value_module.undefined_value,

    //
    // The [[Get]] field.
    //
    getter: Value = value_module.undefined_value,

    //
    // The [[Set]] field.
    //
    setter: Value = value_module.undefined_value,

    //
    // The descriptor_field bits.
    //
    fields: u32 = 0,
};

//
// Returns whether a descriptor is an accessor descriptor.
//
pub fn is_accessor_descriptor(descriptor: *const PropertyDescriptor) bool {
    return descriptor.fields & (descriptor_field.has_get | descriptor_field.has_set) != 0;
}

//
// Returns whether a descriptor is a data descriptor.
//
pub fn is_data_descriptor(descriptor: *const PropertyDescriptor) bool {
    return descriptor.fields & (descriptor_field.has_value | descriptor_field.has_writable) != 0;
}

//
// Returns a complete data descriptor with a value and the given attribute bits.
//
pub fn data_descriptor(value: Value, attributes: u64) PropertyDescriptor {
    var fields: u32 = descriptor_field.has_value | descriptor_field.has_writable |
        descriptor_field.has_enumerable | descriptor_field.has_configurable;
    if (attributes & attribute.writable != 0) {
        fields |= descriptor_field.writable;
    }
    if (attributes & attribute.enumerable != 0) {
        fields |= descriptor_field.enumerable;
    }
    if (attributes & attribute.configurable != 0) {
        fields |= descriptor_field.configurable;
    }
    return .{
        .value = value,
        .fields = fields,
    };
}

//
// Returns the descriptor of a property table entry.
//
pub fn descriptor_of_entry(entry: *const property_table.Entry) PropertyDescriptor {
    if (entry.attributes & attribute.accessor == 0) {
        return data_descriptor(entry.value, entry.attributes);
    }
    var fields: u32 = descriptor_field.has_get | descriptor_field.has_set |
        descriptor_field.has_enumerable | descriptor_field.has_configurable;
    if (entry.attributes & attribute.enumerable != 0) {
        fields |= descriptor_field.enumerable;
    }
    if (entry.attributes & attribute.configurable != 0) {
        fields |= descriptor_field.configurable;
    }
    return .{
        .getter = entry.value,
        .setter = entry.setter,
        .fields = fields,
    };
}

//
// Allocates an object cell of a class-specific layout with its header, prototype and
// extensibility set and every other word zero, for the caller to fill.
//
pub fn allocate_object(rt: *Runtime, comptime Layout: type, class: ObjectClass, prototype: Value) *Layout {
    assert(prototype == value_module.null_value or value_module.is_object(prototype));
    comptime assert(@sizeOf(Layout) % 8 == 0);
    const cell = heap_module.allocate_cell(rt, @sizeOf(Layout), .object);
    const object: *Object = @ptrFromInt(cell);
    object.header.class = @intFromEnum(class);
    object.header.flags = object_flag.extensible;
    object.prototype = prototype;
    return @ptrCast(@alignCast(object));
}

//
// Makes an ordinary object with a prototype (an object or null).
//
pub fn create_object(rt: *Runtime, prototype: Value) Value {
    const object = allocate_object(rt, Object, .ordinary, prototype);
    return object_layout.value_of_object(object);
}

//
// Makes an ordinary object whose prototype is Object.prototype.
//
pub fn create_plain_object(rt: *Runtime) Value {
    return create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
}

//
// Returns the property key of an array index.
//
pub fn index_key(index: u32) Value {
    assert(index <= 4294967294);
    return value_module.from_number(@floatFromInt(index));
}

//
// Returns the array index a property key is, or null for a string or symbol key.
//
pub fn index_of_key(key: Value) ?u32 {
    if (!value_module.is_number(key)) {
        return null;
    }
    const number = value_module.to_number_unchecked(key);
    assert(number >= 0);
    assert(number <= 4294967294);
    return @intFromFloat(number);
}

//
// Returns the property key of a string value: its array index as a number when it is one, else
// the interned string.
//
pub fn key_from_string(rt: *Runtime, text: Value) Value {
    if (string.array_index_of(rt, text)) |index| {
        return index_key(index);
    }
    return intern.intern_string(rt, text);
}

//
// Returns the property key of Latin-1 or WTF-8 bytes.
//
pub fn key_from_bytes(rt: *Runtime, bytes: []const u8) Value {
    if (string.array_index_of_bytes(bytes)) |index| {
        return index_key(index);
    }
    return intern.intern_wtf8(rt, bytes);
}

//
// Returns the property key of a number: an array index or the interned string of the number.
//
pub fn key_from_number(rt: *Runtime, number: f64) Value {
    if (number >= 0 and number <= 4294967294 and @floor(number) == number) {
        return index_key(@intFromFloat(number));
    }
    return intern.intern_string(rt, number_format.number_to_string(rt, number));
}

//
// Returns a property key as a JavaScript value: the string of an index, else the key itself.
//
pub fn key_to_value(rt: *Runtime, key: Value) Value {
    if (index_of_key(key)) |index| {
        return number_format.number_to_string(rt, @floatFromInt(index));
    }
    return key;
}

//
// Returns whether a value is a normalized property key.
//
pub fn is_property_key(key: Value) bool {
    if (value_module.is_symbol(key)) {
        return true;
    }
    if (value_module.is_string(key)) {
        return intern.is_interned(key);
    }
    if (!value_module.is_number(key)) {
        return false;
    }
    return index_of_key(key) != null;
}

//
// Raises the native depth before the runtime calls into JavaScript or recurses through
// objects, throwing a RangeError like a stack overflow when it is too deep.
//
pub fn enter_native(rt: *Runtime) Thrown!void {
    if (rt.native_depth >= native_depth_max) {
        return errors.throw_range_error(rt, "Maximum call stack size exceeded");
    }
    try stack_limit.check_stack(rt);
    rt.native_depth += 1;
}

//
// Lowers the native depth enter_native raised.
//
pub fn leave_native(rt: *Runtime) void {
    assert(rt.native_depth > 0);
    rt.native_depth -= 1;
}

//
// [[GetPrototypeOf]].
//
pub fn get_prototype_of(rt: *Runtime, object: Value) Thrown!Value {
    if (object_layout.class_of(object) == .proxy) {
        return proxy.ops().get_prototype_of(rt, object);
    }
    return object_layout.object_of(object).prototype;
}

//
// [[SetPrototypeOf]]: OrdinarySetPrototypeOf, refusing a change of a non-extensible object, a
// cycle and a change of a module namespace or an immutable prototype.
//
pub fn set_prototype_of(rt: *Runtime, object: Value, prototype: Value) Thrown!bool {
    assert(prototype == value_module.null_value or value_module.is_object(prototype));
    if (object_layout.class_of(object) == .proxy) {
        return proxy.ops().set_prototype_of(rt, object, prototype);
    }
    const target = object_layout.object_of(object);
    if (target.prototype == prototype) {
        return true;
    }
    if (object_layout.class_of(object) == .module_namespace) {
        return false;
    }
    // Object.prototype is an immutable prototype exotic object: only its own prototype stays.
    if (object == runtime_state.intrinsic(rt, .object_prototype)) {
        return false;
    }
    if (target.header.flags & object_flag.extensible == 0) {
        return false;
    }
    var current = prototype;
    while (current != value_module.null_value) {
        if (current == object) {
            return false;
        }
        if (object_layout.class_of(current) == .proxy) {
            break;
        }
        current = object_layout.object_of(current).prototype;
    }
    target.prototype = prototype;
    return true;
}

//
// [[IsExtensible]].
//
pub fn is_extensible(rt: *Runtime, object: Value) Thrown!bool {
    if (object_layout.class_of(object) == .proxy) {
        return proxy.ops().is_extensible(rt, object);
    }
    return object_layout.object_of(object).header.flags & object_flag.extensible != 0;
}

//
// [[PreventExtensions]]. An array keeps its dense elements, which can still change in place.
//
pub fn prevent_extensions(rt: *Runtime, object: Value) Thrown!bool {
    if (object_layout.class_of(object) == .proxy) {
        return proxy.ops().prevent_extensions(rt, object);
    }
    // A Storage has V8's property interceptors, which refuse to make it non-extensible.
    if (object_layout.class_of(object) == .web_storage) {
        return false;
    }
    // A TypedArray whose length can change can't be made non-extensible, so freeze throws.
    if (object_layout.class_of(object) == .typed_array and !typed_array_object.is_fixed_length(typed_array_object.typed_array_of(object))) {
        return false;
    }
    object_layout.object_of(object).header.flags &= ~object_flag.extensible;
    return true;
}

//
// [[GetOwnProperty]]: fills `descriptor` and returns true when the object has the own property.
//
pub fn get_own_property(rt: *Runtime, object: Value, key: Value, descriptor: *PropertyDescriptor) Thrown!bool {
    assert(is_property_key(key));
    switch (object_layout.class_of(object)) {
        .array => {
            if (array.get_own_element(rt, object, key, descriptor)) |found| {
                return found;
            }
        },
        .string_wrapper => {
            if (__get_own_property_string(rt, object, key, descriptor)) {
                return true;
            }
        },
        .module_namespace => {
            return module_namespace.get_own_property(rt, object, key, descriptor);
        },
        .typed_array => {
            if (typed_array_object.get_own_property(rt, object, key, descriptor)) |found| {
                return found;
            }
        },
        .proxy => {
            return proxy.ops().get_own_property(rt, object, key, descriptor);
        },
        .web_storage => {
            return node_webstorage.ops().get_own_property(rt, object, key, descriptor);
        },
        .arguments => {
            return arguments_object.get_own_property(rt, object, key, descriptor);
        },
        else => {},
    }
    return ordinary_get_own_property(rt, object, key, descriptor);
}

//
// OrdinaryGetOwnProperty: looks the key up in the property table.
//
pub fn ordinary_get_own_property(rt: *Runtime, object: Value, key: Value, descriptor: *PropertyDescriptor) bool {
    const table = object_layout.object_of(object).properties;
    const position = property_table.find_entry(rt, table, key) orelse {
        return false;
    };
    descriptor.* = descriptor_of_entry(&property_table.entries_of(table)[position]);
    return true;
}

//
// Returns a String object's index property as StringGetOwnProperty does: the unit at the index,
// non-writable, enumerable and non-configurable.
//
pub fn __get_own_property_string(rt: *Runtime, object: Value, key: Value, descriptor: *PropertyDescriptor) bool {
    const index = index_of_key(key) orelse return false;
    const wrapper = object_layout.layout_of(object_layout.WrapperObject, object);
    const text = wrapper.primitive;
    if (index >= string.length_of(text)) {
        return false;
    }
    descriptor.* = data_descriptor(string.substring(rt, text, index, index + 1), attribute.enumerable);
    return true;
}

//
// [[DefineOwnProperty]]: returns whether the property was defined as the descriptor says.
//
pub fn define_own_property(rt: *Runtime, object: Value, key: Value, descriptor: *const PropertyDescriptor) Thrown!bool {
    assert(is_property_key(key));
    switch (object_layout.class_of(object)) {
        .array => {
            return array.define_own_property(rt, object, key, descriptor);
        },
        .string_wrapper => {
            var current: PropertyDescriptor = .{};
            if (__get_own_property_string(rt, object, key, &current)) {
                return is_compatible_descriptor(rt, false, descriptor, &current);
            }
        },
        .module_namespace => {
            return module_namespace.define_own_property(rt, object, key, descriptor);
        },
        .typed_array => {
            if (try typed_array_object.define_own_property(rt, object, key, descriptor)) |defined| {
                return defined;
            }
        },
        .proxy => {
            return proxy.ops().define_own_property(rt, object, key, descriptor);
        },
        .web_storage => {
            return node_webstorage.ops().define_own_property(rt, object, key, descriptor);
        },
        .arguments => {
            return arguments_object.define_own_property(rt, object, key, descriptor);
        },
        else => {},
    }
    return ordinary_define_own_property(rt, object, key, descriptor);
}

//
// OrdinaryDefineOwnProperty: ValidateAndApplyPropertyDescriptor against the property table.
//
pub fn ordinary_define_own_property(rt: *Runtime, object: Value, key: Value, descriptor: *const PropertyDescriptor) bool {
    const target = object_layout.object_of(object);
    const position = property_table.find_entry(rt, target.properties, key) orelse {
        if (target.header.flags & object_flag.extensible == 0) {
            return false;
        }
        add_property_from_descriptor(rt, object, key, descriptor);
        return true;
    };
    const entry = &property_table.entries_of(target.properties)[position];
    const current = descriptor_of_entry(entry);
    if (!is_compatible_descriptor(rt, true, descriptor, &current)) {
        return false;
    }
    __apply_descriptor(entry, descriptor);
    return true;
}

//
// Adds a new own property from a descriptor whose absent fields take their defaults (undefined
// and false).
//
pub fn add_property_from_descriptor(rt: *Runtime, object: Value, key: Value, descriptor: *const PropertyDescriptor) void {
    var attributes: u64 = 0;
    if (descriptor.fields & descriptor_field.enumerable != 0) {
        attributes |= attribute.enumerable;
    }
    if (descriptor.fields & descriptor_field.configurable != 0) {
        attributes |= attribute.configurable;
    }
    if (is_accessor_descriptor(descriptor)) {
        attributes |= attribute.accessor;
        add_property(rt, object, key, descriptor.getter, descriptor.setter, attributes);
        return;
    }
    if (descriptor.fields & descriptor_field.writable != 0) {
        attributes |= attribute.writable;
    }
    add_property(rt, object, key, descriptor.value, value_module.undefined_value, attributes);
}

//
// Adds a property the object does not have to its table.
//
pub fn add_property(rt: *Runtime, object: Value, key: Value, value: Value, setter: Value, attributes: u64) void {
    if (@import("builtin").is_test) @import("builtins/registry.zig").note_definition(rt, object, key, value);
    const target = object_layout.object_of(object);
    assert(property_table.find_entry(rt, target.properties, key) == null);
    target.properties = property_table.add_entry(rt, target.properties, key, value, setter, attributes);
}

//
// Returns whether a descriptor may be applied to a property whose current descriptor is
// `current`, as ValidateAndApplyPropertyDescriptor checks (steps 4 to 6), for an existing
// property.
//
pub fn is_compatible_descriptor(rt: *Runtime, extensible: bool, descriptor: *const PropertyDescriptor, current: *const PropertyDescriptor) bool {
    _ = extensible;
    const fields = descriptor.fields;
    if (current.fields & descriptor_field.configurable != 0) {
        return true;
    }
    if (fields & descriptor_field.has_configurable != 0 and fields & descriptor_field.configurable != 0) {
        return false;
    }
    if (fields & descriptor_field.has_enumerable != 0) {
        const wanted = fields & descriptor_field.enumerable != 0;
        const existing = current.fields & descriptor_field.enumerable != 0;
        if (wanted != existing) {
            return false;
        }
    }
    const generic = !is_accessor_descriptor(descriptor) and !is_data_descriptor(descriptor);
    if (generic) {
        return true;
    }
    if (is_accessor_descriptor(current) != is_accessor_descriptor(descriptor)) {
        return false;
    }
    if (is_accessor_descriptor(current)) {
        if (fields & descriptor_field.has_get != 0 and descriptor.getter != current.getter) {
            return false;
        }
        if (fields & descriptor_field.has_set != 0 and descriptor.setter != current.setter) {
            return false;
        }
        return true;
    }
    if (current.fields & descriptor_field.writable != 0) {
        return true;
    }
    if (fields & descriptor_field.has_writable != 0 and fields & descriptor_field.writable != 0) {
        return false;
    }
    if (fields & descriptor_field.has_value != 0) {
        return conversions.same_value(rt, descriptor.value, current.value);
    }
    return true;
}

//
// Applies a compatible descriptor to an existing entry: present fields replace the current
// ones, and a change between data and accessor resets the other kind's fields.
//
pub fn __apply_descriptor(entry: *property_table.Entry, descriptor: *const PropertyDescriptor) void {
    const fields = descriptor.fields;
    const was_accessor = entry.attributes & attribute.accessor != 0;
    if (is_accessor_descriptor(descriptor) and !was_accessor) {
        entry.attributes = (entry.attributes & (attribute.enumerable | attribute.configurable)) | attribute.accessor;
        entry.value = value_module.undefined_value;
        entry.setter = value_module.undefined_value;
    }
    if (is_data_descriptor(descriptor) and was_accessor) {
        entry.attributes &= attribute.enumerable | attribute.configurable;
        entry.value = value_module.undefined_value;
        entry.setter = value_module.undefined_value;
    }
    if (fields & descriptor_field.has_value != 0) {
        entry.value = descriptor.value;
    }
    if (fields & descriptor_field.has_get != 0) {
        entry.value = descriptor.getter;
    }
    if (fields & descriptor_field.has_set != 0) {
        entry.setter = descriptor.setter;
    }
    __apply_attribute(entry, fields, descriptor_field.has_writable, descriptor_field.writable, attribute.writable);
    __apply_attribute(entry, fields, descriptor_field.has_enumerable, descriptor_field.enumerable, attribute.enumerable);
    __apply_attribute(entry, fields, descriptor_field.has_configurable, descriptor_field.configurable, attribute.configurable);
}

//
// Sets or clears one attribute bit of an entry when the descriptor has that field.
//
pub fn __apply_attribute(entry: *property_table.Entry, fields: u32, has_bit: u32, value_bit: u32, attribute_bit: u64) void {
    if (fields & has_bit == 0) {
        return;
    }
    if (fields & value_bit != 0) {
        entry.attributes |= attribute_bit;
    } else {
        entry.attributes &= ~attribute_bit;
    }
}

//
// [[HasProperty]]: walks the prototype chain.
//
pub fn has_property(rt: *Runtime, object: Value, key: Value) Thrown!bool {
    var current = object;
    var depth: u64 = 0;
    while (true) {
        if (object_layout.class_of(current) == .proxy) {
            return proxy.ops().has_property(rt, current, key);
        }
        if (object_layout.class_of(current) == .web_storage) {
            return node_webstorage.ops().has_property(rt, current, key);
        }
        if (object_layout.class_of(current) == .typed_array) {
            if (typed_array_object.has_property(rt, current, key)) |found| {
                return found;
            }
        }
        // A namespace answers for a string from its export names alone, without reading the
        // binding, which may still be uninitialized (ECMA-262 10.4.6.7).
        if (object_layout.class_of(current) == .module_namespace and value_module.is_string(key)) {
            return module_namespace.export_position(current, key) != null;
        }
        var descriptor: PropertyDescriptor = .{};
        if (try get_own_property(rt, current, key, &descriptor)) {
            return true;
        }
        const parent = try get_prototype_of(rt, current);
        if (parent == value_module.null_value) {
            return false;
        }
        current = parent;
        depth += 1;
        assert(depth < 1 << 32);
    }
}

//
// [[Get]] with a receiver: finds the property on the object or its prototype chain and returns
// its value, calling a getter with the receiver.
//
pub fn get(rt: *Runtime, object: Value, key: Value, receiver: Value) Thrown!Value {
    assert(is_property_key(key));
    var current = object;
    while (true) {
        const target = object_layout.object_of(current);
        const class: ObjectClass = @enumFromInt(target.header.class);
        if (class == .ordinary or class == .function) {
            if (property_table.find_entry(rt, target.properties, key)) |position| {
                const entry = &property_table.entries_of(target.properties)[position];
                return __get_entry_value(rt, entry, receiver);
            }
        } else {
            if (class == .module_namespace) {
                return module_namespace.get(rt, current, key);
            }
            if (class == .proxy) {
                return proxy.ops().get(rt, current, key, receiver);
            }
            if (class == .web_storage) {
                return node_webstorage.ops().get(rt, current, key, receiver);
            }
            if (class == .typed_array) {
                if (typed_array_object.get(rt, current, key)) |element| {
                    return element;
                }
            }
            var descriptor: PropertyDescriptor = .{};
            if (try get_own_property(rt, current, key, &descriptor)) {
                if (is_accessor_descriptor(&descriptor)) {
                    return call_getter(rt, descriptor.getter, receiver);
                }
                return descriptor.value;
            }
        }
        const parent = target.prototype;
        if (parent == value_module.null_value) {
            return value_module.undefined_value;
        }
        current = parent;
    }
}

//
// Returns the value of a found entry: a data value, or the getter's result.
//
pub fn __get_entry_value(rt: *Runtime, entry: *const property_table.Entry, receiver: Value) Thrown!Value {
    if (entry.attributes & attribute.accessor == 0) {
        return entry.value;
    }
    return call_getter(rt, entry.value, receiver);
}

//
// Calls a getter with a receiver, or returns undefined for an accessor without one.
//
pub fn call_getter(rt: *Runtime, getter: Value, receiver: Value) Thrown!Value {
    if (getter == value_module.undefined_value) {
        return value_module.undefined_value;
    }
    return function.call(rt, getter, receiver, &.{});
}

//
// [[Set]] with a receiver: OrdinarySet. Returns whether the assignment succeeded.
//
pub fn set(rt: *Runtime, object: Value, key: Value, value: Value, receiver: Value) Thrown!bool {
    assert(is_property_key(key));
    if (object == receiver) {
        if (__set_fast(rt, object, key, value)) {
            return true;
        }
    }
    var current = object;
    while (true) {
        if (object_layout.class_of(current) == .module_namespace) {
            return false;
        }
        if (object_layout.class_of(current) == .proxy) {
            return proxy.ops().set(rt, current, key, value, receiver);
        }
        if (object_layout.class_of(current) == .web_storage) {
            if (try node_webstorage.ops().set(rt, current, key, value, receiver)) |done| {
                return done;
            }
            const parent = try get_prototype_of(rt, current);
            if (parent == value_module.null_value) {
                const default_descriptor = data_descriptor(value_module.undefined_value, attribute.default_data);
                return set_with_own_descriptor(rt, key, value, receiver, &default_descriptor);
            }
            current = parent;
            continue;
        }
        if (object_layout.class_of(current) == .typed_array) {
            if (try typed_array_object.set(rt, current, key, value, receiver)) |done| {
                return done;
            }
        }
        var own: PropertyDescriptor = .{};
        if (try get_own_property(rt, current, key, &own)) {
            return set_with_own_descriptor(rt, key, value, receiver, &own);
        }
        const parent = try get_prototype_of(rt, current);
        if (parent == value_module.null_value) {
            const default_descriptor = data_descriptor(value_module.undefined_value, attribute.default_data);
            return set_with_own_descriptor(rt, key, value, receiver, &default_descriptor);
        }
        current = parent;
    }
}

//
// Writes an own writable data property of an ordinary object or an array element in place.
// Returns false when the fast path does not apply.
//
pub fn __set_fast(rt: *Runtime, object: Value, key: Value, value: Value) bool {
    const target = object_layout.object_of(object);
    const class: ObjectClass = @enumFromInt(target.header.class);
    if (class == .array) {
        return array.set_element_fast(rt, object, key, value);
    }
    if (class != .ordinary and class != .function) {
        return false;
    }
    const position = property_table.find_entry(rt, target.properties, key) orelse return false;
    const entry = &property_table.entries_of(target.properties)[position];
    if (entry.attributes & (attribute.writable | attribute.accessor) != attribute.writable) {
        return false;
    }
    entry.value = value;
    return true;
}

//
// OrdinarySetWithOwnDescriptor once the descriptor the assignment meets is found.
//
pub fn set_with_own_descriptor(rt: *Runtime, key: Value, value: Value, receiver: Value, own: *const PropertyDescriptor) Thrown!bool {
    if (is_accessor_descriptor(own)) {
        if (own.setter == value_module.undefined_value) {
            return false;
        }
        _ = try function.call(rt, own.setter, receiver, &.{value});
        return true;
    }
    if (own.fields & descriptor_field.writable == 0) {
        return false;
    }
    if (!value_module.is_object(receiver)) {
        return false;
    }
    var existing: PropertyDescriptor = .{};
    if (try get_own_property(rt, receiver, key, &existing)) {
        if (is_accessor_descriptor(&existing)) {
            return false;
        }
        if (existing.fields & descriptor_field.writable == 0) {
            return false;
        }
        const update: PropertyDescriptor = .{
            .value = value,
            .fields = descriptor_field.has_value,
        };
        return define_own_property(rt, receiver, key, &update);
    }
    const created = data_descriptor(value, attribute.default_data);
    return define_own_property(rt, receiver, key, &created);
}

//
// [[Delete]]: returns whether the property is gone.
//
pub fn delete(rt: *Runtime, object: Value, key: Value) Thrown!bool {
    assert(is_property_key(key));
    switch (object_layout.class_of(object)) {
        .array => {
            if (array.delete_element(rt, object, key)) |deleted| {
                return deleted;
            }
        },
        .string_wrapper => {
            var descriptor: PropertyDescriptor = .{};
            if (__get_own_property_string(rt, object, key, &descriptor)) {
                return false;
            }
        },
        .module_namespace => {
            return module_namespace.delete(rt, object, key);
        },
        .typed_array => {
            if (typed_array_object.delete(rt, object, key)) |deleted| {
                return deleted;
            }
        },
        .proxy => {
            return proxy.ops().delete(rt, object, key);
        },
        .web_storage => {
            return node_webstorage.ops().delete(rt, object, key);
        },
        .arguments => {
            return arguments_object.delete(rt, object, key);
        },
        else => {},
    }
    return ordinary_delete(rt, object, key);
}

//
// OrdinaryDelete against the property table.
//
pub fn ordinary_delete(rt: *Runtime, object: Value, key: Value) bool {
    const table = object_layout.object_of(object).properties;
    const position = property_table.find_entry(rt, table, key) orelse return true;
    const entry = &property_table.entries_of(table)[position];
    if (entry.attributes & attribute.configurable == 0) {
        return false;
    }
    property_table.remove_entry(table, position);
    return true;
}

//
// A list of property keys in a value array: the keys [[OwnPropertyKeys]] returns, as
// normalized property keys.
//
pub const KeyList = struct {
    //
    // The value array, or 0 for an empty list.
    //
    cell: u64,

    //
    // How many keys it holds.
    //
    count: u64,
};

//
// Returns the keys of a key list.
//
pub fn keys_of(list: KeyList) []Value {
    if (list.count == 0) {
        return &.{};
    }
    return value_array.values_of(list.cell)[0..list.count];
}

//
// Appends a key to a key list, growing its value array.
//
pub fn append_key(rt: *Runtime, list: *KeyList, key: Value) void {
    list.cell = value_array.grow_value_array(rt, list.cell, list.count, list.count + 1);
    value_array.values_of(list.cell)[list.count] = key;
    list.count += 1;
}

//
// [[OwnPropertyKeys]]: array indexes in ascending order, then strings in insertion order, then
// symbols in insertion order.
//
pub fn own_property_keys(rt: *Runtime, object: Value) Thrown!KeyList {
    var list: KeyList = .{
        .cell = 0,
        .count = 0,
    };
    switch (object_layout.class_of(object)) {
        .array => {
            array.append_element_keys(rt, object, &list);
        },
        .string_wrapper => {
            const text = object_layout.layout_of(object_layout.WrapperObject, object).primitive;
            for (0..string.length_of(text)) |index| {
                append_key(rt, &list, index_key(@intCast(index)));
            }
        },
        .module_namespace => {
            return module_namespace.own_property_keys(rt, object);
        },
        .typed_array => {
            typed_array_object.append_element_keys(rt, object, &list);
        },
        .proxy => {
            return proxy.ops().own_property_keys(rt, object);
        },
        .web_storage => {
            return node_webstorage.ops().own_property_keys(rt, object);
        },
        else => {},
    }
    append_table_keys(rt, object, &list, object_layout.class_of(object) != .array);
    return list;
}

//
// Appends the keys of an object's property table to a list: its index keys in ascending order,
// unless the caller lists them itself, then its strings and symbols in insertion order. The
// private names of private elements are left out.
//
pub fn append_table_keys(rt: *Runtime, object: Value, list: *KeyList, include_indexes: bool) void {
    const table = object_layout.object_of(object).properties;
    if (table == 0) {
        return;
    }
    const used = property_table.header_of(table).used;
    var position: u32 = 0;
    if (include_indexes) {
        append_index_keys(rt, table, list);
    }
    while (position < used) : (position += 1) {
        const key = property_table.entries_of(table)[position].key;
        if (value_module.is_string(key)) {
            append_key(rt, list, key);
        }
    }
    position = 0;
    while (position < used) : (position += 1) {
        const key = property_table.entries_of(table)[position].key;
        // A private element is an entry under a private name, which no own-keys list shows:
        // `#x` is reachable only through the class that declares it.
        if (value_module.is_symbol(key) and !symbol.is_private(key)) {
            append_key(rt, list, key);
        }
    }
}

//
// Appends the index keys of a property table to a list in ascending order. The keys are sorted
// with a heap sort, which is not stable, rather than std.mem.sort's block sort, which is: no two
// index keys of one table are equal, so both give the same order, and the block sort held 14 KB
// of code in every program, since a CommonJS module's start truncates an array and so lists its
// keys (docs/tree-shaking.md).
//
pub fn append_index_keys(rt: *Runtime, table: u64, list: *KeyList) void {
    const used = property_table.header_of(table).used;
    const first_index = list.count;
    var position: u32 = 0;
    while (position < used) : (position += 1) {
        const key = property_table.entries_of(table)[position].key;
        if (value_module.is_number(key)) {
            append_key(rt, list, key);
        }
    }
    std.sort.heap(Value, keys_of(list.*)[first_index..], {}, __append_table_keys_less);
}

//
// Orders index keys by their numbers.
//
pub fn __append_table_keys_less(context: void, left: Value, right: Value) bool {
    _ = context;
    return value_module.to_number_unchecked(left) < value_module.to_number_unchecked(right);
}

//
// Gets a property by key from an object: [[Get]] with the object as the receiver.
//
pub fn get_property(rt: *Runtime, object: Value, key: Value) Thrown!Value {
    return get(rt, object, key, object);
}

//
// Gets a property named by an interned common name.
//
pub fn get_named(rt: *Runtime, object: Value, name: runtime_state.Name) Thrown!Value {
    return get(rt, object, runtime_state.name_value(rt, name), object);
}

//
// Set(O, P, V, true): assigns and throws a TypeError when the assignment fails.
//
pub fn set_property(rt: *Runtime, object: Value, key: Value, value: Value) Thrown!void {
    if (!try set(rt, object, key, value, object)) {
        return errors.throw_read_only_assignment(rt, key, object);
    }
}

//
// CreateDataProperty: defines an enumerable, writable, configurable data property. Returns
// whether it was defined.
//
pub fn create_data_property(rt: *Runtime, object: Value, key: Value, value: Value) Thrown!bool {
    const target = object_layout.object_of(object);
    const class: ObjectClass = @enumFromInt(target.header.class);
    if (class == .ordinary and target.header.flags & object_flag.extensible != 0) {
        const position = property_table.find_entry(rt, target.properties, key) orelse {
            add_property(rt, object, key, value, value_module.undefined_value, attribute.default_data);
            return true;
        };
        _ = position;
    }
    const descriptor = data_descriptor(value, attribute.default_data);
    return define_own_property(rt, object, key, &descriptor);
}

//
// CreateDataPropertyOrThrow.
//
pub fn create_data_property_or_throw(rt: *Runtime, object: Value, key: Value, value: Value) Thrown!void {
    if (!try create_data_property(rt, object, key, value)) {
        return errors.throw_type_error_key(rt, "Cannot define property ", key, "");
    }
}

//
// DefinePropertyOrThrow.
//
pub fn define_property_or_throw(rt: *Runtime, object: Value, key: Value, descriptor: *const PropertyDescriptor) Thrown!void {
    if (!try define_own_property(rt, object, key, descriptor)) {
        return errors.throw_type_error_key(rt, "Cannot redefine property: ", key, "");
    }
}

//
// Defines a non-enumerable, writable, configurable data property on an object being set up,
// as built-in methods and constructors are defined. The object must not have the property.
//
pub fn define_builtin_property(rt: *Runtime, object: Value, key: Value, value: Value) void {
    add_property(rt, object, key, value, value_module.undefined_value, attribute.writable | attribute.configurable);
}

//
// Defines a data property with explicit attribute bits on an object being set up.
//
pub fn define_property_with_attributes(rt: *Runtime, object: Value, key: Value, value: Value, attributes: u64) void {
    assert(attributes & attribute.accessor == 0);
    add_property(rt, object, key, value, value_module.undefined_value, attributes);
}

//
// Defines an accessor property with explicit attribute bits on an object being set up.
//
pub fn define_accessor_with_attributes(rt: *Runtime, object: Value, key: Value, getter: Value, setter: Value, attributes: u64) void {
    add_property(rt, object, key, getter, setter, attributes | attribute.accessor);
}

//
// Returns whether a value is callable: an object with [[Call]].
//
pub fn is_callable(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return object_layout.object_of(value).header.flags & object_flag.callable != 0;
}

//
// Returns whether a value is a constructor: an object with [[Construct]].
//
pub fn is_constructor(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return object_layout.object_of(value).header.flags & object_flag.constructor != 0;
}

//
// Returns whether a value is an array: an Array exotic object (proxies of arrays answer through
// their target once Proxy is defined).
//
pub fn is_array(value: Value) bool {
    if (object_layout.is_class(value, .proxy)) {
        const target = proxy.target_of(value);
        return target != value_module.null_value and is_array(target);
    }
    return object_layout.is_class(value, .array);
}

//
// IsArray as the specification writes it: like is_array, but a revoked proxy on the way to the
// answer throws a TypeError.
//
pub fn is_array_or_throw(rt: *Runtime, value: Value) Thrown!bool {
    var current = value;
    while (object_layout.is_class(current, .proxy)) {
        const target = proxy.target_of(current);
        if (target == value_module.null_value) {
            return errors.throw_type_error(rt, "Cannot perform 'IsArray' on a proxy that has been revoked");
        }
        current = target;
    }
    std.debug.assert(!object_layout.is_class(current, .proxy));
    return object_layout.is_class(current, .array);
}

//
// SetIntegrityLevel: seals or freezes an object. Returns whether every property took the level.
//
pub fn set_integrity_level(rt: *Runtime, object: Value, frozen: bool) Thrown!bool {
    if (!try prevent_extensions(rt, object)) {
        return false;
    }
    const keys = try own_property_keys(rt, object);
    for (keys_of(keys)) |key| {
        var descriptor: PropertyDescriptor = .{
            .fields = descriptor_field.has_configurable,
        };
        if (frozen) {
            var current: PropertyDescriptor = .{};
            if (try get_own_property(rt, object, key, &current)) {
                if (is_data_descriptor(&current)) {
                    descriptor.fields |= descriptor_field.has_writable;
                }
            }
        }
        try define_property_or_throw(rt, object, key, &descriptor);
    }
    return true;
}

test {
    _ = @import("object.test.zig");
}
