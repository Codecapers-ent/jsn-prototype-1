//
// Proxy exotic objects (ECMA-262 section 10.5): ProxyCreate and the thirteen internal methods,
// each of which calls the handler's trap when it has one and checks the result against the
// target's invariants, or forwards to the target when it has none. object.zig and function.zig
// call these from their switches on the object class.
//

const std = @import("std");
const builtin = @import("builtin");
const array = @import("array.zig");
const builtin_object = @import("builtins/object.zig");
const conversions = @import("conversions.zig");
const errors = @import("errors.zig");
const function = @import("function.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const KeyList = object.KeyList;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const descriptor_field = object.descriptor_field;
const null_value = value_module.null_value;
const object_flag = object_layout.object_flag;
const undefined_value = value_module.undefined_value;

//
// A Proxy exotic object. A revoked proxy has null in both fields.
//
pub const ProxyObject = extern struct {
    object: Object,

    //
    // [[ProxyTarget]].
    //
    target: Value,

    //
    // [[ProxyHandler]].
    //
    handler: Value,
};

const Object = object_layout.Object;

//
// The handler, target and trap an internal method works with.
//
pub const Trap = struct {
    //
    // The proxy's target.
    //
    target: Value,

    //
    // The proxy's handler.
    //
    handler: Value,

    //
    // The trap function, or undefined when the handler has none.
    //
    trap: Value,
};

//
// ProxyCreate(target, handler).
//
// A proxy's internal methods, which the object operations call through `operations` when they
// meet a proxy.
//
pub const Operations = struct {
    get: @TypeOf(&get),
    set: @TypeOf(&set),
    has_property: @TypeOf(&has_property),
    delete: @TypeOf(&delete),
    define_own_property: @TypeOf(&define_own_property),
    get_own_property: @TypeOf(&get_own_property),
    get_prototype_of: @TypeOf(&get_prototype_of),
    set_prototype_of: @TypeOf(&set_prototype_of),
    is_extensible: @TypeOf(&is_extensible),
    prevent_extensions: @TypeOf(&prevent_extensions),
    own_property_keys: @TypeOf(&own_property_keys),
    call: @TypeOf(&call),
    construct: @TypeOf(&construct),
};

//
// The internal methods, which create keeps: an executable makes proxies only when it holds
// create, and only then holds the methods and the handler trap names they look up, such as get,
// which would otherwise keep every built-in method of those names (docs/tree-shaking.md).
//
const kept_operations: Operations = .{
    .get = &get,
    .set = &set,
    .has_property = &has_property,
    .delete = &delete,
    .define_own_property = &define_own_property,
    .get_own_property = &get_own_property,
    .get_prototype_of = &get_prototype_of,
    .set_prototype_of = &set_prototype_of,
    .is_extensible = &is_extensible,
    .prevent_extensions = &prevent_extensions,
    .own_property_keys = &own_property_keys,
    .call = &call,
    .construct = &construct,
};

//
// The internal methods, for the object operations to call, in a section whose references keep
// nothing in the runtime package, so the slot is null when the executable holds no create, and
// then no proxy exists. A var, so the compiler cannot read the value it starts with in its place.
//
pub var operations: ?*const Operations linksection(operations_section) = &kept_operations;

//
// The section of `operations`.
//
const operations_section = if (builtin.os.tag == .freestanding) ".data.rel.ro.jsn_weak.proxy" else switch (builtin.object_format) {
    .macho => "__DATA,__data",
    .coff => ".data",
    else => ".data",
};

//
// The internal methods, which exist whenever a proxy does.
//
pub fn ops() *const Operations {
    // Read through a volatile pointer, so the optimizer cannot put the value the slot starts
    // with in its place.
    const slot: *const volatile ?*const Operations = &operations;
    return slot.*.?;
}

//
pub fn create(rt: *Runtime, target: Value, handler: Value) Thrown!Value {
    // Keeps the internal methods wherever the linker keeps create.
    std.mem.doNotOptimizeAway(&kept_operations);
    if (!value_module.is_object(target) or !value_module.is_object(handler)) {
        return errors.throw_type_error(rt, "Cannot create proxy with a non-object as target or handler");
    }
    const layout = object.allocate_object(rt, ProxyObject, .proxy, null_value);
    layout.target = target;
    layout.handler = handler;
    const target_flags = object_layout.object_of(target).header.flags;
    layout.object.header.flags |= target_flags & (object_flag.callable | object_flag.constructor);
    return object_layout.value_of_object(&layout.object);
}

//
// Revokes a proxy: clears its target and handler.
//
pub fn revoke(proxy: Value) void {
    const layout = object_layout.layout_of(ProxyObject, proxy);
    layout.target = null_value;
    layout.handler = null_value;
}

//
// Returns the target of a proxy, or null when it is revoked.
//
pub fn target_of(proxy: Value) Value {
    return object_layout.layout_of(ProxyObject, proxy).target;
}

//
// Validates that a proxy is not revoked and gets the named trap from its handler (GetMethod).
//
pub fn get_trap(rt: *Runtime, proxy: Value, name: []const u8) Thrown!Trap {
    const layout = object_layout.layout_of(ProxyObject, proxy);
    if (layout.handler == null_value) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot perform '");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, "' on a proxy that has been revoked");
        return errors.throw_built(rt, .type_error, &message);
    }
    const handler = layout.handler;
    const target = layout.target;
    const trap = try object.get_property(rt, handler, object.key_from_bytes(rt, name));
    if (trap == undefined_value or trap == null_value) {
        return .{ .target = target, .handler = handler, .trap = undefined_value };
    }
    if (!object.is_callable(trap)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "'");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, "' on proxy: trap is not a function");
        return errors.throw_built(rt, .type_error, &message);
    }
    return .{ .target = target, .handler = handler, .trap = trap };
}

