//
// Implements node:events in Zig: EventEmitter, EventEmitterAsyncResource and its
// helpers, as node gives them, replacing the JavaScript module that held them. The
// helpers that take an EventTarget read its listeners through
// node:internal/globals/event-target, the errors and validators come from
// node:internal/errors, and EventEmitterAsyncResource's resource class comes from
// node:async_hooks, the module's three dependencies in that order. Each
// function the module makes holds the shared state, with the symbols, the
// dependency values and the two module-level settings, in its first slot, where
// JavaScript code cannot reach it. node-modules.zig evaluates the module by calling
// evaluate_events here. docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_async_hooks = @import("node-async-hooks.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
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
// Fills node:events' exports: the EventEmitter function as the default export and a
// named one, the two symbols, the helper functions, init, usingDomains and
// captureRejections as false, and defaultMaxListeners with the module's current
// setting, which later changes write through to the same export cell. The
// dependencies are node:internal/errors and node:async_hooks, in that order.
// events.js requires internal/event_target lazily, for isEventTarget, kEvents and
// kResistStopPropagation; node:internal/globals/event-target hands them over through
// register_event_target when it runs, and every program that holds node:events holds that
// module too, through the global_modules mask of its entry in src/lib/node-modules.zig.
//
pub fn evaluate_events(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = try make_module_state(rt);
    const error_names = [_][]const u8{
        "AbortError",        "ERR_INVALID_ARG_TYPE", "ERR_UNHANDLED_ERROR",
        "genericNodeError",  "inspect",              "validateAbortSignal",
        "validateBoolean",   "validateFunction",     "validateInteger",
        "validateNumber",    "validateObject",       "validateString",
        "ERR_INVALID_THIS",  "kEnhanceStackBeforeInspector",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const async_resource = try node_modules.dependency_export(rt, index, 1, "AsyncResource");
    node_shared.state_set(rt, state, "AsyncResource", async_resource);
    node_shared.state_set(rt, state, "moduleIndex", value_module.from_number(@floatFromInt(index)));
    const emitter = try create_events(rt, state);
    assert(value_module.is_object(emitter));
    try node_modules.set_export(rt, index, "default", emitter);
    try node_modules.set_export(rt, index, "EventEmitter", emitter);
    const async_emitter = try node_shared.state_get(rt, state, "EventEmitterAsyncResource");
    try node_modules.set_export(rt, index, "EventEmitterAsyncResource", async_emitter);
    const symbol_names = [_][]const u8{ "errorMonitor", "captureRejectionSymbol" };
    for (symbol_names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value_module.is_symbol(value));
        try node_modules.set_export(rt, index, name, value);
    }
    const helper_names = [_][]const u8{
        "getEventListeners", "listenerCount", "getMaxListeners", "setMaxListeners",
        "once",              "on",            "addAbortListener", "init",
    };
    for (helper_names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value_module.is_object(value));
        try node_modules.set_export(rt, index, name, value);
    }
    try node_modules.set_export(rt, index, "usingDomains", value_module.false_value);
    try node_modules.set_export(rt, index, "captureRejections", value_module.false_value);
    const most = try node_shared.state_get(rt, state, "defaultMaxListeners");
    try node_modules.set_export(rt, index, "defaultMaxListeners", most);
}

//
// Makes the shared state of the module: the symbols the JavaScript module made at its
// top level, in its order, the default maximum of ten listeners, captureRejections
// starting false, and no module index until evaluate_events records one. The
// rejection symbol comes from the global Symbol.for, as the JavaScript read it.
//
pub fn make_module_state(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    const descriptions = [_][]const u8{ "kCapture", "shapeMode" };
    const names = [_][]const u8{ "kCapture", "kShapeMode" };
    for (descriptions, names) |description, name| {
        const made = symbol.create_symbol(rt, node_shared.text_value(rt, description));
        assert(value_module.is_symbol(made));
        node_shared.state_set(rt, state, name, made);
    }
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const rejection_name = node_shared.text_value(rt, "nodejs.rejection");
    const rejection = try node_shared.call_method(rt, symbol_global, "for", &.{rejection_name});
    assert(value_module.is_symbol(rejection));
    node_shared.state_set(rt, state, "kRejection", rejection);
    node_shared.state_set(rt, state, "captureRejectionSymbol", rejection);
    const rest_descriptions = [_][]const u8{
        "events.errorMonitor",             "events.emitting",
        "events.maxEventTargetListeners",  "events.maxEventTargetListenersWarned",
        "nodejs.kFirstEventParam",
    };
    const rest_names = [_][]const u8{
        "errorMonitor",                   "kEmitting",
        "kMaxEventTargetListeners",       "kMaxEventTargetListenersWarned",
        "kFirstEventParam",
    };
    for (rest_descriptions, rest_names) |description, name| {
        const made = symbol.create_symbol(rt, node_shared.text_value(rt, description));
        assert(value_module.is_symbol(made));
        node_shared.state_set(rt, state, name, made);
    }
    node_shared.state_set(rt, state, "asyncEmitterStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "referencingStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "defaultMaxListeners", value_module.from_number(10));
    node_shared.state_set(rt, state, "captureRejectionsDefault", value_module.false_value);
    node_shared.state_set(rt, state, "moduleIndex", undefined_value);
    assert(value_module.is_object(state));
    return state;
}

//
// Makes the EventEmitter function, its prototype methods, the helper functions and
// the properties node puts on the constructor, keeps each in the shared state under
// its export name, and returns the EventEmitter function.
//
pub fn create_events(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const emitter = try create_event_emitter(rt, state);
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    try create_async_emitter(rt, state, emitter);
    try create_helpers(rt, state);
    try assign_statics(rt, state, emitter);
    assert(value_module.is_object(emitter));
    return emitter;
}

//
// Makes the EventEmitter function as a plain constructible function, so a subclass
// written as a function can call it on itself, with the captureRejections and
// defaultMaxListeners accessors and the two maximum-listener symbols on it, the
// starting fields on its prototype, init on the constructor, and the prototype
// methods as enumerable assignments in the JavaScript module's order, on and off
// holding the same functions as addListener and removeListener.
//
pub fn create_event_emitter(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const emitter = node_shared.make_plain_function(
        rt,
        event_emitter_body,
        "EventEmitter",
        1,
        state,
    );
    define_accessor(
        rt,
        emitter,
        "captureRejections",
        capture_rejections_getter,
        capture_rejections_setter,
        state,
    );
    define_accessor(
        rt,
        emitter,
        "defaultMaxListeners",
        default_max_listeners_getter,
        default_max_listeners_setter,
        state,
    );
    const maximum_names = [_][]const u8{
        "kMaxEventTargetListeners",
        "kMaxEventTargetListenersWarned",
    };
    for (maximum_names) |name| {
        const made = try node_shared.state_get(rt, state, name);
        assert(value_module.is_symbol(made));
        node_shared.define_data(rt, emitter, name, made, 0);
    }
    const prototype = try node_shared.property(rt, emitter, "prototype");
    assert(value_module.is_object(prototype));
    node_shared.define_data(rt, prototype, "_events", undefined_value, attribute.default_data);
    const zero = value_module.from_number(0);
    node_shared.define_data(rt, prototype, "_eventsCount", zero, attribute.default_data);
    const default_data = attribute.default_data;
    node_shared.define_data(rt, prototype, "_maxListeners", undefined_value, default_data);
    const capture = try node_shared.state_get(rt, state, "kCapture");
    try object.set_property(rt, prototype, capture, value_module.false_value);
    const init = node_shared.make_plain_function(rt, init_body, "init", 1, state);
    node_shared.define_data(rt, emitter, "init", init, attribute.default_data);
    node_shared.state_set(rt, state, "init", init);
    const enhance = node_shared.make_plain_function(rt, enhance_stack_trace_body, "enhanceStackTrace", 2, state);
    node_shared.state_set(rt, state, "enhanceStackTrace", enhance);
    _ = define_plain_method(rt, prototype, "setMaxListeners", set_max_listeners_method, 1, state);
    _ = define_plain_method(rt, prototype, "getMaxListeners", get_max_listeners_method, 0, state);
    _ = define_plain_method(rt, prototype, "emit", emit_method, 1, state);
    const add = define_plain_method(rt, prototype, "addListener", add_listener_method, 2, state);
    node_shared.define_data(rt, prototype, "on", add, attribute.default_data);
    _ = define_plain_method(rt, prototype, "prependListener", prepend_listener_method, 2, state);
    _ = define_plain_method(rt, prototype, "once", once_method, 2, state);
    _ = define_plain_method(
        rt,
        prototype,
        "prependOnceListener",
        prepend_once_listener_method,
        2,
        state,
    );
    const remove = define_plain_method(
        rt,
        prototype,
        "removeListener",
        remove_listener_method,
        2,
        state,
    );
    node_shared.define_data(rt, prototype, "off", remove, attribute.default_data);
    _ = define_plain_method(
        rt,
        prototype,
        "removeAllListeners",
        remove_all_listeners_method,
        1,
        state,
    );
    _ = define_plain_method(rt, prototype, "listeners", listeners_method, 1, state);
    _ = define_plain_method(rt, prototype, "rawListeners", raw_listeners_method, 1, state);
    _ = define_plain_method(rt, prototype, "listenerCount", listener_count_method, 2, state);
    _ = define_plain_method(rt, prototype, "eventNames", event_names_method, 0, state);
    assert(value_module.is_object(emitter));
    return emitter;
}

//
// Makes the helper functions the module exports, as plain constructible functions
// with the names and lengths the JavaScript declarations gave them, except once,
// which keeps an async function's prototype, name and length and no prototype of its
// own. Each is kept in the shared state under its export name.
//
pub fn create_helpers(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const get_listeners = node_shared.make_plain_function(
        rt,
        get_event_listeners_body,
        "getEventListeners",
        2,
        state,
    );
    node_shared.state_set(rt, state, "getEventListeners", get_listeners);
    const count = node_shared.make_plain_function(
        rt,
        listener_count_body,
        "listenerCount",
        2,
        state,
    );
    node_shared.state_set(rt, state, "listenerCount", count);
    const get_maximum = node_shared.make_plain_function(
        rt,
        get_max_listeners_body,
        "getMaxListeners",
        1,
        state,
    );
    node_shared.state_set(rt, state, "getMaxListeners", get_maximum);
    const set_maximum = node_shared.make_plain_function(
        rt,
        set_max_listeners_body,
        "setMaxListeners",
        0,
        state,
    );
    node_shared.state_set(rt, state, "setMaxListeners", set_maximum);
    const once = make_async_function(rt, once_body, "once", 2, state);
    node_shared.state_set(rt, state, "once", once);
    const on = node_shared.make_plain_function(rt, on_body, "on", 2, state);
    node_shared.state_set(rt, state, "on", on);
    const add_abort = node_shared.make_plain_function(
        rt,
        add_abort_listener_body,
        "addAbortListener",
        2,
        state,
    );
    node_shared.state_set(rt, state, "addAbortListener", add_abort);
    assert(value_module.is_object(once));
}

//
// Assigns the properties node puts on the EventEmitter constructor itself, in the
// JavaScript module's order, each writable, enumerable and configurable as an
// assignment makes it.
//
pub fn assign_statics(rt: *Runtime, state: Value, emitter: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(emitter));
    node_shared.define_data(rt, emitter, "EventEmitter", emitter, attribute.default_data);
    const false_value = value_module.false_value;
    node_shared.define_data(rt, emitter, "usingDomains", false_value, attribute.default_data);
    const rejection = try node_shared.state_get(rt, state, "kRejection");
    node_shared.define_data(
        rt,
        emitter,
        "captureRejectionSymbol",
        rejection,
        attribute.default_data,
    );
    const async_emitter = try node_shared.state_get(rt, state, "EventEmitterAsyncResource");
    node_shared.define_data(
        rt,
        emitter,
        "EventEmitterAsyncResource",
        async_emitter,
        attribute.default_data,
    );
    const monitor = try node_shared.state_get(rt, state, "errorMonitor");
    node_shared.define_data(rt, emitter, "errorMonitor", monitor, attribute.default_data);
    const names = [_][]const u8{
        "once", "on", "getEventListeners", "listenerCount",
        "getMaxListeners", "setMaxListeners", "addAbortListener",
    };
    for (names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value_module.is_object(value));
        node_shared.define_data(rt, emitter, name, value, attribute.default_data);
    }
}

//
// Makes the EventEmitterAsyncResource class and the
// EventEmitterReferencingAsyncResource class its instances hold, keeping both
// in the shared state. The resource class is node:async_hooks' AsyncResource
// from the dependency; the unit tests, which make the state without the
// dependency, get one made here with the state's validators.
//
pub fn create_async_emitter(rt: *Runtime, state: Value, emitter: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(emitter));
    var resource_class = try node_shared.state_get(rt, state, "AsyncResource");
    if (resource_class == undefined_value) {
        resource_class = try make_test_resource_class(rt, state);
        node_shared.state_set(rt, state, "AsyncResource", resource_class);
    }
    const referencing = try create_referencing_class(rt, state, resource_class);
    node_shared.state_set(rt, state, "EventEmitterReferencingAsyncResource", referencing);
    const emitter_prototype = try node_shared.property(rt, emitter, "prototype");
    const prototype = object.create_object(rt, emitter_prototype);
    const class = node_shared.create_class(
        rt,
        async_emitter_constructor,
        "EventEmitterAsyncResource",
        0,
        prototype,
        emitter,
        state,
    );
    _ = node_shared.define_method_on(rt, prototype, "emit", async_emitter_emit, 1, state, false);
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "emitDestroy",
        async_emitter_emit_destroy,
        0,
        state,
        false,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "asyncId",
        async_emitter_async_id,
        null,
        state,
        false,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "triggerAsyncId",
        async_emitter_trigger_id,
        null,
        state,
        false,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "asyncResource",
        async_emitter_resource,
        null,
        state,
        false,
    );
    node_shared.state_set(rt, state, "EventEmitterAsyncResource", class);
    assert(value_module.is_object(class));
}

