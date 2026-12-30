//
// The Object constructor, its static functions and Object.prototype: hasOwnProperty,
// isPrototypeOf, propertyIsEnumerable, toString, toLocaleString, valueOf and the __proto__
// accessor. Also converts between property descriptors and descriptor objects for
// defineProperty and getOwnPropertyDescriptor.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const descriptor_field = object.descriptor_field;
const undefined_value = value_module.undefined_value;

//
// Installs Object and Object.prototype's methods.
//
pub fn install(rt: *Runtime) void {
    const prototype = runtime_state.intrinsic(rt, .object_prototype);
    const constructor = define.create_constructor(rt, object_constructor, "Object", 1, prototype, 0);
    define.set_intrinsic(rt, .object_constructor, constructor);
    define.method(rt, constructor, "assign", assign, 2, @src());
    define.method(rt, constructor, "create", create, 2, @src());
    define.method(rt, constructor, "defineProperties", define_properties, 2, @src());
    define.method(rt, constructor, "defineProperty", define_property, 3, @src());
    define.method(rt, constructor, "entries", entries, 1, @src());
    define.method(rt, constructor, "freeze", freeze, 1, @src());
    define.method(rt, constructor, "fromEntries", from_entries, 1, @src());
    define.method(rt, constructor, "getOwnPropertyDescriptor", get_own_property_descriptor, 2, @src());
    define.method(rt, constructor, "getOwnPropertyDescriptors", get_own_property_descriptors, 1, @src());
    define.method(rt, constructor, "getOwnPropertyNames", get_own_property_names, 1, @src());
    define.method(rt, constructor, "getOwnPropertySymbols", get_own_property_symbols, 1, @src());
    define.method(rt, constructor, "getPrototypeOf", get_prototype_of, 1, @src());
    define.method(rt, constructor, "groupBy", group_by, 2, @src());
    define.method(rt, constructor, "hasOwn", has_own, 2, @src());
    define.method(rt, constructor, "is", is, 2, @src());
    define.method(rt, constructor, "isExtensible", is_extensible, 1, @src());
    define.method(rt, constructor, "isFrozen", is_frozen, 1, @src());
    define.method(rt, constructor, "isSealed", is_sealed, 1, @src());
    define.method(rt, constructor, "keys", keys, 1, @src());
    define.method(rt, constructor, "preventExtensions", prevent_extensions, 1, @src());
    define.method(rt, constructor, "seal", seal, 1, @src());
    define.method(rt, constructor, "setPrototypeOf", set_prototype_of, 2, @src());
    define.method(rt, constructor, "values", values, 1, @src());
    define.held_method(rt, prototype, .object_prototype, "hasOwnProperty", has_own_property, 1, @src());
    define.held_method(rt, prototype, .object_prototype, "isPrototypeOf", is_prototype_of, 1, @src());
    define.held_method(rt, prototype, .object_prototype, "propertyIsEnumerable", property_is_enumerable, 1, @src());
    define.held_method(rt, prototype, .object_prototype, "toLocaleString", to_locale_string, 0, @src());
    const to_string_function = define.define_method(rt, prototype, "toString", to_string, 0);
    define.set_intrinsic(rt, .object_prototype_to_string, to_string_function);
    define.held_method(rt, prototype, .object_prototype, "valueOf", value_of, 0, @src());
    define.define_getter(rt, prototype, runtime_state.name_value(rt, .__proto__), proto_getter, proto_setter);
    define.held_method(rt, prototype, .object_prototype, "__defineGetter__", define_getter_method, 2, @src());
    define.held_method(rt, prototype, .object_prototype, "__defineSetter__", define_setter_method, 2, @src());
    define.held_method(rt, prototype, .object_prototype, "__lookupGetter__", lookup_getter_method, 1, @src());
    define.held_method(rt, prototype, .object_prototype, "__lookupSetter__", lookup_setter_method, 1, @src());
}