//
// Throws a TypeError naming a trap whose result broke an invariant.
//
pub fn throw_invariant(rt: *Runtime, name: []const u8, text: []const u8) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "'");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, "' on proxy: ");
    errors.append_text(rt, &message, text);
    return errors.throw_built(rt, .type_error, &message);
}

//
// [[GetPrototypeOf]] (10.5.1).
//
pub fn get_prototype_of(rt: *Runtime, proxy: Value) Thrown!Value {
    const found = try get_trap(rt, proxy, "getPrototypeOf");
    if (found.trap == undefined_value) {
        return object.get_prototype_of(rt, found.target);
    }
    const result = try function.call(rt, found.trap, found.handler, &.{found.target});
    if (!value_module.is_object(result) and result != null_value) {
        return throw_invariant(rt, "getPrototypeOf", "trap returned neither object nor null");
    }
    if (try object.is_extensible(rt, found.target)) {
        return result;
    }
    const target_prototype = try object.get_prototype_of(rt, found.target);
    if (result != target_prototype) {
        return throw_invariant(rt, "getPrototypeOf", "proxy target is non-extensible but the trap did not return its actual prototype");
    }
    return result;
}

//
// [[SetPrototypeOf]] (10.5.2).
//
pub fn set_prototype_of(rt: *Runtime, proxy: Value, prototype: Value) Thrown!bool {
    const found = try get_trap(rt, proxy, "setPrototypeOf");
    if (found.trap == undefined_value) {
        return object.set_prototype_of(rt, found.target, prototype);
    }
    const result = try function.call(rt, found.trap, found.handler, &.{ found.target, prototype });
    if (!conversions.to_boolean(result)) {
        return false;
    }
    if (try object.is_extensible(rt, found.target)) {
        return true;
    }
    const target_prototype = try object.get_prototype_of(rt, found.target);
    if (prototype != target_prototype) {
        return throw_invariant(rt, "setPrototypeOf", "trap returned truish for setting a new prototype on the non-extensible proxy target");
    }
    return true;
}

