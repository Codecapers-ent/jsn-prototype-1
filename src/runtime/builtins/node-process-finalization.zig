//
// Implements node:internal/process/finalization in Zig: node v26.15.0's
// lib/internal/process/finalization.js translated function by function. createFinalization
// gives process.finalization's object, which lib/internal/bootstrap/node.js makes lazily in
// the property's getter: register and registerBeforeExit hold an object weakly, with a
// SafeWeakRef in a SafeSet for the 'exit' or 'beforeExit' event and a
// SafeFinalizationRegistry that forgets the reference when the object is collected, and call
// the function with the object and the event's name when the event comes, through a listener
// each event has while it has a reference.
//
// The closure createFinalization makes, registry, refs and functions, is a state object of its
// own, held in the first slot of each function it makes, beside the module's state with the
// imports. The primordials, SafeFinalizationRegistry, SafeSet and SafeWeakRef, are the global
// constructors and their prototype methods read when the module evaluates, before any program
// code runs, as node's primordials are. The module reads the process its module wrapper would
// give it from attach_process, since the process does not exist yet when it evaluates.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const text_value = node_shared.text_value;

//
// The two events a registration can be for, in the order unregister and clear walk them.
//
pub const events = [_][]const u8{ "exit", "beforeExit" };

//
// Fills the module's one export, createFinalization. Its dependency is node:internal/errors,
// for validateObject and kValidateObjectAllowFunction, which node takes from
// internal/validators.
//
pub fn evaluate_finalization(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    for ([_][]const u8{ "validateObject", "kValidateObjectAllowFunction" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    try capture_primordials(rt, state);
    node_shared.state_set(rt, state, "process", undefined_value);
    const create = node_shared.make_plain_function(rt, create_finalization_body, "createFinalization", 0, state);
    try node_modules.set_export(rt, index, "createFinalization", create);
}

//
// Reads SafeFinalizationRegistry, SafeSet and SafeWeakRef and the methods the module calls on
// them from the global object.
//
pub fn capture_primordials(rt: *Runtime, state: Value) Thrown!void {
    const registry = try node_shared.read_global(rt, "FinalizationRegistry");
    node_shared.state_set(rt, state, "SafeFinalizationRegistry", registry);
    const registry_prototype = try node_shared.property(rt, registry, "prototype");
    node_shared.state_set(rt, state, "registryRegister", try node_shared.property(rt, registry_prototype, "register"));
    node_shared.state_set(rt, state, "registryUnregister", try node_shared.property(rt, registry_prototype, "unregister"));
    const set = try node_shared.read_global(rt, "Set");
    node_shared.state_set(rt, state, "SafeSet", set);
    const set_prototype = try node_shared.property(rt, set, "prototype");
    for ([_][]const u8{ "add", "delete", "clear", "values" }) |name| {
        node_shared.state_set(rt, state, name, try node_shared.property(rt, set_prototype, name));
    }
    const object_constructor = try node_shared.read_global(rt, "Object");
    const size_descriptor = try node_shared.call_method(rt, object_constructor, "getOwnPropertyDescriptor", &.{ set_prototype, text_value(rt, "size") });
    node_shared.state_set(rt, state, "size", try node_shared.property(rt, size_descriptor, "get"));
    const empty_set = try function.construct(rt, set, &.{}, set);
    const iterator = try node_shared.call_method(rt, empty_set, "values", &.{});
    const iterator_prototype = try object.get_prototype_of(rt, iterator);
    node_shared.state_set(rt, state, "setIteratorNext", try node_shared.property(rt, iterator_prototype, "next"));
    const weak_ref = try node_shared.read_global(rt, "WeakRef");
    node_shared.state_set(rt, state, "SafeWeakRef", weak_ref);
    const weak_ref_prototype = try node_shared.property(rt, weak_ref, "prototype");
    node_shared.state_set(rt, state, "deref", try node_shared.property(rt, weak_ref_prototype, "deref"));
}

//
// Gives the module the process object, which its functions read as node's read the process
// their module wrapper gives them. `create` is the module's createFinalization.
//
pub fn attach_process(rt: *Runtime, create: Value, process: Value) void {
    assert(value_module.is_object(process));
    const state = define.slots_of(create)[0];
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "process", process);
}

//
// Calls the primordial `name` the module state holds with `this` and `arguments`.
//
pub fn primordial(rt: *Runtime, closure: Value, name: []const u8, this: Value, arguments: []const Value) Thrown!Value {
    const module_state = try node_shared.state_get(rt, closure, "module");
    const callee = try node_shared.state_get(rt, module_state, name);
    return function.call(rt, callee, this, arguments);
}

//
// Returns refs[event], the SafeSet of references for `event`.
//
pub fn refs_of(rt: *Runtime, closure: Value, event: Value) Thrown!Value {
    const refs = try node_shared.state_get(rt, closure, "refs");
    return conversions.get_value_property(rt, refs, try conversions.to_property_key(rt, event));
}

//
// Returns refs[event].size.
//
pub fn size_of(rt: *Runtime, closure: Value, event: Value) Thrown!f64 {
    const size = try primordial(rt, closure, "size", try refs_of(rt, closure, event), &.{});
    return value_module.to_number_unchecked(size);
}

//
// Returns the process the module was given.
//
pub fn process_of(rt: *Runtime, closure: Value) Thrown!Value {
    const module_state = try node_shared.state_get(rt, closure, "module");
    const process = try node_shared.state_get(rt, module_state, "process");
    assert(value_module.is_object(process));
    return process;
}

//
// Makes one of createFinalization's inner functions, holding its closure.
//
pub fn inner_function(rt: *Runtime, comptime body: define.NativeBody, name: []const u8, length: u32, closure: Value) Value {
    return node_shared.make_plain_function(rt, body, name, length, closure);
}

//
// createFinalization(): makes the closure, refs with an empty SafeSet for each event and
// functions with onExit and onBeforeExit, both null-prototype objects, and the registry null,
// and gives { register, registerBeforeExit, unregister }.
//
pub fn create_finalization_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const module_state = node_shared.state_of(call);
    const closure = node_shared.make_state(rt);
    node_shared.state_set(rt, closure, "module", module_state);
    node_shared.state_set(rt, closure, "registry", value_module.null_value);
    const set_constructor = try node_shared.state_get(rt, module_state, "SafeSet");
    const refs = object.create_object(rt, value_module.null_value);
    for (events) |event| {
        const set = try function.construct(rt, set_constructor, &.{}, set_constructor);
        node_shared.define_data(rt, refs, event, set, property_attributes);
    }
    node_shared.state_set(rt, closure, "refs", refs);
    const functions = object.create_object(rt, value_module.null_value);
    node_shared.define_data(rt, functions, "exit", inner_function(rt, on_exit_body, "onExit", 0, closure), property_attributes);
    node_shared.define_data(rt, functions, "beforeExit", inner_function(rt, on_before_exit_body, "onBeforeExit", 0, closure), property_attributes);
    node_shared.state_set(rt, closure, "functions", functions);
    node_shared.state_set(rt, closure, "clear", inner_function(rt, clear_body, "clear", 1, closure));
    const result = object.create_plain_object(rt);
    node_shared.define_data(rt, result, "register", inner_function(rt, register_body, "register", 2, closure), property_attributes);
    node_shared.define_data(rt, result, "registerBeforeExit", inner_function(rt, register_before_exit_body, "registerBeforeExit", 2, closure), property_attributes);
    node_shared.define_data(rt, result, "unregister", inner_function(rt, unregister_body, "unregister", 1, closure), property_attributes);
    return node_shared.finish_construct(made, result);
}