//
// Makes an AsyncResource class for the unit tests, with the validators the
// events state holds substituting for node:internal/errors' exports.
//
pub fn make_test_resource_class(rt: *Runtime, state: Value) Thrown!Value {
    const hooks_state = try node_async_hooks.make_empty_module_state(rt);
    const names = [_][]const u8{
        "validateFunction", "validateObject", "validateString",
        "ERR_INVALID_THIS", "ERR_INVALID_ARG_TYPE",
    };
    for (names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        node_shared.state_set(rt, hooks_state, name, value);
    }
    const class = node_async_hooks.create_resource_class(rt, hooks_state);
    node_shared.state_set(rt, hooks_state, "AsyncResource", class);
    assert(value_module.is_object(class));
    return class;
}

//
// Makes the EventEmitterReferencingAsyncResource class, which extends
// AsyncResource and holds the emitter it was made for.
//
pub fn create_referencing_class(rt: *Runtime, state: Value, resource_class: Value) Thrown!Value {
    assert(value_module.is_object(resource_class));
    const resource_prototype = try node_shared.property(rt, resource_class, "prototype");
    const prototype = object.create_object(rt, resource_prototype);
    const class = node_shared.create_class(
        rt,
        referencing_constructor,
        "EventEmitterReferencingAsyncResource",
        3,
        prototype,
        resource_class,
        state,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "eventEmitter",
        referencing_event_emitter,
        null,
        state,
        false,
    );
    assert(value_module.is_object(class));
    return class;
}

//
// Returns the state object the WeakMap named `map_name` holds for `this`, or
// throws the private member TypeError for `member`, as node's private field
// read does.
//
pub fn private_state(
    rt: *Runtime,
    state: Value,
    map_name: []const u8,
    this: Value,
    member: []const u8,
) Thrown!Value {
    assert(map_name.len > 0);
    assert(member.len > 0);
    if (value_module.is_object(this)) {
        const map = try node_shared.state_get(rt, state, map_name);
        const held = try node_shared.call_weak_map(rt, map, "get", &.{this});
        if (held != undefined_value) {
            assert(value_module.is_object(held));
            return held;
        }
    }
    return node_async_hooks.throw_private_member(rt, this, member);
}

//
// The EventEmitterReferencingAsyncResource constructor: an AsyncResource of
// the given type and options, holding the emitter it references.
//
pub fn referencing_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(
        rt,
        call,
        "EventEmitterReferencingAsyncResource",
    );
    const state = node_shared.state_of(call);
    const resource_class = try node_shared.state_get(rt, state, "AsyncResource");
    const instance = try function.construct(
        rt,
        resource_class,
        &.{ argument(call, 1), argument(call, 2) },
        call.new_target,
    );
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "eventEmitter", argument(call, 0));
    const map = try node_shared.state_get(rt, state, "referencingStates");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    return instance;
}

//
// The eventEmitter getter of EventEmitterReferencingAsyncResource.prototype.
//
pub fn referencing_event_emitter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try private_state(rt, state, "referencingStates", call.this, "#eventEmitter");
    return node_shared.state_get(rt, held, "eventEmitter");
}

//
// The EventEmitterAsyncResource constructor: options.name must be a string,
// the emitter is set up as an EventEmitter with the options, and a referencing
// resource of that name is made with the options' triggerAsyncId and
// requireManualDestroy, as node's constructor does.
//
pub fn async_emitter_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "EventEmitterAsyncResource");
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    const name = try optional_named(rt, options, "name");
    try call_validator(
        rt,
        state,
        "validateString",
        &.{ name, node_shared.text_value(rt, "options.name") },
    );
    const prototype = try node_shared.prototype_from_new_target(
        rt,
        call,
        try node_shared.property(rt, call.callee, "prototype"),
    );
    const instance = object.create_object(rt, prototype);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const init = try get_named(rt, emitter, "init");
    _ = try node_shared.call_method(rt, init, "call", &.{ instance, options });
    const given_name = try get_named(rt, options, "name");
    const trigger = try get_named(rt, options, "triggerAsyncId");
    const manual = try get_named(rt, options, "requireManualDestroy");
    const resource_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        resource_options,
        "triggerAsyncId",
        trigger,
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        resource_options,
        "requireManualDestroy",
        manual,
        attribute.default_data,
    );
    const referencing = try node_shared.state_get(
        rt,
        state,
        "EventEmitterReferencingAsyncResource",
    );
    const resource = try function.construct(
        rt,
        referencing,
        &.{ instance, given_name, resource_options },
        referencing,
    );
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "asyncResource", resource);
    const map = try node_shared.state_get(rt, state, "asyncEmitterStates");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    return instance;
}

//
// Returns the async resource of an EventEmitterAsyncResource instance.
//
pub fn async_emitter_held_resource(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try private_state(rt, state, "asyncEmitterStates", call.this, "#asyncResource");
    return node_shared.state_get(rt, held, "asyncResource");
}

//
// EventEmitterAsyncResource.prototype.emit: emits in the resource's scope, so
// listeners run with the resource's async id and the context it captured.
//
pub fn async_emitter_emit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const resource = try async_emitter_held_resource(rt, call);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try get_named(rt, emitter, "prototype");
    const emit = try get_named(rt, prototype, "emit");
    const run_in_scope = try get_named(rt, resource, "runInAsyncScope");
    var arguments: std.ArrayList(Value) = .empty;
    defer arguments.deinit(runtime_state.system_allocator(rt));
    arguments.append(runtime_state.system_allocator(rt), emit) catch {
        return error.Thrown;
    };
    arguments.append(runtime_state.system_allocator(rt), call.this) catch {
        return error.Thrown;
    };
    for (call.arguments) |value| {
        arguments.append(runtime_state.system_allocator(rt), value) catch {
            return error.Thrown;
        };
    }
    return function.call(rt, run_in_scope, resource, arguments.items);
}

//
// EventEmitterAsyncResource.prototype.emitDestroy: destroys the resource and
// gives undefined, as node's does.
//
pub fn async_emitter_emit_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const resource = try async_emitter_held_resource(rt, call);
    _ = try node_shared.call_method(rt, resource, "emitDestroy", &.{});
    return undefined_value;
}

//
// The asyncId getter of EventEmitterAsyncResource.prototype.
//
pub fn async_emitter_async_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const resource = try async_emitter_held_resource(rt, call);
    return node_shared.call_method(rt, resource, "asyncId", &.{});
}

//
// The triggerAsyncId getter of EventEmitterAsyncResource.prototype.
//
pub fn async_emitter_trigger_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const resource = try async_emitter_held_resource(rt, call);
    return node_shared.call_method(rt, resource, "triggerAsyncId", &.{});
}

//
// The asyncResource getter of EventEmitterAsyncResource.prototype.
//
pub fn async_emitter_resource(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return async_emitter_held_resource(rt, call);
}

//
// Defines a plain constructible function named `name` on `target` as a writable,
// enumerable and configurable property, as assigning a function expression does, and
// returns the function.
//
pub fn define_plain_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    assert(value_module.is_object(state));
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    node_shared.define_data(rt, target, name, made, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines an enumerable and configurable accessor named `name` on `target`, with a
// getter and setter named as an object literal names them and holding the shared
// state in their first slots, as Object.defineProperties did in the JavaScript
// module.
//
pub fn define_accessor(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
    comptime setter: define.NativeBody,
    state: Value,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    assert(value_module.is_object(state));
    const key = define.key_of(rt, name);
    const getter_name = define.accessor_name(rt, key, "get ");
    const getter_function = define.create_function(rt, getter, getter_name, 0);
    define.slots_of(getter_function)[0] = state;
    const setter_name = define.accessor_name(rt, key, "set ");
    const setter_function = define.create_function(rt, setter, setter_name, 1);
    define.slots_of(setter_function)[0] = state;
    const attributes = attribute.enumerable | attribute.configurable;
    object.define_accessor_with_attributes(
        rt,
        target,
        key,
        getter_function,
        setter_function,
        attributes,
    );
    assert(define.slots_of(getter_function)[0] == state);
    assert(define.slots_of(setter_function)[0] == state);
}

//
// Makes a function with an async function's prototype, name and length and no
// prototype of its own, holding `state` in its first slot, for the once helper the
// JavaScript module declared async. Its body gives a promise for every outcome, as
// an async function's body does.
//
pub fn make_async_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const prototype = runtime_state.intrinsic(rt, .async_function_prototype);
    const options: function.NativeOptions = .{
        .prototype = prototype,
    };
    const code = define.native_code(body);
    const name_key = define.key_of(rt, name);
    const made = function.create_native_function(rt, code, name_key, length, options);
    define.slots_of(made)[0] = state;
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Makes a function holding `held` in its first slot, as a closure in the JavaScript
// module held its variables. It is not constructible and has no prototype, as an
// arrow function or a method is.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(value_module.is_object(held));
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = held;
    assert(define.slots_of(made)[0] == held);
    return made;
}

//
// Makes a plain constructible function holding `held` in its first slot, as a
// function declaration inside another function held its variables and kept its own
// prototype.
//
pub fn make_plain_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(held));
    const made = node_shared.make_plain_function(rt, body, name, length, held);
    assert(define.slots_of(made)[0] == held);
    return made;
}

//
// Returns the `this` a plain function body runs with: the object a `new` call made,
// or the call's own `this` for a plain call.
//
pub fn effective_this(made: Value, this: Value) Value {
    if (made != undefined_value) {
        assert(value_module.is_object(made));
        return made;
    }
    return this;
}

//
// Returns property `key` of `target`, as reading it in JavaScript does, throwing for
// undefined and null and reading a primitive through its prototype.
//
pub fn get_key(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    assert(object.is_property_key(key));
    return conversions.get_value_property(rt, target, key);
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn get_named(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    return node_shared.property(rt, target, name);
}

//
// Returns the symbol-keyed property the shared state keeps the symbol for under
// `symbol_name`, read from `target` as the JavaScript read it.
//
pub fn get_symbol(rt: *Runtime, state: Value, target: Value, symbol_name: []const u8) Thrown!Value {
    assert(symbol_name.len > 0);
    assert(value_module.is_object(state));
    const key = try node_shared.state_get(rt, state, symbol_name);
    assert(value_module.is_symbol(key));
    return get_key(rt, target, key);
}

//
// Assigns `value` to property `key` of `target`, as an assignment in strict code
// does: a setter runs, a failed assignment throws, and a primitive target throws
// through its wrapper.
//
pub fn set_key(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    assert(object.is_property_key(key));
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
    }
    if (value_module.is_object(target)) {
        try object.set_property(rt, target, key, value);
        return;
    }
    const wrapper = try conversions.to_object(rt, target);
    const succeeded = try object.set(rt, wrapper, key, value, target);
    if (!succeeded) {
        return errors.throw_read_only_assignment(rt, key, target);
    }
}

//
// Assigns `value` to property `name` of `target`, as an assignment in JavaScript
// does.
//
pub fn set_named(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    try set_key(rt, target, define.key_of(rt, name), value);
}

//
// Assigns `value` to the symbol-keyed property the shared state keeps the symbol for
// under `symbol_name`, on `target`, as the JavaScript assigned it.
//
pub fn set_symbol(
    rt: *Runtime,
    state: Value,
    target: Value,
    symbol_name: []const u8,
    value: Value,
) Thrown!void {
    assert(symbol_name.len > 0);
    assert(value_module.is_object(state));
    const key = try node_shared.state_get(rt, state, symbol_name);
    assert(value_module.is_symbol(key));
    try set_key(rt, target, key, value);
}

//
// Deletes property `key` of `target`, as `delete` in strict code does, throwing when
// the property cannot be deleted.
//
pub fn delete_key(rt: *Runtime, target: Value, key: Value) Thrown!void {
    assert(object.is_property_key(key));
    const wrapper = try conversions.to_object(rt, target);
    const deleted = try object.delete(rt, wrapper, key);
    if (!deleted) {
        return errors.throw_type_error_key(rt, "Cannot delete property '", key, "'");
    }
}

//
// Returns property `name` of `target`, or undefined when `target` is undefined or
// null, as an optional chain read does.
//
pub fn optional_named(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (value_module.is_nullish(target)) {
        return undefined_value;
    }
    return get_named(rt, target, name);
}

//
// Returns whether property `name` of `target` is a function, reading it through an
// optional chain so undefined and null give false, as a typeof check on an optional
// chain does.
//
pub fn optional_is_function(rt: *Runtime, target: Value, name: []const u8) Thrown!bool {
    assert(name.len > 0);
    const value = try optional_named(rt, target, name);
    return node_shared.is_function_value(rt, value);
}

//
// Returns whether property `name` of `target` is a function, throwing for undefined
// and null as reading the property does.
//
pub fn named_is_function(rt: *Runtime, target: Value, name: []const u8) Thrown!bool {
    assert(name.len > 0);
    const value = try get_named(rt, target, name);
    return node_shared.is_function_value(rt, value);
}

//
// Calls the validator the shared state holds under `name` with `arguments` and no
// `this`, as the JavaScript called the function it imported from
// node:internal/errors.
//
pub fn call_validator(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const validator = try node_shared.state_get(rt, state, name);
    _ = try function.call(rt, validator, undefined_value, arguments);
}

//
// Throws the ERR_INVALID_ARG_TYPE error for argument `name`, which had to be
// `expected` and was `received`, as the JavaScript threw a new one.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: Value,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const name_value = node_shared.text_value(rt, name);
    return node_shared.throw_node_error(rt, constructor, &.{ name_value, expected, received });
}

