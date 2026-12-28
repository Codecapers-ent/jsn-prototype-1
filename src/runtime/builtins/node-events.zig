//
// node:events, node v26.15.0's lib/events.js translated to Zig function by function, with
// addAbortListener from lib/internal/events/abort_listener.js, which events.js re-exports.
// Each function keeps node's branches, reads, calls and errors in node's order.
//
// How the JavaScript maps here:
//
// - The module's top-level bindings (the symbols, defaultMaxListeners, the lazily made
//   EventEmitterAsyncResource) live in the shared state, which every function the module
//   makes holds in its first slot.
// - Closures keep their variables in a state object of their own, held in the closure's
//   first slot.
// - Primordials (ReflectApply, ArrayPrototypeSlice, PromiseResolve, ObjectGetPrototypeOf
//   and the rest) are the intrinsics called directly, never read from the global object.
// - events.js requires internal/event_target, internal/fixed_queue and async_hooks lazily.
//   node:internal/globals/event-target hands its state over through register_event_target
//   when it runs (every program that holds node:events holds it, through the global_modules
//   mask of this module's entry in src/lib/node-modules.zig); node:internal/fixed_queue and
//   node:async_hooks are dependencies.
//
// The dependencies are node:internal/errors, node:async_hooks and node:internal/fixed_queue,
// in that order. docs/events.md explains the module.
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
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The values events.js takes from internal/errors and internal/validators (which in jsn are
// both node:internal/errors).
//
pub const error_names = [_][]const u8{
    "AbortError",       "ERR_INVALID_ARG_TYPE", "ERR_UNHANDLED_ERROR", "genericNodeError",
    "kEnhanceStackBeforeInspector", "inspect",  "validateInteger",     "validateAbortSignal",
    "validateBoolean",  "validateFunction",     "validateNumber",      "validateObject",
    "validateString",
};

//
// Fills node:events' exports: module.exports is EventEmitter, so its default export, and the
// named exports are its own properties, read as node's ESM facade of a built-in reads them
// (EventEmitterAsyncResource through its getter, which makes the class).
//
pub fn evaluate_events(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = try make_module_state(rt);
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    node_shared.state_set(rt, state, "AsyncResource", try node_modules.dependency_export(rt, index, 1, "AsyncResource"));
    node_shared.state_set(rt, state, "FixedQueue", try node_modules.dependency_export(rt, index, 2, "default"));
    const emitter = try create_events(rt, state);
    try node_modules.set_export(rt, index, "default", emitter);
    const names = [_][]const u8{
        "EventEmitter", "EventEmitterAsyncResource", "errorMonitor", "captureRejectionSymbol",
        "getEventListeners", "listenerCount", "getMaxListeners", "setMaxListeners", "once",
        "on", "addAbortListener", "init", "usingDomains", "captureRejections", "defaultMaxListeners",
    };
    for (names) |name| {
        try node_modules.set_export(rt, index, name, try get_named(rt, emitter, name));
    }
}

//
// Makes the module state with events.js's top-level symbols, in node's order, and
// defaultMaxListeners at 10.
//
pub fn make_module_state(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    // const kRejection = SymbolFor('nodejs.rejection');
    node_shared.state_set(rt, state, "kRejection", registered_symbol(rt, "nodejs.rejection"));
    const made = [_][2][]const u8{
        .{ "kCapture", "kCapture" },
        .{ "kErrorMonitor", "events.errorMonitor" },
        .{ "kShapeMode", "shapeMode" },
        .{ "kEmitting", "events.emitting" },
        .{ "kMaxEventTargetListeners", "events.maxEventTargetListeners" },
        .{ "kMaxEventTargetListenersWarned", "events.maxEventTargetListenersWarned" },
        // internal/events/symbols' kFirstEventParam.
        .{ "kFirstEventParam", "kFirstEventParam" },
    };
    for (made) |entry| {
        node_shared.state_set(rt, state, entry[0], symbol.create_symbol(rt, node_shared.text_value(rt, entry[1])));
    }
    node_shared.state_set(rt, state, "kWatermarkData", registered_symbol(rt, "nodejs.watermarkData"));
    node_shared.state_set(rt, state, "asyncEmitterStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "referencingStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "EventEmitterAsyncResource", undefined_value);
    // let defaultMaxListeners = 10;
    node_shared.state_set(rt, state, "defaultMaxListeners", value_module.from_number(10));
    return state;
}

//
// SymbolFor(key).
//
pub fn registered_symbol(rt: *Runtime, key: []const u8) Value {
    const symbol_builtins = @import("symbol.zig");
    return symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, key));
}

//
// The top level of events.js from `function EventEmitter(opts)` on, in node's order: the
// constructor's own properties, the prototype's fields and methods, and the helpers.
// Returns EventEmitter.
//
pub fn create_events(rt: *Runtime, state: Value) Thrown!Value {
    const emitter = node_shared.make_plain_function(rt, event_emitter_body, "EventEmitter", 1, state);
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    const prototype = try get_named(rt, emitter, "prototype");
    const data = attribute.default_data;
    // module.exports.addAbortListener = addAbortListener; and the rest.
    const add_abort = node_shared.make_plain_function(rt, add_abort_listener_body, "addAbortListener", 2, state);
    node_shared.state_set(rt, state, "addAbortListener", add_abort);
    node_shared.define_data(rt, emitter, "addAbortListener", add_abort, data);
    node_shared.define_data(rt, emitter, "once", node_shared.make_async_function(rt, once_body, "once", 2, state), data);
    node_shared.define_data(rt, emitter, "on", node_shared.make_plain_function(rt, on_body, "on", 2, state), data);
    node_shared.define_data(rt, emitter, "getEventListeners", node_shared.make_plain_function(rt, get_event_listeners_body, "getEventListeners", 2, state), data);
    node_shared.define_data(rt, emitter, "getMaxListeners", node_shared.make_plain_function(rt, get_max_listeners_body, "getMaxListeners", 1, state), data);
    node_shared.define_data(rt, emitter, "listenerCount", node_shared.make_plain_function(rt, listener_count_body, "listenerCount", 2, state), data);
    node_shared.define_data(rt, emitter, "EventEmitter", emitter, data);
    node_shared.define_data(rt, emitter, "usingDomains", false_value, data);
    node_shared.define_data(rt, emitter, "captureRejectionSymbol", try node_shared.state_get(rt, state, "kRejection"), data);
    define_accessor(rt, emitter, "captureRejections", "get", capture_rejections_getter, "set", capture_rejections_setter, state, attribute.enumerable);
    define_accessor(rt, emitter, "EventEmitterAsyncResource", "lazyEventEmitterAsyncResource", lazy_event_emitter_async_resource_body, null, null, state, attribute.enumerable | attribute.configurable);
    node_shared.define_data(rt, emitter, "errorMonitor", try node_shared.state_get(rt, state, "kErrorMonitor"), data);
    // ObjectDefineProperty(EventEmitter.prototype, kCapture, { value: false, writable: true, enumerable: false });
    object.define_property_with_attributes(rt, prototype, try node_shared.state_get(rt, state, "kCapture"), false_value, attribute.writable);
    node_shared.define_data(rt, prototype, "_events", undefined_value, data);
    node_shared.define_data(rt, prototype, "_eventsCount", value_module.from_number(0), data);
    node_shared.define_data(rt, prototype, "_maxListeners", undefined_value, data);
    define_accessor(rt, emitter, "defaultMaxListeners", "get", default_max_listeners_getter, "set", default_max_listeners_setter, state, attribute.enumerable);
    for ([_][]const u8{ "kMaxEventTargetListeners", "kMaxEventTargetListenersWarned" }) |name| {
        node_shared.define_data(rt, emitter, name, try node_shared.state_get(rt, state, name), 0);
    }
    // EventEmitter.setMaxListeners = function(n = defaultMaxListeners, ...eventTargets) and
    // EventEmitter.init = function(opts): anonymous function expressions, so named "".
    node_shared.define_data(rt, emitter, "setMaxListeners", node_shared.make_plain_function(rt, set_max_listeners_body, "", 0, state), data);
    node_shared.define_data(rt, emitter, "init", node_shared.make_plain_function(rt, init_body, "", 1, state), data);
    _ = define_plain_method(rt, prototype, "setMaxListeners", set_max_listeners_method, 1, state);
    _ = define_plain_method(rt, prototype, "getMaxListeners", get_max_listeners_method, 0, state);
    _ = define_plain_method(rt, prototype, "emit", emit_method, 1, state);
    const add = define_plain_method(rt, prototype, "addListener", add_listener_method, 2, state);
    node_shared.define_data(rt, prototype, "on", add, data);
    _ = define_plain_method(rt, prototype, "prependListener", prepend_listener_method, 2, state);
    _ = define_plain_method(rt, prototype, "once", once_method, 2, state);
    _ = define_plain_method(rt, prototype, "prependOnceListener", prepend_once_listener_method, 2, state);
    const remove = define_plain_method(rt, prototype, "removeListener", remove_listener_method, 2, state);
    node_shared.define_data(rt, prototype, "off", remove, data);
    _ = define_plain_method(rt, prototype, "removeAllListeners", remove_all_listeners_method, 1, state);
    _ = define_plain_method(rt, prototype, "listeners", listeners_method, 1, state);
    _ = define_plain_method(rt, prototype, "rawListeners", raw_listeners_method, 1, state);
    _ = define_plain_method(rt, prototype, "listenerCount", listener_count_method, 2, state);
    _ = define_plain_method(rt, prototype, "eventNames", event_names_method, 0, state);
    node_shared.state_set(rt, state, "enhanceStackTrace", node_shared.make_plain_function(rt, enhance_stack_trace_body, "enhanceStackTrace", 2, state));
    return emitter;
}

//
// Hands node:events the parts of internal/event_target it requires lazily: the module's
// state (Event, kEvents, kIsBeingDispatched, kTarget, kTrustEvent, kResistStopPropagation)
// and its isEventTarget.
//
pub fn register_event_target(rt: *Runtime, emitter: Value, target_state: Value, is_target: Value) Thrown!void {
    const state = define.slots_of(emitter)[0];
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "eventTargetState", target_state);
    node_shared.state_set(rt, state, "isEventTarget", is_target);
}

//
// require('internal/event_target')[name].
//
pub fn event_target_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    if (std.mem.eql(u8, name, "isEventTarget")) {
        return node_shared.state_get(rt, state, "isEventTarget");
    }
    return node_shared.state_get(rt, try node_shared.state_get(rt, state, "eventTargetState"), name);
}

//
// isEventTarget(value) of internal/event_target.
//
pub fn is_event_target(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    const is_target = try event_target_value(rt, state, "isEventTarget");
    return conversions.to_boolean(try function.call(rt, is_target, undefined_value, &.{value}));
}

// ---------------------------------------------------------------------------------------
// lazyEventEmitterAsyncResource
// ---------------------------------------------------------------------------------------