//
// The attributes of a property an object literal makes.
//
const property_attributes = @import("../property-table.zig").attribute.default_data;

//
// install(event): adds functions[event] as a listener of `event` on the process, unless refs
// for the event already holds a reference.
//
pub fn install(rt: *Runtime, closure: Value, event: Value) Thrown!void {
    if (try size_of(rt, closure, event) > 0) {
        return;
    }
    const functions = try node_shared.state_get(rt, closure, "functions");
    const listener = try conversions.get_value_property(rt, functions, try conversions.to_property_key(rt, event));
    _ = try node_shared.call_method(rt, try process_of(rt, closure), "on", &.{ event, listener });
}

//
// uninstall(event): removes functions[event] from the process's `event` listeners once refs
// for the event is empty, and drops the registry once both are.
//
pub fn uninstall(rt: *Runtime, closure: Value, event: Value) Thrown!void {
    if (try size_of(rt, closure, event) > 0) {
        return;
    }
    const functions = try node_shared.state_get(rt, closure, "functions");
    const listener = try conversions.get_value_property(rt, functions, try conversions.to_property_key(rt, event));
    _ = try node_shared.call_method(rt, try process_of(rt, closure), "removeListener", &.{ event, listener });
    if (try size_of(rt, closure, text_value(rt, "exit")) == 0 and try size_of(rt, closure, text_value(rt, "beforeExit")) == 0) {
        node_shared.state_set(rt, closure, "registry", value_module.null_value);
    }
}