//
// [[IsExtensible]] (10.5.3).
//
pub fn is_extensible(rt: *Runtime, proxy: Value) Thrown!bool {
    const found = try get_trap(rt, proxy, "isExtensible");
    if (found.trap == undefined_value) {
        return object.is_extensible(rt, found.target);
    }
    const result = conversions.to_boolean(try function.call(rt, found.trap, found.handler, &.{found.target}));
    if (result != try object.is_extensible(rt, found.target)) {
        return throw_invariant(rt, "isExtensible", "trap result does not reflect extensibility of proxy target");
    }
    return result;
}

//
// [[PreventExtensions]] (10.5.4).
//
pub fn prevent_extensions(rt: *Runtime, proxy: Value) Thrown!bool {
    const found = try get_trap(rt, proxy, "preventExtensions");
    if (found.trap == undefined_value) {
        return object.prevent_extensions(rt, found.target);
    }
    const result = conversions.to_boolean(try function.call(rt, found.trap, found.handler, &.{found.target}));
    if (result and try object.is_extensible(rt, found.target)) {
        return throw_invariant(rt, "preventExtensions", "trap returned truish but the proxy target is extensible");
    }
    return result;
}

//
// IsCompatiblePropertyDescriptor with an optional current descriptor.
//
pub fn is_compatible(rt: *Runtime, extensible: bool, descriptor: *const PropertyDescriptor, current: ?*const PropertyDescriptor) bool {
    const existing = current orelse return extensible;
    return object.is_compatible_descriptor(rt, extensible, descriptor, existing);
}

//
// CompletePropertyDescriptor: fills the absent fields with their defaults.
//
pub fn complete_descriptor(descriptor: *PropertyDescriptor) void {
    const generic = descriptor_field.has_value | descriptor_field.has_writable | descriptor_field.has_get | descriptor_field.has_set;
    if (descriptor.fields & generic == 0 or object.is_data_descriptor(descriptor)) {
        descriptor.fields |= descriptor_field.has_value | descriptor_field.has_writable;
    } else {
        descriptor.fields |= descriptor_field.has_get | descriptor_field.has_set;
    }
    descriptor.fields |= descriptor_field.has_enumerable | descriptor_field.has_configurable;
}

//
// Returns whether a descriptor says configurable: false.
//
pub fn is_non_configurable(descriptor: *const PropertyDescriptor) bool {
    return descriptor.fields & descriptor_field.has_configurable != 0 and descriptor.fields & descriptor_field.configurable == 0;
}

//
// Returns whether a descriptor says writable: false.
//
pub fn is_non_writable(descriptor: *const PropertyDescriptor) bool {
    return descriptor.fields & descriptor_field.has_writable != 0 and descriptor.fields & descriptor_field.writable == 0;
}

//
// [[GetOwnProperty]] (10.5.5).
//
pub fn get_own_property(rt: *Runtime, proxy: Value, key: Value, descriptor: *PropertyDescriptor) Thrown!bool {
    const name = "getOwnPropertyDescriptor";
    const found = try get_trap(rt, proxy, name);
    if (found.trap == undefined_value) {
        return object.get_own_property(rt, found.target, key, descriptor);
    }
    const key_value = object.key_to_value(rt, key);
    const result = try function.call(rt, found.trap, found.handler, &.{ found.target, key_value });
    if (!value_module.is_object(result) and result != undefined_value) {
        return throw_invariant(rt, name, "trap returned neither object nor undefined for property");
    }
    var target_descriptor: PropertyDescriptor = .{};
    const target_has = try object.get_own_property(rt, found.target, key, &target_descriptor);
    if (result == undefined_value) {
        if (!target_has) {
            return false;
        }
        if (is_non_configurable(&target_descriptor)) {
            return throw_invariant(rt, name, "trap returned undefined for a property which is non-configurable in the proxy target");
        }
        if (!try object.is_extensible(rt, found.target)) {
            return throw_invariant(rt, name, "trap returned undefined for a property which exists in the non-extensible proxy target");
        }
        return false;
    }
    const extensible = try object.is_extensible(rt, found.target);
    var result_descriptor = try builtin_object.to_property_descriptor(rt, result);
    complete_descriptor(&result_descriptor);
    var current: ?*const PropertyDescriptor = null;
    if (target_has) {
        current = &target_descriptor;
    }
    if (!is_compatible(rt, extensible, &result_descriptor, current)) {
        return throw_invariant(rt, name, "trap returned descriptor for property that is incompatible with the existing property in the proxy target");
    }
    if (is_non_configurable(&result_descriptor)) {
        if (!target_has or !is_non_configurable(&target_descriptor)) {
            return throw_invariant(rt, name, "trap reported non-configurability for a property which is either non-existent or configurable in the proxy target");
        }
        if (is_non_writable(&result_descriptor) and !is_non_writable(&target_descriptor)) {
            return throw_invariant(rt, name, "trap reported non-configurable and writable for a property which is non-configurable, non-writable in the proxy target");
        }
    }
    descriptor.* = result_descriptor;
    return true;
}