//
// lazyEventEmitterAsyncResource(): EventEmitterAsyncResource, made the first time it is
// asked for, with the EventEmitterReferencingAsyncResource its instances hold; the getter of
// EventEmitter.EventEmitterAsyncResource.
//
pub fn lazy_event_emitter_async_resource_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, try lazy_event_emitter_async_resource(rt, state));
}

//
// The body of lazyEventEmitterAsyncResource.
//
pub fn lazy_event_emitter_async_resource(rt: *Runtime, state: Value) Thrown!Value {
    const held = try node_shared.state_get(rt, state, "EventEmitterAsyncResource");
    if (held != undefined_value) {
        return held;
    }
    // const { AsyncResource } = require('async_hooks');
    const resource_class = try node_shared.state_get(rt, state, "AsyncResource");
    const resource_prototype = try get_named(rt, resource_class, "prototype");
    const referencing_prototype = object.create_object(rt, resource_prototype);
    const referencing = node_shared.create_class(rt, referencing_constructor, "EventEmitterReferencingAsyncResource", 3, referencing_prototype, resource_class, state);
    node_shared.define_accessor_on(rt, referencing_prototype, "eventEmitter", referencing_event_emitter, null, state, false);
    node_shared.state_set(rt, state, "EventEmitterReferencingAsyncResource", referencing);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = object.create_object(rt, try get_named(rt, emitter, "prototype"));
    const class = node_shared.create_class(rt, async_emitter_constructor, "EventEmitterAsyncResource", 0, prototype, emitter, state);
    node_shared.define_kept_method(rt, prototype, "emit", async_emitter_emit, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "emitDestroy", async_emitter_emit_destroy, 0, state, false, @src());
    node_shared.define_accessor_on(rt, prototype, "asyncId", async_emitter_async_id, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "triggerAsyncId", async_emitter_trigger_id, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "asyncResource", async_emitter_resource, null, state, false);
    node_shared.state_set(rt, state, "EventEmitterAsyncResource", class);
    return class;
}

//
// The state a #private field's WeakMap holds for `this`, or V8's private member TypeError.
//
pub fn private_state(rt: *Runtime, state: Value, map_name: []const u8, this: Value, member: []const u8) Thrown!Value {
    if (value_module.is_object(this)) {
        const held = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, map_name), "get", &.{this});
        if (held != undefined_value) {
            return held;
        }
    }
    return node_async_hooks.throw_private_member(rt, this, member);
}

//
// constructor(ee, type, options) of EventEmitterReferencingAsyncResource: super(type,
// options), then this.#eventEmitter = ee.
//
pub fn referencing_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "EventEmitterReferencingAsyncResource");
    const state = node_shared.state_of(call);
    const resource_class = try node_shared.state_get(rt, state, "AsyncResource");
    const instance = try function.construct(rt, resource_class, &.{ argument(call, 1), argument(call, 2) }, call.new_target);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "eventEmitter", argument(call, 0));
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "referencingStates"), "set", &.{ instance, held });
    return instance;
}

//
// get eventEmitter(): this.#eventEmitter.
//
pub fn referencing_event_emitter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try private_state(rt, node_shared.state_of(call), "referencingStates", call.this, "#eventEmitter");
    return node_shared.state_get(rt, held, "eventEmitter");
}

//
// constructor(options = undefined) of EventEmitterAsyncResource: a string option is the
// name; otherwise options.name, checked as a string when new.target is the class itself, or
// new.target's name. super(options) sets the emitter up, then this.#asyncResource is a new
// EventEmitterReferencingAsyncResource(this, name, options).
//
pub fn async_emitter_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "EventEmitterAsyncResource");
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    var name = undefined_value;
    if (value_module.is_string(options)) {
        name = options;
        options = undefined_value;
    } else {
        if (call.new_target == try node_shared.state_get(rt, state, "EventEmitterAsyncResource")) {
            try call_validator(rt, state, "validateString", &.{ try optional_named(rt, options, "name"), node_shared.text_value(rt, "options.name") });
        }
        name = try optional_named(rt, options, "name");
        if (!conversions.to_boolean(name)) {
            name = try get_named(rt, call.new_target, "name");
        }
    }
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const instance = try function.construct(rt, emitter, &.{options}, call.new_target);
    const referencing = try node_shared.state_get(rt, state, "EventEmitterReferencingAsyncResource");
    const resource = try function.construct(rt, referencing, &.{ instance, name, options }, referencing);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "asyncResource", resource);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "asyncEmitterStates"), "set", &.{ instance, held });
    return instance;
}

//
// this.#asyncResource.
//
pub fn async_emitter_held_resource(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try private_state(rt, node_shared.state_of(call), "asyncEmitterStates", call.this, "#asyncResource");
    return node_shared.state_get(rt, held, "asyncResource");
}

//
// emit(event, ...args): ArrayPrototypeUnshift(args, super.emit, this, event), then
// ReflectApply(asyncResource.runInAsyncScope, asyncResource, args). super.emit is read from
// the class prototype's own prototype, as `super` reads it.
//
pub fn async_emitter_emit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const resource = try async_emitter_held_resource(rt, call);
    const class = try node_shared.state_get(rt, state, "EventEmitterAsyncResource");
    const home = try object.get_prototype_of(rt, try get_named(rt, class, "prototype"));
    const super_emit = try object.get(rt, home, define.key_of(rt, "emit"), call.this);
    const gpa = runtime_state.system_allocator(rt);
    var arguments: std.ArrayList(Value) = .empty;
    defer arguments.deinit(gpa);
    runtime_state.root_values(rt, &arguments.items);
    defer runtime_state.unroot_values(rt, &arguments.items);
    arguments.appendSlice(gpa, &.{ super_emit, call.this, argument(call, 0) }) catch return errors.throw_range_error(rt, "Out of memory");
    if (call.arguments.len > 1) {
        arguments.appendSlice(gpa, call.arguments[1..]) catch return errors.throw_range_error(rt, "Out of memory");
    }
    return function.call(rt, try get_named(rt, resource, "runInAsyncScope"), resource, arguments.items);
}

//
// emitDestroy(): this.#asyncResource.emitDestroy().
//
pub fn async_emitter_emit_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try node_shared.call_method(rt, try async_emitter_held_resource(rt, call), "emitDestroy", &.{});
    return undefined_value;
}

//
// get asyncId(): this.#asyncResource.asyncId().
//
pub fn async_emitter_async_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.call_method(rt, try async_emitter_held_resource(rt, call), "asyncId", &.{});
}

//
// get triggerAsyncId(): this.#asyncResource.triggerAsyncId().
//
pub fn async_emitter_trigger_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.call_method(rt, try async_emitter_held_resource(rt, call), "triggerAsyncId", &.{});
}

//
// get asyncResource(): this.#asyncResource.
//
pub fn async_emitter_resource(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return async_emitter_held_resource(rt, call);
}

// ---------------------------------------------------------------------------------------
// EventEmitter, its accessors, setMaxListeners and init
// ---------------------------------------------------------------------------------------

//
// function EventEmitter(opts) { EventEmitter.init.call(this, opts); }
//
pub fn event_emitter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const init = try get_named(rt, try node_shared.state_get(rt, state, "EventEmitter"), "init");
    _ = try node_shared.call_method(rt, init, "call", &.{ this, argument(call, 0) });
    return node_shared.finish_construct(made, undefined_value);
}

//
// get() of EventEmitter.captureRejections: EventEmitter.prototype[kCapture].
//
pub fn capture_rejections_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const prototype = try get_named(rt, try node_shared.state_get(rt, state, "EventEmitter"), "prototype");
    return get_symbol(rt, state, prototype, "kCapture");
}

//
// set(value) of EventEmitter.captureRejections: validateBoolean(value,
// 'EventEmitter.captureRejections'), then EventEmitter.prototype[kCapture] = value.
//
pub fn capture_rejections_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    try call_validator(rt, state, "validateBoolean", &.{ value, node_shared.text_value(rt, "EventEmitter.captureRejections") });
    const prototype = try get_named(rt, try node_shared.state_get(rt, state, "EventEmitter"), "prototype");
    try set_symbol(rt, state, prototype, "kCapture", value);
    return undefined_value;
}

//
// get: function() of EventEmitter.defaultMaxListeners: the module's defaultMaxListeners.
//
pub fn default_max_listeners_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.state_get(rt, node_shared.state_of(call), "defaultMaxListeners");
}

//
// set: function(arg) of EventEmitter.defaultMaxListeners: validateNumber(arg,
// 'defaultMaxListeners', 0), then defaultMaxListeners = arg. The ESM named export keeps the
// value it had until module.syncBuiltinESMExports() runs, as node's does.
//
pub fn default_max_listeners_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    try call_validator(rt, state, "validateNumber", &.{ value, node_shared.text_value(rt, "defaultMaxListeners"), value_module.from_number(0) });
    node_shared.state_set(rt, state, "defaultMaxListeners", value);
    return undefined_value;
}

//
// checkListener(listener): validateFunction(listener, 'listener').
//
pub fn check_listener(rt: *Runtime, state: Value, listener: Value) Thrown!void {
    try call_validator(rt, state, "validateFunction", &.{ listener, node_shared.text_value(rt, "listener") });
}