//
// Object(value): a new object for undefined and null, else ToObject; with a new.target other
// than Object itself, an ordinary object from new.target's prototype.
//
pub fn object_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const new_target = call.new_target;
    if (new_target != undefined_value and new_target != call.callee) {
        const prototype = try function.prototype_from_constructor(rt, new_target, .object_prototype);
        return object.create_object(rt, prototype);
    }
    const value = argument(call, 0);
    if (value_module.is_nullish(value)) {
        return object.create_plain_object(rt);
    }
    return conversions.to_object(rt, value);
}

//
// Object.assign(target, ...sources): copies each source's own enumerable properties.
//
pub fn assign(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, argument(call, 0));
    if (call.arguments.len < 2) {
        return target;
    }
    for (call.arguments[1..]) |source| {
        if (value_module.is_nullish(source)) {
            continue;
        }
        const from = try conversions.to_object(rt, source);
        const list = try object.own_property_keys(rt, from);
        for (object.keys_of(list)) |key| {
            var descriptor: PropertyDescriptor = .{};
            if (!try object.get_own_property(rt, from, key, &descriptor)) {
                continue;
            }
            if (descriptor.fields & descriptor_field.enumerable == 0) {
                continue;
            }
            const value = try object.get(rt, from, key, from);
            try object.set_property(rt, target, key, value);
        }
    }
    return target;
}

//
// Throws "Object prototype may only be an Object or null: x".
//
pub fn throw_bad_prototype(rt: *Runtime, value: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Object prototype may only be an Object or null: ");
    errors.append_value(rt, &message, value);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Object.create(prototype, properties).
//
pub fn create(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const prototype = argument(call, 0);
    if (!value_module.is_object(prototype) and prototype != value_module.null_value) {
        return throw_bad_prototype(rt, prototype);
    }
    const made = object.create_object(rt, prototype);
    const properties = argument(call, 1);
    if (properties != undefined_value) {
        try object_define_properties(rt, made, properties);
    }
    return made;
}

//
// Throws "Object.x called on non-object".
//
pub fn throw_non_object(rt: *Runtime, method: []const u8) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " called on non-object");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Object.defineProperties(object, properties).
//
pub fn define_properties(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return throw_non_object(rt, "Object.defineProperties");
    }
    try object_define_properties(rt, target, argument(call, 1));
    return target;
}

//
// ObjectDefineProperties: reads every descriptor first, then defines them in order.
//
pub fn object_define_properties(rt: *Runtime, target: Value, properties: Value) Thrown!void {
    const source = try conversions.to_object(rt, properties);
    const list = try object.own_property_keys(rt, source);
    var pending: object.KeyList = .{
        .cell = 0,
        .count = 0,
    };
    for (object.keys_of(list)) |key| {
        var own: PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, source, key, &own)) {
            continue;
        }
        if (own.fields & descriptor_field.enumerable == 0) {
            continue;
        }
        const descriptor_object = try object.get(rt, source, key, source);
        _ = try to_property_descriptor(rt, descriptor_object);
        object.append_key(rt, &pending, key);
        object.append_key(rt, &pending, descriptor_object);
    }
    const pairs = object.keys_of(pending);
    var position: usize = 0;
    while (position < pairs.len) : (position += 2) {
        const descriptor = try to_property_descriptor(rt, pairs[position + 1]);
        try object.define_property_or_throw(rt, target, pairs[position], &descriptor);
    }
}

//
// Object.defineProperty(object, key, attributes).
//
pub fn define_property(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return throw_non_object(rt, "Object.defineProperty");
    }
    const key = try conversions.to_property_key(rt, argument(call, 1));
    const descriptor = try to_property_descriptor(rt, argument(call, 2));
    try object.define_property_or_throw(rt, target, key, &descriptor);
    return target;
}