//
// [[DefineOwnProperty]] (10.5.6).
//
pub fn define_own_property(rt: *Runtime, proxy: Value, key: Value, descriptor: *const PropertyDescriptor) Thrown!bool {
    const name = "defineProperty";
    const found = try get_trap(rt, proxy, name);
    if (found.trap == undefined_value) {
        return object.define_own_property(rt, found.target, key, descriptor);
    }
    const descriptor_object = builtin_object.from_property_descriptor(rt, descriptor);
    const key_value = object.key_to_value(rt, key);
    const result = try function.call(rt, found.trap, found.handler, &.{ found.target, key_value, descriptor_object });
    if (!conversions.to_boolean(result)) {
        return false;
    }
    var target_descriptor: PropertyDescriptor = .{};
    const target_has = try object.get_own_property(rt, found.target, key, &target_descriptor);
    const extensible = try object.is_extensible(rt, found.target);
    const setting_non_configurable = is_non_configurable(descriptor);
    if (!target_has) {
        if (!extensible) {
            return throw_invariant(rt, name, "trap returned truish for adding property to the non-extensible proxy target");
        }
        if (setting_non_configurable) {
            return throw_invariant(rt, name, "trap returned truish for defining non-configurable property which is either non-existent or configurable in the proxy target");
        }
        return true;
    }
    if (!is_compatible(rt, extensible, descriptor, &target_descriptor)) {
        return throw_invariant(rt, name, "trap returned truish for adding property that is incompatible with the existing property in the proxy target");
    }
    if (setting_non_configurable and !is_non_configurable(&target_descriptor)) {
        return throw_invariant(rt, name, "trap returned truish for defining non-configurable property which is either non-existent or configurable in the proxy target");
    }
    if (object.is_data_descriptor(&target_descriptor) and is_non_configurable(&target_descriptor) and !is_non_writable(&target_descriptor)) {
        if (is_non_writable(descriptor)) {
            return throw_invariant(rt, name, "trap returned truish for defining non-configurable property which cannot be non-writable, unless there exists a corresponding non-configurable, non-writable own property of the target object.");
        }
    }
    return true;
}

//
// [[HasProperty]] (10.5.7).
//
pub fn has_property(rt: *Runtime, proxy: Value, key: Value) Thrown!bool {
    const name = "has";
    const found = try get_trap(rt, proxy, name);
    if (found.trap == undefined_value) {
        return object.has_property(rt, found.target, key);
    }
    const key_value = object.key_to_value(rt, key);
    const result = conversions.to_boolean(try function.call(rt, found.trap, found.handler, &.{ found.target, key_value }));
    if (result) {
        return true;
    }
    var target_descriptor: PropertyDescriptor = .{};
    if (try object.get_own_property(rt, found.target, key, &target_descriptor)) {
        if (is_non_configurable(&target_descriptor)) {
            return throw_invariant(rt, name, "trap returned falsish for property which exists in the proxy target as non-configurable");
        }
        if (!try object.is_extensible(rt, found.target)) {
            return throw_invariant(rt, name, "trap returned falsish for property but the proxy target is not extensible");
        }
    }
    return false;
}

