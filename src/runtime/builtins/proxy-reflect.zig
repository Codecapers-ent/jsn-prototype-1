//
// Built-in area: proxy-reflect. The Proxy constructor and Proxy.revocable (ECMA-262 section 28.2)
// and the Reflect namespace object (section 28.1). The proxy exotic object itself is proxy.zig.
//

const std = @import("std");
const array = @import("../array.zig");
const builtin_function = @import("function.zig");
const builtin_object = @import("object.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const global_object = @import("global-object.zig");
const object = @import("../object.zig");
const proxy = @import("../proxy.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// Installs this area's built-ins on the realm: the global Proxy and Reflect.
//
pub fn install(rt: *Runtime) void {
    // Reflect's methods look up, define and list keys they are given, which can name any
    // built-in method, so an executable that holds Reflect holds every method. Its own methods
    // share names such as get and set with the methods of other built-ins, which the runtime
    // names everywhere, so the area keeps them all rather than each method.
    define.keep_all_members();
    const proxy_constructor = function.create_native_function(rt, define.native_code(construct_proxy), define.key_of(rt, "Proxy"), 2, .{
        .constructor = true,
    });
    define.method(rt, proxy_constructor, "revocable", revocable, 2, @src());
    global_object.define_global(rt, "Proxy", proxy_constructor);
    const reflect = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    define.method(rt, reflect, "apply", reflect_apply, 3, @src());
    define.method(rt, reflect, "construct", reflect_construct, 2, @src());
    define.method(rt, reflect, "defineProperty", reflect_define_property, 3, @src());
    define.method(rt, reflect, "deleteProperty", reflect_delete_property, 2, @src());
    define.method(rt, reflect, "get", reflect_get, 2, @src());
    define.method(rt, reflect, "getOwnPropertyDescriptor", reflect_get_own_property_descriptor, 2, @src());
    define.method(rt, reflect, "getPrototypeOf", reflect_get_prototype_of, 1, @src());
    define.method(rt, reflect, "has", reflect_has, 2, @src());
    define.method(rt, reflect, "isExtensible", reflect_is_extensible, 1, @src());
    define.method(rt, reflect, "ownKeys", reflect_own_keys, 1, @src());
    define.method(rt, reflect, "preventExtensions", reflect_prevent_extensions, 1, @src());
    define.method(rt, reflect, "set", reflect_set, 3, @src());
    define.method(rt, reflect, "setPrototypeOf", reflect_set_prototype_of, 2, @src());
    define.define_string_tag(rt, reflect, "Reflect");
    global_object.define_global(rt, "Reflect", reflect);
    assert(value_module.is_object(reflect));
}

//
// new Proxy(target, handler). Calling Proxy without new throws.
//
pub fn construct_proxy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return errors.throw_type_error(rt, "Constructor Proxy requires 'new'");
    }
    return proxy.create(rt, argument(call, 0), argument(call, 1));
}

//
// Proxy.revocable(target, handler): { proxy, revoke }, revoke being a function that clears the
// proxy it keeps in its first slot.
//
pub fn revocable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try proxy.create(rt, argument(call, 0), argument(call, 1));
    const revoker = define.create_function(rt, revoke, function.native_name(rt, ""), 0);
    define.slots_of(revoker)[0] = made;
    const result = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "proxy"), made);
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "revoke"), revoker);
    return result;
}

//
// A revoke function of Proxy.revocable: revokes its proxy once.
//
pub fn revoke(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const slots = define.slots_of(call.callee);
    if (slots[0] == undefined_value or slots[0] == null_value or slots[0] == 0) {
        return undefined_value;
    }
    proxy.revoke(slots[0]);
    slots[0] = null_value;
    return undefined_value;
}

//
// Returns the first argument, or throws the TypeError every Reflect method throws on a
// non-object target.
//
pub fn require_target(rt: *Runtime, call: *const NativeCall, method: []const u8) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Reflect.");
        errors.append_text(rt, &message, method);
        errors.append_text(rt, &message, " called on non-object");
        return errors.throw_built(rt, .type_error, &message);
    }
    return target;
}