//
// EventEmitter.setMaxListeners(n = defaultMaxListeners, ...eventTargets): the module default
// with no targets; otherwise each EventTarget gets [kMaxEventTargetListeners] = n and
// [kMaxEventTargetListenersWarned] = false, each object with a setMaxListeners method has it
// called, and anything else throws ERR_INVALID_ARG_TYPE.
//
pub fn set_max_listeners_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var n = argument(call, 0);
    if (n == undefined_value) {
        n = try node_shared.state_get(rt, state, "defaultMaxListeners");
    }
    try call_validator(rt, state, "validateNumber", &.{ n, node_shared.text_value(rt, "setMaxListeners"), value_module.from_number(0) });
    if (call.arguments.len <= 1) {
        node_shared.state_set(rt, state, "defaultMaxListeners", n);
        return node_shared.finish_construct(made, undefined_value);
    }
    for (call.arguments[1..]) |target| {
        if (try is_event_target(rt, state, target)) {
            try set_symbol(rt, state, target, "kMaxEventTargetListeners", n);
            try set_symbol(rt, state, target, "kMaxEventTargetListenersWarned", false_value);
        } else if (try named_is_function(rt, target, "setMaxListeners")) {
            _ = try node_shared.call_method(rt, target, "setMaxListeners", &.{n});
        } else {
            return throw_invalid_arg_type(rt, state, "eventTargets", try text_array(rt, &.{ "EventEmitter", "EventTarget" }), target);
        }
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// EventEmitter.init(opts): a fresh _events, _eventsCount 0 and shape mode off when this has
// no _events or only its prototype's, shape mode on otherwise; `this._maxListeners ||=
// undefined`; and [kCapture] from opts.captureRejections, checked as a boolean, or from
// EventEmitter.prototype.
//
pub fn init_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const opts = argument(call, 0);
    var fresh = (try get_named(rt, this, "_events")) == undefined_value;
    if (!fresh) {
        const prototype = try object.get_prototype_of(rt, try conversions.to_object(rt, this));
        fresh = (try get_named(rt, this, "_events")) == (try get_named(rt, prototype, "_events"));
    }
    if (fresh) {
        try set_named(rt, this, "_events", object.create_object(rt, null_value));
        try set_named(rt, this, "_eventsCount", value_module.from_number(0));
        try set_symbol(rt, state, this, "kShapeMode", false_value);
    } else {
        try set_symbol(rt, state, this, "kShapeMode", true_value);
    }
    if (!conversions.to_boolean(try get_named(rt, this, "_maxListeners"))) {
        try set_named(rt, this, "_maxListeners", undefined_value);
    }
    if (conversions.to_boolean(try optional_named(rt, opts, "captureRejections"))) {
        try call_validator(rt, state, "validateBoolean", &.{ try get_named(rt, opts, "captureRejections"), node_shared.text_value(rt, "options.captureRejections") });
        try set_symbol(rt, state, this, "kCapture", value_module.from_boolean(conversions.to_boolean(try get_named(rt, opts, "captureRejections"))));
    } else {
        const prototype = try get_named(rt, try node_shared.state_get(rt, state, "EventEmitter"), "prototype");
        try set_symbol(rt, state, this, "kCapture", try get_symbol(rt, state, prototype, "kCapture"));
    }
    return node_shared.finish_construct(made, undefined_value);
}

// ---------------------------------------------------------------------------------------
// addCatch and emitUnhandledRejectionOrErr
// ---------------------------------------------------------------------------------------

//
// addCatch(that, promise, type, args): when `that` captures rejections, a then of the
// promise whose rejection handler hands the error to emitUnhandledRejectionOrErr on the
// next tick; reading or calling then throwing emits 'error' with what it threw.
//
pub fn add_catch(rt: *Runtime, state: Value, that: Value, result: Value, event_type: Value, args: Value) Thrown!void {
    if (!conversions.to_boolean(try get_symbol(rt, state, that, "kCapture"))) {
        return;
    }
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "that", that);
    node_shared.state_set(rt, held, "type", event_type);
    node_shared.state_set(rt, held, "args", args);
    watch_result(rt, held, result) catch {
        const err = promise.take_exception(rt);
        _ = try node_shared.call_method(rt, that, "emit", &.{ node_shared.text_value(rt, "error"), err });
    };
}

//
// The try block of addCatch: const then = promise.then; if it is a function,
// then.call(promise, undefined, function(err) { ... }).
//
pub fn watch_result(rt: *Runtime, held: Value, result: Value) Thrown!void {
    const then = try get_named(rt, result, "then");
    if (node_shared.is_function_value(rt, then)) {
        const handler = node_shared.make_plain_function(rt, rejection_handler, "", 1, held);
        _ = try node_shared.call_method(rt, then, "call", &.{ result, undefined_value, handler });
    }
}

//
// function(err) of addCatch: process.nextTick(emitUnhandledRejectionOrErr, that, err, type,
// args).
//
pub fn rejection_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const emit_later = node_shared.make_plain_function(rt, emit_unhandled_rejection_or_err_body, "emitUnhandledRejectionOrErr", 4, state);
    const process = try node_shared.read_global(rt, "process");
    _ = try node_shared.call_method(rt, process, "nextTick", &.{
        emit_later,
        try node_shared.state_get(rt, held, "that"),
        argument(call, 0),
        try node_shared.state_get(rt, held, "type"),
        try node_shared.state_get(rt, held, "args"),
    });
    return node_shared.finish_construct(made, undefined_value);
}

//
// emitUnhandledRejectionOrErr(ee, err, type, args) as a function.
//
pub fn emit_unhandled_rejection_or_err_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try emit_unhandled_rejection_or_err(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3));
    return node_shared.finish_construct(made, undefined_value);
}

//
// emitUnhandledRejectionOrErr(ee, err, type, args): ee[kRejection](err, type, ...args) when
// it is a function; otherwise ee.emit('error', err) with ee[kCapture] false meanwhile and put
// back in a finally.
//
pub fn emit_unhandled_rejection_or_err(rt: *Runtime, state: Value, ee: Value, err: Value, event_type: Value, args: Value) Thrown!void {
    if (node_shared.is_function_value(rt, try get_symbol(rt, state, ee, "kRejection"))) {
        const gpa = runtime_state.system_allocator(rt);
        var values: std.ArrayList(Value) = .empty;
        defer values.deinit(gpa);
        runtime_state.root_values(rt, &values.items);
        defer runtime_state.unroot_values(rt, &values.items);
        values.appendSlice(gpa, &.{ err, event_type }) catch return errors.throw_range_error(rt, "Out of memory");
        try collect_iterable(rt, args, &values);
        const method = try get_symbol(rt, state, ee, "kRejection");
        _ = try function.call(rt, method, ee, values.items);
        return;
    }
    const prev = try get_symbol(rt, state, ee, "kCapture");
    const outcome = emit_error_without_capture(rt, state, ee, err);
    var thrown: ?Value = null;
    if (outcome) |_| {} else |_| {
        thrown = promise.take_exception(rt);
    }
    // finally { ee[kCapture] = prev; }
    try set_symbol(rt, state, ee, "kCapture", prev);
    if (thrown) |value| {
        return runtime_state.throw_value(rt, value);
    }
}

//
// The try block of emitUnhandledRejectionOrErr: ee[kCapture] = false; ee.emit('error', err).
//
pub fn emit_error_without_capture(rt: *Runtime, state: Value, ee: Value, err: Value) Thrown!void {
    try set_symbol(rt, state, ee, "kCapture", false_value);
    _ = try node_shared.call_method(rt, ee, "emit", &.{ node_shared.text_value(rt, "error"), err });
}

// ---------------------------------------------------------------------------------------
// setMaxListeners, getMaxListeners and emit
// ---------------------------------------------------------------------------------------

//
// EventEmitter.prototype.setMaxListeners(n): validateNumber(n, 'setMaxListeners', 0), then
// this._maxListeners = n; returns this.
//
pub fn set_max_listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const n = argument(call, 0);
    try call_validator(rt, state, "validateNumber", &.{ n, node_shared.text_value(rt, "setMaxListeners"), value_module.from_number(0) });
    try set_named(rt, this, "_maxListeners", n);
    return node_shared.finish_construct(made, this);
}

//
// _getMaxListeners(that): that._maxListeners, or EventEmitter.defaultMaxListeners when it
// is undefined, reading _maxListeners twice as node's does.
//
pub fn get_max_listeners_of(rt: *Runtime, state: Value, that: Value) Thrown!Value {
    if ((try get_named(rt, that, "_maxListeners")) == undefined_value) {
        return get_named(rt, try node_shared.state_get(rt, state, "EventEmitter"), "defaultMaxListeners");
    }
    return get_named(rt, that, "_maxListeners");
}

//
// EventEmitter.prototype.getMaxListeners(): _getMaxListeners(this).
//
pub fn get_max_listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    return node_shared.finish_construct(made, try get_max_listeners_of(rt, node_shared.state_of(call), this));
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
// getUnhandledErrorException(ee, args): an Error argument itself, given a
// [kEnhanceStackBeforeInspector] function, enhanceStackTrace bound to the emitter, the
// error and a stack captured here, for the fatal exception printer; any other argument in
// an ERR_UNHANDLED_ERROR of its inspected form (or the argument itself when inspect
// throws), holding the argument as its context.
//
pub fn get_unhandled_error_exception(rt: *Runtime, state: Value, ee: Value, rest: []const Value) Thrown!Value {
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
    if (function.call(rt, try node_shared.state_get(rt, state, "inspect"), undefined_value, &.{er})) |value| {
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
    if (!try object.define_own_property(rt, er, key, &descriptor)) {
        return errors.throw_type_error_key(rt, "Cannot redefine property: ", key, "");
    }
}

//
// EventEmitter.prototype.emit(type, ...args): runs the listeners of `type` with the
// arguments and returns whether there were any. An 'error' event first emits
// kErrorMonitor with the same arguments, and with no 'error' listener throws
// getUnhandledErrorException's error. A listener array is counted as emitting in
// handler[kEmitting] while its listeners run, read live, so a listener added or taken off
// meanwhile goes to a copy (ensureMutableListenerArray) and this emit does not see it.
// A listener's result that is neither undefined nor null goes to addCatch.
//
pub fn emit_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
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
        if (do_error and (try get_symbol(rt, state, events, "kErrorMonitor")) != undefined_value) {
            try emit_spread(rt, this, try node_shared.state_get(rt, state, "kErrorMonitor"), args);
        }
        // doError &&= events.error === undefined;
        if (do_error) {
            do_error = (try get_named(rt, events, "error")) == undefined_value;
        }
    } else if (!do_error) {
        return node_shared.finish_construct(made, false_value);
    }
    if (do_error) {
        const er = try get_unhandled_error_exception(rt, state, this, rest);
        return runtime_state.throw_value(rt, er); // Unhandled 'error' event
    }
    const handler = try get_key(rt, events, try conversions.to_property_key(rt, event_type));
    if (handler == undefined_value) {
        return node_shared.finish_construct(made, false_value);
    }
    if (node_shared.is_function_value(rt, handler)) {
        const result = try function.call(rt, handler, this, rest);
        if (result != undefined_value and result != null_value) {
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
    return node_shared.finish_construct(made, true_value);
}

//
// The loop of emit over a listener array: `for (let i = 0; i < handler.length; ++i)`, each
// listener read and called with ReflectApply as the loop reaches it.
//
pub fn emit_each(rt: *Runtime, state: Value, this: Value, handler: Value, event_type: Value, rest: []const Value, args: Value) Thrown!void {
    var index: f64 = 0;
    while (try operators.compare(rt, .less, value_module.from_number(index), try get_named(rt, handler, "length"))) : (index += 1) {
        const listener = try get_key(rt, handler, try conversions.to_property_key(rt, value_module.from_number(index)));
        const result = try function.call(rt, listener, this, rest);
        if (result != undefined_value and result != null_value) {
            try add_catch(rt, state, this, result, event_type, args);
        }
    }
}

//
// this.emit(type, ...args), the arguments spread from the array `args`.
//
pub fn emit_spread(rt: *Runtime, emitter: Value, event_type: Value, args: Value) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    var values: std.ArrayList(Value) = .empty;
    defer values.deinit(gpa);
    runtime_state.root_values(rt, &values.items);
    defer runtime_state.unroot_values(rt, &values.items);
    values.append(gpa, event_type) catch return errors.throw_range_error(rt, "Out of memory");
    try collect_iterable(rt, args, &values);
    _ = try node_shared.call_method(rt, emitter, "emit", values.items);
}