//
// [[Get]] (10.5.8).
//
pub fn get(rt: *Runtime, proxy: Value, key: Value, receiver: Value) Thrown!Value {
    const name = "get";
    const found = try get_trap(rt, proxy, name);
    if (found.trap == undefined_value) {
        return object.get(rt, found.target, key, receiver);
    }
    const key_value = object.key_to_value(rt, key);
    const result = try function.call(rt, found.trap, found.handler, &.{ found.target, key_value, receiver });
    var target_descriptor: PropertyDescriptor = .{};
    if (try object.get_own_property(rt, found.target, key, &target_descriptor)) {
        if (is_non_configurable(&target_descriptor)) {
            if (object.is_data_descriptor(&target_descriptor) and is_non_writable(&target_descriptor)) {
                if (!conversions.same_value(rt, result, target_descriptor.value)) {
                    return throw_invariant(rt, name, "property is a read-only and non-configurable data property on the proxy target but the proxy did not return its actual value");
                }
            }
            if (object.is_accessor_descriptor(&target_descriptor) and target_descriptor.getter == undefined_value) {
                if (result != undefined_value) {
                    return throw_invariant(rt, name, "property is a non-configurable accessor property on the proxy target and does not have a getter function, but the trap did not return 'undefined'");
                }
            }
        }
    }
    return result;
}

//
// [[Set]] (10.5.9).
//
pub fn set(rt: *Runtime, proxy: Value, key: Value, value: Value, receiver: Value) Thrown!bool {
    const name = "set";
    const found = try get_trap(rt, proxy, name);
    if (found.trap == undefined_value) {
        return object.set(rt, found.target, key, value, receiver);
    }
    const key_value = object.key_to_value(rt, key);
    const result = try function.call(rt, found.trap, found.handler, &.{ found.target, key_value, value, receiver });
    if (!conversions.to_boolean(result)) {
        return false;
    }
    var target_descriptor: PropertyDescriptor = .{};
    if (try object.get_own_property(rt, found.target, key, &target_descriptor)) {
        if (is_non_configurable(&target_descriptor)) {
            if (object.is_data_descriptor(&target_descriptor) and is_non_writable(&target_descriptor)) {
                if (!conversions.same_value(rt, value, target_descriptor.value)) {
                    return throw_invariant(rt, name, "trap returned truish for property which exists in the proxy target as a non-configurable and non-writable data property with a different value");
                }
            }
            if (object.is_accessor_descriptor(&target_descriptor) and target_descriptor.setter == undefined_value) {
                return throw_invariant(rt, name, "trap returned truish for property which exists in the proxy target as a non-configurable and non-writable accessor property without a setter");
            }
        }
    }
    return true;
}

//
// [[Delete]] (10.5.10).
//
pub fn delete(rt: *Runtime, proxy: Value, key: Value) Thrown!bool {
    const name = "deleteProperty";
    const found = try get_trap(rt, proxy, name);
    if (found.trap == undefined_value) {
        return object.delete(rt, found.target, key);
    }
    const key_value = object.key_to_value(rt, key);
    const result = conversions.to_boolean(try function.call(rt, found.trap, found.handler, &.{ found.target, key_value }));
    if (!result) {
        return false;
    }
    var target_descriptor: PropertyDescriptor = .{};
    if (try object.get_own_property(rt, found.target, key, &target_descriptor)) {
        if (is_non_configurable(&target_descriptor)) {
            return throw_invariant(rt, name, "trap returned truish for property which is non-configurable in the proxy target");
        }
        if (!try object.is_extensible(rt, found.target)) {
            return throw_invariant(rt, name, "trap returned truish for property but the proxy target is non-extensible");
        }
    }
    return true;
}

//
// Returns the position of a key in a key list, or null.
//
pub fn find_key(keys: []const Value, key: Value) ?usize {
    for (keys, 0..) |candidate, position| {
        if (candidate == key) {
            return position;
        }
    }
    return null;
}

