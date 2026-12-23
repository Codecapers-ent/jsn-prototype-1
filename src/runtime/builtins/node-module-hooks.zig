//
// Implements module.registerHooks in Zig, node's lib/internal/modules/customization_hooks.js
// rewritten for node:module: registerHooks validates the resolve and load hooks it is given
// and returns a ModuleHooks, a frozen object holding them, with an id symbol, which joins
// the lists of registered resolve and load hooks until its deregister method, or
// Symbol.dispose, which is the same function, takes it off them.
//
// jsn links every module of a program ahead of time, so no module is resolved or loaded
// while the program runs and the registered hooks are never called. That is a departure
// from node, which calls them for each later import and require; docs/node-modules.md notes
// it. The lists are kept as node keeps them, so registering and deregistering behave as
// node's do. node-modules.zig makes the function when it evaluates node:module.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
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
const undefined_value = value_module.undefined_value;

//
// Makes registerHooks and its state, as the JavaScript module made at its top level: the
// lists of resolve and load hooks, the hookId symbol, the count of hooks made and the
// ModuleHooks class, and returns the function. `validate_function` is node:internal/errors'
// validateFunction.
//
pub fn make_register_hooks(rt: *Runtime, validate_function: Value) Thrown!Value {
    assert(value_module.is_object(validate_function));
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "validateFunction", validate_function);
    node_shared.state_set(rt, state, "resolveHooks", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "loadHooks", node_shared.make_array(rt));
    const hook_id = try make_symbol(rt, "kModuleHooksIdKey");
    node_shared.state_set(rt, state, "hookId", hook_id);
    node_shared.state_set(rt, state, "nextHookId", value_module.from_number(0));
    const class = create_module_hooks_class(rt, state);
    node_shared.state_set(rt, state, "ModuleHooks", class);
    const register = define.create_function(
        rt,
        register_hooks,
        define.key_of(rt, "registerHooks"),
        1,
    );
    define.slots_of(register)[0] = state;
    return register;
}

//
// Makes a symbol with `description`, as Symbol(description) does.
//
pub fn make_symbol(rt: *Runtime, description: []const u8) Thrown!Value {
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const text = node_shared.text_value(rt, description);
    const made = try function.call(rt, symbol_constructor, undefined_value, &.{text});
    assert(value_module.is_symbol(made));
    return made;
}

//
// Makes the ModuleHooks class: a constructor of length 2 whose prototype has deregister,
// not enumerable as a class method is, and Symbol.dispose holding the same function, as
// the JavaScript set it after the class.
//
pub fn create_module_hooks_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const class = node_shared.create_class(
        rt,
        construct_module_hooks,
        "ModuleHooks",
        2,
        prototype,
        0,
        state,
    );
    const deregister = node_shared.define_method_on(
        rt,
        prototype,
        "deregister",
        deregister_hooks,
        0,
        state,
        false,
    );
    const dispose = runtime_state.well_known_symbol(rt, .dispose);
    object.define_property_with_attributes(
        rt,
        prototype,
        dispose,
        deregister,
        attribute.writable | attribute.configurable,
    );
    assert(value_module.is_object(class));
    return class;
}

//
// registerHooks(hooks): reads resolve and load from `hooks`, as destructuring does, so
// undefined and null throw, checks each given hook is a function, naming it hooks.resolve
// or hooks.load in node's ERR_INVALID_ARG_TYPE, and returns a new ModuleHooks holding them.
//
pub fn register_hooks(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const hooks = argument(call, 0);
    if (value_module.is_nullish(hooks)) {
        return throw_destructure(rt, hooks);
    }
    const resolve = try node_shared.property(rt, hooks, "resolve");
    const load = try node_shared.property(rt, hooks, "load");
    const validate_function = try node_shared.state_get(rt, state, "validateFunction");
    if (conversions.to_boolean(resolve)) {
        const name = node_shared.text_value(rt, "hooks.resolve");
        _ = try function.call(rt, validate_function, undefined_value, &.{ resolve, name });
    }
    if (conversions.to_boolean(load)) {
        const name = node_shared.text_value(rt, "hooks.load");
        _ = try function.call(rt, validate_function, undefined_value, &.{ load, name });
    }
    const class = try node_shared.state_get(rt, state, "ModuleHooks");
    return function.construct(rt, class, &.{ resolve, load }, class);
}

//
// Throws the TypeError destructuring `hooks` throws when it is undefined or null, with
// V8's message.
//
pub fn throw_destructure(rt: *Runtime, value: Value) Thrown {
    assert(value_module.is_nullish(value));
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Cannot destructure property 'resolve' of 'hooks' as it is ");
    if (value == value_module.null_value) {
        errors.append_text(rt, &message, "null.");
    } else {
        errors.append_text(rt, &message, "undefined.");
    }
    return errors.throw_built(rt, .type_error, &message);
}

//
// new ModuleHooks(resolve, load): gives the new object its id, a symbol described
// module-hook-<n> under the hookId symbol, then resolve and load as its own properties,
// undefined ones included, adds it to the list of each hook it holds and freezes it.
// Called without new it throws, as a class constructor does.
//
pub fn construct_module_hooks(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ModuleHooks");
    const state = node_shared.state_of(call);
    const class = try node_shared.state_get(rt, state, "ModuleHooks");
    const fallback = try node_shared.property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const next = try node_shared.state_get(rt, state, "nextHookId");
    const count = value_module.to_number_unchecked(next);
    node_shared.state_set(rt, state, "nextHookId", value_module.from_number(count + 1));
    const prefix = node_shared.text_value(rt, "module-hook-");
    const number_text = try node_shared.to_string_value(rt, next);
    const description = try string.concat(rt, prefix, number_text);
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const id = try function.call(rt, symbol_constructor, undefined_value, &.{description});
    const hook_id = try node_shared.state_get(rt, state, "hookId");
    try object.set_property(rt, made, hook_id, id);
    const resolve = argument(call, 0);
    const load = argument(call, 1);
    try node_shared.set_property(rt, made, "resolve", resolve);
    try node_shared.set_property(rt, made, "load", load);
    if (conversions.to_boolean(resolve)) {
        _ = try node_shared.array_push(rt, try node_shared.state_get(rt, state, "resolveHooks"), made);
    }
    if (conversions.to_boolean(load)) {
        _ = try node_shared.array_push(rt, try node_shared.state_get(rt, state, "loadHooks"), made);
    }
    _ = try object.set_integrity_level(rt, made, true);
    return made;
}

//
// deregister(): takes the hooks whose id is `this`'s off the resolve list and the load
// list, the first match of each, as the JavaScript found them with findIndex and splice.
//
pub fn deregister_hooks(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const hook_id = try node_shared.state_get(rt, state, "hookId");
    const id = try get_key(rt, call.this, hook_id);
    const lists = [_][]const u8{ "resolveHooks", "loadHooks" };
    for (lists) |name| {
        const list = try node_shared.state_get(rt, state, name);
        const length = try node_shared.array_length(rt, list);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const hook = try node_shared.array_at(rt, list, index);
            if (try get_key(rt, hook, hook_id) == id) {
                _ = try node_shared.array_remove_at(rt, list, index);
                break;
            }
        }
    }
    return undefined_value;
}

//
// Reads property `key` of `target`, as `target[key]` does, so a primitive `this` reads
// through its wrapper and undefined or null throws.
//
pub fn get_key(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    return conversions.get_value_property(rt, target, key);
}

test {
    _ = @import("node-module-hooks.test.zig");
}