//
// ToPropertyDescriptor: reads enumerable, configurable, value, writable, get and set from a
// descriptor object.
//
pub fn to_property_descriptor(rt: *Runtime, source: Value) Thrown!PropertyDescriptor {
    if (!value_module.is_object(source)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Property description must be an object: ");
        errors.append_value(rt, &message, source);
        return errors.throw_built(rt, .type_error, &message);
    }
    var descriptor: PropertyDescriptor = .{};
    const flags = [_]struct { name: runtime_state.Name, has: u32, set: u32 }{
        .{
            .name = .enumerable,
            .has = descriptor_field.has_enumerable,
            .set = descriptor_field.enumerable,
        },
        .{
            .name = .configurable,
            .has = descriptor_field.has_configurable,
            .set = descriptor_field.configurable,
        },
    };
    for (flags) |flag| {
        const key = runtime_state.name_value(rt, flag.name);
        if (try object.has_property(rt, source, key)) {
            descriptor.fields |= flag.has;
            if (conversions.to_boolean(try object.get(rt, source, key, source))) {
                descriptor.fields |= flag.set;
            }
        }
    }
    const value_key = runtime_state.name_value(rt, .value);
    if (try object.has_property(rt, source, value_key)) {
        descriptor.fields |= descriptor_field.has_value;
        descriptor.value = try object.get(rt, source, value_key, source);
    }
    const writable_key = runtime_state.name_value(rt, .writable);
    if (try object.has_property(rt, source, writable_key)) {
        descriptor.fields |= descriptor_field.has_writable;
        if (conversions.to_boolean(try object.get(rt, source, writable_key, source))) {
            descriptor.fields |= descriptor_field.writable;
        }
    }
    const get_key = runtime_state.name_value(rt, .get);
    if (try object.has_property(rt, source, get_key)) {
        const getter = try object.get(rt, source, get_key, source);
        if (getter != undefined_value and !object.is_callable(getter)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Getter must be a function: ");
            errors.append_value(rt, &message, getter);
            return errors.throw_built(rt, .type_error, &message);
        }
        descriptor.fields |= descriptor_field.has_get;
        descriptor.getter = getter;
    }
    const set_key = runtime_state.name_value(rt, .set);
    if (try object.has_property(rt, source, set_key)) {
        const setter = try object.get(rt, source, set_key, source);
        if (setter != undefined_value and !object.is_callable(setter)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Setter must be a function: ");
            errors.append_value(rt, &message, setter);
            return errors.throw_built(rt, .type_error, &message);
        }
        descriptor.fields |= descriptor_field.has_set;
        descriptor.setter = setter;
    }
    if (object.is_accessor_descriptor(&descriptor) and object.is_data_descriptor(&descriptor)) {
        return errors.throw_type_error(
            rt,
            "Invalid property descriptor. Cannot both specify accessors and a value or writable " ++
                "attribute",
        );
    }
    return descriptor;
}

//
// FromPropertyDescriptor: a descriptor object with the fields the descriptor has, in the order
// value, writable, get, set, enumerable, configurable.
//
pub fn from_property_descriptor(rt: *Runtime, descriptor: *const PropertyDescriptor) Value {
    const made = object.create_plain_object(rt);
    const fields = descriptor.fields;
    const data = attribute.default_data;
    if (fields & descriptor_field.has_value != 0) {
        object.add_property(rt, made, runtime_state.name_value(rt, .value), descriptor.value, undefined_value, data);
    }
    if (fields & descriptor_field.has_writable != 0) {
        const writable = value_module.from_boolean(fields & descriptor_field.writable != 0);
        object.add_property(rt, made, runtime_state.name_value(rt, .writable), writable, undefined_value, data);
    }
    if (fields & descriptor_field.has_get != 0) {
        object.add_property(rt, made, runtime_state.name_value(rt, .get), descriptor.getter, undefined_value, data);
    }
    if (fields & descriptor_field.has_set != 0) {
        object.add_property(rt, made, runtime_state.name_value(rt, .set), descriptor.setter, undefined_value, data);
    }
    if (fields & descriptor_field.has_enumerable != 0) {
        const enumerable = value_module.from_boolean(fields & descriptor_field.enumerable != 0);
        object.add_property(rt, made, runtime_state.name_value(rt, .enumerable), enumerable, undefined_value, data);
    }
    if (fields & descriptor_field.has_configurable != 0) {
        const configurable = value_module.from_boolean(fields & descriptor_field.configurable != 0);
        object.add_property(rt, made, runtime_state.name_value(rt, .configurable), configurable, undefined_value, data);
    }
    return made;
}