//
// Makes an array of the strings in `names`, as an array literal of them did for an
// error constructor's expected-types argument.
//
pub fn text_array(rt: *Runtime, names: []const []const u8) Thrown!Value {
    assert(names.len > 0);
    const made = node_shared.make_array(rt);
    for (names) |name| {
        assert(name.len > 0);
        _ = try node_shared.array_push(rt, made, node_shared.text_value(rt, name));
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Makes an array holding `values`, as a rest parameter or an array literal held
// them, each element writable, enumerable and configurable.
//
pub fn array_of(rt: *Runtime, values: []const Value) Thrown!Value {
    // A rest parameter defines its elements, so a setter on Array.prototype is never run.
    const made = array.create_array_from(rt, values);
    assert(value_module.is_object(made));
    assert(try node_shared.array_length(rt, made) == values.len);
    return made;
}

//
// Makes the iterator result object { value, done } the async iterator helpers give,
// with both properties writable, enumerable and configurable in that order.
//
pub fn iterator_result(rt: *Runtime, value: Value, done: bool) Value {
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "value", value, attribute.default_data);
    var done_value = value_module.false_value;
    if (done) {
        done_value = value_module.true_value;
    }
    node_shared.define_data(rt, made, "done", done_value, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a promise resolved with `value`, through the global Promise read at call
// time as the JavaScript read it.
//
pub fn promise_resolve(rt: *Runtime, value: Value) Thrown!Value {
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try node_shared.call_method(rt, promise_global, "resolve", &.{value});
    return made;
}

//
// Returns a promise rejected with `reason`, through the global Promise read at call
// time as the JavaScript read it.
//
pub fn promise_reject(rt: *Runtime, reason: Value) Thrown!Value {
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try node_shared.call_method(rt, promise_global, "reject", &.{reason});
    return made;
}

//
// Makes a promise with the global Promise constructor read at call time, running
// `executor` with its resolve and reject functions, as `new Promise(executor)` did.
//
pub fn promise_construct(rt: *Runtime, executor: Value) Thrown!Value {
    assert(value_module.is_object(executor));
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try function.construct(rt, promise_global, &.{executor}, promise_global);
    return made;
}

//
// Returns the own keys of `target`, through Reflect.ownKeys read from the global
// Reflect at call time as the JavaScript read it.
//
pub fn reflect_own_keys(rt: *Runtime, target: Value) Thrown!Value {
    const reflect = try node_shared.read_global(rt, "Reflect");
    const keys = try node_shared.call_method(rt, reflect, "ownKeys", &.{target});
    return keys;
}

//
// Returns whether `value` is an array, through Array.isArray read from the global
// Array at call time as the JavaScript read it.
//
pub fn is_array_value(rt: *Runtime, value: Value) Thrown!bool {
    const array_global = try node_shared.read_global(rt, "Array");
    const result = try node_shared.call_method(rt, array_global, "isArray", &.{value});
    return conversions.to_boolean(result);
}

//
// Returns the property key the global Symbol holds under `name`, converted as a
// computed property key converts it, for the Symbol.asyncIterator and Symbol.dispose
// methods the JavaScript defined by computed key.
//
pub fn global_symbol_key(rt: *Runtime, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const value = try get_named(rt, symbol_global, name);
    const key = try conversions.to_property_key(rt, value);
    assert(object.is_property_key(key));
    return key;
}

//
// Defines a method keyed by `key` on `target` as a writable, enumerable and
// configurable property, as a computed method in an object literal defines it, with
// `name` as its function name and `held` in its first slot.
//
pub fn define_keyed_method(
    rt: *Runtime,
    target: Value,
    key: Value,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    assert(value_module.is_object(held));
    const made = make_closure(rt, body, name, length, held);
    object.define_property_with_attributes(rt, target, key, made, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes an AbortError with the reason of `signal` as its cause, as the helpers throw
// or reject with when a signal has aborted. A missing signal gives an undefined
// cause, as an optional chain read of its reason did.
//
pub fn make_abort_error(rt: *Runtime, state: Value, signal: Value) Thrown!Value {
    assert(value_module.is_object(state));
    var cause = undefined_value;
    if (!value_module.is_nullish(signal)) {
        cause = try get_named(rt, signal, "reason");
    }
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "cause", cause, attribute.default_data);
    const constructor = try node_shared.state_get(rt, state, "AbortError");
    const made = try node_shared.make_node_error(rt, constructor, &.{ undefined_value, options });
    assert(value_module.is_object(made));
    return made;
}

//
// Records `value` as the module's default maximum number of listeners and writes it
// through to the defaultMaxListeners export cell once the module has evaluated, so
// an import of the binding reads the current setting as the live binding did.
//
pub fn update_default_max_listeners(rt: *Runtime, state: Value, value: Value) Thrown!void {
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "defaultMaxListeners", value);
    const index_value = try node_shared.state_get(rt, state, "moduleIndex");
    if (index_value == undefined_value) {
        return;
    }
    assert(value_module.is_number(index_value));
    const node_modules = @import("node-modules.zig");
    const index: u64 = @intFromFloat(value_module.to_number_unchecked(index_value));
    const cell = try node_modules.export_cell(rt, index, "defaultMaxListeners");
    if (cell.* != value_module.empty_value) {
        cell.* = value;
    }
    assert(try node_shared.state_get(rt, state, "defaultMaxListeners") == value);
}

//
// _getMaxListeners(that): that._maxListeners, or EventEmitter.defaultMaxListeners when it
// is undefined, reading _maxListeners twice as node's does.
//
pub fn get_max_listeners_of(rt: *Runtime, state: Value, that: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if ((try get_named(rt, that, "_maxListeners")) == undefined_value) {
        return get_named(rt, try node_shared.state_get(rt, state, "EventEmitter"), "defaultMaxListeners");
    }
    return get_named(rt, that, "_maxListeners");
}

//
// Checks `listener` is a function, through validateFunction from
// node:internal/errors, as every method that takes a listener did.
//
pub fn check_listener(rt: *Runtime, state: Value, listener: Value) Thrown!void {
    assert(value_module.is_object(state));
    const name = node_shared.text_value(rt, "listener");
    try call_validator(rt, state, "validateFunction", &.{ listener, name });
}

//
// Collects the values `iterable` yields into `values`, as spreading it into a call
// did, closing its iterator when collecting throws.
//
pub fn collect_iterable(rt: *Runtime, iterable: Value, values: *std.ArrayList(Value)) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    const record = try iteration.get_iterator(rt, iterable, false);
    while (true) {
        const value = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (value == value_module.empty_value) {
            return;
        }
        values.append(gpa, value) catch {
            iteration.close_on_throw(rt, record);
            return errors.throw_range_error(rt, "Out of memory");
        };
    }
}

//
// EventEmitter(options): sets the emitter up through the constructor's current init
// property called on `this`, as the JavaScript function did, so a subclass written
// as a function can call it on itself and a replaced init runs instead. A `new` call
// gives the object made from new.target's prototype unless init returns an object.
//
pub fn event_emitter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const init = try get_named(rt, emitter, "init");
    const result = try node_shared.call_method(rt, init, "call", &.{ this, argument(call, 0) });
    return node_shared.finish_construct(made, result);
}

//
// init(options): gives `this` a fresh null-prototype _events object and a zero count
// when it has none of its own, marking whether the events object came from a
// prototype, keeps its _maxListeners or undefined, and sets whether it captures
// rejections from the options or from the prototype. It is the constructor's own
// property and the module's init export.
//
pub fn init_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const options = argument(call, 0);
    var fresh = false;
    const events = try get_named(rt, this, "_events");
    if (events == undefined_value) {
        fresh = true;
    } else {
        const again = try get_named(rt, this, "_events");
        const object_global = try node_shared.read_global(rt, "Object");
        const method = "getPrototypeOf";
        const prototype = try node_shared.call_method(rt, object_global, method, &.{this});
        const inherited = try get_named(rt, prototype, "_events");
        if (again == inherited) {
            fresh = true;
        }
    }
    const marked_name = "kShapeMode";
    if (fresh) {
        const empty = object.create_object(rt, value_module.null_value);
        try set_named(rt, this, "_events", empty);
        try set_named(rt, this, "_eventsCount", value_module.from_number(0));
        try set_symbol(rt, state, this, marked_name, value_module.false_value);
    } else {
        try set_symbol(rt, state, this, marked_name, value_module.true_value);
    }
    const most = try get_named(rt, this, "_maxListeners");
    var kept = most;
    if (!conversions.to_boolean(most)) {
        kept = undefined_value;
    }
    try set_named(rt, this, "_maxListeners", kept);
    const capture_option = try optional_named(rt, options, "captureRejections");
    if (conversions.to_boolean(capture_option)) {
        const given = try get_named(rt, options, "captureRejections");
        const name = node_shared.text_value(rt, "options.captureRejections");
        try call_validator(rt, state, "validateBoolean", &.{ given, name });
        const again = try get_named(rt, options, "captureRejections");
        const boolean_global = try node_shared.read_global(rt, "Boolean");
        const converted = try function.call(rt, boolean_global, undefined_value, &.{again});
        try set_symbol(rt, state, this, "kCapture", converted);
    } else {
        const emitter = try node_shared.state_get(rt, state, "EventEmitter");
        const prototype = try get_named(rt, emitter, "prototype");
        const inherited = try get_symbol(rt, state, prototype, "kCapture");
        try set_symbol(rt, state, this, "kCapture", inherited);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns whether new emitters capture rejections by default, the module setting
// behind EventEmitter.captureRejections.
//
pub fn capture_rejections_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const value = try node_shared.state_get(rt, state, "captureRejectionsDefault");
    assert(value_module.is_boolean(value));
    return value;
}

//
// Sets whether new emitters capture rejections by default, validating the value as
// a boolean and putting it on the prototype, as the accessor in the JavaScript
// module did.
//
pub fn capture_rejections_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = node_shared.text_value(rt, "EventEmitter.captureRejections");
    try call_validator(rt, state, "validateBoolean", &.{ value, name });
    node_shared.state_set(rt, state, "captureRejectionsDefault", value);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try get_named(rt, emitter, "prototype");
    try set_symbol(rt, state, prototype, "kCapture", value);
    return undefined_value;
}

//
// Returns the module's default maximum number of listeners, behind
// EventEmitter.defaultMaxListeners.
//
pub fn default_max_listeners_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const value = try node_shared.state_get(rt, state, "defaultMaxListeners");
    assert(value != value_module.empty_value);
    return value;
}

//
// Sets the module's default maximum number of listeners, validating it as a number
// of at least zero and writing it through to the export binding.
//
pub fn default_max_listeners_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = node_shared.text_value(rt, "defaultMaxListeners");
    const zero = value_module.from_number(0);
    try call_validator(rt, state, "validateNumber", &.{ value, name, zero });
    try update_default_max_listeners(rt, state, value);
    return undefined_value;
}

//
// Watches the promise-like `result` a listener returned when `that` captures
// rejections: a rejection queues a microtask that gives the reason to the emitter's
// rejection handler or its "error" event, and a `then` that throws when read or
// called emits "error" with what it threw.
//
pub fn add_catch(
    rt: *Runtime,
    state: Value,
    that: Value,
    result: Value,
    event_type: Value,
    args: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(args));
    const capture = try get_symbol(rt, state, that, "kCapture");
    if (!conversions.to_boolean(capture)) {
        return;
    }
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "emitter", that);
    node_shared.state_set(rt, held, "type", event_type);
    node_shared.state_set(rt, held, "args", args);
    const outcome = watch_result(rt, held, result);
    if (outcome) |_| {
        return;
    } else |_| {
        const thrown = promise.take_exception(rt);
        const error_name = node_shared.text_value(rt, "error");
        _ = try node_shared.call_method(rt, that, "emit", &.{ error_name, thrown });
    }
}

//
// Calls the `then` of `result` with no fulfilment handler and the rejection handler
// the held state makes, when `then` is a function, throwing what reading or calling
// it threw for add_catch to emit as "error".
//
pub fn watch_result(rt: *Runtime, held: Value, result: Value) Thrown!void {
    assert(value_module.is_object(held));
    const then = try get_named(rt, result, "then");
    if (!node_shared.is_function_value(rt, then)) {
        return;
    }
    const handler = make_closure(rt, rejection_handler, "", 1, held);
    _ = try node_shared.call_method(rt, then, "call", &.{ result, undefined_value, handler });
}

//
// Queues the microtask that gives a captured rejection reason to the emitter, as
// the rejection handler add_catch gave the promise did.
//
pub fn rejection_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    node_shared.state_set(rt, held, "reason", argument(call, 0));
    const queue_microtask = try node_shared.read_global(rt, "queueMicrotask");
    const queued = make_closure(rt, queued_rejection, "", 0, held);
    _ = try function.call(rt, queue_microtask, undefined_value, &.{queued});
    return undefined_value;
}

//
// Gives the captured rejection reason held in the closure to the emitter, from the
// microtask rejection_handler queued.
//
pub fn queued_rejection(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const state = try node_shared.state_get(rt, held, "moduleState");
    const emitter = try node_shared.state_get(rt, held, "emitter");
    const reason = try node_shared.state_get(rt, held, "reason");
    const event_type = try node_shared.state_get(rt, held, "type");
    const args = try node_shared.state_get(rt, held, "args");
    try emit_unhandled_rejection(rt, state, emitter, reason, event_type, args);
    return undefined_value;
}

//
// Gives a captured rejection `reason` to the emitter's
// Symbol.for("nodejs.rejection") method with the event type and arguments when it
// has one, and otherwise emits "error" with capturing turned off while it runs and
// restored after, even when the emit throws.
//
pub fn emit_unhandled_rejection(
    rt: *Runtime,
    state: Value,
    emitter: Value,
    reason: Value,
    event_type: Value,
    args: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(args));
    const handler = try get_symbol(rt, state, emitter, "kRejection");
    if (node_shared.is_function_value(rt, handler)) {
        const gpa = runtime_state.system_allocator(rt);
        var values: std.ArrayList(Value) = .empty;
        defer values.deinit(gpa);
        values.append(gpa, reason) catch {
            return errors.throw_range_error(rt, "Out of memory");
        };
        values.append(gpa, event_type) catch {
            return errors.throw_range_error(rt, "Out of memory");
        };
        try collect_iterable(rt, args, &values);
        _ = try function.call(rt, handler, emitter, values.items);
        return;
    }
    const previous = try get_symbol(rt, state, emitter, "kCapture");
    const outcome = emit_error_without_capture(rt, state, emitter, reason);
    if (outcome) |_| {
        try set_symbol(rt, state, emitter, "kCapture", previous);
        return;
    } else |_| {
        const thrown = promise.take_exception(rt);
        try set_symbol(rt, state, emitter, "kCapture", previous);
        return runtime_state.throw_value(rt, thrown);
    }
}

//
// Emits "error" with `reason` on `emitter` with capturing turned off first, for
// emit_unhandled_rejection to restore capturing around.
//
pub fn emit_error_without_capture(
    rt: *Runtime,
    state: Value,
    emitter: Value,
    reason: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    try set_symbol(rt, state, emitter, "kCapture", value_module.false_value);
    const error_name = node_shared.text_value(rt, "error");
    _ = try node_shared.call_method(rt, emitter, "emit", &.{ error_name, reason });
}