// ---------------------------------------------------------------------------------------
// Adding and removing listeners
// ---------------------------------------------------------------------------------------

//
// _addListener(target, type, listener, prepend): checks the listener, makes the events
// object on the first listener, emits 'newListener' first when there is one (reading
// _events again, as a newListener listener may replace it), stores one listener as
// itself and two or more as an array counted by kEmitting, made mutable before a
// listener goes into it, and warns once when the array passes _getMaxListeners. Returns
// the target.
//
pub fn add_listener_internal(rt: *Runtime, state: Value, target: Value, event_type: Value, listener: Value, prepend: bool) Thrown!Value {
    try check_listener(rt, state, listener);
    var events = try get_named(rt, target, "_events");
    var existing = undefined_value;
    if (events == undefined_value) {
        events = object.create_object(rt, null_value);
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
// warnMaxListenersExceeded(target, type, existing, m): marks the array warned and gives
// process.emitWarning a genericNodeError named MaxListenersExceededWarning, with the
// emitter, the type and the count, whose message shows the target by inspect at depth -1.
//
pub fn warn_max_listeners_exceeded(rt: *Runtime, state: Value, target: Value, event_type: Value, existing: Value, m: Value) Thrown!void {
    try set_named(rt, existing, "warned", true_value);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "depth", value_module.from_number(-1), attribute.default_data);
    const shown = try function.call(rt, try node_shared.state_get(rt, state, "inspect"), undefined_value, &.{ target, options });
    // String(type), which gives a symbol's descriptive string.
    const type_text = try function.call(rt, runtime_state.intrinsic(rt, .string_constructor), undefined_value, &.{event_type});
    const pieces = [_]Value{
        node_shared.text_value(rt, "Possible EventEmitter memory leak detected. "),
        try conversions.to_string(rt, try get_named(rt, existing, "length")),
        node_shared.text_value(rt, " "),
        type_text,
        node_shared.text_value(rt, " listeners added to "),
        try conversions.to_string(rt, shown),
        node_shared.text_value(rt, ". MaxListeners is "),
        try conversions.to_string(rt, m),
        node_shared.text_value(rt, ". Use emitter.setMaxListeners() to increase limit"),
    };
    var message = pieces[0];
    for (pieces[1..]) |piece| {
        message = try string.concat(rt, message, piece);
    }
    const properties = object.create_plain_object(rt);
    node_shared.define_data(rt, properties, "name", node_shared.text_value(rt, "MaxListenersExceededWarning"), attribute.default_data);
    node_shared.define_data(rt, properties, "emitter", target, attribute.default_data);
    node_shared.define_data(rt, properties, "type", event_type, attribute.default_data);
    node_shared.define_data(rt, properties, "count", try get_named(rt, existing, "length"), attribute.default_data);
    const w = try function.call(rt, try node_shared.state_get(rt, state, "genericNodeError"), undefined_value, &.{ message, properties });
    const process = try node_shared.read_global(rt, "process");
    _ = try node_shared.call_method(rt, process, "emitWarning", &.{w});
}

//
// EventEmitter.prototype.addListener(type, listener), which on is too.
//
pub fn add_listener_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    return node_shared.finish_construct(made, try add_listener_internal(rt, node_shared.state_of(call), this, argument(call, 0), argument(call, 1), false));
}

//
// EventEmitter.prototype.prependListener(type, listener).
//
pub fn prepend_listener_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    return node_shared.finish_construct(made, try add_listener_internal(rt, node_shared.state_of(call), this, argument(call, 0), argument(call, 1), true));
}

//
// _onceWrap(target, type, listener): the function `wrapper`, which on its first call marks
// itself fired, takes itself off the target and runs the listener on the target with its
// arguments, and does nothing after; wrapper.listener is the listener. The closure's
// variables live in its state.
//
pub fn once_wrap(rt: *Runtime, target: Value, event_type: Value, listener: Value) Thrown!Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "fired", false_value);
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
    if (try node_shared.state_get(rt, held, "fired") == true_value) {
        return node_shared.finish_construct(made, undefined_value);
    }
    node_shared.state_set(rt, held, "fired", true_value);
    const target = try node_shared.state_get(rt, held, "target");
    _ = try node_shared.call_method(rt, target, "removeListener", &.{ try node_shared.state_get(rt, held, "type"), try node_shared.state_get(rt, held, "wrapper") });
    const result = try function.call(rt, try node_shared.state_get(rt, held, "listener"), target, call.arguments);
    return node_shared.finish_construct(made, result);
}

//
// EventEmitter.prototype.once(type, listener): checkListener, then this.on(type,
// _onceWrap(this, type, listener)); returns this.
//
pub fn once_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    try check_listener(rt, state, argument(call, 1));
    const wrapped = try once_wrap(rt, this, argument(call, 0), argument(call, 1));
    _ = try node_shared.call_method(rt, this, "on", &.{ argument(call, 0), wrapped });
    return node_shared.finish_construct(made, this);
}

//
// EventEmitter.prototype.prependOnceListener(type, listener): checkListener, then
// this.prependListener(type, _onceWrap(this, type, listener)); returns this.
//
pub fn prepend_once_listener_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    try check_listener(rt, state, argument(call, 1));
    const wrapped = try once_wrap(rt, this, argument(call, 0), argument(call, 1));
    _ = try node_shared.call_method(rt, this, "prependListener", &.{ argument(call, 0), wrapped });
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
            try set_named(rt, this, "_events", object.create_object(rt, null_value));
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
            try set_key(rt, events, try conversions.to_property_key(rt, event_type), try get_key(rt, list, object.index_key(0)));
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
    const start = try operators.numeric(rt, .subtract, try get_named(rt, list, "length"), value_module.from_number(1));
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
// EventEmitter.prototype.removeAllListeners(type): with no 'removeListener' listener, clears
// everything (no argument) or the one type; otherwise removes each type but
// 'removeListener' through itself, then 'removeListener', or one type's listeners last
// first through removeListener. Shape mode goes off where node turns it off.
//
pub fn remove_all_listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const event_type = argument(call, 0);
    const no_argument = call.arguments.len == 0;
    const events = try get_named(rt, this, "_events");
    if (events == undefined_value) {
        return node_shared.finish_construct(made, this);
    }
    if ((try get_named(rt, events, "removeListener")) == undefined_value) {
        if (no_argument) {
            try set_named(rt, this, "_events", object.create_object(rt, null_value));
            try set_named(rt, this, "_eventsCount", value_module.from_number(0));
        } else if ((try get_key(rt, events, try conversions.to_property_key(rt, event_type))) != undefined_value) {
            const count = try operators.step_numeric(rt, try get_named(rt, this, "_eventsCount"), -1);
            try set_named(rt, this, "_eventsCount", count);
            if (operators.strictly_equal(rt, count, value_module.from_number(0))) {
                try set_named(rt, this, "_events", object.create_object(rt, null_value));
            } else {
                try delete_key(rt, events, try conversions.to_property_key(rt, event_type));
            }
        }
        try set_symbol(rt, state, this, "kShapeMode", false_value);
        return node_shared.finish_construct(made, this);
    }
    if (no_argument) {
        const keys = try node_shared.call_primordial(rt, @import("proxy-reflect.zig").reflect_own_keys, undefined_value, &.{events});
        const count = try node_shared.array_length(rt, keys);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const key = try node_shared.array_at(rt, keys, index);
            if (operators.strictly_equal(rt, key, node_shared.text_value(rt, "removeListener"))) continue;
            _ = try node_shared.call_method(rt, this, "removeAllListeners", &.{key});
        }
        _ = try node_shared.call_method(rt, this, "removeAllListeners", &.{node_shared.text_value(rt, "removeListener")});
        try set_named(rt, this, "_events", object.create_object(rt, null_value));
        try set_named(rt, this, "_eventsCount", value_module.from_number(0));
        try set_symbol(rt, state, this, "kShapeMode", false_value);
        return node_shared.finish_construct(made, this);
    }
    const listeners = try get_key(rt, events, try conversions.to_property_key(rt, event_type));
    if (node_shared.is_function_value(rt, listeners)) {
        _ = try node_shared.call_method(rt, this, "removeListener", &.{ event_type, listeners });
    } else if (listeners != undefined_value) {
        // LIFO order
        var index = try conversions.to_number(rt, try operators.numeric(rt, .subtract, try get_named(rt, listeners, "length"), value_module.from_number(1)));
        while (index >= 0) : (index -= 1) {
            const listener = try get_key(rt, listeners, try conversions.to_property_key(rt, value_module.from_number(index)));
            _ = try node_shared.call_method(rt, this, "removeListener", &.{ event_type, listener });
        }
    }
    return node_shared.finish_construct(made, this);
}

// ---------------------------------------------------------------------------------------
// Reading listeners
// ---------------------------------------------------------------------------------------

//
// _listeners(target, type, unwrap): [] without events or listeners; a lone listener in an
// array, unwrapped to listener.listener || listener when asked; an array through
// unwrapListeners or arrayClone.
//
pub fn listeners_of(rt: *Runtime, target: Value, event_type: Value, unwrap: bool) Thrown!Value {
    const events = try get_named(rt, target, "_events");
    if (events == undefined_value) {
        return node_shared.make_array(rt);
    }
    const evlistener = try get_key(rt, events, try conversions.to_property_key(rt, event_type));
    if (evlistener == undefined_value) {
        return node_shared.make_array(rt);
    }
    if (node_shared.is_function_value(rt, evlistener)) {
        if (unwrap) {
            var shown = try get_named(rt, evlistener, "listener");
            if (!conversions.to_boolean(shown)) {
                shown = evlistener;
            }
            return array_of(rt, &.{shown});
        }
        return array_of(rt, &.{evlistener});
    }
    if (unwrap) {
        return unwrap_listeners(rt, evlistener);
    }
    return array_clone(rt, evlistener);
}

//
// EventEmitter.prototype.listeners(type): _listeners(this, type, true).
//
pub fn listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    return node_shared.finish_construct(made, try listeners_of(rt, this, argument(call, 0), true));
}

//
// EventEmitter.prototype.rawListeners(type): _listeners(this, type, false).
//
pub fn raw_listeners_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    return node_shared.finish_construct(made, try listeners_of(rt, this, argument(call, 0), false));
}