//
// What EnumerableOwnProperties collects.
//
pub const EnumerableKind = enum {
    keys,
    values,
    entries,
};

//
// EnumerableOwnProperties: an array of the own enumerable string keys, their values, or
// [key, value] pairs, in property order.
//
pub fn enumerable_own_properties(rt: *Runtime, target: Value, kind: EnumerableKind) Thrown!Value {
    const result = array.create_array(rt, 0);
    const list = try object.own_property_keys(rt, target);
    for (object.keys_of(list)) |key| {
        if (value_module.is_symbol(key)) {
            continue;
        }
        var descriptor: PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, target, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & descriptor_field.enumerable == 0) {
            continue;
        }
        const key_value = object.key_to_value(rt, key);
        switch (kind) {
            .keys => {
                array.append(rt, result, key_value);
            },
            .values => {
                array.append(rt, result, try object.get(rt, target, key, target));
            },
            .entries => {
                const value = try object.get(rt, target, key, target);
                array.append(rt, result, array.create_array_from(rt, &.{ key_value, value }));
            },
        }
    }
    return result;
}

//
// Object.keys(object).
//
pub fn keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, argument(call, 0));
    return enumerable_own_properties(rt, target, .keys);
}

//
// Object.values(object).
//
pub fn values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, argument(call, 0));
    return enumerable_own_properties(rt, target, .values);
}

//
// Object.entries(object).
//
pub fn entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, argument(call, 0));
    return enumerable_own_properties(rt, target, .entries);
}

//
// Object.freeze(object).
//
pub fn freeze(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return target;
    }
    if (!try object.set_integrity_level(rt, target, true)) {
        return errors.throw_type_error(rt, "Cannot freeze");
    }
    return target;
}

//
// Object.seal(object).
//
pub fn seal(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return target;
    }
    if (!try object.set_integrity_level(rt, target, false)) {
        return errors.throw_type_error(rt, "Cannot seal");
    }
    return target;
}

//
// Object.preventExtensions(object).
//
pub fn prevent_extensions(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return target;
    }
    if (!try object.prevent_extensions(rt, target)) {
        return errors.throw_type_error(rt, "Cannot prevent extensions");
    }
    return target;
}

//
// TestIntegrityLevel: whether an object is not extensible and every own property is
// non-configurable (and, for frozen, every data property non-writable).
//
pub fn test_integrity_level(rt: *Runtime, target: Value, frozen: bool) Thrown!bool {
    if (try object.is_extensible(rt, target)) {
        return false;
    }
    const list = try object.own_property_keys(rt, target);
    for (object.keys_of(list)) |key| {
        var descriptor: PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, target, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & descriptor_field.configurable != 0) {
            return false;
        }
        if (frozen and object.is_data_descriptor(&descriptor)) {
            if (descriptor.fields & descriptor_field.writable != 0) {
                return false;
            }
        }
    }
    return true;
}

//
// Object.isFrozen(object).
//
pub fn is_frozen(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return value_module.true_value;
    }
    return value_module.from_boolean(try test_integrity_level(rt, target, true));
}

//
// Object.isSealed(object).
//
pub fn is_sealed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return value_module.true_value;
    }
    return value_module.from_boolean(try test_integrity_level(rt, target, false));
}

//
// Object.isExtensible(object).
//
pub fn is_extensible(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return value_module.false_value;
    }
    return value_module.from_boolean(try object.is_extensible(rt, target));
}

//
// Object.fromEntries(iterable): an object from [key, value] pairs.
//
pub fn from_entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const iterable = argument(call, 0);
    if (value_module.is_nullish(iterable)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_value(rt, &message, iterable);
        errors.append_text(rt, &message, " is not iterable");
        return errors.throw_built(rt, .type_error, &message);
    }
    const made = object.create_plain_object(rt);
    const record = try iteration.get_iterator(rt, iterable, false);
    while (true) {
        const entry = try iteration.step(rt, record);
        if (entry == value_module.empty_value) {
            return made;
        }
        __from_entries_add(rt, made, entry) catch {
            iteration.close_on_throw(rt, record);
            return error.Thrown;
        };
    }
}