//
// onExit(): callRefsToFree('exit').
//
pub fn on_exit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try call_refs_to_free(rt, node_shared.state_of(call), text_value(rt, "exit"));
    return node_shared.finish_construct(made, undefined_value);
}

//
// onBeforeExit(): callRefsToFree('beforeExit').
//
pub fn on_before_exit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try call_refs_to_free(rt, node_shared.state_of(call), text_value(rt, "beforeExit"));
    return node_shared.finish_construct(made, undefined_value);
}

//
// A live iterator over a SafeSet, as `for (const ref of set)` walks it, through the
// primordial values and next.
//
pub const SetWalk = struct {
    //
    // The closure, whose module state holds the primordials.
    //
    closure: Value,
    //
    // The set's values iterator.
    //
    iterator: Value,

    //
    // Starts a walk over `set`.
    //
    pub fn start(rt: *Runtime, closure: Value, set: Value) Thrown!SetWalk {
        return .{ .closure = closure, .iterator = try primordial(rt, closure, "values", set, &.{}) };
    }

    //
    // Gives the next value, or null once the set is walked.
    //
    pub fn next(self: *SetWalk, rt: *Runtime) Thrown!?Value {
        const result = try primordial(rt, self.closure, "setIteratorNext", self.iterator, &.{});
        if (conversions.to_boolean(try node_shared.property(rt, result, "done"))) {
            return null;
        }
        return try node_shared.property(rt, result, "value");
    }
};

//
// callRefsToFree(event): calls each reference's fn with its object, while the object is
// alive, and the event's name, then clears refs for the event.
//
pub fn call_refs_to_free(rt: *Runtime, closure: Value, event: Value) Thrown!void {
    const set = try refs_of(rt, closure, event);
    var walk = try SetWalk.start(rt, closure, set);
    while (try walk.next(rt)) |ref| {
        const target = try primordial(rt, closure, "deref", ref, &.{});
        const fn_value = try node_shared.property(rt, ref, "fn");
        if (target != undefined_value) {
            _ = try function.call(rt, fn_value, undefined_value, &.{ target, event });
        }
    }
    _ = try primordial(rt, closure, "clear", set, &.{});
}

//
// clear(ref): the registry's cleanup callback, for an object that was collected: takes the
// reference out of both events' sets, uninstalling an event's listener when it took one out.
//
pub fn clear_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const closure = node_shared.state_of(call);
    const ref = define.argument(call, 0);
    for (events) |name| {
        const event = text_value(rt, name);
        const removed = try primordial(rt, closure, "delete", try refs_of(rt, closure, event), &.{ref});
        if (conversions.to_boolean(removed)) {
            try uninstall(rt, closure, event);
        }
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// _register(event, obj, fn): installs the event's listener, holds the object in a
// SafeWeakRef carrying fn, registers it with the registry, made the first time, adds the
// reference to the event's set and gives the unregister function, which does not hold the
// object.
//
pub fn register_for(rt: *Runtime, closure: Value, event: Value, target: Value, fn_value: Value) Thrown!Value {
    try install(rt, closure, event);
    const module_state = try node_shared.state_get(rt, closure, "module");
    const weak_ref = try node_shared.state_get(rt, module_state, "SafeWeakRef");
    const ref = try function.construct(rt, weak_ref, &.{target}, weak_ref);
    try node_shared.set_property(rt, ref, "fn", fn_value);
    var registry = try node_shared.state_get(rt, closure, "registry");
    if (!conversions.to_boolean(registry)) {
        const registry_constructor = try node_shared.state_get(rt, module_state, "SafeFinalizationRegistry");
        const clear = try node_shared.state_get(rt, closure, "clear");
        registry = try function.construct(rt, registry_constructor, &.{clear}, registry_constructor);
        node_shared.state_set(rt, closure, "registry", registry);
    }
    _ = try primordial(rt, closure, "registryRegister", registry, &.{ target, ref, ref });
    _ = try primordial(rt, closure, "add", try refs_of(rt, closure, event), &.{ref});
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "closure", closure);
    node_shared.state_set(rt, held, "event", event);
    node_shared.state_set(rt, held, "ref", ref);
    return node_shared.make_plain_function(rt, registration_unregister_body, "unregister", 0, held);
}