//
// setMaxListeners(n): sets the most listeners this emitter takes before node warns,
// validating `n` as a number of at least zero, and returns the emitter.
//
pub fn set_max_listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const count = argument(call, 0);
    const name = node_shared.text_value(rt, "setMaxListeners");
    const zero = value_module.from_number(0);
    try call_validator(rt, state, "validateNumber", &.{ count, name, zero });
    try set_named(rt, this, "_maxListeners", count);
    return node_shared.finish_construct(made, this);
}

//
// getMaxListeners(): returns the most listeners this emitter takes before node
// warns, its own setting or the module default.
//
pub fn get_max_listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const most = try get_max_listeners_of(rt, state, this);
    return node_shared.finish_construct(made, most);
}

//
// EventEmitter.prototype.emit(type, ...args): runs the listeners of `type` with the
// arguments and returns whether there were any. An 'error' event first emits
// kErrorMonitor with the same arguments, and with no 'error' listener throws
// getUnhandledErrorException's error. A listener array is counted as emitting in
// handler[kEmitting] while its listeners run, read live, so a listener added or taken off
// meanwhile goes to a copy (ensureMutableListenerArray) and this emit does not see it.
// A listener's promise-like result goes to addCatch.
//
pub fn emit_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const event_type = argument(call, 0);
    var rest: []const Value = &.{};
    if (call.arguments.len > 1) {
        rest = call.arguments[1..];
    }
    const args = try array_of(rt, rest);
    var do_error = operators.strictly_equal(rt, event_type, node_shared.text_value(rt, "error"));
    const events = try get_named(rt, this, "_events");
    if (events != undefined_value) {
        if (do_error and (try get_symbol(rt, state, events, "errorMonitor")) != undefined_value) {
            try emit_spread(rt, this, try node_shared.state_get(rt, state, "errorMonitor"), args);
        }
        // doError &&= events.error === undefined;
        if (do_error) {
            do_error = (try get_named(rt, events, "error")) == undefined_value;
        }
    } else if (!do_error) {
        return node_shared.finish_construct(made, value_module.false_value);
    }
    if (do_error) {
        const er = try get_unhandled_error_exception(rt, state, this, rest);
        return runtime_state.throw_value(rt, er); // Unhandled 'error' event
    }
    const handler = try get_key(rt, events, try conversions.to_property_key(rt, event_type));
    if (handler == undefined_value) {
        return node_shared.finish_construct(made, value_module.false_value);
    }
    if (node_shared.is_function_value(rt, handler)) {
        const result = try function.call(rt, handler, this, rest);
        if (result != undefined_value and result != value_module.null_value) {
            try add_catch(rt, state, this, result, event_type, args);
        }
    } else {
        try set_symbol(rt, state, handler, "kEmitting", try operators.step_numeric(rt, try get_symbol(rt, state, handler, "kEmitting"), 1));
        const outcome = emit_each(rt, state, this, handler, event_type, rest, args);
        // finally { handler[kEmitting]--; }
        var thrown: ?Value = null;
        if (outcome) |_| {} else |_| {
            thrown = promise.take_exception(rt);
        }
        try set_symbol(rt, state, handler, "kEmitting", try operators.step_numeric(rt, try get_symbol(rt, state, handler, "kEmitting"), -1));
        if (thrown) |value| {
            return runtime_state.throw_value(rt, value);
        }
    }
    return node_shared.finish_construct(made, value_module.true_value);
}

//
// The loop of emit over a listener array: `for (let i = 0; i < handler.length; ++i)`, each
// listener read and called with ReflectApply as the loop reaches it.
//
pub fn emit_each(
    rt: *Runtime,
    state: Value,
    this: Value,
    handler: Value,
    event_type: Value,
    rest: []const Value,
    args: Value,
) Thrown!void {
    var index: f64 = 0;
    while (try operators.compare(rt, .less, value_module.from_number(index), try get_named(rt, handler, "length"))) : (index += 1) {
        const listener = try get_key(rt, handler, try conversions.to_property_key(rt, value_module.from_number(index)));
        const result = try function.call(rt, listener, this, rest);
        if (result != undefined_value and result != value_module.null_value) {
            try add_catch(rt, state, this, result, event_type, args);
        }
    }
}

//
// Emits `type` on `emitter` with the arguments in `args` spread into the call,
// through the emitter's own emit method, as `this.emit(kErrorMonitor, ...args)` does.
//
pub fn emit_spread(rt: *Runtime, emitter: Value, event_type: Value, args: Value) Thrown!void {
    assert(value_module.is_object(args));
    const gpa = runtime_state.system_allocator(rt);
    var values: std.ArrayList(Value) = .empty;
    defer values.deinit(gpa);
    values.append(gpa, event_type) catch {
        return errors.throw_range_error(rt, "Out of memory");
    };
    try collect_iterable(rt, args, &values);
    _ = try node_shared.call_method(rt, emitter, "emit", values.items);
}

//
// getUnhandledErrorException(ee, args): an Error argument itself, given a
// [kEnhanceStackBeforeInspector] function, enhanceStackTrace bound to the emitter, the
// error and a stack captured here, for the fatal exception printer; any other argument in
// an ERR_UNHANDLED_ERROR of its inspected form (or the argument itself when inspect
// throws), holding the argument as its context.
//
pub fn get_unhandled_error_exception(rt: *Runtime, state: Value, ee: Value, rest: []const Value) Thrown!Value {
    assert(value_module.is_object(state));
    var er = undefined_value;
    if (rest.len > 0) {
        er = rest[0];
    }
    if (try operators.instance_of(rt, er, runtime_state.intrinsic(rt, .error_constructor))) {
        enhance_error(rt, state, ee, er) catch {
            // Continue regardless of error.
            _ = promise.take_exception(rt);
        };
        return er;
    }
    var stringified = er;
    const inspect = try node_shared.state_get(rt, state, "inspect");
    if (function.call(rt, inspect, undefined_value, &.{er})) |value| {
        stringified = value;
    } else |_| {
        _ = promise.take_exception(rt);
        stringified = er;
    }
    const unhandled = try node_shared.make_node_error(rt, try node_shared.state_get(rt, state, "ERR_UNHANDLED_ERROR"), &.{stringified});
    try set_named(rt, unhandled, "context", er);
    return unhandled;
}

//
// The try block of getUnhandledErrorException for an Error: ErrorCaptureStackTrace(capture,
// EventEmitter.prototype.emit), then ObjectDefineProperty(er, kEnhanceStackBeforeInspector,
// { value: FunctionPrototypeBind(enhanceStackTrace, ee, er, capture), configurable: true }).
//
pub fn enhance_error(rt: *Runtime, state: Value, ee: Value, er: Value) Thrown!void {
    const error_builtins = @import("error.zig");
    const function_builtins = @import("function.zig");
    const capture = object.create_plain_object(rt);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const emit = try get_named(rt, try get_named(rt, emitter, "prototype"), "emit");
    _ = try node_shared.call_primordial(rt, error_builtins.capture_stack_trace, runtime_state.intrinsic(rt, .error_constructor), &.{ capture, emit });
    const enhance = try node_shared.state_get(rt, state, "enhanceStackTrace");
    const bound = try node_shared.call_primordial(rt, function_builtins.bind, enhance, &.{ ee, er, capture });
    var descriptor: object.PropertyDescriptor = .{
        .value = bound,
        .fields = object.descriptor_field.has_value | object.descriptor_field.has_configurable | object.descriptor_field.configurable,
    };
    const key = try node_shared.state_get(rt, state, "kEnhanceStackBeforeInspector");
    if (!value_module.is_object(er) or !try object.define_own_property(rt, er, key, &descriptor)) {
        return errors.throw_type_error_key(rt, "Cannot redefine property: ", key, "");
    }
}

//
// enhanceStackTrace(err, own), called with the emitter as this: err.stack, then
// "\nEmitted 'error' event at:\n" (naming the emitter's constructor when it is not
// EventEmitter), then the frames of `own`'s stack. node destructures `{ len, offset }`
// from identicalSequenceRange's array result, so len is undefined and the frames shared
// with err's stack are never folded; that is kept.
//
pub fn enhance_stack_trace_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const string_methods = @import("string-methods.zig");
    const array_builtins = @import("array.zig");
    const inspect_module = @import("../inspect.zig");
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const err = argument(call, 0);
    const own = argument(call, 1);
    var ctor_info = node_shared.text_value(rt, "");
    if (constructor_info(rt, this)) |info| {
        ctor_info = info;
    } else |_| {
        // Continue regardless of error.
        _ = promise.take_exception(rt);
    }
    const sep = try string.concat(rt, try string.concat(rt, node_shared.text_value(rt, "\nEmitted 'error' event"), ctor_info), node_shared.text_value(rt, " at:\n"));
    const newline = node_shared.text_value(rt, "\n");
    const one = value_module.from_number(1);
    const err_split = try node_shared.call_primordial(rt, string_methods.split, try get_named(rt, err, "stack"), &.{newline});
    const err_stack = try node_shared.call_primordial(rt, array_builtins.slice, err_split, &.{one});
    const own_split = try node_shared.call_primordial(rt, string_methods.split, try get_named(rt, own, "stack"), &.{newline});
    const own_stack = try node_shared.call_primordial(rt, array_builtins.slice, own_split, &.{one});
    const range = try inspect_module.identical_sequence_range(rt, own_stack, err_stack);
    const len = try get_named(rt, range, "len");
    const offset = try get_named(rt, range, "offset");
    if (try operators.compare(rt, .greater, len, value_module.from_number(0))) {
        const start = try operators.add(rt, offset, one);
        const count = try operators.numeric(rt, .subtract, len, value_module.from_number(2));
        _ = try node_shared.call_primordial(rt, array_builtins.splice, own_stack, &.{ start, count, node_shared.text_value(rt, "    [... lines matching original stack trace ...]") });
    }
    const joined = try node_shared.call_primordial(rt, array_builtins.join, own_stack, &.{newline});
    const head = try operators.add(rt, try get_named(rt, err, "stack"), sep);
    return node_shared.finish_construct(made, try operators.add(rt, head, joined));
}

//
// The try block of enhanceStackTrace: ` on ${name} instance` for this.constructor's name
// when it is not 'EventEmitter', and '' otherwise.
//
pub fn constructor_info(rt: *Runtime, this: Value) Thrown!Value {
    const constructor = try get_key(rt, this, runtime_state.name_value(rt, .constructor));
    const name = try get_named(rt, constructor, "name");
    if (operators.strictly_equal(rt, name, node_shared.text_value(rt, "EventEmitter"))) {
        return node_shared.text_value(rt, "");
    }
    const shown = try conversions.to_string(rt, name);
    return string.concat(rt, try string.concat(rt, node_shared.text_value(rt, " on "), shown), node_shared.text_value(rt, " instance"));
}

//
// _addListener(target, type, listener, prepend): checks the listener, makes the events
// object on the first listener, emits 'newListener' first when there is one (reading
// _events again, as a newListener listener may replace it), stores one listener as
// itself and two or more as an array counted by kEmitting, made mutable before a
// listener goes into it, and warns once when the array passes _getMaxListeners. Returns
// the target.
//
pub fn add_listener_internal(
    rt: *Runtime,
    state: Value,
    target: Value,
    event_type: Value,
    listener: Value,
    prepend: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    try check_listener(rt, state, listener);
    var events = try get_named(rt, target, "_events");
    var existing = undefined_value;
    if (events == undefined_value) {
        events = object.create_object(rt, value_module.null_value);
        try set_named(rt, target, "_events", events);
        try set_named(rt, target, "_eventsCount", value_module.from_number(0));
    } else {
        if ((try get_named(rt, events, "newListener")) != undefined_value) {
            var shown = try get_named(rt, listener, "listener");
            if (value_module.is_nullish(shown)) {
                shown = listener;
            }
            _ = try node_shared.call_method(rt, target, "emit", &.{ node_shared.text_value(rt, "newListener"), event_type, shown });
            events = try get_named(rt, target, "_events");
        }
        existing = try get_key(rt, events, try conversions.to_property_key(rt, event_type));
    }
    if (existing == undefined_value) {
        try set_key(rt, events, try conversions.to_property_key(rt, event_type), listener);
        try set_named(rt, target, "_eventsCount", try operators.step_numeric(rt, try get_named(rt, target, "_eventsCount"), 1));
        return target;
    }
    if (node_shared.is_function_value(rt, existing)) {
        var pair: [2]Value = .{ existing, listener };
        if (prepend) {
            pair = .{ listener, existing };
        }
        existing = try array_of(rt, &pair);
        try set_symbol(rt, state, existing, "kEmitting", value_module.from_number(0));
        try set_key(rt, events, try conversions.to_property_key(rt, event_type), existing);
    } else {
        existing = try ensure_mutable_listener_array(rt, state, events, event_type, existing);
        if (prepend) {
            _ = try node_shared.call_method(rt, existing, "unshift", &.{listener});
        } else {
            _ = try node_shared.call_method(rt, existing, "push", &.{listener});
        }
    }
    const m = try get_max_listeners_of(rt, state, target);
    if (try operators.compare(rt, .greater, m, value_module.from_number(0)) and
        try operators.compare(rt, .greater, try get_named(rt, existing, "length"), m) and
        !conversions.to_boolean(try get_named(rt, existing, "warned")))
    {
        try warn_max_listeners_exceeded(rt, state, target, event_type, existing, m);
    }
    return target;
}

//
// arrayClone(arr): a new array of arr's entries, written out for two to six entries and
// made by ArrayPrototypeSlice otherwise, as node's is.
//
pub fn array_clone(rt: *Runtime, arr: Value) Thrown!Value {
    const array_builtins = @import("array.zig");
    const length = try get_named(rt, arr, "length");
    if (value_module.is_number(length)) {
        const count = value_module.to_number_unchecked(length);
        if (count == 2 or count == 3 or count == 4 or count == 5 or count == 6) {
            var entries: [6]Value = undefined;
            const used: usize = @intFromFloat(count);
            for (entries[0..used], 0..) |*entry, position| {
                entry.* = try get_key(rt, arr, object.index_key(@intCast(position)));
            }
            return array_of(rt, entries[0..used]);
        }
    }
    return node_shared.call_primordial(rt, array_builtins.slice, arr, &.{});
}