//
// Adds one entry of Object.fromEntries.
//
pub fn __from_entries_add(rt: *Runtime, made: Value, entry: Value) Thrown!void {
    if (!value_module.is_object(entry)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Iterator value ");
        errors.append_value(rt, &message, entry);
        errors.append_text(rt, &message, " is not an entry object");
        return errors.throw_built(rt, .type_error, &message);
    }
    const key = try object.get(rt, entry, object.index_key(0), entry);
    const value = try object.get(rt, entry, object.index_key(1), entry);
    const property_key = try conversions.to_property_key(rt, key);
    try object.create_data_property_or_throw(rt, made, property_key, value);
}

//
// Object.getOwnPropertyDescriptor(object, key).
//
pub fn get_own_property_descriptor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, argument(call, 0));
    const key = try conversions.to_property_key(rt, argument(call, 1));
    var descriptor: PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, target, key, &descriptor)) {
        return undefined_value;
    }
    return from_property_descriptor(rt, &descriptor);
}

//
// Object.getOwnPropertyDescriptors(object).
//
pub fn get_own_property_descriptors(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, argument(call, 0));
    const made = object.create_plain_object(rt);
    const list = try object.own_property_keys(rt, target);
    for (object.keys_of(list)) |key| {
        var descriptor: PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, target, key, &descriptor)) {
            continue;
        }
        const descriptor_object = from_property_descriptor(rt, &descriptor);
        try object.create_data_property_or_throw(rt, made, key, descriptor_object);
    }
    return made;
}

//
// Returns an array of an object's own string keys, or its own symbol keys.
//
pub fn own_keys_array(rt: *Runtime, target_value: Value, symbols: bool) Thrown!Value {
    const target = try conversions.to_object(rt, target_value);
    const result = array.create_array(rt, 0);
    const list = try object.own_property_keys(rt, target);
    for (object.keys_of(list)) |key| {
        if (value_module.is_symbol(key) != symbols) {
            continue;
        }
        array.append(rt, result, object.key_to_value(rt, key));
    }
    return result;
}

//
// Object.getOwnPropertyNames(object).
//
pub fn get_own_property_names(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return own_keys_array(rt, argument(call, 0), false);
}

//
// Object.getOwnPropertySymbols(object).
//
pub fn get_own_property_symbols(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return own_keys_array(rt, argument(call, 0), true);
}

//
// Object.getPrototypeOf(object).
//
pub fn get_prototype_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, argument(call, 0));
    return object.get_prototype_of(rt, target);
}

//
// Object.setPrototypeOf(object, prototype).
//
pub fn set_prototype_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (value_module.is_nullish(target)) {
        return errors.throw_type_error(rt, "Object.setPrototypeOf called on null or undefined");
    }
    const prototype = argument(call, 1);
    if (!value_module.is_object(prototype) and prototype != value_module.null_value) {
        return throw_bad_prototype(rt, prototype);
    }
    if (!value_module.is_object(target)) {
        return target;
    }
    if (!try object.set_prototype_of(rt, target, prototype)) {
        return throw_set_prototype_failed(rt, target, prototype);
    }
    return target;
}

//
// Throws V8's TypeError for a [[SetPrototypeOf]] that returned false: a cycle or a
// non-extensible object.
//
pub fn throw_set_prototype_failed(rt: *Runtime, target: Value, prototype: Value) Thrown {
    if (!try object.is_extensible(rt, target)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_value(rt, &message, target);
        errors.append_text(rt, &message, " is not extensible");
        return errors.throw_built(rt, .type_error, &message);
    }
    _ = prototype;
    return errors.throw_type_error(rt, "Cyclic __proto__ value");
}

//
// Object.hasOwn(object, key).
//
pub fn has_own(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, argument(call, 0));
    const key = try conversions.to_property_key(rt, argument(call, 1));
    var descriptor: PropertyDescriptor = .{};
    return value_module.from_boolean(try object.get_own_property(rt, target, key, &descriptor));
}

//
// Object.is(left, right): SameValue.
//
pub fn is(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_boolean(conversions.same_value(rt, argument(call, 0), argument(call, 1)));
}