//
// The unregister function _register gives: when the reference is still in the event's set,
// takes it out, unregisters it from the registry and uninstalls the event's listener.
//
pub fn registration_unregister_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const closure = try node_shared.state_get(rt, held, "closure");
    const event = try node_shared.state_get(rt, held, "event");
    const ref = try node_shared.state_get(rt, held, "ref");
    const removed = try primordial(rt, closure, "delete", try refs_of(rt, closure, event), &.{ref});
    if (!conversions.to_boolean(removed)) {
        return node_shared.finish_construct(made, undefined_value);
    }
    const registry = try node_shared.state_get(rt, closure, "registry");
    _ = try primordial(rt, closure, "registryUnregister", registry, &.{ref});
    try uninstall(rt, closure, event);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Validates obj as validateObject(obj, 'obj', kValidateObjectAllowFunction) does.
//
pub fn validate_target(rt: *Runtime, closure: Value, target: Value) Thrown!void {
    const module_state = try node_shared.state_get(rt, closure, "module");
    const validate = try node_shared.state_get(rt, module_state, "validateObject");
    const allow_function = try node_shared.state_get(rt, module_state, "kValidateObjectAllowFunction");
    _ = try function.call(rt, validate, undefined_value, &.{ target, text_value(rt, "obj"), allow_function });
}

//
// register(obj, fn): validates obj and registers it for 'exit'.
//
pub fn register_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const closure = node_shared.state_of(call);
    try validate_target(rt, closure, define.argument(call, 0));
    const given = try register_for(rt, closure, text_value(rt, "exit"), define.argument(call, 0), define.argument(call, 1));
    return node_shared.finish_construct(made, given);
}

//
// registerBeforeExit(obj, fn): validates obj and registers it for 'beforeExit'.
//
pub fn register_before_exit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const closure = node_shared.state_of(call);
    try validate_target(rt, closure, define.argument(call, 0));
    const given = try register_for(rt, closure, text_value(rt, "beforeExit"), define.argument(call, 0), define.argument(call, 1));
    return node_shared.finish_construct(made, given);
}

//
// unregister(obj): with a registry, takes out of both events' sets, and out of the registry,
// every reference whose object is obj or has been collected, then uninstalls both events'
// listeners where their sets are empty.
//
pub fn unregister_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const closure = node_shared.state_of(call);
    const target = define.argument(call, 0);
    const registry = try node_shared.state_get(rt, closure, "registry");
    if (!conversions.to_boolean(registry)) {
        return node_shared.finish_construct(made, undefined_value);
    }
    for (events) |name| {
        const event = text_value(rt, name);
        const set = try refs_of(rt, closure, event);
        var walk = try SetWalk.start(rt, closure, set);
        while (try walk.next(rt)) |ref| {
            const held = try primordial(rt, closure, "deref", ref, &.{});
            if (!conversions.to_boolean(held) or held == target) {
                _ = try primordial(rt, closure, "delete", set, &.{ref});
                _ = try primordial(rt, closure, "registryUnregister", registry, &.{ref});
            }
        }
    }
    try uninstall(rt, closure, text_value(rt, "exit"));
    try uninstall(rt, closure, text_value(rt, "beforeExit"));
    return node_shared.finish_construct(made, undefined_value);
}

test {
    _ = @import("node-process-finalization.test.zig");
}