//
// Reflect.apply(target, thisArgument, argumentsList).
//
pub fn reflect_apply(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!object.is_callable(target)) {
        return errors.throw_not_callable(rt, target, "function");
    }
    const values = try builtin_function.create_list_from_array_like(rt, argument(call, 2));
    return function.call(rt, target, argument(call, 1), values);
}

//
// Reflect.construct(target, argumentsList [, newTarget]).
//
pub fn reflect_construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!object.is_constructor(target)) {
        return errors.throw_not_callable(rt, target, "constructor");
    }
    var new_target = target;
    if (call.arguments.len > 2) {
        new_target = call.arguments[2];
        if (!object.is_constructor(new_target)) {
            return errors.throw_not_callable(rt, new_target, "constructor");
        }
    }
    const values = try builtin_function.create_list_from_array_like(rt, argument(call, 1));
    return function.construct(rt, target, values, new_target);
}

//
// Reflect.defineProperty(target, propertyKey, attributes).
//
pub fn reflect_define_property(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "defineProperty");
    const key = try conversions.to_property_key(rt, argument(call, 1));
    const descriptor = try builtin_object.to_property_descriptor(rt, argument(call, 2));
    return value_module.from_boolean(try object.define_own_property(rt, target, key, &descriptor));
}

//
// Reflect.deleteProperty(target, propertyKey).
//
pub fn reflect_delete_property(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "deleteProperty");
    const key = try conversions.to_property_key(rt, argument(call, 1));
    return value_module.from_boolean(try object.delete(rt, target, key));
}

//
// Reflect.get(target, propertyKey [, receiver]).
//
pub fn reflect_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "get");
    const key = try conversions.to_property_key(rt, argument(call, 1));
    var receiver = target;
    if (call.arguments.len > 2) {
        receiver = call.arguments[2];
    }
    return object.get(rt, target, key, receiver);
}

//
// Reflect.getOwnPropertyDescriptor(target, propertyKey).
//
pub fn reflect_get_own_property_descriptor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "getOwnPropertyDescriptor");
    const key = try conversions.to_property_key(rt, argument(call, 1));
    var descriptor: PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, target, key, &descriptor)) {
        return undefined_value;
    }
    return builtin_object.from_property_descriptor(rt, &descriptor);
}

//
// Reflect.getPrototypeOf(target).
//
pub fn reflect_get_prototype_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "getPrototypeOf");
    return object.get_prototype_of(rt, target);
}

//
// Reflect.has(target, propertyKey).
//
pub fn reflect_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "has");
    const key = try conversions.to_property_key(rt, argument(call, 1));
    return value_module.from_boolean(try object.has_property(rt, target, key));
}

//
// Reflect.isExtensible(target).
//
pub fn reflect_is_extensible(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "isExtensible");
    return value_module.from_boolean(try object.is_extensible(rt, target));
}

//
// Reflect.ownKeys(target): CreateArrayFromList of [[OwnPropertyKeys]].
//
pub fn reflect_own_keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "ownKeys");
    const list = try object.own_property_keys(rt, target);
    const keys = object.keys_of(list);
    const result = array.create_array_from(rt, &.{});
    for (keys, 0..) |key, index| {
        const element = object.key_to_value(rt, key);
        try object.create_data_property_or_throw(rt, result, object.index_key(@intCast(index)), element);
    }
    return result;
}

//
// Reflect.preventExtensions(target).
//
pub fn reflect_prevent_extensions(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "preventExtensions");
    return value_module.from_boolean(try object.prevent_extensions(rt, target));
}

//
// Reflect.set(target, propertyKey, V [, receiver]).
//
pub fn reflect_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "set");
    const key = try conversions.to_property_key(rt, argument(call, 1));
    var receiver = target;
    if (call.arguments.len > 3) {
        receiver = call.arguments[3];
    }
    return value_module.from_boolean(try object.set(rt, target, key, argument(call, 2), receiver));
}

//
// Reflect.setPrototypeOf(target, proto).
//
pub fn reflect_set_prototype_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try require_target(rt, call, "setPrototypeOf");
    const prototype = argument(call, 1);
    if (!value_module.is_object(prototype) and prototype != null_value) {
        return errors.throw_type_error(rt, "Object prototype may only be an Object or null");
    }
    return value_module.from_boolean(try object.set_prototype_of(rt, target, prototype));
}

test {
    _ = @import("proxy-reflect.test.zig");
}