//
// [[OwnPropertyKeys]] (10.5.11).
//
pub fn own_property_keys(rt: *Runtime, proxy: Value) Thrown!KeyList {
    const name = "ownKeys";
    const found = try get_trap(rt, proxy, name);
    if (found.trap == undefined_value) {
        return object.own_property_keys(rt, found.target);
    }
    const result = try function.call(rt, found.trap, found.handler, &.{found.target});
    if (!value_module.is_object(result)) {
        return errors.throw_type_error(rt, "CreateListFromArrayLike called on non-object");
    }
    const length = try conversions.length_of_array_like(rt, result);
    var trap_keys: KeyList = .{ .cell = 0, .count = 0 };
    var index: f64 = 0;
    while (index < length) : (index += 1) {
        const element = try object.get_property(rt, result, object.key_from_number(rt, index));
        if (!value_module.is_string(element) and !value_module.is_symbol(element)) {
            return throw_invariant(rt, name, "trap result elements must be strings or symbols");
        }
        const key = try conversions.to_property_key(rt, element);
        if (find_key(object.keys_of(trap_keys), key) != null) {
            return throw_invariant(rt, name, "trap returned duplicate entries");
        }
        object.append_key(rt, &trap_keys, key);
    }
    const extensible = try object.is_extensible(rt, found.target);
    const target_keys = try object.own_property_keys(rt, found.target);
    var configurable_keys: KeyList = .{ .cell = 0, .count = 0 };
    var non_configurable_keys: KeyList = .{ .cell = 0, .count = 0 };
    for (object.keys_of(target_keys)) |key| {
        var descriptor: PropertyDescriptor = .{};
        const has = try object.get_own_property(rt, found.target, key, &descriptor);
        if (has and is_non_configurable(&descriptor)) {
            object.append_key(rt, &non_configurable_keys, key);
        } else {
            object.append_key(rt, &configurable_keys, key);
        }
    }
    if (extensible and non_configurable_keys.count == 0) {
        return trap_keys;
    }
    var unchecked = trap_keys;
    unchecked.cell = 0;
    unchecked.count = 0;
    for (object.keys_of(trap_keys)) |key| {
        object.append_key(rt, &unchecked, key);
    }
    for (object.keys_of(non_configurable_keys)) |key| {
        const position = find_key(object.keys_of(unchecked), key) orelse {
            return throw_invariant(rt, name, "trap result did not include a non-configurable key of the proxy target");
        };
        object.keys_of(unchecked)[position] = value_module.empty_value;
    }
    if (extensible) {
        return trap_keys;
    }
    for (object.keys_of(configurable_keys)) |key| {
        const position = find_key(object.keys_of(unchecked), key) orelse {
            return throw_invariant(rt, name, "trap result did not include a key of the non-extensible proxy target");
        };
        object.keys_of(unchecked)[position] = value_module.empty_value;
    }
    for (object.keys_of(unchecked)) |key| {
        if (key != value_module.empty_value) {
            return throw_invariant(rt, name, "trap returned extra keys but proxy target is non-extensible");
        }
    }
    return trap_keys;
}

//
// [[Call]] (10.5.12).
//
pub fn call(rt: *Runtime, proxy: Value, this: Value, arguments: []const Value) Thrown!Value {
    const found = try get_trap(rt, proxy, "apply");
    if (found.trap == undefined_value) {
        return function.call(rt, found.target, this, arguments);
    }
    const argument_array = array.create_array_from(rt, arguments);
    return function.call(rt, found.trap, found.handler, &.{ found.target, this, argument_array });
}

//
// [[Construct]] (10.5.13).
//
pub fn construct(rt: *Runtime, proxy: Value, arguments: []const Value, new_target: Value) Thrown!Value {
    const found = try get_trap(rt, proxy, "construct");
    if (found.trap == undefined_value) {
        return function.construct(rt, found.target, arguments, new_target);
    }
    const argument_array = array.create_array_from(rt, arguments);
    const result = try function.call(rt, found.trap, found.handler, &.{ found.target, argument_array, new_target });
    if (!value_module.is_object(result)) {
        return throw_invariant(rt, "construct", "trap returned non-object");
    }
    return result;
}

test {
    _ = @import("proxy.test.zig");
}