//
// cloneEventListenerArray(arr): arrayClone's copy, counted as not emitting, keeping
// arr's warned mark.
//
pub fn clone_event_listener_array(rt: *Runtime, state: Value, arr: Value) Thrown!Value {
    const copy = try array_clone(rt, arr);
    try set_symbol(rt, state, copy, "kEmitting", value_module.from_number(0));
    if (conversions.to_boolean(try get_named(rt, arr, "warned"))) {
        try set_named(rt, copy, "warned", value_module.true_value);
    }
    return copy;
}

//
// ensureMutableListenerArray(events, type, handler): a copy put in events[type] when
// handler is being emitted, so the emit in progress keeps the listeners it started with;
// handler itself otherwise.
//
pub fn ensure_mutable_listener_array(rt: *Runtime, state: Value, events: Value, event_type: Value, handler: Value) Thrown!Value {
    if (try operators.compare(rt, .greater, try get_symbol(rt, state, handler, "kEmitting"), value_module.from_number(0))) {
        const copy = try clone_event_listener_array(rt, state, handler);
        try set_key(rt, events, try conversions.to_property_key(rt, event_type), copy);
        return copy;
    }
    return handler;
}

//
// Marks `existing` warned and emits node's MaxListenersExceededWarning for `type` on
// `target` through process.emitWarning: a genericNodeError named
// MaxListenersExceededWarning, with the emitter, the type and the listener count, whose
// message shows the target by inspect at depth -1, as node's warnMaxListenersExceeded
// does.
//
pub fn warn_max_listeners_exceeded(
    rt: *Runtime,
    state: Value,
    target: Value,
    event_type: Value,
    existing: Value,
    most: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    try set_named(rt, existing, "warned", value_module.true_value);
    const count = try get_named(rt, existing, "length");
    const options = object.create_plain_object(rt);
    const depth = value_module.from_number(-1);
    node_shared.define_data(rt, options, "depth", depth, attribute.default_data);
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const shown = try function.call(rt, inspect, undefined_value, &.{ target, options });
    const string_function = try node_shared.read_global(rt, "String");
    const type_text = try function.call(rt, string_function, undefined_value, &.{event_type});
    const pieces = [_]Value{
        node_shared.text_value(rt, "Possible EventEmitter memory leak detected. "),
        try conversions.to_string(rt, count),
        node_shared.text_value(rt, " "),
        type_text,
        node_shared.text_value(rt, " listeners added to "),
        try conversions.to_string(rt, shown),
        node_shared.text_value(rt, ". MaxListeners is "),
        try conversions.to_string(rt, most),
        node_shared.text_value(rt, ". Use emitter.setMaxListeners() to increase limit"),
    };
    var message = pieces[0];
    for (pieces[1..]) |piece| {
        message = try string.concat(rt, message, piece);
    }
    const properties = object.create_plain_object(rt);
    const warning_name = node_shared.text_value(rt, "MaxListenersExceededWarning");
    node_shared.define_data(rt, properties, "name", warning_name, attribute.default_data);
    node_shared.define_data(rt, properties, "emitter", target, attribute.default_data);
    node_shared.define_data(rt, properties, "type", event_type, attribute.default_data);
    node_shared.define_data(rt, properties, "count", count, attribute.default_data);
    const generic = try node_shared.state_get(rt, state, "genericNodeError");
    const warning = try function.call(rt, generic, undefined_value, &.{ message, properties });
    const process = try node_shared.read_global(rt, "process");
    _ = try node_shared.call_method(rt, process, "emitWarning", &.{warning});
}

//
// addListener(type, listener): adds `listener` for `type` on this emitter and
// returns the emitter. The on method is this same function.
//
pub fn add_listener_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const event_type = argument(call, 0);
    const listener = argument(call, 1);
    const result = try add_listener_internal(rt, state, this, event_type, listener, false);
    return node_shared.finish_construct(made, result);
}

//
// prependListener(type, listener): adds `listener` for `type` at the front of this
// emitter's listeners and returns the emitter.
//
pub fn prepend_listener_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const event_type = argument(call, 0);
    const listener = argument(call, 1);
    const result = try add_listener_internal(rt, state, this, event_type, listener, true);
    return node_shared.finish_construct(made, result);
}

//
// _onceWrap(target, type, listener): the function `wrapper`, which on its first call marks
// itself fired, takes itself off the target and runs the listener on the target with its
// arguments, and does nothing after; wrapper.listener is the listener. The closure's
// variables live in its state.
//
pub fn once_wrap(
    rt: *Runtime,
    target: Value,
    event_type: Value,
    listener: Value,
) Thrown!Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "fired", value_module.false_value);
    node_shared.state_set(rt, held, "target", target);
    node_shared.state_set(rt, held, "type", event_type);
    node_shared.state_set(rt, held, "listener", listener);
    const wrapper = node_shared.make_plain_function(rt, once_wrapper_body, "wrapper", 0, held);
    node_shared.state_set(rt, held, "wrapper", wrapper);
    try set_named(rt, wrapper, "listener", listener);
    return wrapper;
}

//
// function wrapper(...args) of _onceWrap: if (fired) return; fired = true;
// target.removeListener(type, wrapper); return ReflectApply(listener, target, args).
//
pub fn once_wrapper_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    if (try node_shared.state_get(rt, held, "fired") == value_module.true_value) {
        return node_shared.finish_construct(made, undefined_value);
    }
    node_shared.state_set(rt, held, "fired", value_module.true_value);
    const target = try node_shared.state_get(rt, held, "target");
    _ = try node_shared.call_method(rt, target, "removeListener", &.{ try node_shared.state_get(rt, held, "type"), try node_shared.state_get(rt, held, "wrapper") });
    const result = try function.call(rt, try node_shared.state_get(rt, held, "listener"), target, call.arguments);
    return node_shared.finish_construct(made, result);
}

//
// once(type, listener): adds a wrapper that runs `listener` for the next `type`
// event on this emitter and then removes itself, through the emitter's own on
// method, and returns the emitter.
//
pub fn once_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const listener = argument(call, 1);
    try check_listener(rt, state, listener);
    const wrapped = try once_wrap(rt, this, argument(call, 0), listener);
    _ = try node_shared.call_method(rt, this, "on", &.{ argument(call, 0), wrapped });
    return node_shared.finish_construct(made, this);
}

//
// prependOnceListener(type, listener): adds a wrapper that runs `listener` for the
// next `type` event at the front of this emitter's listeners, through the emitter's
// own prependListener method, and returns the emitter.
//
pub fn prepend_once_listener_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const listener = argument(call, 1);
    try check_listener(rt, state, listener);
    const wrapped = try once_wrap(rt, this, argument(call, 0), listener);
    const name = "prependListener";
    _ = try node_shared.call_method(rt, this, name, &.{ argument(call, 0), wrapped });
    return node_shared.finish_construct(made, this);
}

//
// EventEmitter.prototype.removeListener(type, listener): takes the listener (or a once
// wrapper of it) off. A lone listener lowers _eventsCount, leaves the key undefined in
// shape mode, resets _events at zero or deletes the key, then emits 'removeListener' when
// the events object it read listens for it. In an array, made mutable first, the last
// matching entry goes, the array gives way to its one remaining listener, and
// 'removeListener' is emitted for listener.listener || listener. The off method is this
// same function.
//
pub fn remove_listener_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const event_type = argument(call, 0);
    const listener = argument(call, 1);
    try check_listener(rt, state, listener);
    const events = try get_named(rt, this, "_events");
    if (events == undefined_value) {
        return node_shared.finish_construct(made, this);
    }
    var list = try get_key(rt, events, try conversions.to_property_key(rt, event_type));
    if (list == undefined_value) {
        return node_shared.finish_construct(made, this);
    }
    if (list == listener or (try get_named(rt, list, "listener")) == listener) {
        try set_named(rt, this, "_eventsCount", try operators.numeric(rt, .subtract, try get_named(rt, this, "_eventsCount"), value_module.from_number(1)));
        if (conversions.to_boolean(try get_symbol(rt, state, this, "kShapeMode"))) {
            try set_key(rt, events, try conversions.to_property_key(rt, event_type), undefined_value);
        } else if (operators.strictly_equal(rt, try get_named(rt, this, "_eventsCount"), value_module.from_number(0))) {
            try set_named(rt, this, "_events", object.create_object(rt, value_module.null_value));
        } else {
            try delete_key(rt, events, try conversions.to_property_key(rt, event_type));
        }
        if ((try get_named(rt, events, "removeListener")) != undefined_value) {
            var shown = try get_named(rt, list, "listener");
            if (!conversions.to_boolean(shown)) {
                shown = listener;
            }
            _ = try node_shared.call_method(rt, this, "emit", &.{ node_shared.text_value(rt, "removeListener"), event_type, shown });
        }
    } else if (!node_shared.is_function_value(rt, list)) {
        list = try ensure_mutable_listener_array(rt, state, events, event_type, list);
        const position = try find_listener_position(rt, list, listener);
        if (position < 0) {
            return node_shared.finish_construct(made, this);
        }
        if (position == 0) {
            _ = try node_shared.call_method(rt, list, "shift", &.{});
        } else {
            try splice_one(rt, list, position);
        }
        if (operators.strictly_equal(rt, try get_named(rt, list, "length"), value_module.from_number(1))) {
            const first = try get_key(rt, list, object.index_key(0));
            try set_key(rt, events, try conversions.to_property_key(rt, event_type), first);
        }
        if ((try get_named(rt, events, "removeListener")) != undefined_value) {
            var shown = try get_named(rt, listener, "listener");
            if (!conversions.to_boolean(shown)) {
                shown = listener;
            }
            _ = try node_shared.call_method(rt, this, "emit", &.{ node_shared.text_value(rt, "removeListener"), event_type, shown });
        }
    }
    return node_shared.finish_construct(made, this);
}

//
// spliceOne(list, index) of lib/internal/util.js: moves each later entry down one and pops
// the last, `for (; index + 1 < list.length; index++) list[index] = list[index + 1];
// list.pop();`.
//
pub fn splice_one(rt: *Runtime, list: Value, start: f64) Thrown!void {
    var index = start;
    while (try operators.compare(rt, .less, value_module.from_number(index + 1), try get_named(rt, list, "length"))) : (index += 1) {
        const next = try get_key(rt, list, try conversions.to_property_key(rt, value_module.from_number(index + 1)));
        try set_key(rt, list, try conversions.to_property_key(rt, value_module.from_number(index)), next);
    }
    _ = try node_shared.call_method(rt, list, "pop", &.{});
}

//
// The loop of removeListener over a listener array: the position of the last entry that is
// `listener` or wraps it, from `list.length - 1` down, or -1.
//
pub fn find_listener_position(rt: *Runtime, list: Value, listener: Value) Thrown!f64 {
    const length = try get_named(rt, list, "length");
    const start = try operators.numeric(rt, .subtract, length, value_module.from_number(1));
    var index = try conversions.to_number(rt, start);
    while (index >= 0) : (index -= 1) {
        const entry = try get_key(rt, list, try conversions.to_property_key(rt, value_module.from_number(index)));
        if (entry == listener or (try get_named(rt, entry, "listener")) == listener) {
            return index;
        }
    }
    return -1;
}

//
// removeAllListeners(type): takes every listener of `type` off this emitter, or
// every listener of every type when called with no argument, emitting
// "removeListener" for each when the emitter listens for it, and returns the
// emitter.
//
pub fn remove_all_listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const events = try get_named(rt, this, "_events");
    if (events == undefined_value) {
        return node_shared.finish_construct(made, this);
    }
    const remove_listeners = try get_named(rt, events, "removeListener");
    if (remove_listeners == undefined_value) {
        try remove_all_quietly(rt, state, this, events, call);
        return node_shared.finish_construct(made, this);
    }
    if (call.arguments.len == 0) {
        try remove_all_with_events(rt, state, this, events);
        return node_shared.finish_construct(made, this);
    }
    const event_type = argument(call, 0);
    const key = try conversions.to_property_key(rt, event_type);
    const listeners = try get_key(rt, events, key);
    if (node_shared.is_function_value(rt, listeners)) {
        _ = try node_shared.call_method(rt, this, "removeListener", &.{ event_type, listeners });
    } else {
        if (listeners != undefined_value) {
            try remove_listed_listeners(rt, this, event_type, listeners);
        }
    }
    return node_shared.finish_construct(made, this);
}

//
// Removes listeners with no "removeListener" event to emit: every type when the
// call gave no argument, or the one type it gave, resetting the events object when
// the count reaches zero and clearing the mode init marks either way.
//
pub fn remove_all_quietly(
    rt: *Runtime,
    state: Value,
    this: Value,
    events: Value,
    call: *const NativeCall,
) Thrown!void {
    assert(value_module.is_object(state));
    if (call.arguments.len == 0) {
        const empty = object.create_object(rt, value_module.null_value);
        try set_named(rt, this, "_events", empty);
        try set_named(rt, this, "_eventsCount", value_module.from_number(0));
    } else {
        const event_type = argument(call, 0);
        const key = try conversions.to_property_key(rt, event_type);
        const found = try get_key(rt, events, key);
        if (found != undefined_value) {
            const count = try get_named(rt, this, "_eventsCount");
            const stepped = try operators.step_numeric(rt, count, -1);
            try set_named(rt, this, "_eventsCount", stepped);
            if (stepped == value_module.from_number(0)) {
                const empty = object.create_object(rt, value_module.null_value);
                try set_named(rt, this, "_events", empty);
            } else {
                const again = try conversions.to_property_key(rt, event_type);
                try delete_key(rt, events, again);
            }
        }
    }
    try set_symbol(rt, state, this, "kShapeMode", value_module.false_value);
}

//
// Removes every listener of every type through the emitter's own
// removeAllListeners, so each removal emits "removeListener", then the
// "removeListener" listeners themselves, and resets the events object, the count
// and the mode init marks.
//
pub fn remove_all_with_events(rt: *Runtime, state: Value, this: Value, events: Value) Thrown!void {
    assert(value_module.is_object(state));
    const keys = try reflect_own_keys(rt, events);
    const record = try iteration.get_iterator(rt, keys, false);
    while (true) {
        const key = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (key == value_module.empty_value) {
            break;
        }
        const remove_name = node_shared.text_value(rt, "removeListener");
        const is_remove = operators.strictly_equal(rt, key, remove_name);
        if (is_remove) {
            continue;
        }
        const outcome = node_shared.call_method(rt, this, "removeAllListeners", &.{key});
        if (outcome) |_| {} else |err| {
            iteration.close_on_throw(rt, record);
            return err;
        }
    }
    const name = node_shared.text_value(rt, "removeListener");
    _ = try node_shared.call_method(rt, this, "removeAllListeners", &.{name});
    const empty = object.create_object(rt, value_module.null_value);
    try set_named(rt, this, "_events", empty);
    try set_named(rt, this, "_eventsCount", value_module.from_number(0));
    try set_symbol(rt, state, this, "kShapeMode", value_module.false_value);
}