//
// Object.prototype.hasOwnProperty(key).
//
pub fn has_own_property(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const key = try conversions.to_property_key(rt, argument(call, 0));
    const target = try conversions.to_object(rt, call.this);
    var descriptor: PropertyDescriptor = .{};
    return value_module.from_boolean(try object.get_own_property(rt, target, key, &descriptor));
}

//
// Object.prototype.isPrototypeOf(value).
//
pub fn is_prototype_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (!value_module.is_object(value)) {
        return value_module.false_value;
    }
    const target = try conversions.to_object(rt, call.this);
    var current = try object.get_prototype_of(rt, value);
    while (current != value_module.null_value) {
        if (current == target) {
            return value_module.true_value;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return value_module.false_value;
}

//
// Object.prototype.propertyIsEnumerable(key).
//
pub fn property_is_enumerable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const key = try conversions.to_property_key(rt, argument(call, 0));
    const target = try conversions.to_object(rt, call.this);
    var descriptor: PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, target, key, &descriptor)) {
        return value_module.false_value;
    }
    return value_module.from_boolean(descriptor.fields & descriptor_field.enumerable != 0);
}

//
// Object.prototype.toLocaleString(): this.toString().
//
pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return function.invoke(rt, call.this, runtime_state.name_value(rt, .toString), &.{});
}

//
// Object.prototype.toString(): "[object Tag]".
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.this == undefined_value) {
        return string.string_from_latin1(rt, "[object Undefined]");
    }
    if (call.this == value_module.null_value) {
        return string.string_from_latin1(rt, "[object Null]");
    }
    const target = try conversions.to_object(rt, call.this);
    var tag = string.string_from_latin1(rt, builtin_tag_of(target));
    const own_tag = try object.get(rt, target, runtime_state.well_known_symbol(rt, .to_string_tag), target);
    if (value_module.is_string(own_tag)) {
        tag = own_tag;
    }
    const opened = try string.concat(rt, string.string_from_latin1(rt, "[object "), tag);
    return string.concat(rt, opened, string.string_from_latin1(rt, "]"));
}

//
// Returns the builtinTag of Object.prototype.toString for an object's class.
//
pub fn builtin_tag_of(target: Value) []const u8 {
    // IsArray sees through proxies (20.1.3.6 step 4).
    if (object.is_array(target)) {
        return runtime_state.label("Array");
    }
    if (object.is_callable(target)) {
        return runtime_state.label("Function");
    }
    switch (object_layout.class_of(target)) {
        .array => {
            return runtime_state.label("Array");
        },
        .arguments => {
            return "Arguments";
        },
        .@"error" => {
            return runtime_state.label("Error");
        },
        .boolean_wrapper => {
            return runtime_state.label("Boolean");
        },
        .number_wrapper => {
            return runtime_state.label("Number");
        },
        .string_wrapper => {
            return runtime_state.label("String");
        },
        .date => {
            return runtime_state.label("Date");
        },
        .regexp => {
            return runtime_state.label("RegExp");
        },
        else => {
            return runtime_state.label("Object");
        },
    }
}

//
// Object.prototype.valueOf(): ToObject(this).
//
pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return conversions.to_object(rt, call.this);
}

//
// get Object.prototype.__proto__.
//
pub fn proto_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, call.this);
    return object.get_prototype_of(rt, target);
}

//
// set Object.prototype.__proto__.
//
pub fn proto_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = call.this;
    if (value_module.is_nullish(target)) {
        return errors.throw_type_error(rt, "Object.prototype.__proto__ called on null or undefined");
    }
    const prototype = argument(call, 0);
    if (!value_module.is_object(prototype) and prototype != value_module.null_value) {
        return undefined_value;
    }
    if (!value_module.is_object(target)) {
        return undefined_value;
    }
    if (!try object.set_prototype_of(rt, target, prototype)) {
        return throw_set_prototype_failed(rt, target, prototype);
    }
    return undefined_value;
}