//
// EventEmitter.prototype.listenerCount(type, listener): the listeners of `type`, or, with a
// listener that is neither undefined nor null, those that are it or wrap it.
//
pub fn listener_count_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    const listener = argument(call, 1);
    const events = try get_named(rt, this, "_events");
    if (events != undefined_value) {
        const evlistener = try get_key(rt, events, try conversions.to_property_key(rt, argument(call, 0)));
        if (node_shared.is_function_value(rt, evlistener)) {
            if (!value_module.is_nullish(listener)) {
                const matches = listener == evlistener or listener == try get_named(rt, evlistener, "listener");
                return node_shared.finish_construct(made, value_module.from_number(if (matches) 1 else 0));
            }
            return node_shared.finish_construct(made, value_module.from_number(1));
        } else if (evlistener != undefined_value) {
            if (!value_module.is_nullish(listener)) {
                var matching: f64 = 0;
                const length = try get_named(rt, evlistener, "length");
                var index: f64 = 0;
                while (try operators.compare(rt, .less, value_module.from_number(index), length)) : (index += 1) {
                    const entry = try get_key(rt, evlistener, try conversions.to_property_key(rt, value_module.from_number(index)));
                    if (entry == listener or (try get_named(rt, entry, "listener")) == listener) {
                        matching += 1;
                    }
                }
                return node_shared.finish_construct(made, value_module.from_number(matching));
            }
            return node_shared.finish_construct(made, try get_named(rt, evlistener, "length"));
        }
    }
    return node_shared.finish_construct(made, value_module.from_number(0));
}

//
// EventEmitter.prototype.eventNames(): [] at an _eventsCount of 0; otherwise every own key
// of _events, ReflectOwnKeys's order, whose value is not undefined.
//
pub fn event_names_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = effective_this(made, call.this);
    if (operators.strictly_equal(rt, try get_named(rt, this, "_eventsCount"), value_module.from_number(0))) {
        return node_shared.finish_construct(made, node_shared.make_array(rt));
    }
    const events = try get_named(rt, this, "_events");
    const names = node_shared.make_array(rt);
    const keys = try node_shared.call_primordial(rt, @import("proxy-reflect.zig").reflect_own_keys, undefined_value, &.{events});
    const count = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        if ((try get_key(rt, events, key)) != undefined_value) {
            _ = try node_shared.call_primordial(rt, @import("array.zig").push, names, &.{key});
        }
    }
    return node_shared.finish_construct(made, names);
}

//
// arrayClone(arr): a new array of arr's entries, written out for two to six entries and
// made by ArrayPrototypeSlice otherwise, as node's is.
//
pub fn array_clone(rt: *Runtime, arr: Value) Thrown!Value {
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
    return node_shared.call_primordial(rt, @import("array.zig").slice, arr, &.{});
}

//
// cloneEventListenerArray(arr): arrayClone's copy, counted as not emitting, keeping
// arr's warned mark.
//
pub fn clone_event_listener_array(rt: *Runtime, state: Value, arr: Value) Thrown!Value {
    const copy = try array_clone(rt, arr);
    try set_symbol(rt, state, copy, "kEmitting", value_module.from_number(0));
    if (conversions.to_boolean(try get_named(rt, arr, "warned"))) {
        try set_named(rt, copy, "warned", true_value);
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
// unwrapListeners(arr): arrayClone's copy with each entry whose .listener is a function
// replaced by it.
//
pub fn unwrap_listeners(rt: *Runtime, arr: Value) Thrown!Value {
    const ret = try array_clone(rt, arr);
    var index: f64 = 0;
    while (try operators.compare(rt, .less, value_module.from_number(index), try get_named(rt, ret, "length"))) : (index += 1) {
        const key = try conversions.to_property_key(rt, value_module.from_number(index));
        const orig = try get_named(rt, try get_key(rt, ret, key), "listener");
        if (node_shared.is_function_value(rt, orig)) {
            try set_key(rt, ret, key, orig);
        }
    }
    return ret;
}

//
// getEventListeners(emitterOrTarget, type): emitterOrTarget.listeners(type) for an emitter;
// for an EventTarget, each listener of its list for `type`, a weak one dereferenced; and
// ERR_INVALID_ARG_TYPE otherwise.
//
pub fn get_event_listeners_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const target = argument(call, 0);
    const event_type = argument(call, 1);
    if (try named_is_function(rt, target, "listeners")) {
        return node_shared.finish_construct(made, try node_shared.call_method(rt, target, "listeners", &.{event_type}));
    }
    if (try is_event_target(rt, state, target)) {
        const root = try target_root(rt, state, target, event_type);
        const listeners = node_shared.make_array(rt);
        var handler = try optional_named(rt, root, "next");
        while ((try optional_named(rt, handler, "listener")) != undefined_value) {
            const deref = try optional_named(rt, try get_named(rt, handler, "listener"), "deref");
            const listener = if (conversions.to_boolean(deref))
                try node_shared.call_method(rt, try get_named(rt, handler, "listener"), "deref", &.{})
            else
                try get_named(rt, handler, "listener");
            _ = try node_shared.call_method(rt, listeners, "push", &.{listener});
            handler = try get_named(rt, handler, "next");
        }
        return node_shared.finish_construct(made, listeners);
    }
    return throw_invalid_arg_type(rt, state, "emitter", try text_array(rt, &.{ "EventEmitter", "EventTarget" }), target);
}

//
// emitterOrTarget[kEvents]?.get(type).
//
pub fn target_root(rt: *Runtime, state: Value, target: Value, event_type: Value) Thrown!Value {
    const events = try get_key(rt, target, try event_target_value(rt, state, "kEvents"));
    if (value_module.is_nullish(events)) {
        return undefined_value;
    }
    return node_shared.call_method(rt, events, "get", &.{event_type});
}

//
// getMaxListeners(emitterOrTarget): _getMaxListeners for an object with a getMaxListeners
// method, its [kMaxEventTargetListeners] when that is a number, and ERR_INVALID_ARG_TYPE
// otherwise.
//
pub fn get_max_listeners_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const target = argument(call, 0);
    if (try optional_is_function(rt, target, "getMaxListeners")) {
        return node_shared.finish_construct(made, try get_max_listeners_of(rt, state, target));
    }
    if (!value_module.is_nullish(target) and value_module.is_number(try get_symbol(rt, state, target, "kMaxEventTargetListeners"))) {
        return node_shared.finish_construct(made, try get_symbol(rt, state, target, "kMaxEventTargetListeners"));
    }
    return throw_invalid_arg_type(rt, state, "emitter", try text_array(rt, &.{ "EventEmitter", "EventTarget" }), target);
}

//
// listenerCount(emitterOrTarget, type): emitterOrTarget.listenerCount(type) for an emitter,
// the size of an EventTarget's list for `type` (0 without one), and ERR_INVALID_ARG_TYPE
// otherwise.
//
pub fn listener_count_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const target = argument(call, 0);
    const event_type = argument(call, 1);
    if (try named_is_function(rt, target, "listenerCount")) {
        return node_shared.finish_construct(made, try node_shared.call_method(rt, target, "listenerCount", &.{event_type}));
    }
    if (try is_event_target(rt, state, target)) {
        const size = try optional_named(rt, try target_root(rt, state, target, event_type), "size");
        return node_shared.finish_construct(made, if (value_module.is_nullish(size)) value_module.from_number(0) else size);
    }
    return throw_invalid_arg_type(rt, state, "emitter", try text_array(rt, &.{ "EventEmitter", "EventTarget" }), target);
}

// ---------------------------------------------------------------------------------------
// once
// ---------------------------------------------------------------------------------------

//
// async function once(emitter, name, options = kEmptyObject): its body's promise, or a
// promise rejected with what the body threw.
//
pub fn once_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const outer = promise.create_intrinsic_promise(rt);
    if (once_inner(rt, state, argument(call, 0), argument(call, 1), argument(call, 2))) |value| {
        promise.resolve_promise(rt, outer, value);
    } else |_| {
        promise.reject_promise(rt, outer, promise.take_exception(rt));
    }
    return outer;
}

//
// The body of once: validates the options and signal, throws an AbortError for a signal that
// has aborted, and returns new Promise of the resolver, errorListener and abortListener.
//
pub fn once_inner(rt: *Runtime, state: Value, emitter: Value, name: Value, given_options: Value) Thrown!Value {
    var options = given_options;
    if (options == undefined_value) {
        options = try empty_object(rt);
    }
    try call_validator(rt, state, "validateObject", &.{ options, node_shared.text_value(rt, "options") });
    const signal = try get_named(rt, options, "signal");
    try call_validator(rt, state, "validateAbortSignal", &.{ signal, node_shared.text_value(rt, "options.signal") });
    if (conversions.to_boolean(try optional_named(rt, signal, "aborted"))) {
        return runtime_state.throw_value(rt, try make_abort_error(rt, state, try get_named(rt, signal, "reason")));
    }
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "emitter", emitter);
    node_shared.state_set(rt, held, "name", name);
    node_shared.state_set(rt, held, "signal", signal);
    const executor = make_closure(rt, once_executor, "", 2, held);
    const promise_class = runtime_state.intrinsic(rt, .promise_constructor);
    return function.construct(rt, promise_class, &.{executor}, promise_class);
}

//
// { __proto__: null, once: true, [kResistStopPropagation]: true }.
//
pub fn make_listener_flags(rt: *Runtime, state: Value) Thrown!Value {
    const flags = object.create_object(rt, null_value);
    node_shared.define_data(rt, flags, "once", true_value, attribute.default_data);
    try object.set_property(rt, flags, try event_target_value(rt, state, "kResistStopPropagation"), true_value);
    return flags;
}

//
// The executor of once's promise: errorListener, resolver and abortListener; the resolver
// added for `name` with once and kResistStopPropagation; errorListener on 'error' through
// emitter.once for a name other than 'error' when there is one; and abortListener on the
// signal with flags of its own.
//
pub fn once_executor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const given = node_shared.state_of(call);
    const state = try node_shared.state_get(rt, given, "moduleState");
    const emitter = try node_shared.state_get(rt, given, "emitter");
    const name = try node_shared.state_get(rt, given, "name");
    const signal = try node_shared.state_get(rt, given, "signal");
    node_shared.state_set(rt, given, "resolve", argument(call, 0));
    node_shared.state_set(rt, given, "reject", argument(call, 1));
    node_shared.state_set(rt, given, "errorListener", make_closure(rt, once_error_listener, "errorListener", 1, given));
    const resolver = make_closure(rt, once_resolver, "resolver", 0, given);
    node_shared.state_set(rt, given, "resolver", resolver);
    node_shared.state_set(rt, given, "abortListener", node_shared.make_plain_function(rt, once_abort_listener, "abortListener", 0, given));
    try event_target_agnostic_add_listener(rt, state, emitter, name, resolver, try make_listener_flags(rt, state));
    if (!operators.strictly_equal(rt, name, node_shared.text_value(rt, "error")) and try named_is_function(rt, emitter, "once")) {
        _ = try node_shared.call_method(rt, emitter, "once", &.{ node_shared.text_value(rt, "error"), try node_shared.state_get(rt, given, "errorListener") });
    }
    if (!value_module.is_nullish(signal)) {
        try event_target_agnostic_add_listener(rt, state, signal, node_shared.text_value(rt, "abort"), try node_shared.state_get(rt, given, "abortListener"), try make_listener_flags(rt, state));
    }
    return undefined_value;
}