//
// Removes each listener in `listeners` for `type` through the emitter's own
// removeListener, from the end of the list as the JavaScript loop did.
//
pub fn remove_listed_listeners(
    rt: *Runtime,
    this: Value,
    event_type: Value,
    listeners: Value,
) Thrown!void {
    const length = try get_named(rt, listeners, "length");
    const start = try operators.numeric(rt, .subtract, length, value_module.from_number(1));
    var index = try conversions.to_number(rt, start);
    while (index >= 0) {
        const key = try conversions.to_property_key(rt, value_module.from_number(index));
        const listener = try get_key(rt, listeners, key);
        _ = try node_shared.call_method(rt, this, "removeListener", &.{ event_type, listener });
        index -= 1;
    }
}

//
// Returns the listeners of `type` on `target`, unwrapping once wrappers when
// `unwrap` is set, as a new array the caller may change without touching the
// emitter.
//
pub fn listeners_of(rt: *Runtime, target: Value, event_type: Value, unwrap: bool) Thrown!Value {
    const events = try get_named(rt, target, "_events");
    if (events == undefined_value) {
        return node_shared.make_array(rt);
    }
    const key = try conversions.to_property_key(rt, event_type);
    const listener = try get_key(rt, events, key);
    if (listener == undefined_value) {
        return node_shared.make_array(rt);
    }
    if (node_shared.is_function_value(rt, listener)) {
        var shown = listener;
        if (unwrap) {
            const wrapped = try get_named(rt, listener, "listener");
            if (conversions.to_boolean(wrapped)) {
                shown = wrapped;
            }
        }
        return array_of(rt, &.{shown});
    }
    if (unwrap) {
        const state = node_shared.make_state(rt);
        const mapper = make_closure(rt, unwrap_listener, "", 1, state);
        return node_shared.call_method(rt, listener, "map", &.{mapper});
    }
    return node_shared.call_method(rt, listener, "slice", &.{});
}

//
// Returns the listener a once wrapper wraps, or the entry itself when it wraps
// none, for the map listeners_of runs over a listener array.
//
pub fn unwrap_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const entry = argument(call, 0);
    const wrapped = try get_named(rt, entry, "listener");
    if (conversions.to_boolean(wrapped)) {
        return wrapped;
    }
    return entry;
}

//
// listeners(type): returns this emitter's listeners of `type`, once wrappers
// unwrapped to the listeners they wrap.
//
pub fn listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const found = try listeners_of(rt, this, argument(call, 0), true);
    return node_shared.finish_construct(made, found);
}

//
// rawListeners(type): returns this emitter's listeners of `type` as they were
// added, once wrappers included.
//
pub fn raw_listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const found = try listeners_of(rt, this, argument(call, 0), false);
    return node_shared.finish_construct(made, found);
}

//
// listenerCount(type, listener): returns how many listeners of `type` this emitter
// has, or how many of them are `listener` or wrap it when one is given.
//
pub fn listener_count_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const event_type = argument(call, 0);
    const listener = argument(call, 1);
    const events = try get_named(rt, this, "_events");
    if (events != undefined_value) {
        const key = try conversions.to_property_key(rt, event_type);
        const found = try get_key(rt, events, key);
        if (node_shared.is_function_value(rt, found)) {
            if (!value_module.is_nullish(listener)) {
                var matches = listener == found;
                if (!matches) {
                    const wrapped = try get_named(rt, found, "listener");
                    matches = listener == wrapped;
                }
                var count = value_module.from_number(0);
                if (matches) {
                    count = value_module.from_number(1);
                }
                return node_shared.finish_construct(made, count);
            }
            return node_shared.finish_construct(made, value_module.from_number(1));
        }
        if (found != undefined_value) {
            if (!value_module.is_nullish(listener)) {
                const matching = try count_matching_listeners(rt, found, listener);
                return node_shared.finish_construct(made, matching);
            }
            const length = try get_named(rt, found, "length");
            return node_shared.finish_construct(made, length);
        }
    }
    return node_shared.finish_construct(made, value_module.from_number(0));
}

//
// Counts the entries of `found` that are `listener` or wrap it, iterating `found`
// as the JavaScript for-of loop did.
//
pub fn count_matching_listeners(rt: *Runtime, found: Value, listener: Value) Thrown!Value {
    const record = try iteration.get_iterator(rt, found, false);
    var matching: u64 = 0;
    while (true) {
        const entry = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (entry == value_module.empty_value) {
            break;
        }
        var matches = entry == listener;
        if (!matches) {
            const wrapped = get_named(rt, entry, "listener") catch |err| {
                iteration.close_on_throw(rt, record);
                return err;
            };
            matches = wrapped == listener;
        }
        if (matches) {
            matching += 1;
        }
    }
    return value_module.from_number(@floatFromInt(matching));
}

//
// eventNames(): returns the types this emitter has listeners for, or an empty
// array when its count is not above zero.
//
pub fn event_names_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const count = try get_named(rt, this, "_eventsCount");
    const above = try operators.compare(rt, .greater, count, value_module.from_number(0));
    if (!above) {
        return node_shared.finish_construct(made, node_shared.make_array(rt));
    }
    const events = try get_named(rt, this, "_events");
    const keys = try reflect_own_keys(rt, events);
    return node_shared.finish_construct(made, keys);
}

//
// Hands node:events what events.js requires lazily from internal/event_target: the
// isEventTarget function and the kEvents and kResistStopPropagation symbols, kept in the state
// of `emitter`, the EventEmitter function, which holds it in its first slot.
//
pub fn register_event_target(rt: *Runtime, emitter: Value, is_target: Value, events_key: Value, resist_key: Value) Thrown!void {
    const state = define.slots_of(emitter)[0];
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "isEventTarget", is_target);
    node_shared.state_set(rt, state, "kEvents", events_key);
    node_shared.state_set(rt, state, "kResistStopPropagation", resist_key);
}

//
// isEventTarget(value) of internal/event_target, truthy for an EventTarget.
//
pub fn is_event_target(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    const is_target = try node_shared.state_get(rt, state, "isEventTarget");
    return conversions.to_boolean(try function.call(rt, is_target, undefined_value, &.{value}));
}

//
// emitterOrTarget[kEvents]?.get(type): the root of `type`'s listener list on an
// EventTarget, or undefined.
//
pub fn target_root(rt: *Runtime, state: Value, target: Value, event_type: Value) Thrown!Value {
    const events = try get_symbol(rt, state, target, "kEvents");
    if (value_module.is_nullish(events)) {
        return undefined_value;
    }
    return node_shared.call_method(rt, events, "get", &.{event_type});
}

//
// getEventListeners(emitterOrTarget, type): an EventEmitter's listeners(type), or a copy of
// an EventTarget's listeners of `type` from its list, each weak one dereferenced, and
// ERR_INVALID_ARG_TYPE for anything else.
//
pub fn get_event_listeners_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const target = argument(call, 0);
    const event_type = argument(call, 1);
    if (try named_is_function(rt, target, "listeners")) {
        const found = try node_shared.call_method(rt, target, "listeners", &.{event_type});
        return node_shared.finish_construct(made, found);
    }
    if (try is_event_target(rt, state, target)) {
        const root = try target_root(rt, state, target, event_type);
        const listeners = node_shared.make_array(rt);
        var handler = try optional_named(rt, root, "next");
        while ((try optional_named(rt, handler, "listener")) != undefined_value) {
            const held_listener = try get_named(rt, handler, "listener");
            var listener = held_listener;
            if (conversions.to_boolean(try optional_named(rt, held_listener, "deref"))) {
                listener = try node_shared.call_method(rt, try get_named(rt, handler, "listener"), "deref", &.{});
            } else {
                listener = try get_named(rt, handler, "listener");
            }
            _ = try node_shared.array_push(rt, listeners, listener);
            handler = try get_named(rt, handler, "next");
        }
        return node_shared.finish_construct(made, listeners);
    }
    const expected = try text_array(rt, &.{ "EventEmitter", "EventTarget" });
    return throw_invalid_arg_type(rt, state, "emitter", expected, target);
}

//
// listenerCount(emitterOrTarget, type): an EventEmitter's listenerCount(type), or the size of
// an EventTarget's list of `type`, 0 when it has none, and ERR_INVALID_ARG_TYPE for anything
// else.
//
pub fn listener_count_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const target = argument(call, 0);
    const event_type = argument(call, 1);
    if (try named_is_function(rt, target, "listenerCount")) {
        const count = try node_shared.call_method(rt, target, "listenerCount", &.{event_type});
        return node_shared.finish_construct(made, count);
    }
    if (try is_event_target(rt, state, target)) {
        const root = try target_root(rt, state, target, event_type);
        const size = try optional_named(rt, root, "size");
        return node_shared.finish_construct(made, if (value_module.is_nullish(size)) value_module.from_number(0) else size);
    }
    const expected = try text_array(rt, &.{ "EventEmitter", "EventTarget" });
    return throw_invalid_arg_type(rt, state, "emitter", expected, target);
}

//
// getMaxListeners(emitterOrTarget): returns the most listeners an EventEmitter or
// an EventTarget takes before node warns, and throws ERR_INVALID_ARG_TYPE for
// anything else.
//
pub fn get_max_listeners_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const target = argument(call, 0);
    if (try optional_is_function(rt, target, "getMaxListeners")) {
        const most = try get_max_listeners_of(rt, state, target);
        return node_shared.finish_construct(made, most);
    }
    if (!value_module.is_nullish(target)) {
        const own = try get_symbol(rt, state, target, "kMaxEventTargetListeners");
        if (value_module.is_number(own)) {
            return node_shared.finish_construct(made, own);
        }
    }
    const expected = try text_array(rt, &.{ "EventEmitter", "EventTarget" });
    return throw_invalid_arg_type(rt, state, "emitter", expected, target);
}

//
// setMaxListeners(n, ...eventTargets): sets the most listeners each of
// `eventTargets` takes before node warns, or the module default for every new
// emitter when none is given, with `n` defaulting to the current default. An
// EventTarget keeps the setting in the module's symbols and clears its warned mark;
// an emitter is set through its setMaxListeners method; anything else throws
// ERR_INVALID_ARG_TYPE after the targets before it were set.
//
pub fn set_max_listeners_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var count = argument(call, 0);
    if (count == undefined_value) {
        count = try node_shared.state_get(rt, state, "defaultMaxListeners");
    }
    const name = node_shared.text_value(rt, "setMaxListeners");
    const zero = value_module.from_number(0);
    try call_validator(rt, state, "validateNumber", &.{ count, name, zero });
    if (call.arguments.len <= 1) {
        try update_default_max_listeners(rt, state, count);
        return node_shared.finish_construct(made, undefined_value);
    }
    for (call.arguments[1..]) |target| {
        try set_max_listeners_on(rt, state, count, target);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Sets the maximum number of listeners on one `target` for setMaxListeners: an
// EventTarget through the module's symbols, an emitter through its setMaxListeners
// method, and anything else by throwing ERR_INVALID_ARG_TYPE.
//
pub fn set_max_listeners_on(rt: *Runtime, state: Value, count: Value, target: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (try is_event_target(rt, state, target)) {
        try set_symbol(rt, state, target, "kMaxEventTargetListeners", count);
        const warned_name = "kMaxEventTargetListenersWarned";
        try set_symbol(rt, state, target, warned_name, value_module.false_value);
        return;
    }
    if (try named_is_function(rt, target, "setMaxListeners")) {
        _ = try node_shared.call_method(rt, target, "setMaxListeners", &.{count});
        return;
    }
    const expected = try text_array(rt, &.{ "EventEmitter", "EventTarget" });
    return throw_invalid_arg_type(rt, state, "eventTargets", expected, target);
}

//
// Adds `listener` for `name` on `emitter`, whichever kind it is: through on or once
// for an emitter, through addEventListener with `flags` for a target, and by
// throwing ERR_INVALID_ARG_TYPE for anything else.
//
pub fn add_agnostic_listener(
    rt: *Runtime,
    state: Value,
    emitter: Value,
    name: Value,
    listener: Value,
    flags: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    if (try named_is_function(rt, emitter, "on")) {
        const once = try optional_named(rt, flags, "once");
        if (conversions.to_boolean(once)) {
            _ = try node_shared.call_method(rt, emitter, "once", &.{ name, listener });
        } else {
            _ = try node_shared.call_method(rt, emitter, "on", &.{ name, listener });
        }
        return;
    }
    if (try named_is_function(rt, emitter, "addEventListener")) {
        const method = "addEventListener";
        _ = try node_shared.call_method(rt, emitter, method, &.{ name, listener, flags });
        return;
    }
    const expected = node_shared.text_value(rt, "EventEmitter");
    return throw_invalid_arg_type(rt, state, "emitter", expected, emitter);
}

//
// Removes `listener` for `name` from `emitter`, whichever kind it is: through
// removeListener for an emitter, through removeEventListener with `flags` for a
// target, and by throwing ERR_INVALID_ARG_TYPE for anything else.
//
pub fn remove_agnostic_listener(
    rt: *Runtime,
    state: Value,
    emitter: Value,
    name: Value,
    listener: Value,
    flags: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    if (try named_is_function(rt, emitter, "removeListener")) {
        _ = try node_shared.call_method(rt, emitter, "removeListener", &.{ name, listener });
        return;
    }
    if (try named_is_function(rt, emitter, "removeEventListener")) {
        const method = "removeEventListener";
        _ = try node_shared.call_method(rt, emitter, method, &.{ name, listener, flags });
        return;
    }
    const expected = node_shared.text_value(rt, "EventEmitter");
    return throw_invalid_arg_type(rt, state, "emitter", expected, emitter);
}

//
// once(emitter, name, options): a promise of the arguments of the next `name` event
// of `emitter`, rejecting on an "error" event first or when options.signal aborts.
// The function is async, so a validation throw or an aborted signal rejects the
// promise it gives instead of throwing, and the promise it gives adopts the inner
// promise the JavaScript body returned.
//
pub fn once_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const outer = promise.create_intrinsic_promise(rt);
    const inner = once_inner(rt, state, call);
    if (inner) |value| {
        promise.resolve_promise(rt, outer, value);
    } else |_| {
        const reason = promise.take_exception(rt);
        promise.reject_promise(rt, outer, reason);
    }
    assert(value_module.is_object(outer));
    return outer;
}