//
// Object.groupBy(items, callback): a null-prototype object whose keys are the callback's results
// (as property keys) and whose values are arrays of the items in iteration order.
//
pub fn group_by(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const items = argument(call, 0);
    const callback = argument(call, 1);
    if (value_module.is_nullish(items)) {
        return errors.throw_type_error(rt, "Object.groupBy called on null or undefined");
    }
    if (!object.is_callable(callback)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_value(rt, &message, callback);
        errors.append_text(rt, &message, " is not a function");
        return errors.throw_built(rt, .type_error, &message);
    }
    const groups = object.create_object(rt, value_module.null_value);
    const record = try iteration.get_iterator(rt, items, false);
    var index: f64 = 0;
    while (true) {
        const item = try iteration.step(rt, record);
        if (item == value_module.empty_value) {
            return groups;
        }
        __group_by_add(rt, groups, callback, item, index) catch {
            iteration.close_on_throw(rt, record);
            return error.Thrown;
        };
        index += 1;
    }
}

//
// Adds one item of Object.groupBy to the group its callback result names.
//
pub fn __group_by_add(rt: *Runtime, groups: Value, callback: Value, item: Value, index: f64) Thrown!void {
    const result = try function.call(rt, callback, undefined_value, &.{ item, value_module.from_number(index) });
    const key = try conversions.to_property_key(rt, result);
    var descriptor: PropertyDescriptor = .{};
    if (try object.get_own_property(rt, groups, key, &descriptor)) {
        array.append(rt, descriptor.value, item);
        return;
    }
    const group = array.create_array_from(rt, &.{item});
    try object.create_data_property_or_throw(rt, groups, key, group);
}

//
// Object.prototype.__defineGetter__(key, getter).
//
pub fn define_getter_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return define_legacy_accessor(rt, call, true);
}

//
// Object.prototype.__defineSetter__(key, setter).
//
pub fn define_setter_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return define_legacy_accessor(rt, call, false);
}

//
// Defines an enumerable, configurable accessor half on ToObject(this), as __defineGetter__ and
// __defineSetter__ do.
//
pub fn define_legacy_accessor(rt: *Runtime, call: *const NativeCall, is_getter: bool) Thrown!Value {
    const target = try conversions.to_object(rt, call.this);
    const accessor = argument(call, 1);
    if (!object.is_callable(accessor)) {
        if (is_getter) {
            return errors.throw_type_error(rt, "Object.prototype.__defineGetter__: Expecting function");
        }
        return errors.throw_type_error(rt, "Object.prototype.__defineSetter__: Expecting function");
    }
    const key = try conversions.to_property_key(rt, argument(call, 0));
    var descriptor: PropertyDescriptor = .{
        .fields = descriptor_field.has_enumerable | descriptor_field.enumerable |
            descriptor_field.has_configurable | descriptor_field.configurable,
    };
    if (is_getter) {
        descriptor.getter = accessor;
        descriptor.fields |= descriptor_field.has_get;
    } else {
        descriptor.setter = accessor;
        descriptor.fields |= descriptor_field.has_set;
    }
    try object.define_property_or_throw(rt, target, key, &descriptor);
    return undefined_value;
}

//
// Object.prototype.__lookupGetter__(key).
//
pub fn lookup_getter_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return lookup_legacy_accessor(rt, call, true);
}

//
// Object.prototype.__lookupSetter__(key).
//
pub fn lookup_setter_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return lookup_legacy_accessor(rt, call, false);
}

//
// Walks the prototype chain of ToObject(this) to the first own property named key and returns
// its getter or setter, or undefined for a data property or no property.
//
pub fn lookup_legacy_accessor(rt: *Runtime, call: *const NativeCall, is_getter: bool) Thrown!Value {
    var current = try conversions.to_object(rt, call.this);
    const key = try conversions.to_property_key(rt, argument(call, 0));
    while (current != value_module.null_value) {
        var descriptor: PropertyDescriptor = .{};
        if (try object.get_own_property(rt, current, key, &descriptor)) {
            if (descriptor.fields & (descriptor_field.has_get | descriptor_field.has_set) == 0) {
                return undefined_value;
            }
            if (is_getter) {
                return descriptor.getter;
            }
            return descriptor.setter;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return undefined_value;
}

test {
    _ = @import("object.test.zig");
}