//
// errorListener(err) of once: emitter.removeListener(name, resolver), the abort listener
// off the signal, then reject(err).
//
pub fn once_error_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, held, "emitter"), "removeListener", &.{ try node_shared.state_get(rt, held, "name"), try node_shared.state_get(rt, held, "resolver") });
    const signal = try node_shared.state_get(rt, held, "signal");
    if (!value_module.is_nullish(signal)) {
        try event_target_agnostic_remove_listener(rt, state, signal, node_shared.text_value(rt, "abort"), try node_shared.state_get(rt, held, "abortListener"), undefined_value);
    }
    _ = try function.call(rt, try node_shared.state_get(rt, held, "reject"), undefined_value, &.{argument(call, 0)});
    return undefined_value;
}

//
// resolver(...args) of once: errorListener off when the emitter has removeListener, the
// abort listener off the signal, then resolve(args).
//
pub fn once_resolver(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const emitter = try node_shared.state_get(rt, held, "emitter");
    if (try named_is_function(rt, emitter, "removeListener")) {
        _ = try node_shared.call_method(rt, emitter, "removeListener", &.{ node_shared.text_value(rt, "error"), try node_shared.state_get(rt, held, "errorListener") });
    }
    const signal = try node_shared.state_get(rt, held, "signal");
    if (!value_module.is_nullish(signal)) {
        try event_target_agnostic_remove_listener(rt, state, signal, node_shared.text_value(rt, "abort"), try node_shared.state_get(rt, held, "abortListener"), undefined_value);
    }
    _ = try function.call(rt, try node_shared.state_get(rt, held, "resolve"), undefined_value, &.{try array_of(rt, call.arguments)});
    return undefined_value;
}

//
// function abortListener() of once: the resolver and errorListener off the emitter, then
// reject(new AbortError(undefined, { cause: signal?.reason })).
//
pub fn once_abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const emitter = try node_shared.state_get(rt, held, "emitter");
    try event_target_agnostic_remove_listener(rt, state, emitter, try node_shared.state_get(rt, held, "name"), try node_shared.state_get(rt, held, "resolver"), undefined_value);
    try event_target_agnostic_remove_listener(rt, state, emitter, node_shared.text_value(rt, "error"), try node_shared.state_get(rt, held, "errorListener"), undefined_value);
    const reason = try optional_named(rt, try node_shared.state_get(rt, held, "signal"), "reason");
    _ = try function.call(rt, try node_shared.state_get(rt, held, "reject"), undefined_value, &.{try make_abort_error(rt, state, reason)});
    return node_shared.finish_construct(made, undefined_value);
}

//
// new AbortError(undefined, { cause }).
//
pub fn make_abort_error(rt: *Runtime, state: Value, cause: Value) Thrown!Value {
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "cause", cause, attribute.default_data);
    return node_shared.make_node_error(rt, try node_shared.state_get(rt, state, "AbortError"), &.{ undefined_value, options });
}

//
// createIterResult(value, done): { value, done }.
//
pub fn create_iter_result(rt: *Runtime, value: Value, done: Value) Value {
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "value", value, attribute.default_data);
    node_shared.define_data(rt, made, "done", done, attribute.default_data);
    return made;
}

//
// eventTargetAgnosticRemoveListener(emitter, name, listener, flags): removeListener for an
// emitter, removeEventListener with the flags for a target, ERR_INVALID_ARG_TYPE otherwise.
//
pub fn event_target_agnostic_remove_listener(rt: *Runtime, state: Value, emitter: Value, name: Value, listener: Value, flags: Value) Thrown!void {
    if (try named_is_function(rt, emitter, "removeListener")) {
        _ = try node_shared.call_method(rt, emitter, "removeListener", &.{ name, listener });
    } else if (try named_is_function(rt, emitter, "removeEventListener")) {
        _ = try node_shared.call_method(rt, emitter, "removeEventListener", &.{ name, listener, flags });
    } else {
        return throw_invalid_arg_type(rt, state, "emitter", node_shared.text_value(rt, "EventEmitter"), emitter);
    }
}

//
// eventTargetAgnosticAddListener(emitter, name, listener, flags): once or on for an emitter,
// as flags?.once says, addEventListener with the flags for a target, ERR_INVALID_ARG_TYPE
// otherwise.
//
pub fn event_target_agnostic_add_listener(rt: *Runtime, state: Value, emitter: Value, name: Value, listener: Value, flags: Value) Thrown!void {
    if (try named_is_function(rt, emitter, "on")) {
        if (conversions.to_boolean(try optional_named(rt, flags, "once"))) {
            _ = try node_shared.call_method(rt, emitter, "once", &.{ name, listener });
        } else {
            _ = try node_shared.call_method(rt, emitter, "on", &.{ name, listener });
        }
    } else if (try named_is_function(rt, emitter, "addEventListener")) {
        _ = try node_shared.call_method(rt, emitter, "addEventListener", &.{ name, listener, flags });
    } else {
        return throw_invalid_arg_type(rt, state, "emitter", node_shared.text_value(rt, "EventEmitter"), emitter);
    }
}

// ---------------------------------------------------------------------------------------
// on
// ---------------------------------------------------------------------------------------

//
// on(emitter, event, options = kEmptyObject): an async iterator of `event`'s events. It
// checks the options, signal and water marks, keeps the unconsumed events and promises in
// two FixedQueues, listens through listenersController for the event (its first argument
// alone with options[kFirstEventParam]), for 'error' on an emitter, for each of
// options.close, and for the signal through addAbortListener. Its variables live in the
// state `held`, which its functions hold.
//
pub fn on_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const emitter = argument(call, 0);
    const event = argument(call, 1);
    var options = argument(call, 2);
    if (options == undefined_value) {
        options = try empty_object(rt);
    }
    try call_validator(rt, state, "validateObject", &.{ options, node_shared.text_value(rt, "options") });
    const signal = try get_named(rt, options, "signal");
    try call_validator(rt, state, "validateAbortSignal", &.{ signal, node_shared.text_value(rt, "options.signal") });
    if (conversions.to_boolean(try optional_named(rt, signal, "aborted"))) {
        return runtime_state.throw_value(rt, try make_abort_error(rt, state, try get_named(rt, signal, "reason")));
    }
    // options.highWaterMark ?? options.highWatermark ?? NumberMAX_SAFE_INTEGER
    var high = try get_named(rt, options, "highWaterMark");
    if (value_module.is_nullish(high)) high = try get_named(rt, options, "highWatermark");
    if (value_module.is_nullish(high)) high = value_module.from_number(9007199254740991);
    try call_validator(rt, state, "validateInteger", &.{ high, node_shared.text_value(rt, "options.highWaterMark"), value_module.from_number(1) });
    var low = try get_named(rt, options, "lowWaterMark");
    if (value_module.is_nullish(low)) low = try get_named(rt, options, "lowWatermark");
    if (value_module.is_nullish(low)) low = value_module.from_number(1);
    try call_validator(rt, state, "validateInteger", &.{ low, node_shared.text_value(rt, "options.lowWaterMark"), value_module.from_number(1) });
    const queue_class = try node_shared.state_get(rt, state, "FixedQueue");
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "emitter", emitter);
    node_shared.state_set(rt, held, "signal", signal);
    node_shared.state_set(rt, held, "highWatermark", high);
    node_shared.state_set(rt, held, "lowWatermark", low);
    node_shared.state_set(rt, held, "unconsumedEvents", try function.construct(rt, queue_class, &.{}, queue_class));
    node_shared.state_set(rt, held, "unconsumedPromises", try function.construct(rt, queue_class, &.{}, queue_class));
    node_shared.state_set(rt, held, "paused", false_value);
    node_shared.state_set(rt, held, "error", null_value);
    node_shared.state_set(rt, held, "finished", false_value);
    node_shared.state_set(rt, held, "size", value_module.from_number(0));
    // const abortListenerDisposable is in its temporal dead zone until it is set below.
    node_shared.state_set(rt, held, "abortListenerDisposable", value_module.empty_value);
    // The hoisted function declarations.
    node_shared.state_set(rt, held, "abortListener", node_shared.make_plain_function(rt, on_abort_listener, "abortListener", 0, held));
    node_shared.state_set(rt, held, "eventHandler", node_shared.make_plain_function(rt, on_event_handler, "eventHandler", 1, held));
    node_shared.state_set(rt, held, "errorHandler", node_shared.make_plain_function(rt, on_error_handler, "errorHandler", 1, held));
    node_shared.state_set(rt, held, "closeHandler", node_shared.make_plain_function(rt, on_close_handler, "closeHandler", 0, held));
    const iterator = try make_on_iterator(rt, state, held);
    const controller = try listeners_controller(rt, state);
    const add = try get_named(rt, controller, "addEventListener");
    node_shared.state_set(rt, held, "removeAll", try get_named(rt, controller, "removeAll"));
    var handler = try node_shared.state_get(rt, held, "eventHandler");
    if (!conversions.to_boolean(try get_symbol(rt, state, options, "kFirstEventParam"))) {
        handler = node_shared.make_plain_function(rt, on_args_handler, "", 0, held);
    }
    _ = try function.call(rt, add, undefined_value, &.{ emitter, event, handler });
    if (!operators.strictly_equal(rt, event, node_shared.text_value(rt, "error")) and try named_is_function(rt, emitter, "on")) {
        _ = try function.call(rt, add, undefined_value, &.{ emitter, node_shared.text_value(rt, "error"), try node_shared.state_get(rt, held, "errorHandler") });
    }
    const close_events = try optional_named(rt, options, "close");
    if (conversions.to_boolean(try optional_named(rt, close_events, "length"))) {
        var index: f64 = 0;
        while (try operators.compare(rt, .less, value_module.from_number(index), try get_named(rt, close_events, "length"))) : (index += 1) {
            const name = try get_key(rt, close_events, try conversions.to_property_key(rt, value_module.from_number(index)));
            _ = try function.call(rt, add, undefined_value, &.{ emitter, name, try node_shared.state_get(rt, held, "closeHandler") });
        }
    }
    var disposable = null_value;
    if (conversions.to_boolean(signal)) {
        disposable = try function.call(rt, try node_shared.state_get(rt, state, "addAbortListener"), undefined_value, &.{ signal, try node_shared.state_get(rt, held, "abortListener") });
    }
    node_shared.state_set(rt, held, "abortListenerDisposable", disposable);
    return node_shared.finish_construct(made, iterator);
}