//
// Runs the body of the async once helper: validates the options and signal, throws
// an AbortError for a signal that has aborted, and otherwise gives the promise the
// executor sets up, for once_body to adopt or reject with what this threw.
//
pub fn once_inner(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    var options = argument(call, 2);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    const options_name = node_shared.text_value(rt, "options");
    try call_validator(rt, state, "validateObject", &.{ options, options_name });
    const signal = try optional_named(rt, options, "signal");
    const signal_name = node_shared.text_value(rt, "options.signal");
    try call_validator(rt, state, "validateAbortSignal", &.{ signal, signal_name });
    const aborted = try optional_named(rt, signal, "aborted");
    if (conversions.to_boolean(aborted)) {
        const reason = try make_abort_error(rt, state, signal);
        return runtime_state.throw_value(rt, reason);
    }
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "emitter", argument(call, 0));
    node_shared.state_set(rt, held, "name", argument(call, 1));
    node_shared.state_set(rt, held, "signal", signal);
    const executor = make_closure(rt, once_executor, "", 2, held);
    const made = try promise_construct(rt, executor);
    return made;
}

//
// Makes the error, result and abort listeners for the once helper's promise executor,
// holding the resolve and reject functions, adds the result listener for
// the event and, for a name other than "error", the error listener, and listens for
// the signal aborting, with the flags that keep a target listener once-only and
// resisting stopPropagation.
//
pub fn once_executor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const given = define.slots_of(call.callee)[0];
    assert(value_module.is_object(given));
    const state = try node_shared.state_get(rt, given, "moduleState");
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    const emitter = try node_shared.state_get(rt, given, "emitter");
    node_shared.state_set(rt, held, "emitter", emitter);
    const name = try node_shared.state_get(rt, given, "name");
    node_shared.state_set(rt, held, "name", name);
    const signal = try node_shared.state_get(rt, given, "signal");
    node_shared.state_set(rt, held, "signal", signal);
    node_shared.state_set(rt, held, "resolve", argument(call, 0));
    node_shared.state_set(rt, held, "reject", argument(call, 1));
    const error_listener = make_closure(rt, once_error_listener, "", 1, held);
    node_shared.state_set(rt, held, "errorListener", error_listener);
    const resolver = make_closure(rt, once_resolver, "", 0, held);
    node_shared.state_set(rt, held, "resolver", resolver);
    const abort_listener = make_plain_closure(rt, once_abort_listener, "abortListener", 0, held);
    node_shared.state_set(rt, held, "abortListener", abort_listener);
    const flags = try make_listener_flags(rt, state);
    try add_agnostic_listener(rt, state, emitter, name, resolver, flags);
    const is_error = operators.strictly_equal(rt, name, node_shared.text_value(rt, "error"));
    if (!is_error) {
        if (try named_is_function(rt, emitter, "once")) {
            const error_name = node_shared.text_value(rt, "error");
            _ = try node_shared.call_method(rt, emitter, "once", &.{ error_name, error_listener });
        }
    }
    if (!value_module.is_nullish(signal)) {
        const abort_name = node_shared.text_value(rt, "abort");
        try add_agnostic_listener(rt, state, signal, abort_name, abort_listener, flags);
    }
    return undefined_value;
}

//
// Makes the null-prototype flags object the once helper and addAbortListener give a
// target: once true and the resist-stop-propagation symbol true, in that order.
//
pub fn make_listener_flags(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const flags = object.create_object(rt, value_module.null_value);
    node_shared.define_data(rt, flags, "once", value_module.true_value, attribute.default_data);
    const key = try node_shared.state_get(rt, state, "kResistStopPropagation");
    assert(value_module.is_symbol(key));
    try object.set_property(rt, flags, key, value_module.true_value);
    assert(value_module.is_object(flags));
    return flags;
}

//
// Takes the result listener off the emitter for the once helper's error listener, the
// abort listener off the signal, and rejects with the error it was given.
//
pub fn once_error_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const state = try node_shared.state_get(rt, held, "moduleState");
    const emitter = try node_shared.state_get(rt, held, "emitter");
    const name = try node_shared.state_get(rt, held, "name");
    const resolver = try node_shared.state_get(rt, held, "resolver");
    _ = try node_shared.call_method(rt, emitter, "removeListener", &.{ name, resolver });
    try remove_once_abort_listener(rt, state, held);
    const reject = try node_shared.state_get(rt, held, "reject");
    _ = try function.call(rt, reject, undefined_value, &.{argument(call, 0)});
    return undefined_value;
}

//
// Takes the error listener off the emitter for the once helper's result listener when
// it has a removeListener, the abort listener off the signal, and resolves with the
// array of the event's arguments.
//
pub fn once_resolver(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const state = try node_shared.state_get(rt, held, "moduleState");
    const emitter = try node_shared.state_get(rt, held, "emitter");
    if (try named_is_function(rt, emitter, "removeListener")) {
        const error_listener = try node_shared.state_get(rt, held, "errorListener");
        const error_name = node_shared.text_value(rt, "error");
        const method = "removeListener";
        _ = try node_shared.call_method(rt, emitter, method, &.{ error_name, error_listener });
    }
    try remove_once_abort_listener(rt, state, held);
    const args = try array_of(rt, call.arguments);
    const resolve = try node_shared.state_get(rt, held, "resolve");
    _ = try function.call(rt, resolve, undefined_value, &.{args});
    return undefined_value;
}

//
// Takes the once helper's abort listener off its signal when it has one, through
// the agnostic removal the JavaScript used.
//
pub fn remove_once_abort_listener(rt: *Runtime, state: Value, held: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(held));
    const signal = try node_shared.state_get(rt, held, "signal");
    if (value_module.is_nullish(signal)) {
        return;
    }
    const abort_listener = try node_shared.state_get(rt, held, "abortListener");
    const abort_name = node_shared.text_value(rt, "abort");
    try remove_agnostic_listener(rt, state, signal, abort_name, abort_listener, undefined_value);
}

//
// Takes the result and error listeners off the emitter for the once helper's abort
// listener and rejects with an AbortError holding the signal's reason as its cause.
//
pub fn once_abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const made = try node_shared.begin_construct(rt, call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const emitter = try node_shared.state_get(rt, held, "emitter");
    const name = try node_shared.state_get(rt, held, "name");
    const resolver = try node_shared.state_get(rt, held, "resolver");
    try remove_agnostic_listener(rt, state, emitter, name, resolver, undefined_value);
    const error_listener = try node_shared.state_get(rt, held, "errorListener");
    const error_name = node_shared.text_value(rt, "error");
    try remove_agnostic_listener(rt, state, emitter, error_name, error_listener, undefined_value);
    const signal = try node_shared.state_get(rt, held, "signal");
    const reason = try make_abort_error(rt, state, signal);
    const reject = try node_shared.state_get(rt, held, "reject");
    _ = try function.call(rt, reject, undefined_value, &.{reason});
    return node_shared.finish_construct(made, undefined_value);
}

//
// on(emitter, event, options): an async iterator of the arguments of each `event`
// of `emitter`, as an array, which ends on one of options.close, throws on an
// "error" event, and pauses and resumes the emitter at its high and low water
// marks. The iterator's prototype is the async iterator prototype, as the
// JavaScript set it, and its methods hold the iterator's state in their first
// slots, as the closures held it.
//
pub fn on_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const emitter = argument(call, 0);
    const event = argument(call, 1);
    var options = argument(call, 2);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    const options_name = node_shared.text_value(rt, "options");
    try call_validator(rt, state, "validateObject", &.{ options, options_name });
    const signal = try get_named(rt, options, "signal");
    const signal_name = node_shared.text_value(rt, "options.signal");
    try call_validator(rt, state, "validateAbortSignal", &.{ signal, signal_name });
    const aborted = try optional_named(rt, signal, "aborted");
    if (conversions.to_boolean(aborted)) {
        const reason = try make_abort_error(rt, state, signal);
        return runtime_state.throw_value(rt, reason);
    }
    const high = try watermark_of(rt, options, "highWaterMark", "highWatermark", true);
    const high_name = node_shared.text_value(rt, "options.highWaterMark");
    const one = value_module.from_number(1);
    try call_validator(rt, state, "validateInteger", &.{ high, high_name, one });
    const low = try watermark_of(rt, options, "lowWaterMark", "lowWatermark", false);
    const low_name = node_shared.text_value(rt, "options.lowWaterMark");
    try call_validator(rt, state, "validateInteger", &.{ low, low_name, one });
    const held = make_iterator_state(rt, state, emitter, signal, high, low);
    const iterator = try make_async_iterator(rt, held);
    try listen_for_events(rt, state, held, emitter, event, options);
    if (!try events_include_error(rt, held)) {
        const error_handler = try node_shared.state_get(rt, held, "errorHandler");
        const error_name = node_shared.text_value(rt, "error");
        try listen(rt, state, held, emitter, error_name, error_handler);
    }
    const close_events = try optional_named(rt, options, "close");
    const close_length = try optional_named(rt, close_events, "length");
    if (conversions.to_boolean(close_length)) {
        try listen_for_close(rt, state, held, emitter, close_events);
    }
    if (conversions.to_boolean(signal)) {
        const abort_listener = try node_shared.state_get(rt, held, "abortListener");
        const abort_name = node_shared.text_value(rt, "abort");
        try listen(rt, state, held, signal, abort_name, abort_listener);
    }
    return node_shared.finish_construct(made, iterator);
}

//
// Returns a water mark from `options`: the value under `name`, or under
// `other_name` when the first is undefined or null, or the default, the largest
// safe integer for the high mark and one for the low mark, read as the JavaScript
// nullish chain read them.
//
pub fn watermark_of(
    rt: *Runtime,
    options: Value,
    name: []const u8,
    other_name: []const u8,
    is_high: bool,
) Thrown!Value {
    assert(name.len > 0);
    assert(other_name.len > 0);
    var value = try get_named(rt, options, name);
    if (value_module.is_nullish(value)) {
        value = try get_named(rt, options, other_name);
    }
    if (!value_module.is_nullish(value)) {
        return value;
    }
    if (!is_high) {
        return value_module.from_number(1);
    }
    const number_global = try node_shared.read_global(rt, "Number");
    const most = try get_named(rt, number_global, "MAX_SAFE_INTEGER");
    return most;
}

//
// Makes the state one on() iterator keeps: the emitter, signal and water marks, the
// queues of events and waiting promises, whether it is paused, finished or holding
// an error, the listeners it added, and the handler functions it adds, each holding
// this state in its first slot.
//
pub fn make_iterator_state(
    rt: *Runtime,
    state: Value,
    emitter: Value,
    signal: Value,
    high: Value,
    low: Value,
) Value {
    assert(value_module.is_object(state));
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "emitter", emitter);
    node_shared.state_set(rt, held, "signal", signal);
    node_shared.state_set(rt, held, "highWatermark", high);
    node_shared.state_set(rt, held, "lowWatermark", low);
    node_shared.state_set(rt, held, "unconsumedEvents", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "unconsumedPromises", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "paused", value_module.false_value);
    node_shared.state_set(rt, held, "error", value_module.null_value);
    node_shared.state_set(rt, held, "finished", value_module.false_value);
    node_shared.state_set(rt, held, "listeners", node_shared.make_array(rt));
    const event_handler = make_plain_closure(rt, iterator_event_handler, "eventHandler", 1, held);
    node_shared.state_set(rt, held, "eventHandler", event_handler);
    const error_handler = make_plain_closure(rt, iterator_error_handler, "errorHandler", 1, held);
    node_shared.state_set(rt, held, "errorHandler", error_handler);
    const close_handler = make_plain_closure(rt, iterator_close_handler, "closeHandler", 0, held);
    node_shared.state_set(rt, held, "closeHandler", close_handler);
    const abort_body = iterator_abort_listener;
    const abort_listener = make_plain_closure(rt, abort_body, "abortListener", 0, held);
    node_shared.state_set(rt, held, "abortListener", abort_listener);
    assert(value_module.is_object(held));
    return held;
}

//
// Makes the iterator object on() gives: next, return and throw methods and a
// Symbol.asyncIterator method, each writable, enumerable and configurable in that
// order, on an object whose prototype is the async iterator prototype.
//
pub fn make_async_iterator(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const prototype = runtime_state.intrinsic(rt, .async_iterator_prototype);
    const iterator = object.create_object(rt, prototype);
    const next = make_closure(rt, iterator_next, "next", 0, held);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    const returned = make_closure(rt, iterator_return, "return", 0, held);
    node_shared.define_data(rt, iterator, "return", returned, attribute.default_data);
    const thrown = make_closure(rt, iterator_throw, "throw", 1, held);
    node_shared.define_data(rt, iterator, "throw", thrown, attribute.default_data);
    const key = try global_symbol_key(rt, "asyncIterator");
    const async_name = "[Symbol.asyncIterator]";
    _ = define_keyed_method(rt, iterator, key, iterator_async_iterator, async_name, 0, held);
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// Adds the iterator's listener for each event name in `event`, an array of names or
// one name, giving the handler the first argument alone when the options hold the
// first-event-parameter symbol and the array of arguments otherwise, read for each
// name as the JavaScript read it.
//
pub fn listen_for_events(
    rt: *Runtime,
    state: Value,
    held: Value,
    emitter: Value,
    event: Value,
    options: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(held));
    var events = event;
    if (!try is_array_value(rt, event)) {
        events = try array_of(rt, &.{event});
    }
    node_shared.state_set(rt, held, "events", events);
    const record = try iteration.get_iterator(rt, events, false);
    while (true) {
        const name = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (name == value_module.empty_value) {
            return;
        }
        const outcome = listen_for_one_event(rt, state, held, emitter, name, options);
        if (outcome) |_| {} else |err| {
            iteration.close_on_throw(rt, record);
            return err;
        }
    }
}

//
// Adds the iterator's listener for one event `name`, choosing the handler by the
// first-event-parameter symbol in `options`.
//
pub fn listen_for_one_event(
    rt: *Runtime,
    state: Value,
    held: Value,
    emitter: Value,
    name: Value,
    options: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(held));
    const first = try get_symbol(rt, state, options, "kFirstEventParam");
    var listener = undefined_value;
    if (conversions.to_boolean(first)) {
        listener = try node_shared.state_get(rt, held, "eventHandler");
    } else {
        listener = make_closure(rt, iterator_args_handler, "", 0, held);
    }
    try listen(rt, state, held, emitter, name, listener);
}

//
// Returns whether the event names the iterator listens for include "error", through
// the includes method of the array of names the JavaScript kept, which is the
// caller's array when one was given.
//
pub fn events_include_error(rt: *Runtime, held: Value) Thrown!bool {
    assert(value_module.is_object(held));
    const events = try node_shared.state_get(rt, held, "events");
    const error_name = node_shared.text_value(rt, "error");
    const included = try node_shared.call_method(rt, events, "includes", &.{error_name});
    return conversions.to_boolean(included);
}

//
// Adds the iterator's close handler for each name in `close_events`, iterating it
// as the JavaScript for-of loop did.
//
pub fn listen_for_close(
    rt: *Runtime,
    state: Value,
    held: Value,
    emitter: Value,
    close_events: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(held));
    const record = try iteration.get_iterator(rt, close_events, false);
    while (true) {
        const name = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (name == value_module.empty_value) {
            return;
        }
        const close_handler = node_shared.state_get(rt, held, "closeHandler") catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        const outcome = listen(rt, state, held, emitter, name, close_handler);
        if (outcome) |_| {} else |err| {
            iteration.close_on_throw(rt, record);
            return err;
        }
    }
}

//
// Adds `listener` for `name` on `target` for the iterator and records the three in
// its listeners list, as the listen helper in the JavaScript did.
//
pub fn listen(
    rt: *Runtime,
    state: Value,
    held: Value,
    target: Value,
    name: Value,
    listener: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(held));
    try add_agnostic_listener(rt, state, target, name, listener, undefined_value);
    const entry = try array_of(rt, &.{ target, name, listener });
    const listeners = try node_shared.state_get(rt, held, "listeners");
    _ = try node_shared.call_method(rt, listeners, "push", &.{entry});
}

//
// Gives a promise of the next queued event for the iterator's next method, resuming the
// emitter when the queue drops below the low water mark, a rejected promise for a
// held error, the close result once finished, and otherwise a promise that waits
// in the queue for the next event, error or close.
//
pub fn iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const events = try node_shared.state_get(rt, held, "unconsumedEvents");
    const length = try get_named(rt, events, "length");
    const queued = try operators.compare(rt, .greater, length, value_module.from_number(0));
    if (queued) {
        const value = try node_shared.call_method(rt, events, "shift", &.{});
        const paused = try node_shared.state_get(rt, held, "paused");
        if (conversions.to_boolean(paused)) {
            const remaining = try get_named(rt, events, "length");
            const low = try node_shared.state_get(rt, held, "lowWatermark");
            const below = try operators.compare(rt, .less, remaining, low);
            if (below) {
                const emitter = try node_shared.state_get(rt, held, "emitter");
                _ = try node_shared.call_method(rt, emitter, "resume", &.{});
                node_shared.state_set(rt, held, "paused", value_module.false_value);
            }
        }
        return promise_resolve(rt, iterator_result(rt, value, false));
    }
    const held_error = try node_shared.state_get(rt, held, "error");
    if (conversions.to_boolean(held_error)) {
        const rejected = try promise_reject(rt, held_error);
        node_shared.state_set(rt, held, "error", value_module.null_value);
        return rejected;
    }
    const finished = try node_shared.state_get(rt, held, "finished");
    if (conversions.to_boolean(finished)) {
        return close_iterator(rt, held);
    }
    const executor = make_closure(rt, iterator_wait_executor, "", 2, held);
    const made = try promise_construct(rt, executor);
    return made;
}

//
// Queues the resolve and reject functions of a waiting next() promise for the next
// event, error or close to settle.
//
pub fn iterator_wait_executor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const entry = object.create_plain_object(rt);
    node_shared.define_data(rt, entry, "resolve", argument(call, 0), attribute.default_data);
    node_shared.define_data(rt, entry, "reject", argument(call, 1), attribute.default_data);
    const promises = try node_shared.state_get(rt, held, "unconsumedPromises");
    _ = try node_shared.call_method(rt, promises, "push", &.{entry});
    return undefined_value;
}

//
// Closes the iterator for its return method and gives a promise of the
// done result.
//
pub fn iterator_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const made = try close_iterator(rt, held);
    return made;
}

//
// Gives `thrown` to the error handler for the iterator's throw method when it is an
// Error, closing the iterator, and throws ERR_INVALID_ARG_TYPE for anything else.
// It returns undefined, as the JavaScript method did.
//
pub fn iterator_throw(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const state = try node_shared.state_get(rt, held, "moduleState");
    const thrown = argument(call, 0);
    var valid = false;
    if (conversions.to_boolean(thrown)) {
        const error_global = try node_shared.read_global(rt, "Error");
        valid = try operators.instance_of(rt, thrown, error_global);
    }
    if (!valid) {
        const expected = node_shared.text_value(rt, "Error");
        return throw_invalid_arg_type(rt, state, "EventEmitter.AsyncIterator", expected, thrown);
    }
    try iterator_error(rt, held, thrown);
    return undefined_value;
}

//
// Returns `this`, the iterator itself, for its Symbol.asyncIterator method.
//
pub fn iterator_async_iterator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    return call.this;
}

//
// Gives the array of arguments to the event handler, as the listener the iterator
// adds for an event when the handler takes the array of arguments.
//
pub fn iterator_args_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const args = try array_of(rt, call.arguments);
    try iterator_event(rt, held, args);
    return undefined_value;
}

//
// Gives the first argument to the iterator, as the event handler function it adds
// when the first argument alone is wanted.
//
pub fn iterator_event_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const made = try node_shared.begin_construct(rt, call);
    try iterator_event(rt, held, argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Gives one event `value` to the iterator: resolving the oldest waiting promise
// with it, or queueing it and pausing the emitter once the queue passes the high
// water mark and the emitter can pause.
//
pub fn iterator_event(rt: *Runtime, held: Value, value: Value) Thrown!void {
    assert(value_module.is_object(held));
    const promises = try node_shared.state_get(rt, held, "unconsumedPromises");
    const waiting = try get_named(rt, promises, "length");
    const any_waiting = try operators.compare(rt, .greater, waiting, value_module.from_number(0));
    if (any_waiting) {
        const entry = try node_shared.call_method(rt, promises, "shift", &.{});
        const result = iterator_result(rt, value, false);
        _ = try node_shared.call_method(rt, entry, "resolve", &.{result});
        return;
    }
    const events = try node_shared.state_get(rt, held, "unconsumedEvents");
    _ = try node_shared.call_method(rt, events, "push", &.{value});
    const paused = try node_shared.state_get(rt, held, "paused");
    if (conversions.to_boolean(paused)) {
        return;
    }
    const length = try get_named(rt, events, "length");
    const high = try node_shared.state_get(rt, held, "highWatermark");
    const over = try operators.compare(rt, .greater, length, high);
    if (!over) {
        return;
    }
    const emitter = try node_shared.state_get(rt, held, "emitter");
    if (!try named_is_function(rt, emitter, "pause")) {
        return;
    }
    node_shared.state_set(rt, held, "paused", value_module.true_value);
    _ = try node_shared.call_method(rt, emitter, "pause", &.{});
}

//
// Gives the error to the iterator, as the error handler function it adds for
// "error" events, which rejects a waiting promise or holds it for the next call,
// and closes the iterator.
//
pub fn iterator_error_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const made = try node_shared.begin_construct(rt, call);
    try iterator_error(rt, held, argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Gives `thrown` to the iterator: rejecting the oldest waiting promise with it or
// holding it as the error the next call rejects with, then closing the iterator.
//
pub fn iterator_error(rt: *Runtime, held: Value, thrown: Value) Thrown!void {
    assert(value_module.is_object(held));
    const promises = try node_shared.state_get(rt, held, "unconsumedPromises");
    const waiting = try get_named(rt, promises, "length");
    const any_waiting = try operators.compare(rt, .greater, waiting, value_module.from_number(0));
    if (any_waiting) {
        const entry = try node_shared.call_method(rt, promises, "shift", &.{});
        _ = try node_shared.call_method(rt, entry, "reject", &.{thrown});
    } else {
        node_shared.state_set(rt, held, "error", thrown);
    }
    _ = try close_iterator(rt, held);
}

//
// Closes the iterator, as the close handler function it adds for close events, and
// gives a promise of the done result.
//
pub fn iterator_close_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const made = try node_shared.begin_construct(rt, call);
    const result = try close_iterator(rt, held);
    return node_shared.finish_construct(made, result);
}

//
// Gives an AbortError holding the signal's reason as its cause to the iterator's
// error path, as the abort listener it adds to the signal does.
//
pub fn iterator_abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const made = try node_shared.begin_construct(rt, call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const signal = try node_shared.state_get(rt, held, "signal");
    const reason = try make_abort_error(rt, state, signal);
    try iterator_error(rt, held, reason);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Closes the iterator: takes every listener it added off its target, marks it
// finished, resolves every waiting promise with the done result, and gives a
// promise of that result.
//
pub fn close_iterator(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const state = try node_shared.state_get(rt, held, "moduleState");
    const listeners = try node_shared.state_get(rt, held, "listeners");
    try remove_recorded_listeners(rt, state, listeners);
    try set_named(rt, listeners, "length", value_module.from_number(0));
    node_shared.state_set(rt, held, "finished", value_module.true_value);
    const done = iterator_result(rt, undefined_value, true);
    const promises = try node_shared.state_get(rt, held, "unconsumedPromises");
    while (true) {
        const waiting = try get_named(rt, promises, "length");
        const zero = value_module.from_number(0);
        const any_waiting = try operators.compare(rt, .greater, waiting, zero);
        if (!any_waiting) {
            break;
        }
        const entry = try node_shared.call_method(rt, promises, "shift", &.{});
        _ = try node_shared.call_method(rt, entry, "resolve", &.{done});
    }
    const made = try promise_resolve(rt, done);
    return made;
}

//
// Takes each recorded listener off its target, iterating the recorded triples and
// destructuring each as the JavaScript loop did, through the agnostic removal.
//
pub fn remove_recorded_listeners(rt: *Runtime, state: Value, listeners: Value) Thrown!void {
    assert(value_module.is_object(state));
    const record = try iteration.get_iterator(rt, listeners, false);
    while (true) {
        const entry = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (entry == value_module.empty_value) {
            return;
        }
        const outcome = remove_recorded_listener(rt, state, entry);
        if (outcome) |_| {} else |err| {
            iteration.close_on_throw(rt, record);
            return err;
        }
    }
}

//
// Destructures one recorded [target, name, listener] triple and takes the listener
// off the target, closing the triple's iterator as destructuring does.
//
pub fn remove_recorded_listener(rt: *Runtime, state: Value, entry: Value) Thrown!void {
    assert(value_module.is_object(state));
    const record = try iteration.get_iterator(rt, entry, false);
    var values: [3]Value = .{ undefined_value, undefined_value, undefined_value };
    var index: u64 = 0;
    while (index < 3) : (index += 1) {
        const value = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (value != value_module.empty_value) {
            values[index] = value;
        }
    }
    try iteration.close_iterator(rt, record);
    try remove_agnostic_listener(rt, state, values[0], values[1], values[2], undefined_value);
}

//
// addAbortListener(signal, listener): calls `listener` once when `signal` aborts,
// in a microtask at once when it has already aborted, and gives a disposable with
// no prototype whose Symbol.dispose method stops the listener from running.
//
pub fn add_abort_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const signal = argument(call, 0);
    const listener = argument(call, 1);
    if (signal == undefined_value) {
        const expected = node_shared.text_value(rt, "AbortSignal");
        return throw_invalid_arg_type(rt, state, "signal", expected, signal);
    }
    const signal_name = node_shared.text_value(rt, "signal");
    try call_validator(rt, state, "validateAbortSignal", &.{ signal, signal_name });
    try check_listener(rt, state, listener);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "signal", signal);
    node_shared.state_set(rt, held, "listener", listener);
    node_shared.state_set(rt, held, "removable", value_module.false_value);
    const aborted = try get_named(rt, signal, "aborted");
    if (conversions.to_boolean(aborted)) {
        const queue_microtask = try node_shared.read_global(rt, "queueMicrotask");
        const queued = make_closure(rt, queued_abort_listener, "", 0, held);
        _ = try function.call(rt, queue_microtask, undefined_value, &.{queued});
    } else {
        const flags = try make_listener_flags(rt, state);
        const abort_name = node_shared.text_value(rt, "abort");
        const method = "addEventListener";
        _ = try node_shared.call_method(rt, signal, method, &.{ abort_name, listener, flags });
        node_shared.state_set(rt, held, "removable", value_module.true_value);
    }
    const disposable = object.create_object(rt, value_module.null_value);
    const key = try global_symbol_key(rt, "dispose");
    const dispose_name = "[Symbol.dispose]";
    _ = define_keyed_method(rt, disposable, key, dispose_abort_listener, dispose_name, 0, held);
    return node_shared.finish_construct(made, disposable);
}

//
// Calls the listener addAbortListener queued for a signal that had already aborted,
// with no arguments and no `this`.
//
pub fn queued_abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const listener = try node_shared.state_get(rt, held, "listener");
    const result = try function.call(rt, listener, undefined_value, &.{});
    return result;
}

//
// Takes the listener off the signal for the disposable's Symbol.dispose method when
// addAbortListener added it, and does nothing when the signal had already aborted.
//
pub fn dispose_abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const removable = try node_shared.state_get(rt, held, "removable");
    if (!conversions.to_boolean(removable)) {
        return undefined_value;
    }
    const signal = try node_shared.state_get(rt, held, "signal");
    const listener = try node_shared.state_get(rt, held, "listener");
    const abort_name = node_shared.text_value(rt, "abort");
    _ = try node_shared.call_method(rt, signal, "removeEventListener", &.{ abort_name, listener });
    return undefined_value;
}

test {
    _ = @import("node-events.test.zig");
}