//
// The iterator object of on: next, return and throw methods, [SymbolAsyncIterator]() and
// [kWatermarkData] with the size, low, high and isPaused getters, in the literal's order,
// its prototype set to AsyncIteratorPrototype.
//
pub fn make_on_iterator(rt: *Runtime, state: Value, held: Value) Thrown!Value {
    const iterator = object.create_plain_object(rt);
    node_shared.define_data(rt, iterator, "next", make_closure(rt, on_next, "next", 0, held), attribute.default_data);
    node_shared.define_data(rt, iterator, "return", make_closure(rt, on_return, "return", 0, held), attribute.default_data);
    node_shared.define_data(rt, iterator, "throw", make_closure(rt, on_throw, "throw", 1, held), attribute.default_data);
    const async_iterator = runtime_state.well_known_symbol(rt, .async_iterator);
    const self_method = define.create_function(rt, on_async_iterator, define.symbol_function_name(rt, async_iterator, ""), 0);
    object.define_property_with_attributes(rt, iterator, async_iterator, self_method, attribute.default_data);
    const watermark = object.create_plain_object(rt);
    const getters = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "size", .body = watermark_size },
        .{ .name = "low", .body = watermark_low },
        .{ .name = "high", .body = watermark_high },
        .{ .name = "isPaused", .body = watermark_is_paused },
    };
    inline for (getters) |getter| {
        const key = define.key_of(rt, getter.name);
        const made = define.create_function(rt, getter.body, define.accessor_name(rt, key, "get "), 0);
        define.slots_of(made)[0] = held;
        object.define_accessor_with_attributes(rt, watermark, key, made, undefined_value, attribute.enumerable | attribute.configurable);
    }
    object.define_property_with_attributes(rt, iterator, try node_shared.state_get(rt, state, "kWatermarkData"), watermark, attribute.default_data);
    _ = try object.set_prototype_of(rt, iterator, runtime_state.intrinsic(rt, .async_iterator_prototype));
    return iterator;
}

//
// get size() of [kWatermarkData].
//
pub fn watermark_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.state_get(rt, node_shared.state_of(call), "size");
}

//
// get low() of [kWatermarkData].
//
pub fn watermark_low(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.state_get(rt, node_shared.state_of(call), "lowWatermark");
}

//
// get high() of [kWatermarkData].
//
pub fn watermark_high(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.state_get(rt, node_shared.state_of(call), "highWatermark");
}

//
// get isPaused() of [kWatermarkData].
//
pub fn watermark_is_paused(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.state_get(rt, node_shared.state_of(call), "paused");
}

//
// [SymbolAsyncIterator]() { return this; }
//
pub fn on_async_iterator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return call.this;
}

//
// next(): an unread event first (resuming a paused emitter below the low water mark), then
// a held error once, then closeHandler() once finished, else a promise that waits in
// unconsumedPromises.
//
pub fn on_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const size = try node_shared.state_get(rt, held, "size");
    if (conversions.to_boolean(size)) {
        const value = try node_shared.call_method(rt, try node_shared.state_get(rt, held, "unconsumedEvents"), "shift", &.{});
        node_shared.state_set(rt, held, "size", try operators.step_numeric(rt, try node_shared.state_get(rt, held, "size"), -1));
        if (conversions.to_boolean(try node_shared.state_get(rt, held, "paused")) and
            try operators.compare(rt, .less, try node_shared.state_get(rt, held, "size"), try node_shared.state_get(rt, held, "lowWatermark")))
        {
            _ = try node_shared.call_method(rt, try node_shared.state_get(rt, held, "emitter"), "resume", &.{}); // Can not be finished yet
            node_shared.state_set(rt, held, "paused", false_value);
        }
        return primordial_promise_resolve(rt, create_iter_result(rt, value, false_value));
    }
    const err = try node_shared.state_get(rt, held, "error");
    if (conversions.to_boolean(err)) {
        const p = try primordial_promise_reject(rt, err);
        node_shared.state_set(rt, held, "error", null_value);
        return p;
    }
    if (conversions.to_boolean(try node_shared.state_get(rt, held, "finished"))) {
        return close_handler(rt, held);
    }
    const executor = node_shared.make_plain_function(rt, on_wait_executor, "", 2, held);
    const promise_class = runtime_state.intrinsic(rt, .promise_constructor);
    return function.construct(rt, promise_class, &.{executor}, promise_class);
}

//
// function(resolve, reject) { unconsumedPromises.push({ resolve, reject }); }
//
pub fn on_wait_executor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const record = object.create_plain_object(rt);
    node_shared.define_data(rt, record, "resolve", argument(call, 0), attribute.default_data);
    node_shared.define_data(rt, record, "reject", argument(call, 1), attribute.default_data);
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, held, "unconsumedPromises"), "push", &.{record});
    return node_shared.finish_construct(made, undefined_value);
}

//
// return(): closeHandler().
//
pub fn on_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return close_handler(rt, node_shared.state_of(call));
}

//
// throw(err): ERR_INVALID_ARG_TYPE('EventEmitter.AsyncIterator', 'Error', err) unless err is
// an Error, then errorHandler(err).
//
pub fn on_throw(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const err = argument(call, 0);
    if (!conversions.to_boolean(err) or !try operators.instance_of(rt, err, runtime_state.intrinsic(rt, .error_constructor))) {
        return throw_invalid_arg_type(rt, state, "EventEmitter.AsyncIterator", node_shared.text_value(rt, "Error"), err);
    }
    try error_handler(rt, held, err);
    return undefined_value;
}

//
// function(...args) { return eventHandler(args); }
//
pub fn on_args_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const handler = try node_shared.state_get(rt, held, "eventHandler");
    return node_shared.finish_construct(made, try function.call(rt, handler, undefined_value, &.{try array_of(rt, call.arguments)}));
}

//
// function abortListener() { errorHandler(new AbortError(undefined, { cause: signal?.reason })); }
//
pub fn on_abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const reason = try optional_named(rt, try node_shared.state_get(rt, held, "signal"), "reason");
    try error_handler(rt, held, try make_abort_error(rt, state, reason));
    return node_shared.finish_construct(made, undefined_value);
}

//
// function eventHandler(value): queued when no promise waits, pausing the emitter past the
// high water mark; otherwise the first waiting promise resolves with it.
//
pub fn on_event_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const value = argument(call, 0);
    const waiting = try node_shared.state_get(rt, held, "unconsumedPromises");
    if (conversions.to_boolean(try node_shared.call_method(rt, waiting, "isEmpty", &.{}))) {
        node_shared.state_set(rt, held, "size", try operators.step_numeric(rt, try node_shared.state_get(rt, held, "size"), 1));
        if (!conversions.to_boolean(try node_shared.state_get(rt, held, "paused")) and
            try operators.compare(rt, .greater, try node_shared.state_get(rt, held, "size"), try node_shared.state_get(rt, held, "highWatermark")))
        {
            node_shared.state_set(rt, held, "paused", true_value);
            _ = try node_shared.call_method(rt, try node_shared.state_get(rt, held, "emitter"), "pause", &.{});
        }
        _ = try node_shared.call_method(rt, try node_shared.state_get(rt, held, "unconsumedEvents"), "push", &.{value});
    } else {
        const record = try node_shared.call_method(rt, waiting, "shift", &.{});
        _ = try node_shared.call_method(rt, record, "resolve", &.{create_iter_result(rt, value, false_value)});
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// function errorHandler(err) as a function.
//
pub fn on_error_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try error_handler(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// errorHandler(err): held for the next `next` when no promise waits, else the first waiting
// promise rejects; then closeHandler().
//
pub fn error_handler(rt: *Runtime, held: Value, err: Value) Thrown!void {
    const waiting = try node_shared.state_get(rt, held, "unconsumedPromises");
    if (conversions.to_boolean(try node_shared.call_method(rt, waiting, "isEmpty", &.{}))) {
        node_shared.state_set(rt, held, "error", err);
    } else {
        const record = try node_shared.call_method(rt, waiting, "shift", &.{});
        _ = try node_shared.call_method(rt, record, "reject", &.{err});
    }
    _ = try close_handler(rt, held);
}

//
// function closeHandler() as a function.
//
pub fn on_close_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, try close_handler(rt, node_shared.state_of(call)));
}

//
// closeHandler(): disposes of the abort listener, removes every listener, marks the iterator
// finished and not paused, resolves each waiting promise with the done result, and returns
// PromiseResolve(doneResult). Reading abortListenerDisposable before on() set it throws
// the ReferenceError of its temporal dead zone.
//
pub fn close_handler(rt: *Runtime, held: Value) Thrown!Value {
    const disposable = try node_shared.state_get(rt, held, "abortListenerDisposable");
    if (disposable == value_module.empty_value) {
        return errors.throw_reference_error(rt, "Cannot access 'abortListenerDisposable' before initialization");
    }
    if (!value_module.is_nullish(disposable)) {
        const dispose = try get_key(rt, disposable, runtime_state.well_known_symbol(rt, .dispose));
        _ = try function.call(rt, dispose, disposable, &.{});
    }
    _ = try function.call(rt, try node_shared.state_get(rt, held, "removeAll"), undefined_value, &.{});
    node_shared.state_set(rt, held, "finished", true_value);
    node_shared.state_set(rt, held, "paused", false_value);
    const done_result = create_iter_result(rt, undefined_value, true_value);
    const waiting = try node_shared.state_get(rt, held, "unconsumedPromises");
    while (!conversions.to_boolean(try node_shared.call_method(rt, waiting, "isEmpty", &.{}))) {
        const record = try node_shared.call_method(rt, waiting, "shift", &.{});
        _ = try node_shared.call_method(rt, record, "resolve", &.{done_result});
    }
    return primordial_promise_resolve(rt, done_result);
}

//
// PromiseResolve(value).
//
pub fn primordial_promise_resolve(rt: *Runtime, value: Value) Thrown!Value {
    const promise_builtins = @import("promise.zig");
    return node_shared.call_primordial(rt, promise_builtins.promise_resolve, runtime_state.intrinsic(rt, .promise_constructor), &.{value});
}

//
// PromiseReject(reason).
//
pub fn primordial_promise_reject(rt: *Runtime, reason: Value) Thrown!Value {
    const promise_builtins = @import("promise.zig");
    return node_shared.call_primordial(rt, promise_builtins.promise_reject, runtime_state.intrinsic(rt, .promise_constructor), &.{reason});
}

//
// listenersController(): an object whose addEventListener(emitter, event, handler, flags)
// adds through eventTargetAgnosticAddListener and records the four, and whose removeAll()
// pops each record and removes it through eventTargetAgnosticRemoveListener.
//
pub fn listeners_controller(rt: *Runtime, state: Value) Thrown!Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "listeners", node_shared.make_array(rt));
    const controller = object.create_plain_object(rt);
    node_shared.define_data(rt, controller, "addEventListener", make_closure(rt, controller_add_event_listener, "addEventListener", 4, held), attribute.default_data);
    node_shared.define_data(rt, controller, "removeAll", make_closure(rt, controller_remove_all, "removeAll", 0, held), attribute.default_data);
    return controller;
}

//
// addEventListener(emitter, event, handler, flags) of listenersController.
//
pub fn controller_add_event_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    try event_target_agnostic_add_listener(rt, state, argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3));
    const record = try array_of(rt, &.{ argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3) });
    _ = try node_shared.call_primordial(rt, @import("array.zig").push, try node_shared.state_get(rt, held, "listeners"), &.{record});
    return undefined_value;
}

//
// removeAll() of listenersController: while (listeners.length > 0)
// ReflectApply(eventTargetAgnosticRemoveListener, undefined, ArrayPrototypePop(listeners)).
//
pub fn controller_remove_all(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const listeners = try node_shared.state_get(rt, held, "listeners");
    while (try operators.compare(rt, .greater, try get_named(rt, listeners, "length"), value_module.from_number(0))) {
        const record = try node_shared.call_primordial(rt, @import("array.zig").pop, listeners, &.{});
        var entries: [4]Value = undefined;
        for (&entries, 0..) |*entry, index| {
            entry.* = try get_key(rt, record, object.index_key(@intCast(index)));
        }
        try event_target_agnostic_remove_listener(rt, state, entries[0], entries[1], entries[2], entries[3]);
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// addAbortListener, from lib/internal/events/abort_listener.js
// ---------------------------------------------------------------------------------------

//
// addAbortListener(signal, listener): ERR_INVALID_ARG_TYPE for an undefined signal, then the
// signal and listener checked. For an aborted signal a microtask, unless disposed, calls the
// listener with a trusted 'abort' Event targeted at the signal and marked as being
// dispatched; otherwise the listener goes on the signal with { once: true,
// [kResistStopPropagation]: true }. Returns { __proto__: null, [SymbolDispose]() } that takes
// it off.
//
pub fn add_abort_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const signal = argument(call, 0);
    const listener = argument(call, 1);
    if (signal == undefined_value) {
        return throw_invalid_arg_type(rt, state, "signal", node_shared.text_value(rt, "AbortSignal"), signal);
    }
    try call_validator(rt, state, "validateAbortSignal", &.{ signal, node_shared.text_value(rt, "signal") });
    try check_listener(rt, state, listener);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "signal", signal);
    node_shared.state_set(rt, held, "listener", listener);
    node_shared.state_set(rt, held, "disposed", false_value);
    if (conversions.to_boolean(try get_named(rt, signal, "aborted"))) {
        node_shared.state_set(rt, held, "aborted", true_value);
        const queued = make_closure(rt, queued_abort_listener, "", 0, held);
        _ = try node_shared.call_primordial(rt, @import("timer.zig").queue_microtask, undefined_value, &.{queued});
    } else {
        node_shared.state_set(rt, held, "aborted", false_value);
        if ((try node_shared.state_get(rt, state, "abortListenerOptions")) == undefined_value) {
            const options = try make_listener_flags(rt, state);
            _ = try object.set_integrity_level(rt, options, true);
            node_shared.state_set(rt, state, "abortListenerOptions", options);
        }
        _ = try node_shared.call_method(rt, signal, "addEventListener", &.{ node_shared.text_value(rt, "abort"), listener, try node_shared.state_get(rt, state, "abortListenerOptions") });
    }
    const disposable = object.create_object(rt, null_value);
    const dispose = runtime_state.well_known_symbol(rt, .dispose);
    const method = define.create_function(rt, dispose_abort_listener, define.symbol_function_name(rt, dispose, ""), 0);
    define.slots_of(method)[0] = held;
    object.define_property_with_attributes(rt, disposable, dispose, method, attribute.default_data);
    return node_shared.finish_construct(made, disposable);
}

//
// The microtask of addAbortListener for an aborted signal: unless disposed, a new
// Event('abort', { [kTrustEvent]: true }) with [kTarget] the signal and
// [kIsBeingDispatched] true while the listener runs with it.
//
pub fn queued_abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    if (conversions.to_boolean(try node_shared.state_get(rt, held, "disposed"))) {
        return undefined_value;
    }
    const state = try node_shared.state_get(rt, held, "moduleState");
    const event_class = try event_target_value(rt, state, "Event");
    const init = object.create_plain_object(rt);
    try object.set_property(rt, init, try event_target_value(rt, state, "kTrustEvent"), true_value);
    const event = try function.construct(rt, event_class, &.{ node_shared.text_value(rt, "abort"), init }, event_class);
    try object.set_property(rt, event, try event_target_value(rt, state, "kTarget"), try node_shared.state_get(rt, held, "signal"));
    try object.set_property(rt, event, try event_target_value(rt, state, "kIsBeingDispatched"), true_value);
    _ = try function.call(rt, try node_shared.state_get(rt, held, "listener"), undefined_value, &.{event});
    try object.set_property(rt, event, try event_target_value(rt, state, "kIsBeingDispatched"), false_value);
    return undefined_value;
}

//
// [SymbolDispose]() of addAbortListener's disposable: removeEventListener?.(), which sets
// disposed for an aborted signal and takes the listener off the signal otherwise.
//
pub fn dispose_abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    if (conversions.to_boolean(try node_shared.state_get(rt, held, "aborted"))) {
        node_shared.state_set(rt, held, "disposed", true_value);
    } else {
        _ = try node_shared.call_method(rt, try node_shared.state_get(rt, held, "signal"), "removeEventListener", &.{ node_shared.text_value(rt, "abort"), try node_shared.state_get(rt, held, "listener") });
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------------------

//
// kEmptyObject of internal/util: ObjectFreeze({ __proto__: null }).
//
pub fn empty_object(rt: *Runtime) Thrown!Value {
    const made = object.create_object(rt, null_value);
    _ = try object.set_integrity_level(rt, made, true);
    return made;
}

//
// Defines an accessor on `target` with the getter and setter named as their function
// expressions in node's descriptor are, holding the shared state, and `attributes`.
//
pub fn define_accessor(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    getter_name: []const u8,
    comptime getter: define.NativeBody,
    setter_name: ?[]const u8,
    comptime setter: ?define.NativeBody,
    state: Value,
    attributes: u32,
) void {
    const key = define.key_of(rt, name);
    const getter_function = define.create_function(rt, getter, node_shared.text_value(rt, getter_name), 0);
    define.slots_of(getter_function)[0] = state;
    var setter_function = undefined_value;
    if (setter) |body| {
        setter_function = define.create_function(rt, body, node_shared.text_value(rt, setter_name.?), 1);
        define.slots_of(setter_function)[0] = state;
    }
    object.define_accessor_with_attributes(rt, target, key, getter_function, setter_function, attributes);
}

//
// Defines a plain constructible function named `name` on `target` as a writable,
// enumerable and configurable property, as assigning a named function expression does, and
// returns the function.
//
pub fn define_plain_method(rt: *Runtime, target: Value, name: []const u8, comptime body: define.NativeBody, length: u32, state: Value) Value {
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    node_shared.define_data(rt, target, name, made, attribute.default_data);
    return made;
}

//
// A function holding `held` in its first slot that is not constructible and has no
// prototype, as an arrow function or a method is.
//
pub fn make_closure(rt: *Runtime, comptime body: define.NativeBody, name: []const u8, length: u32, held: Value) Value {
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = held;
    return made;
}

//
// The `this` a plain function body runs with: the object a `new` call made, or the call's
// own `this`.
//
pub fn effective_this(made: Value, this: Value) Value {
    if (made != undefined_value) {
        return made;
    }
    return this;
}

//
// target[key], as JavaScript reads it: undefined and null throw, a primitive is read
// through its prototype.
//
pub fn get_key(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    return conversions.get_value_property(rt, target, key);
}

//
// target.name.
//
pub fn get_named(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    return node_shared.property(rt, target, name);
}

//
// target[symbol] for one of the state's symbols.
//
pub fn get_symbol(rt: *Runtime, state: Value, target: Value, symbol_name: []const u8) Thrown!Value {
    return get_key(rt, target, try node_shared.state_get(rt, state, symbol_name));
}

//
// target[key] = value, as an assignment in strict code makes it.
//
pub fn set_key(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
    }
    if (value_module.is_object(target)) {
        try object.set_property(rt, target, key, value);
        return;
    }
    const wrapper = try conversions.to_object(rt, target);
    if (!try object.set(rt, wrapper, key, value, target)) {
        return errors.throw_read_only_assignment(rt, key, target);
    }
}

//
// target.name = value.
//
pub fn set_named(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try set_key(rt, target, define.key_of(rt, name), value);
}

//
// target[symbol] = value for one of the state's symbols.
//
pub fn set_symbol(rt: *Runtime, state: Value, target: Value, symbol_name: []const u8, value: Value) Thrown!void {
    try set_key(rt, target, try node_shared.state_get(rt, state, symbol_name), value);
}

//
// delete target[key] in strict code, throwing for a property it cannot delete.
//
pub fn delete_key(rt: *Runtime, target: Value, key: Value) Thrown!void {
    const wrapper = try conversions.to_object(rt, target);
    if (!try object.delete(rt, wrapper, key)) {
        return errors.throw_delete_failure(rt, key, target);
    }
}

//
// target?.name.
//
pub fn optional_named(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    if (value_module.is_nullish(target)) {
        return undefined_value;
    }
    return get_named(rt, target, name);
}

//
// typeof target?.name === 'function'.
//
pub fn optional_is_function(rt: *Runtime, target: Value, name: []const u8) Thrown!bool {
    return node_shared.is_function_value(rt, try optional_named(rt, target, name));
}

//
// typeof target.name === 'function'.
//
pub fn named_is_function(rt: *Runtime, target: Value, name: []const u8) Thrown!bool {
    return node_shared.is_function_value(rt, try get_named(rt, target, name));
}

//
// Calls the validator the state holds under `name`.
//
pub fn call_validator(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!void {
    _ = try function.call(rt, try node_shared.state_get(rt, state, name), undefined_value, arguments);
}

//
// throw new ERR_INVALID_ARG_TYPE(name, expected, received).
//
pub fn throw_invalid_arg_type(rt: *Runtime, state: Value, name: []const u8, expected: Value, received: Value) Thrown {
    return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE"), &.{ node_shared.text_value(rt, name), expected, received });
}

//
// An array literal of strings.
//
pub fn text_array(rt: *Runtime, names: []const []const u8) Thrown!Value {
    const made = node_shared.make_array(rt);
    for (names) |name| {
        _ = try node_shared.array_push(rt, made, node_shared.text_value(rt, name));
    }
    return made;
}

//
// An array holding `values`, as a rest parameter or an array literal makes it: its
// elements are defined, so a setter on Array.prototype never runs.
//
pub fn array_of(rt: *Runtime, values: []const Value) Thrown!Value {
    return array.create_array_from(rt, values);
}

//
// The values `iterable` gives, appended to `values`, as spreading it into a call takes them.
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

test {
    _ = @import("node-events.test.zig");
}
