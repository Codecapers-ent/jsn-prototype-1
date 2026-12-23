//
// node's lib/internal/event_target.js (v26.15.0) translated to Zig: Event, CustomEvent, the
// Listener linked list, EventTarget, NodeEventTarget, validateEventListener, isEventTarget,
// isNodeEventTarget, addCatch, emitUncaughtException, makeEventHandler and
// defineEventHandler, each function in node's order with node's checks, conversions,
// errors, warnings and results. node:internal/globals/event-target is this module: it puts
// Event, EventTarget and CustomEvent on the global object as node's bootstrap does, and
// exports what event_target.js exports.
//
// How the JavaScript maps here:
//
// - The symbols node keys its fields by (kType, kTarget, kEvents and the rest) are made once
//   in the module state and set and read as properties, as node's are.
// - An Event's private fields (#cancelable, #bubbles, #composed, #defaultPrevented,
//   #timestamp, #propagationStopped and #isTrusted) are a record in the "privates" WeakMap
//   only this file reaches, so `#isTrusted in this` is whether the WeakMap holds the object.
// - The primordials SafeMap, SafeSet, SafeWeakMap, SafeWeakRef and SafeFinalizationRegistry
//   are the intrinsic classes, whose methods are called directly, never looked up, as
//   primordials are.
// - `require('events')` is node:events, a dependency here. events.js requires this module
//   lazily, so node:events takes isEventTarget, kEvents and kResistStopPropagation from it
//   through register_event_target when this module runs.
//
// ErrorEvent, MessageEvent and CloseEvent are not node's event_target.js but undici's
// lib/web/websocket/events.js; they are kept here, with their own audit item in
// docs/faithful-port-audit.md, until that file is translated. docs/event-target.md
// explains the module.
//

const std = @import("std");
const collections = @import("collections.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_events = @import("node-events.zig");
const node_modules = @import("node-modules.zig");
const node_performance = @import("node-performance.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const symbol_builtins = @import("symbol.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");
const webidl = @import("node-internal-webidl.zig");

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
// The Listener flags, node's kFlagOnce to kFlagResistStopPropagation.
//
pub const flag_once: u32 = 1 << 0;
pub const flag_capture: u32 = 1 << 1;
pub const flag_passive: u32 = 1 << 2;
pub const flag_node_style: u32 = 1 << 3;
pub const flag_weak: u32 = 1 << 4;
pub const flag_removed: u32 = 1 << 5;
pub const flag_resist_stop_propagation: u32 = 1 << 6;

//
// The symbols event_target.js makes with Symbol(description), by the name the state keeps
// each under and its description, in node's order.
//
const private_symbols = [_][2][]const u8{
    .{ "kIsNodeEventTarget", "kIsNodeEventTarget" },
    .{ "kEvents", "kEvents" },
    .{ "kIsBeingDispatched", "kIsBeingDispatched" },
    .{ "kStop", "kStop" },
    .{ "kTarget", "kTarget" },
    .{ "kHandlers", "kHandlers" },
    .{ "kWeakHandler", "kWeak" },
    .{ "kResistStopPropagation", "kResistStopPropagation" },
    .{ "kRemoveWeakListenerHelper", "kRemoveWeakListenerHelper" },
    .{ "kCreateEvent", "kCreateEvent" },
    .{ "kNewListener", "kNewListener" },
    .{ "kRemoveListener", "kRemoveListener" },
    .{ "kIsNodeStyleListener", "kIsNodeStyleListener" },
    .{ "kTrustEvent", "kTrustEvent" },
    .{ "kType", "type" },
    .{ "kDetail", "detail" },
    .{ "kInPassiveListener", "kInPassiveListener" },
};

//
// The symbols event_target.js makes with Symbol.for(key): kIsEventTarget, a well-known key
// because an EventTarget may come from another realm, and kHybridDispatch.
//
const registered_symbols = [_][2][]const u8{
    .{ "kIsEventTarget", "nodejs.event_target" },
    .{ "kHybridDispatch", "nodejs.internal.kHybridDispatch" },
};

//
// The coded errors of node:internal/errors' codes this module throws.
//
pub const error_codes = [_][]const u8{
    "ERR_EVENT_RECURSION", "ERR_INVALID_ARG_TYPE", "ERR_INVALID_THIS", "ERR_MISSING_ARGS",
};

//
// The validators and the inspect function the module reads from node:internal/errors, which
// in jsn also gives node's internal/validators and util.inspect.
//
pub const validator_names = [_][]const u8{
    "validateAbortSignal", "validateObject",              "validateString",
    "validateThisInternalField", "kValidateObjectAllowObjects", "inspect",
};

//
// The names of Event's static phase constants, node's staticProps, whose values are their
// positions.
//
const static_props = [_][]const u8{ "NONE", "CAPTURING_PHASE", "AT_TARGET", "BUBBLING_PHASE" };

//
// Runs the module: makes its state, the Event, CustomEvent, EventTarget and NodeEventTarget
// classes and undici's three event classes, puts the globals node's bootstrap exposes on the
// global object, hands node:events what it requires lazily, and fills the exports in
// event_target.js's module.exports order. The dependencies are node:internal/errors,
// node:events and node:internal/globals/process, in that order.
//
pub fn evaluate_event_target(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    try create_classes(rt, state);
    const event = try node_shared.state_get(rt, state, "Event");
    const custom = try node_shared.state_get(rt, state, "CustomEvent");
    const target = try node_shared.state_get(rt, state, "EventTarget");
    const node_target = try node_shared.state_get(rt, state, "NodeEventTarget");
    const error_event = try node_shared.state_get(rt, state, "ErrorEvent");
    const message_event = try node_shared.state_get(rt, state, "MessageEvent");
    const close_event = try node_shared.state_get(rt, state, "CloseEvent");
    node_shared.define_global(rt, "Event", event, false);
    node_shared.define_global(rt, "EventTarget", target, false);
    node_shared.define_global(rt, "CustomEvent", custom, false);
    node_shared.define_global(rt, "ErrorEvent", error_event, false);
    node_shared.define_global(rt, "MessageEvent", message_event, false);
    node_shared.define_global(rt, "CloseEvent", close_event, false);
    const is_target = node_shared.make_plain_function(rt, is_event_target_body, "isEventTarget", 1, state);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    try node_events.register_event_target(
        rt,
        emitter,
        is_target,
        try node_shared.state_get(rt, state, "kEvents"),
        try node_shared.state_get(rt, state, "kResistStopPropagation"),
    );
    try node_modules.set_export(rt, index, "Event", event);
    try node_modules.set_export(rt, index, "CustomEvent", custom);
    try node_modules.set_export(rt, index, "EventTarget", target);
    try node_modules.set_export(rt, index, "NodeEventTarget", node_target);
    const define_handler = node_shared.make_plain_function(rt, define_event_handler_body, "defineEventHandler", 2, state);
    try node_modules.set_export(rt, index, "defineEventHandler", define_handler);
    const init = node_shared.make_plain_function(rt, init_event_target_body, "initEventTarget", 1, state);
    try node_modules.set_export(rt, index, "initEventTarget", init);
    const init_node = node_shared.make_plain_function(rt, init_node_event_target_body, "initNodeEventTarget", 1, state);
    try node_modules.set_export(rt, index, "initNodeEventTarget", init_node);
    const exported_symbols = [_][]const u8{
        "kCreateEvent", "kNewListener", "kTrustEvent", "kRemoveListener", "kEvents",
        "kIsBeingDispatched", "kTarget", "kWeakHandler", "kResistStopPropagation",
    };
    for (exported_symbols) |name| {
        try node_modules.set_export(rt, index, name, try node_shared.state_get(rt, state, name));
    }
    try node_modules.set_export(rt, index, "isEventTarget", is_target);
    try node_modules.set_export(rt, index, "ErrorEvent", error_event);
    try node_modules.set_export(rt, index, "MessageEvent", message_event);
    try node_modules.set_export(rt, index, "CloseEvent", close_event);
}

//
// Makes the module's classes in event_target.js's order, Event, CustomEvent, Listener,
// EventTarget and NodeEventTarget, then undici's ErrorEvent, MessageEvent and CloseEvent,
// keeping each in the state under its name.
//
pub fn create_classes(rt: *Runtime, state: Value) Thrown!void {
    const event = try create_event_class(rt, state);
    _ = try create_custom_event_class(rt, state, event);
    try create_listener_class(rt, state);
    const target = try create_event_target_class(rt, state);
    _ = try create_node_event_target_class(rt, state, target);
    node_shared.state_set(rt, state, "ErrorEvent", try create_error_event_class(rt, state, event));
    node_shared.state_set(rt, state, "MessageEvent", try create_message_event_class(rt, state, event));
    node_shared.state_set(rt, state, "CloseEvent", try create_close_event_class(rt, state, event));
}

//
// Makes the module state: the symbols, the privates WeakMap of the Event private fields, the
// details WeakMap undici's event classes keep their fields in, kEmptyObject, the coded
// errors, validators and inspect of node:internal/errors, EventEmitter with its
// kMaxEventTargetListeners and kMaxEventTargetListenersWarned, and process.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    const codes = try node_modules.dependency_export(rt, index, 0, "codes");
    for (error_codes) |name| {
        node_shared.state_set(rt, state, name, try node_shared.property(rt, codes, name));
    }
    for (validator_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    const emitter = try node_modules.dependency_export(rt, index, 1, "EventEmitter");
    node_shared.state_set(rt, state, "process", try node_modules.dependency_export(rt, index, 2, "default"));
    try fill_state(rt, state, emitter);
    return state;
}

//
// Fills the part of the state that needs no module record: EventEmitter and the two symbols
// node reads off it (`const { kMaxEventTargetListeners, kMaxEventTargetListenersWarned } =
// EventEmitter`), the symbols, the WeakMaps and kEmptyObject, a frozen object with a null
// prototype. Tests that build the state by hand call this after setting the errors.
//
pub fn fill_state(rt: *Runtime, state: Value, emitter: Value) Thrown!void {
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    node_shared.state_set(rt, state, "kMaxEventTargetListeners", try u.get(rt, emitter, "kMaxEventTargetListeners"));
    node_shared.state_set(rt, state, "kMaxEventTargetListenersWarned", try u.get(rt, emitter, "kMaxEventTargetListenersWarned"));
    for (private_symbols) |pair| {
        node_shared.state_set(rt, state, pair[0], symbol.create_symbol(rt, node_shared.text_value(rt, pair[1])));
    }
    for (registered_symbols) |pair| {
        node_shared.state_set(rt, state, pair[0], symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, pair[1])));
    }
    node_shared.state_set(rt, state, "customInspectSymbol", symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.util.inspect.custom")));
    node_shared.state_set(rt, state, "privates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "details", try node_shared.make_weak_map(rt));
    const empty = object.create_object(rt, null_value);
    _ = try object.set_integrity_level(rt, empty, true);
    node_shared.state_set(rt, state, "kEmptyObject", empty);
    node_shared.state_set(rt, state, "weakListenersState", null_value);
    node_shared.state_set(rt, state, "objectToWeakListenerMap", null_value);
}

//
// The state's symbol `name`.
//
pub fn state_key(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    return node_shared.state_get(rt, state, name);
}

//
// target[symbol]: `target` converted to an object first when it is a primitive, as a
// property read on a primitive does.
//
pub fn sget(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!Value {
    const object_target = if (value_module.is_object(target)) target else try conversions.to_object(rt, target);
    return object.get_property(rt, object_target, try state_key(rt, state, name));
}

//
// target?.[symbol]: undefined for null and undefined.
//
pub fn sget_optional(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!Value {
    if (u.nullish(target)) return undefined_value;
    return sget(rt, state, target, name);
}

//
// target[symbol] = value, a [[Set]] in strict mode code.
//
pub fn sput(rt: *Runtime, state: Value, target: Value, name: []const u8, value: Value) Thrown!void {
    try object.set_property(rt, target, try state_key(rt, state, name), value);
}

//
// Calls target[symbol](...arguments) with `target` as this.
//
pub fn scall(rt: *Runtime, state: Value, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const callee = try sget(rt, state, target, name);
    return function.call(rt, callee, target, arguments);
}

//
// Throws `new code(...arguments)` for one of the state's coded errors.
//
pub fn throw_code(rt: *Runtime, state: Value, code: []const u8, arguments: []const Value) Thrown {
    return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, code), arguments);
}

//
// Calls one of the validators of the state with `arguments`.
//
pub fn validate(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!void {
    _ = try function.call(rt, try node_shared.state_get(rt, state, name), undefined_value, arguments);
}

//
// Number.isInteger(value): a finite number with no fraction.
//
pub fn is_integer(value: Value) bool {
    if (!value_module.is_number(value)) return false;
    const number = value_module.to_number_unchecked(value);
    return std.math.isFinite(number) and @trunc(number) == number;
}

//
// The opts node's custom inspect methods pass on: ObjectAssign({}, options, { depth:
// NumberIsInteger(options.depth) ? options.depth - 1 : options.depth }), reading
// options.depth twice, as the ternary does.
//
pub fn nested_inspect_options(rt: *Runtime, options: Value) Thrown!Value {
    const first = try u.get(rt, options, "depth");
    var depth = try u.get(rt, options, "depth");
    if (is_integer(first)) {
        depth = value_module.from_number(try conversions.to_number(rt, depth) - 1);
    }
    const overrides = u.plain(rt);
    try u.put(rt, overrides, "depth", depth);
    const object_constructor = runtime_state.intrinsic(rt, .object_constructor);
    return u.call(rt, object_constructor, "assign", &.{ u.plain(rt), options, overrides });
}

//
// `${name} ${inspect(value, opts)}`, the string node's custom inspect methods return.
//
pub fn inspect_with_name(rt: *Runtime, state: Value, name: Value, value: Value, opts: Value) Thrown!Value {
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const shown = try function.call(rt, inspect, undefined_value, &.{ value, opts });
    return u.concat(rt, &.{ name, u.text(rt, " "), shown });
}

//
// this.constructor.name.
//
pub fn constructor_name(rt: *Runtime, this: Value) Thrown!Value {
    const constructor = try object.get_property(rt, if (value_module.is_object(this)) this else try conversions.to_object(rt, this), runtime_state.name_value(rt, .constructor));
    return u.get(rt, constructor, "name");
}

// ---------------------------------------------------------------------------------------
// Event
// ---------------------------------------------------------------------------------------

//
// isEvent(value): typeof value?.[kType] === 'string'.
//
pub fn is_event(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    return value_module.is_string(try sget_optional(rt, state, value, "kType"));
}

//
// Throws ERR_INVALID_THIS('Event') unless `this` is an event, the check every Event member
// starts with.
//
pub fn check_event(rt: *Runtime, state: Value, this: Value) Thrown!void {
    if (!try is_event(rt, state, this)) {
        return throw_code(rt, state, "ERR_INVALID_THIS", &.{u.text(rt, "Event")});
    }
}

//
// The record of the private fields of `this`, or the TypeError V8 throws for a private
// member read (or written, when `writing`) on an object whose class did not declare it.
//
pub fn privates_of(rt: *Runtime, state: Value, this: Value, field: []const u8, writing: bool) Thrown!Value {
    if (value_module.is_object(this)) {
        const privates = try node_shared.state_get(rt, state, "privates");
        const record = try node_shared.call_weak_map(rt, privates, "get", &.{this});
        if (record != undefined_value) return record;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, if (writing) "Cannot write private member #" else "Cannot read private member #");
    errors.append_text(rt, &message, field);
    errors.append_text(rt, &message, if (writing) " to an object whose class did not declare it" else " from an object whose class did not declare it");
    return errors.throw_built(rt, .type_error, &message);
}

//
// this.#field.
//
pub fn private_get(rt: *Runtime, state: Value, this: Value, field: []const u8) Thrown!Value {
    return u.get(rt, try privates_of(rt, state, this, field, false), field);
}

//
// this.#field = value.
//
pub fn private_set(rt: *Runtime, state: Value, this: Value, field: []const u8, value: Value) Thrown!void {
    try u.put(rt, try privates_of(rt, state, this, field, true), field, value);
}

//
// Makes the Event class: the members in node's class body order, the ObjectDefineProperties
// that makes them enumerable and adds Symbol.toStringTag and the isTrusted accessor, and the
// static phase constants.
//
pub fn create_event_class(rt: *Runtime, state: Value) Thrown!Value {
    const prototype = object.create_plain_object(rt);
    const class = node_shared.create_class(rt, construct_event, "Event", 1, prototype, 0, state);
    node_shared.state_set(rt, state, "Event", class);
    _ = node_shared.define_method_on(rt, prototype, "initEvent", init_event, 1, state, true);
    try define_symbol_method(rt, state, prototype, "customInspectSymbol", event_inspect, 2);
    _ = node_shared.define_method_on(rt, prototype, "stopImmediatePropagation", stop_immediate_propagation, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "preventDefault", prevent_default, 0, state, true);
    node_shared.define_accessor_on(rt, prototype, "target", target_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "currentTarget", current_target_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "srcElement", src_element_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "type", type_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "cancelable", cancelable_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "defaultPrevented", default_prevented_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "timeStamp", time_stamp_getter, null, state, true);
    _ = node_shared.define_method_on(rt, prototype, "composedPath", composed_path, 0, state, true);
    node_shared.define_accessor_on(rt, prototype, "returnValue", return_value_getter, return_value_setter, state, true);
    node_shared.define_accessor_on(rt, prototype, "bubbles", bubbles_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "composed", composed_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "eventPhase", event_phase_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "cancelBubble", cancel_bubble_getter, cancel_bubble_setter, state, true);
    _ = node_shared.define_method_on(rt, prototype, "stopPropagation", stop_propagation, 0, state, true);
    // The static block's isTrusted, the getter of an object literal's `get isTrusted()`,
    // defined not configurable and enumerable.
    const key_name = define.key_of(rt, "isTrusted");
    const is_trusted = define.create_function(rt, is_trusted_getter, define.accessor_name(rt, key_name, "get "), 0);
    define.slots_of(is_trusted)[0] = state;
    node_shared.state_set(rt, state, "isTrusted", is_trusted);
    object.define_accessor_with_attributes(rt, prototype, key_name, is_trusted, undefined_value, attribute.enumerable);
    node_shared.define_tag(rt, prototype, "Event");
    for (static_props, 0..) |name, position| {
        object.define_property_with_attributes(rt, class, define.key_of(rt, name), value_module.from_number(@floatFromInt(position)), attribute.enumerable);
    }
    return class;
}

//
// A method keyed by one of the state's symbols, not enumerable, as a class method is, named
// "[description]".
//
pub fn define_symbol_method(rt: *Runtime, state: Value, target: Value, name: []const u8, comptime body: define.NativeBody, length: u32) Thrown!void {
    const symbol_key = try state_key(rt, state, name);
    const made = define.create_function(rt, body, define.symbol_function_name(rt, symbol_key, ""), length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, target, symbol_key, made, attribute.writable | attribute.configurable);
}

//
// new Event(type, options): the private fields' initializers, then the constructor body: the
// argument count, the options check, the three flags, `${type}`, kTrustEvent, and kTarget,
// kIsBeingDispatched and kInPassiveListener.
//
pub fn construct_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Event");
    const state = node_shared.state_of(call);
    const class = try node_shared.state_get(rt, state, "Event");
    const prototype = try node_shared.prototype_from_new_target(rt, call, try u.get(rt, class, "prototype"));
    const made = object.create_object(rt, prototype);
    const record = u.plain(rt);
    try u.put(rt, record, "cancelable", false_value);
    try u.put(rt, record, "bubbles", false_value);
    try u.put(rt, record, "composed", false_value);
    try u.put(rt, record, "defaultPrevented", false_value);
    try u.put(rt, record, "timestamp", value_module.from_number(node_performance.now_milliseconds(rt)));
    try u.put(rt, record, "propagationStopped", false_value);
    try u.put(rt, record, "isTrusted", false_value);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "privates"), "set", &.{ made, record });
    if (call.arguments.len == 0) {
        return throw_code(rt, state, "ERR_MISSING_ARGS", &.{u.text(rt, "type")});
    }
    const options = argument(call, 1);
    if (!u.nullish(options)) {
        try validate(rt, state, "validateObject", &.{ options, u.text(rt, "options") });
    }
    try private_set(rt, state, made, "bubbles", u.boolean(u.truthy(try u.optional(rt, options, "bubbles"))));
    try private_set(rt, state, made, "cancelable", u.boolean(u.truthy(try u.optional(rt, options, "cancelable"))));
    try private_set(rt, state, made, "composed", u.boolean(u.truthy(try u.optional(rt, options, "composed"))));
    try sput(rt, state, made, "kType", try conversions.to_string(rt, argument(call, 0)));
    if (u.truthy(try sget_optional(rt, state, options, "kTrustEvent"))) {
        try private_set(rt, state, made, "isTrusted", true_value);
    }
    try sput(rt, state, made, "kTarget", null_value);
    try sput(rt, state, made, "kIsBeingDispatched", false_value);
    try sput(rt, state, made, "kInPassiveListener", false_value);
    return made;
}

//
// initEvent(type, bubbles = false, cancelable = false): nothing while the event is being
// dispatched, otherwise sets its type and its two flags.
//
pub fn init_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    if (call.arguments.len == 0) {
        return throw_code(rt, state, "ERR_MISSING_ARGS", &.{u.text(rt, "type")});
    }
    if (u.truthy(try sget(rt, state, call.this, "kIsBeingDispatched"))) {
        return undefined_value;
    }
    try sput(rt, state, call.this, "kType", try conversions.to_string(rt, argument(call, 0)));
    try private_set(rt, state, call.this, "bubbles", u.boolean(u.truthy(argument(call, 1))));
    try private_set(rt, state, call.this, "cancelable", u.boolean(u.truthy(argument(call, 2))));
    return undefined_value;
}

//
// [customInspectSymbol](depth, options): the constructor's name below depth 0, otherwise
// the name and the type, defaultPrevented, cancelable and timeStamp shown one level down.
//
pub fn event_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    const name = try constructor_name(rt, call.this);
    if (try u.less(rt, argument(call, 0), value_module.from_number(0))) {
        return name;
    }
    const opts = try nested_inspect_options(rt, argument(call, 1));
    const shown = u.plain(rt);
    try u.put(rt, shown, "type", try sget(rt, state, call.this, "kType"));
    try u.put(rt, shown, "defaultPrevented", try private_get(rt, state, call.this, "defaultPrevented"));
    try u.put(rt, shown, "cancelable", try private_get(rt, state, call.this, "cancelable"));
    try u.put(rt, shown, "timeStamp", try private_get(rt, state, call.this, "timestamp"));
    return inspect_with_name(rt, state, name, shown, opts);
}

//
// stopImmediatePropagation(): this.stopPropagation(), then kStop, as the spec sets both
// flags.
//
pub fn stop_immediate_propagation(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    _ = try u.call(rt, call.this, "stopPropagation", &.{});
    try sput(rt, state, call.this, "kStop", true_value);
    return undefined_value;
}

//
// preventDefault(): sets #defaultPrevented for a cancelable event outside a passive listener.
//
pub fn prevent_default(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    if (!u.truthy(try private_get(rt, state, call.this, "cancelable")) or u.truthy(try sget(rt, state, call.this, "kInPassiveListener"))) {
        return undefined_value;
    }
    try private_set(rt, state, call.this, "defaultPrevented", true_value);
    return undefined_value;
}

//
// get target(): this[kTarget].
//
pub fn target_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    return sget(rt, state, call.this, "kTarget");
}

//
// get currentTarget(): this[kTarget] while it is being dispatched, otherwise null.
//
pub fn current_target_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    if (u.truthy(try sget(rt, state, call.this, "kIsBeingDispatched"))) {
        return sget(rt, state, call.this, "kTarget");
    }
    return null_value;
}

//
// get srcElement(): this[kTarget].
//
pub fn src_element_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    return sget(rt, state, call.this, "kTarget");
}

//
// get type(): this[kType].
//
pub fn type_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    return sget(rt, state, call.this, "kType");
}

//
// get cancelable(): this.#cancelable.
//
pub fn cancelable_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    return private_get(rt, state, call.this, "cancelable");
}

//
// get defaultPrevented(): this.#cancelable && this.#defaultPrevented.
//
pub fn default_prevented_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    const cancelable = try private_get(rt, state, call.this, "cancelable");
    if (!u.truthy(cancelable)) return cancelable;
    return private_get(rt, state, call.this, "defaultPrevented");
}

//
// get timeStamp(): this.#timestamp.
//
pub fn time_stamp_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    return private_get(rt, state, call.this, "timestamp");
}

//
// composedPath(): [this[kTarget]] while it is being dispatched, otherwise [].
//
pub fn composed_path(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    const path = u.array(rt);
    if (u.truthy(try sget(rt, state, call.this, "kIsBeingDispatched"))) {
        try u.push(rt, path, try sget(rt, state, call.this, "kTarget"));
    }
    return path;
}

//
// get returnValue(): !this.#cancelable || !this.#defaultPrevented.
//
pub fn return_value_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    if (!u.truthy(try private_get(rt, state, call.this, "cancelable"))) return true_value;
    return u.boolean(!u.truthy(try private_get(rt, state, call.this, "defaultPrevented")));
}

//
// set returnValue(value): a falsy value prevents the default as preventDefault does.
//
pub fn return_value_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    if (!u.truthy(argument(call, 0))) {
        if (!u.truthy(try private_get(rt, state, call.this, "cancelable")) or u.truthy(try sget(rt, state, call.this, "kInPassiveListener"))) {
            return undefined_value;
        }
        try private_set(rt, state, call.this, "defaultPrevented", true_value);
    }
    return undefined_value;
}

//
// get bubbles(): this.#bubbles.
//
pub fn bubbles_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    return private_get(rt, state, call.this, "bubbles");
}

//
// get composed(): this.#composed.
//
pub fn composed_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    return private_get(rt, state, call.this, "composed");
}

//
// get eventPhase(): Event.AT_TARGET while it is being dispatched, otherwise Event.NONE. The
// two are Event's constants, which are neither writable nor configurable.
//
pub fn event_phase_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    const class = try node_shared.state_get(rt, state, "Event");
    if (u.truthy(try sget(rt, state, call.this, "kIsBeingDispatched"))) {
        return u.get(rt, class, "AT_TARGET");
    }
    return u.get(rt, class, "NONE");
}

//
// get cancelBubble(): this.#propagationStopped.
//
pub fn cancel_bubble_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    return private_get(rt, state, call.this, "propagationStopped");
}

//
// set cancelBubble(value): a truthy value stops propagation.
//
pub fn cancel_bubble_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    if (u.truthy(argument(call, 0))) {
        try private_set(rt, state, call.this, "propagationStopped", true_value);
    }
    return undefined_value;
}

//
// stopPropagation(): sets #propagationStopped.
//
pub fn stop_propagation(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_event(rt, state, call.this);
    try private_set(rt, state, call.this, "propagationStopped", true_value);
    return undefined_value;
}

//
// get isTrusted(): typeof this === 'object' && this !== null && #isTrusted in this &&
// this.#isTrusted.
//
pub fn is_trusted_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (!value_module.is_object(call.this) or node_shared.is_function_value(rt, call.this)) return false_value;
    const privates = try node_shared.state_get(rt, state, "privates");
    const record = try node_shared.call_weak_map(rt, privates, "get", &.{call.this});
    if (record == undefined_value) return false_value;
    return u.get(rt, record, "isTrusted");
}

// ---------------------------------------------------------------------------------------
// CustomEvent
// ---------------------------------------------------------------------------------------

//
// isCustomEvent(value): isEvent(value) && value?.[kDetail] !== undefined.
//
pub fn is_custom_event(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    if (!try is_event(rt, state, value)) return false;
    return (try sget_optional(rt, state, value, "kDetail")) != undefined_value;
}

//
// Makes the CustomEvent class, extending Event, with its detail getter and its
// Symbol.toStringTag, detail made enumerable as ObjectDefineProperties makes it.
//
pub fn create_custom_event_class(rt: *Runtime, state: Value, event: Value) Thrown!Value {
    const prototype = object.create_object(rt, try u.get(rt, event, "prototype"));
    const class = node_shared.create_class(rt, construct_custom_event, "CustomEvent", 1, prototype, event, state);
    node_shared.state_set(rt, state, "CustomEvent", class);
    node_shared.define_accessor_on(rt, prototype, "detail", detail_getter, null, state, true);
    node_shared.define_tag(rt, prototype, "CustomEvent");
    return class;
}

//
// new CustomEvent(type, options = kEmptyObject): the argument count, super(type, options),
// then this[kDetail] = options?.detail ?? null.
//
pub fn construct_custom_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "CustomEvent");
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        return throw_code(rt, state, "ERR_MISSING_ARGS", &.{u.text(rt, "type")});
    }
    var options = argument(call, 1);
    if (options == undefined_value) options = try node_shared.state_get(rt, state, "kEmptyObject");
    const event = try node_shared.state_get(rt, state, "Event");
    const made = try function.construct(rt, event, &.{ argument(call, 0), options }, call.new_target);
    var detail = try u.optional(rt, options, "detail");
    if (u.nullish(detail)) detail = null_value;
    try sput(rt, state, made, "kDetail", detail);
    return made;
}

//
// get detail(): this[kDetail].
//
pub fn detail_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (!try is_custom_event(rt, state, call.this)) {
        return throw_code(rt, state, "ERR_INVALID_THIS", &.{u.text(rt, "CustomEvent")});
    }
    return sget(rt, state, call.this, "kDetail");
}

// ---------------------------------------------------------------------------------------
// Weak listeners and Listener
// ---------------------------------------------------------------------------------------

//
// new SafeWeakRef(target).
//
pub fn make_weak_ref(rt: *Runtime, target: Value) Thrown!Value {
    const class = runtime_state.intrinsic(rt, .weak_ref_constructor);
    return function.construct(rt, class, &.{target}, class);
}

//
// SafeWeakRef.prototype.deref called on `reference`.
//
pub fn deref(rt: *Runtime, reference: Value) Thrown!Value {
    return node_shared.call_primordial(rt, collections.weak_ref_deref, reference, &.{});
}

//
// weakListeners(): the FinalizationRegistry that takes a collected weak listener off its
// target, and the WeakMap that keeps each weak listener alive with its retainer, both made
// the first time they are needed (lazily, as node's must be for snapshots), as a plain
// object { registry, map }.
//
pub fn weak_listeners(rt: *Runtime, state: Value) Thrown!Value {
    if ((try node_shared.state_get(rt, state, "weakListenersState")) == null_value) {
        const cleanup = u.closure(rt, weak_listener_cleanup, "", 1, state, undefined_value);
        const class = runtime_state.intrinsic(rt, .finalization_registry_constructor);
        node_shared.state_set(rt, state, "weakListenersState", try function.construct(rt, class, &.{cleanup}, class));
    }
    if ((try node_shared.state_get(rt, state, "objectToWeakListenerMap")) == null_value) {
        node_shared.state_set(rt, state, "objectToWeakListenerMap", try node_shared.make_weak_map(rt));
    }
    const pair = u.plain(rt);
    try u.put(rt, pair, "registry", try node_shared.state_get(rt, state, "weakListenersState"));
    try u.put(rt, pair, "map", try node_shared.state_get(rt, state, "objectToWeakListenerMap"));
    return pair;
}

//
// The registry's cleanup, ({ eventTarget, listener, eventType }) =>
// eventTarget.deref()?.[kRemoveWeakListenerHelper](eventType, listener).
//
pub fn weak_listener_cleanup(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held_value = argument(call, 0);
    const event_target = try u.get(rt, held_value, "eventTarget");
    const listener = try u.get(rt, held_value, "listener");
    const event_type = try u.get(rt, held_value, "eventType");
    const target = try deref(rt, event_target);
    if (u.nullish(target)) return undefined_value;
    _ = try scall(rt, state, target, "kRemoveWeakListenerHelper", &.{ event_type, listener });
    return undefined_value;
}

//
// Makes the Listener class node keeps a target's listeners in, a linked list: the
// constructor, and the once, capture, passive, isNodeStyleListener, weak,
// resistStopPropagation and removed accessors and the same and remove methods, none of them
// enumerable, as a class body defines them.
//
pub fn create_listener_class(rt: *Runtime, state: Value) Thrown!void {
    const prototype = object.create_plain_object(rt);
    const class = node_shared.create_class(rt, construct_listener, "Listener", 10, prototype, 0, state);
    node_shared.state_set(rt, state, "Listener", class);
    node_shared.state_set(rt, state, "ListenerPrototype", prototype);
    node_shared.define_accessor_on(rt, prototype, "once", listener_once, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "capture", listener_capture, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "passive", listener_passive, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "isNodeStyleListener", listener_is_node_style, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "weak", listener_weak, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "resistStopPropagation", listener_resist_stop_propagation, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "removed", listener_removed_getter, listener_removed_setter, state, false);
    _ = node_shared.define_method_on(rt, prototype, "same", listener_same, 2, state, false);
    _ = node_shared.define_method_on(rt, prototype, "remove", listener_remove, 0, state, false);
}

//
// new Listener(eventTarget, eventType, previous, listener, once, capture, passive,
// isNodeStyleListener, weak, resistStopPropagation), as a JavaScript caller reaching the
// class through a listener's prototype makes one.
//
pub fn construct_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Listener");
    const state = node_shared.state_of(call);
    const fallback = try node_shared.state_get(rt, state, "ListenerPrototype");
    const made = object.create_object(rt, try node_shared.prototype_from_new_target(rt, call, fallback));
    var given: [10]Value = undefined;
    for (&given, 0..) |*slot, position| slot.* = argument(call, position);
    try init_listener(rt, state, made, given);
    return made;
}

//
// new Listener(...) from this file: a listener object on Listener.prototype, initialized.
//
pub fn new_listener(rt: *Runtime, state: Value, given: [10]Value) Thrown!Value {
    const made = object.create_object(rt, try node_shared.state_get(rt, state, "ListenerPrototype"));
    try init_listener(rt, state, made, given);
    return made;
}

//
// The Listener constructor body: links the listener after `previous`, sets its flags, and
// makes its callback: a SafeWeakRef registered for cleanup and retained by the weak
// retainer for a weak listener, the function itself, or an async function calling
// handleEvent for an object.
//
pub fn init_listener(rt: *Runtime, state: Value, this: Value, given: [10]Value) Thrown!void {
    const event_target = given[0];
    const event_type = given[1];
    const previous = given[2];
    const listener = given[3];
    const weak = given[8];
    try u.put(rt, this, "next", undefined_value);
    if (previous != undefined_value) {
        try u.put(rt, previous, "next", this);
    }
    try u.put(rt, this, "previous", previous);
    try u.put(rt, this, "listener", listener);
    var flags: u32 = 0;
    if (u.truthy(given[4])) flags |= flag_once;
    if (u.truthy(given[5])) flags |= flag_capture;
    if (u.truthy(given[6])) flags |= flag_passive;
    if (u.truthy(given[7])) flags |= flag_node_style;
    if (u.truthy(weak)) flags |= flag_weak;
    if (u.truthy(given[9])) flags |= flag_resist_stop_propagation;
    try u.put(rt, this, "flags", value_module.from_number(@floatFromInt(flags)));
    if (u.truthy(weak)) {
        const callback = try make_weak_ref(rt, listener);
        try u.put(rt, this, "callback", callback);
        const held_value = object.create_object(rt, null_value);
        try u.put(rt, held_value, "eventTarget", try make_weak_ref(rt, event_target));
        try u.put(rt, held_value, "listener", this);
        try u.put(rt, held_value, "eventType", event_type);
        const registry = try u.get(rt, try weak_listeners(rt, state), "registry");
        _ = try node_shared.call_primordial(rt, collections.registry_register, registry, &.{ listener, held_value, this });
        try u.put(rt, this, "weakKeyRef", try make_weak_ref(rt, weak));
        const map = try u.get(rt, try weak_listeners(rt, state), "map");
        var retained = try node_shared.call_weak_map(rt, map, "get", &.{weak});
        if (retained == undefined_value) {
            const set_class = runtime_state.intrinsic(rt, .set_constructor);
            retained = try function.construct(rt, set_class, &.{}, set_class);
            _ = try node_shared.call_weak_map(rt, try u.get(rt, try weak_listeners(rt, state), "map"), "set", &.{ weak, retained });
        }
        _ = try node_shared.call_primordial(rt, collections.set_add, retained, &.{listener});
        try u.put(rt, this, "listener", try u.get(rt, this, "callback"));
    } else if (u.is_function(rt, listener)) {
        try u.put(rt, this, "callback", listener);
        try u.put(rt, this, "listener", listener);
    } else {
        try u.put(rt, this, "callback", u.closure(rt, object_listener_callback, "callback", 0, state, listener));
        try u.put(rt, this, "listener", listener);
    }
}

//
// The callback of an object listener, async (...args) => { if (listener.handleEvent) await
// ReflectApply(listener.handleEvent, listener, args); }: a promise that settles once the
// awaited result does, rejected with anything thrown.
//
pub fn object_listener_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const listener = u.context_of(call);
    const frame = try u.make_frame(rt);
    object_listener_body(rt, state, listener, call.arguments, frame) catch {
        try u.async_throw(rt, frame);
    };
    return u.get(rt, frame, "promise");
}

//
// The body of the object listener's callback up to its await.
//
pub fn object_listener_body(rt: *Runtime, state: Value, listener: Value, arguments: []const Value, frame: Value) Thrown!void {
    if (u.truthy(try u.get(rt, listener, "handleEvent"))) {
        const handle_event = try u.get(rt, listener, "handleEvent");
        const result = try function.call(rt, handle_event, listener, arguments);
        try u.await_value(rt, state, result, object_listener_fulfilled, object_listener_rejected, frame);
        return;
    }
    try u.async_return(rt, frame, undefined_value);
}

//
// The object listener's await settling with a value: the async function returns undefined.
//
pub fn object_listener_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try u.async_return(rt, u.context_of(call), undefined_value);
    return undefined_value;
}

//
// The object listener's await settling with a reason: the async function throws it.
//
pub fn object_listener_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const promise = @import("../promise.zig");
    promise.reject_promise(rt, try u.get(rt, u.context_of(call), "promise"), argument(call, 0));
    return undefined_value;
}

//
// this.flags as the 32-bit integer the & operator reads.
//
pub fn flags_of(rt: *Runtime, this: Value) Thrown!u32 {
    return @bitCast(try conversions.to_int32(rt, try u.get(rt, this, "flags")));
}

//
// Boolean(this.flags & flag), the body of each flag getter.
//
pub fn flag_getter(rt: *Runtime, call: *const NativeCall, flag: u32) Thrown!Value {
    return u.boolean((try flags_of(rt, call.this)) & flag != 0);
}

//
// get once().
//
pub fn listener_once(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return flag_getter(rt, call, flag_once);
}

//
// get capture().
//
pub fn listener_capture(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return flag_getter(rt, call, flag_capture);
}

//
// get passive().
//
pub fn listener_passive(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return flag_getter(rt, call, flag_passive);
}

//
// get isNodeStyleListener().
//
pub fn listener_is_node_style(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return flag_getter(rt, call, flag_node_style);
}

//
// get weak().
//
pub fn listener_weak(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return flag_getter(rt, call, flag_weak);
}

//
// get resistStopPropagation().
//
pub fn listener_resist_stop_propagation(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return flag_getter(rt, call, flag_resist_stop_propagation);
}

//
// get removed().
//
pub fn listener_removed_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return flag_getter(rt, call, flag_removed);
}

//
// set removed(value): sets or clears the removed flag.
//
pub fn listener_removed_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var flags = try flags_of(rt, call.this);
    if (u.truthy(argument(call, 0))) flags |= flag_removed else flags &= ~flag_removed;
    try put_flags(rt, call.this, flags);
    return undefined_value;
}

//
// this.flags = flags, the 32-bit result of a bitwise operator as a number.
//
pub fn put_flags(rt: *Runtime, this: Value, flags: u32) Thrown!void {
    const signed: i32 = @bitCast(flags);
    try u.put(rt, this, "flags", value_module.from_number(@floatFromInt(signed)));
}

//
// same(listener, capture): whether this listener is `listener` (dereferenced when weak) with
// the same capture.
//
pub fn listener_same(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return u.boolean(try listener_is_same(rt, call.this, argument(call, 0), argument(call, 1)));
}

//
// The body of same(), for this file's own walks of the list.
//
pub fn listener_is_same(rt: *Runtime, this: Value, listener: Value, capture: Value) Thrown!bool {
    const flags = try flags_of(rt, this);
    const mine = if (flags & flag_weak != 0) try deref(rt, try u.get(rt, this, "listener")) else try u.get(rt, this, "listener");
    return operators.strictly_equal(rt, mine, listener) and
        operators.strictly_equal(rt, u.boolean(flags & flag_capture != 0), capture);
}

//
// remove(): unlinks the listener, marks it removed, and for a weak listener takes it off the
// registry and out of its retainer's set, dropping the set when it empties.
//
pub fn listener_remove(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try remove_listener_node(rt, state, call.this);
    return undefined_value;
}

//
// The body of remove(), for this file's own calls.
//
pub fn remove_listener_node(rt: *Runtime, state: Value, this: Value) Thrown!void {
    const previous = try u.get(rt, this, "previous");
    if (previous != undefined_value) {
        try u.put(rt, previous, "next", try u.get(rt, this, "next"));
    }
    const next = try u.get(rt, this, "next");
    if (next != undefined_value) {
        try u.put(rt, next, "previous", try u.get(rt, this, "previous"));
    }
    try put_flags(rt, this, (try flags_of(rt, this)) | flag_removed);
    if ((try flags_of(rt, this)) & flag_weak != 0) {
        const registry = try u.get(rt, try weak_listeners(rt, state), "registry");
        _ = try node_shared.call_primordial(rt, collections.registry_unregister, registry, &.{this});
        const key_ref = try u.get(rt, this, "weakKeyRef");
        const weak_key = if (u.nullish(key_ref)) undefined_value else try deref(rt, key_ref);
        const callback = try u.get(rt, this, "callback");
        const listener = if (u.nullish(callback)) undefined_value else try deref(rt, callback);
        if (weak_key != undefined_value and listener != undefined_value) {
            const map = try u.get(rt, try weak_listeners(rt, state), "map");
            const retained = try node_shared.call_weak_map(rt, map, "get", &.{weak_key});
            if (retained != undefined_value) {
                _ = try node_shared.call_primordial(rt, collections.set_delete, retained, &.{listener});
                const size = try node_shared.call_primordial(rt, collections.set_size, retained, &.{});
                if (u.num(size) == 0) {
                    _ = try node_shared.call_weak_map(rt, try u.get(rt, try weak_listeners(rt, state), "map"), "delete", &.{weak_key});
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------------------
// EventTarget
// ---------------------------------------------------------------------------------------

//
// initEventTarget(self): no listener map yet, the most listeners before a warning from
// EventEmitter.defaultMaxListeners, the warned mark, and no on<event> handlers yet.
//
pub fn init_event_target(rt: *Runtime, state: Value, self: Value) Thrown!void {
    try sput(rt, state, self, "kEvents", undefined_value);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    try sput(rt, state, self, "kMaxEventTargetListeners", try u.get(rt, emitter, "defaultMaxListeners"));
    try sput(rt, state, self, "kMaxEventTargetListenersWarned", false_value);
    try sput(rt, state, self, "kHandlers", undefined_value);
}

//
// The exported initEventTarget(self).
//
pub fn init_event_target_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try init_event_target(rt, node_shared.state_of(call), argument(call, 0));
    return undefined_value;
}

//
// The exported initNodeEventTarget(self): initEventTarget(self).
//
pub fn init_node_event_target_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try init_event_target(rt, node_shared.state_of(call), argument(call, 0));
    return undefined_value;
}

//
// getEventsMap(self): self[kEvents], a new SafeMap the first time.
//
pub fn get_events_map(rt: *Runtime, state: Value, self: Value) Thrown!Value {
    if ((try sget(rt, state, self, "kEvents")) == undefined_value) {
        try sput(rt, state, self, "kEvents", try node_shared.make_map(rt));
    }
    return sget(rt, state, self, "kEvents");
}

//
// isEventTarget(obj): obj?.constructor?.[kIsEventTarget], the value itself.
//
pub fn is_event_target(rt: *Runtime, state: Value, obj: Value) Thrown!Value {
    if (u.nullish(obj)) return undefined_value;
    const object_target = if (value_module.is_object(obj)) obj else try conversions.to_object(rt, obj);
    const constructor = try object.get_property(rt, object_target, runtime_state.name_value(rt, .constructor));
    return sget_optional(rt, state, constructor, "kIsEventTarget");
}

//
// The exported isEventTarget(obj).
//
pub fn is_event_target_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return is_event_target(rt, node_shared.state_of(call), argument(call, 0));
}

//
// isNodeEventTarget(obj): obj?.constructor?.[kIsNodeEventTarget].
//
pub fn is_node_event_target(rt: *Runtime, state: Value, obj: Value) Thrown!Value {
    if (u.nullish(obj)) return undefined_value;
    const object_target = if (value_module.is_object(obj)) obj else try conversions.to_object(rt, obj);
    const constructor = try object.get_property(rt, object_target, runtime_state.name_value(rt, .constructor));
    return sget_optional(rt, state, constructor, "kIsNodeEventTarget");
}

//
// Makes the EventTarget class: the members in node's class body order, the three methods
// made enumerable, Symbol.toStringTag, and the static [kIsEventTarget] = true.
//
pub fn create_event_target_class(rt: *Runtime, state: Value) Thrown!Value {
    const prototype = object.create_plain_object(rt);
    const class = node_shared.create_class(rt, construct_event_target, "EventTarget", 0, prototype, 0, state);
    node_shared.state_set(rt, state, "EventTarget", class);
    try define_symbol_method(rt, state, prototype, "kNewListener", new_listener_hook, 7);
    try define_symbol_method(rt, state, prototype, "kRemoveListener", remove_listener_hook, 4);
    _ = node_shared.define_method_on(rt, prototype, "addEventListener", add_event_listener, 2, state, true);
    _ = node_shared.define_method_on(rt, prototype, "removeEventListener", remove_event_listener, 2, state, true);
    try define_symbol_method(rt, state, prototype, "kRemoveWeakListenerHelper", remove_weak_listener_helper, 2);
    _ = node_shared.define_method_on(rt, prototype, "dispatchEvent", dispatch_event, 1, state, true);
    try define_symbol_method(rt, state, prototype, "kHybridDispatch", hybrid_dispatch_body, 3);
    try define_symbol_method(rt, state, prototype, "kCreateEvent", create_event_hook, 2);
    try define_symbol_method(rt, state, prototype, "customInspectSymbol", target_inspect, 2);
    node_shared.define_tag(rt, prototype, "EventTarget");
    _ = try object.create_data_property(rt, class, try state_key(rt, state, "kIsEventTarget"), true_value);
    return class;
}

//
// new EventTarget(): initEventTarget(this).
//
pub fn construct_event_target(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "EventTarget");
    const state = node_shared.state_of(call);
    const class = try node_shared.state_get(rt, state, "EventTarget");
    const made = object.create_object(rt, try node_shared.prototype_from_new_target(rt, call, try u.get(rt, class, "prototype")));
    try init_event_target(rt, state, made);
    return made;
}

//
// [kNewListener](size, type, listener, once, capture, passive, weak): the first time `size`
// passes the target's maximum, a MaxListenersExceededWarning through process.emitWarning.
//
pub fn new_listener_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const size = argument(call, 0);
    const event_type = argument(call, 1);
    const zero = value_module.from_number(0);
    if (!try u.less(rt, zero, try sget(rt, state, this, "kMaxEventTargetListeners"))) return undefined_value;
    if (!try u.less(rt, try sget(rt, state, this, "kMaxEventTargetListeners"), size)) return undefined_value;
    if (u.truthy(try sget(rt, state, this, "kMaxEventTargetListenersWarned"))) return undefined_value;
    try sput(rt, state, this, "kMaxEventTargetListenersWarned", true_value);
    const head = try u.concat(rt, &.{ size, u.text(rt, " "), event_type, u.text(rt, " listeners ") });
    const depth_options = u.plain(rt);
    try u.put(rt, depth_options, "depth", value_module.from_number(-1));
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const shown = try function.call(rt, inspect, undefined_value, &.{ this, depth_options });
    const tail = try u.concat(rt, &.{ u.text(rt, "added to "), shown, u.text(rt, ". MaxListeners is "), try sget(rt, state, this, "kMaxEventTargetListeners"), u.text(rt, ". Use ") });
    const message = try u.concat(rt, &.{ u.text(rt, "Possible EventTarget memory leak detected. "), head, tail, u.text(rt, "events.setMaxListeners() to increase limit") });
    const error_class = runtime_state.intrinsic(rt, .error_constructor);
    const warning = try function.construct(rt, error_class, &.{message}, error_class);
    try u.put(rt, warning, "name", u.text(rt, "MaxListenersExceededWarning"));
    try u.put(rt, warning, "target", this);
    try u.put(rt, warning, "type", event_type);
    try u.put(rt, warning, "count", size);
    _ = try u.call(rt, try node_shared.state_get(rt, state, "process"), "emitWarning", &.{warning});
    return undefined_value;
}

//
// [kRemoveListener](size, type, listener, capture): nothing, for subclasses to override.
//
pub fn remove_listener_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// addEventListener(type, listener, options = kEmptyObject): flattens the options, reading
// their getters before the listener check as the spec requires, hooks a signal's abort to
// remove the listener, warns for a listener that has no effect, converts the type, and
// links a new Listener at the end of the type's list unless the same one is there already.
//
pub fn add_event_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (!u.truthy(try is_event_target(rt, state, this))) {
        return throw_code(rt, state, "ERR_INVALID_THIS", &.{u.text(rt, "EventTarget")});
    }
    if (call.arguments.len < 2) {
        return throw_code(rt, state, "ERR_MISSING_ARGS", &.{ u.text(rt, "type"), u.text(rt, "listener") });
    }
    var event_type = argument(call, 0);
    const listener = argument(call, 1);
    const empty = try node_shared.state_get(rt, state, "kEmptyObject");
    var options = argument(call, 2);
    if (options == undefined_value) options = empty;
    var once = false;
    var capture = false;
    var passive = false;
    var is_node_style = false;
    var weak = false_value;
    var resist = false_value;
    // The signal's abort listener, whose type is the converted type, as the arrow reads the
    // variable after it is reassigned.
    var abort_frame = undefined_value;
    if (value_module.is_boolean(options)) {
        capture = options == true_value;
    } else if (options != empty and options != null_value) {
        try validate(rt, state, "validateObject", &.{ options, u.text(rt, "options"), try node_shared.state_get(rt, state, "kValidateObjectAllowObjects") });
        once = u.truthy(try u.get(rt, options, "once"));
        capture = u.truthy(try u.get(rt, options, "capture"));
        passive = u.truthy(try u.get(rt, options, "passive"));
        const signal = try u.get(rt, options, "signal");
        weak = try sget(rt, state, options, "kWeakHandler");
        resist = try sget(rt, state, options, "kResistStopPropagation");
        if (u.nullish(resist)) resist = false_value;
        is_node_style = u.truthy(try sget(rt, state, options, "kIsNodeStyleListener"));
        if (signal != undefined_value) {
            try validate(rt, state, "validateAbortSignal", &.{ signal, u.text(rt, "options.signal") });
            if (u.truthy(try u.get(rt, signal, "aborted"))) {
                return undefined_value;
            }
            abort_frame = u.plain(rt);
            try u.put(rt, abort_frame, "target", this);
            try u.put(rt, abort_frame, "type", event_type);
            try u.put(rt, abort_frame, "listener", listener);
            try u.put(rt, abort_frame, "capture", u.boolean(capture));
            const on_abort = u.closure(rt, abort_remove_listener, "", 0, state, abort_frame);
            const abort_options = object.create_object(rt, null_value);
            try u.put(rt, abort_options, "once", true_value);
            try sput(rt, state, abort_options, "kWeakHandler", this);
            try sput(rt, state, abort_options, "kResistStopPropagation", true_value);
            _ = try u.call(rt, signal, "addEventListener", &.{ u.text(rt, "abort"), on_abort, abort_options });
        }
    }
    if (!try validate_event_listener(rt, state, listener)) {
        const message = try u.concat(rt, &.{ u.text(rt, "addEventListener called with "), listener, u.text(rt, " which has no effect.") });
        const error_class = runtime_state.intrinsic(rt, .error_constructor);
        const warning = try function.construct(rt, error_class, &.{message}, error_class);
        try u.put(rt, warning, "name", u.text(rt, "AddEventListenerArgumentTypeWarning"));
        try u.put(rt, warning, "target", this);
        try u.put(rt, warning, "type", event_type);
        _ = try u.call(rt, try node_shared.state_get(rt, state, "process"), "emitWarning", &.{warning});
        return undefined_value;
    }
    event_type = try webidl.dom_string(rt, event_type, .{});
    if (abort_frame != undefined_value) try u.put(rt, abort_frame, "type", event_type);
    const events_map = try get_events_map(rt, state, this);
    var root = try node_shared.call_map(rt, events_map, "get", &.{event_type});
    const given = [10]Value{ this, event_type, undefined_value, listener, u.boolean(once), u.boolean(capture), u.boolean(passive), u.boolean(is_node_style), weak, resist };
    if (root == undefined_value) {
        root = u.plain(rt);
        try u.put(rt, root, "size", value_module.from_number(1));
        try u.put(rt, root, "next", undefined_value);
        try u.put(rt, root, "resistStopPropagation", u.boolean(u.truthy(resist)));
        var first = given;
        first[2] = root;
        _ = try new_listener(rt, state, first);
        _ = try scall(rt, state, this, "kNewListener", &.{ try u.get(rt, root, "size"), event_type, listener, u.boolean(once), u.boolean(capture), u.boolean(passive), weak });
        _ = try node_shared.call_map(rt, events_map, "set", &.{ event_type, root });
        return undefined_value;
    }
    var handler = try u.get(rt, root, "next");
    var previous = root;
    while (handler != undefined_value and !u.truthy(try u.call(rt, handler, "same", &.{ listener, u.boolean(capture) }))) {
        previous = handler;
        handler = try u.get(rt, handler, "next");
    }
    if (handler != undefined_value) {
        return undefined_value;
    }
    var linked = given;
    linked[2] = previous;
    _ = try new_listener(rt, state, linked);
    try u.put(rt, root, "size", value_module.from_number(try conversions.to_number(rt, try u.get(rt, root, "size")) + 1));
    if (!u.truthy(try u.get(rt, root, "resistStopPropagation"))) {
        try u.put(rt, root, "resistStopPropagation", u.boolean(u.truthy(resist)));
    }
    _ = try scall(rt, state, this, "kNewListener", &.{ try u.get(rt, root, "size"), event_type, listener, u.boolean(once), u.boolean(capture), u.boolean(passive), weak });
    return undefined_value;
}

//
// The abort listener addEventListener hooks on options.signal, () =>
// this.removeEventListener(type, listener, removeCapture).
//
pub fn abort_remove_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const frame = u.context_of(call);
    const target = try u.get(rt, frame, "target");
    _ = try u.call(rt, target, "removeEventListener", &.{ try u.get(rt, frame, "type"), try u.get(rt, frame, "listener"), try u.get(rt, frame, "capture") });
    return undefined_value;
}

//
// removeEventListener(type, listener, options = kEmptyObject): unlinks the listener matching
// `listener` and the flattened capture, calling [kRemoveListener] with the new size.
//
pub fn remove_event_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (!u.truthy(try is_event_target(rt, state, this))) {
        return throw_code(rt, state, "ERR_INVALID_THIS", &.{u.text(rt, "EventTarget")});
    }
    if (call.arguments.len < 2) {
        return throw_code(rt, state, "ERR_MISSING_ARGS", &.{ u.text(rt, "type"), u.text(rt, "listener") });
    }
    const listener = argument(call, 1);
    if (!try validate_event_listener(rt, state, listener)) {
        return undefined_value;
    }
    const event_type = try webidl.dom_string(rt, argument(call, 0), .{});
    var options = argument(call, 2);
    if (options == undefined_value) options = try node_shared.state_get(rt, state, "kEmptyObject");
    const capture = if (value_module.is_boolean(options)) options == true_value else (try u.optional(rt, options, "capture")) == true_value;
    if ((try sget(rt, state, this, "kEvents")) == undefined_value) {
        return undefined_value;
    }
    const root = try node_shared.call_map(rt, try sget(rt, state, this, "kEvents"), "get", &.{event_type});
    if (root == undefined_value or (try u.get(rt, root, "next")) == undefined_value) {
        return undefined_value;
    }
    var handler = try u.get(rt, root, "next");
    while (handler != undefined_value) {
        if (u.truthy(try u.call(rt, handler, "same", &.{ listener, u.boolean(capture) }))) {
            _ = try u.call(rt, handler, "remove", &.{});
            const size = try conversions.to_number(rt, try u.get(rt, root, "size")) - 1;
            try u.put(rt, root, "size", value_module.from_number(size));
            if (size == 0) {
                _ = try node_shared.call_map(rt, try sget(rt, state, this, "kEvents"), "delete", &.{event_type});
            }
            _ = try scall(rt, state, this, "kRemoveListener", &.{ try u.get(rt, root, "size"), event_type, listener, u.boolean(capture) });
            break;
        }
        handler = try u.get(rt, handler, "next");
    }
    return undefined_value;
}

//
// [kRemoveWeakListenerHelper](type, listener): unlinks the Listener object `listener`,
// whose weak callback was collected, passing undefined to [kRemoveListener] for it.
//
pub fn remove_weak_listener_helper(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const event_type = argument(call, 0);
    const listener = argument(call, 1);
    if ((try sget(rt, state, this, "kEvents")) == undefined_value) {
        return undefined_value;
    }
    const root = try node_shared.call_map(rt, try sget(rt, state, this, "kEvents"), "get", &.{event_type});
    if (root == undefined_value or (try u.get(rt, root, "next")) == undefined_value) {
        return undefined_value;
    }
    const capture = (try u.get(rt, listener, "capture")) == true_value;
    var handler = try u.get(rt, root, "next");
    while (handler != undefined_value) {
        if (handler == listener) {
            _ = try u.call(rt, handler, "remove", &.{});
            const size = try conversions.to_number(rt, try u.get(rt, root, "size")) - 1;
            try u.put(rt, root, "size", value_module.from_number(size));
            if (size == 0) {
                _ = try node_shared.call_map(rt, try sget(rt, state, this, "kEvents"), "delete", &.{event_type});
            }
            _ = try scall(rt, state, this, "kRemoveListener", &.{ try u.get(rt, root, "size"), event_type, undefined_value, u.boolean(capture) });
            break;
        }
        handler = try u.get(rt, handler, "next");
    }
    return undefined_value;
}

//
// dispatchEvent(event): checks `this`, the argument and that the event is not already being
// dispatched, runs this[kHybridDispatch](event, event.type, event), and returns whether the
// default was not prevented.
//
pub fn dispatch_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (!u.truthy(try is_event_target(rt, state, this))) {
        return throw_code(rt, state, "ERR_INVALID_THIS", &.{u.text(rt, "EventTarget")});
    }
    if (call.arguments.len < 1) {
        return throw_code(rt, state, "ERR_MISSING_ARGS", &.{u.text(rt, "event")});
    }
    const event = argument(call, 0);
    if (!try operators.instance_of(rt, event, try node_shared.state_get(rt, state, "Event"))) {
        return throw_code(rt, state, "ERR_INVALID_ARG_TYPE", &.{ u.text(rt, "event"), u.text(rt, "Event"), event });
    }
    if (u.truthy(try sget(rt, state, event, "kIsBeingDispatched"))) {
        return throw_code(rt, state, "ERR_EVENT_RECURSION", &.{try u.get(rt, event, "type")});
    }
    _ = try scall(rt, state, this, "kHybridDispatch", &.{ event, try u.get(rt, event, "type"), event });
    return u.boolean((try u.get(rt, event, "defaultPrevented")) != true_value);
}

//
// [kHybridDispatch](nodeValue, type, event).
//
pub fn hybrid_dispatch_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try hybrid_dispatch(rt, node_shared.state_of(call), call.this, argument(call, 0), argument(call, 1), argument(call, 2));
    return undefined_value;
}

//
// kHybridDispatch: runs the type's listeners in order, a node-style one with `node_value`
// and any other with the event, made through [kCreateEvent] the first time one needs it
// when `event` is undefined. A listener that was removed, or one that does not resist
// stopImmediatePropagation once it was called, is skipped; a once listener comes off before
// it runs; an error a listener throws, or a rejection of the promise it returns, reaches
// the process as an uncaught exception on the next tick.
//
pub fn hybrid_dispatch(rt: *Runtime, state: Value, this: Value, node_value: Value, event_type: Value, given_event: Value) Thrown!void {
    var event = given_event;
    if (event != undefined_value) {
        try sput(rt, state, event, "kTarget", this);
        try sput(rt, state, event, "kIsBeingDispatched", true_value);
    }
    const events = try sget(rt, state, this, "kEvents");
    const root = if (u.nullish(events)) undefined_value else try node_shared.call_map(rt, events, "get", &.{event_type});
    if (root == undefined_value or (try u.get(rt, root, "next")) == undefined_value) {
        if (event != undefined_value) {
            try sput(rt, state, event, "kIsBeingDispatched", false_value);
        }
        return;
    }
    var handler = try u.get(rt, root, "next");
    while (handler != undefined_value) {
        if (!u.truthy(try u.get(rt, root, "resistStopPropagation")) and
            !u.truthy(try u.get(rt, handler, "passive")) and
            (try sget_optional(rt, state, event, "kStop")) == true_value)
        {
            break;
        }
        const next = try u.get(rt, handler, "next");
        if (u.truthy(try u.get(rt, handler, "removed")) or
            ((try sget_optional(rt, state, event, "kStop")) == true_value and !u.truthy(try u.get(rt, handler, "resistStopPropagation"))))
        {
            handler = next;
            continue;
        }
        if (u.truthy(try u.get(rt, handler, "once"))) {
            _ = try u.call(rt, handler, "remove", &.{});
            try u.put(rt, root, "size", value_module.from_number(try conversions.to_number(rt, try u.get(rt, root, "size")) - 1));
            const listener = try u.get(rt, handler, "listener");
            const capture = try u.get(rt, handler, "capture");
            _ = try scall(rt, state, this, "kRemoveListener", &.{ try u.get(rt, root, "size"), event_type, listener, capture });
        }
        var arg = undefined_value;
        run_one_listener(rt, state, this, handler, node_value, event_type, &event, &arg) catch {
            const thrown = u.take_exception(rt);
            try emit_uncaught_exception(rt, state, thrown);
        };
        if (u.truthy(try sget_optional(rt, state, arg, "kInPassiveListener"))) {
            try sput(rt, state, arg, "kInPassiveListener", false_value);
        }
        handler = next;
    }
    if (event != undefined_value) {
        try sput(rt, state, event, "kIsBeingDispatched", false_value);
    }
}

//
// The try block of kHybridDispatch for one listener: picks the argument, makes the event
// when it is needed, calls the callback with the target as this (dereferenced when weak,
// skipped when collected), marks a passive listener's call, and hands a returned value to
// addCatch.
//
pub fn run_one_listener(rt: *Runtime, state: Value, this: Value, handler: Value, node_value: Value, event_type: Value, event: *Value, arg: *Value) Thrown!void {
    const node_style = u.truthy(try u.get(rt, handler, "isNodeStyleListener"));
    if (node_style) {
        arg.* = node_value;
    } else {
        if (event.* == undefined_value) {
            event.* = try scall(rt, state, this, "kCreateEvent", &.{ node_value, event_type });
            try sput(rt, state, event.*, "kTarget", this);
            try sput(rt, state, event.*, "kIsBeingDispatched", true_value);
        }
        arg.* = event.*;
    }
    const callback = if (u.truthy(try u.get(rt, handler, "weak"))) try deref(rt, try u.get(rt, handler, "callback")) else try u.get(rt, handler, "callback");
    var result = undefined_value;
    if (u.truthy(callback)) {
        if (u.truthy(try u.get(rt, handler, "passive")) and !u.truthy(try u.get(rt, handler, "isNodeStyleListener"))) {
            try sput(rt, state, arg.*, "kInPassiveListener", true_value);
        }
        result = try function.call(rt, callback, this, &.{arg.*});
        if (!u.truthy(try u.get(rt, handler, "isNodeStyleListener"))) {
            try sput(rt, state, arg.*, "kIsBeingDispatched", false_value);
        }
    }
    if (!u.nullish(result)) {
        try add_catch(rt, state, result);
    }
}

//
// [kCreateEvent](nodeValue, type): new CustomEvent(type, { detail: nodeValue }).
//
pub fn create_event_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const init = u.plain(rt);
    try u.put(rt, init, "detail", argument(call, 0));
    return u.construct(rt, try node_shared.state_get(rt, state, "CustomEvent"), &.{ argument(call, 1), init });
}

//
// EventTarget's [customInspectSymbol](depth, options): the constructor's name below depth
// 0, otherwise the name and an empty object shown one level down.
//
pub fn target_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = try constructor_name(rt, call.this);
    if (try u.less(rt, argument(call, 0), value_module.from_number(0))) {
        return name;
    }
    const opts = try nested_inspect_options(rt, argument(call, 1));
    return inspect_with_name(rt, state, name, u.plain(rt), opts);
}

// ---------------------------------------------------------------------------------------
// NodeEventTarget
// ---------------------------------------------------------------------------------------

//
// Makes the NodeEventTarget class, extending EventTarget, with its static [kIsNodeEventTarget]
// = true and defaultMaxListeners = 10 and the node:events-style methods, made enumerable as
// ObjectDefineProperties makes them.
//
pub fn create_node_event_target_class(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const prototype = object.create_object(rt, try u.get(rt, target, "prototype"));
    const class = node_shared.create_class(rt, construct_node_event_target, "NodeEventTarget", 0, prototype, target, state);
    node_shared.state_set(rt, state, "NodeEventTarget", class);
    _ = node_shared.define_method_on(rt, prototype, "setMaxListeners", node_set_max_listeners, 1, state, true);
    _ = node_shared.define_method_on(rt, prototype, "getMaxListeners", node_get_max_listeners, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "eventNames", node_event_names, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "listenerCount", node_listener_count, 1, state, true);
    _ = node_shared.define_method_on(rt, prototype, "off", node_off, 3, state, true);
    _ = node_shared.define_method_on(rt, prototype, "removeListener", node_off, 3, state, true);
    _ = node_shared.define_method_on(rt, prototype, "on", node_on, 2, state, true);
    _ = node_shared.define_method_on(rt, prototype, "addListener", node_on, 2, state, true);
    _ = node_shared.define_method_on(rt, prototype, "emit", node_emit, 2, state, true);
    _ = node_shared.define_method_on(rt, prototype, "once", node_once, 2, state, true);
    _ = node_shared.define_method_on(rt, prototype, "removeAllListeners", node_remove_all_listeners, 1, state, true);
    _ = try object.create_data_property(rt, class, try state_key(rt, state, "kIsNodeEventTarget"), true_value);
    _ = try object.create_data_property(rt, class, define.key_of(rt, "defaultMaxListeners"), value_module.from_number(10));
    return class;
}

//
// new NodeEventTarget(): super(), then initNodeEventTarget(this).
//
pub fn construct_node_event_target(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "NodeEventTarget");
    const state = node_shared.state_of(call);
    const made = try function.construct(rt, try node_shared.state_get(rt, state, "EventTarget"), &.{}, call.new_target);
    try init_event_target(rt, state, made);
    return made;
}

//
// Throws ERR_INVALID_THIS('NodeEventTarget') unless `this` is a NodeEventTarget.
//
pub fn check_node_event_target(rt: *Runtime, state: Value, this: Value) Thrown!void {
    if (!u.truthy(try is_node_event_target(rt, state, this))) {
        return throw_code(rt, state, "ERR_INVALID_THIS", &.{u.text(rt, "NodeEventTarget")});
    }
}

//
// String(value): ToString, except that a Symbol gives its descriptive string.
//
pub fn string_function(rt: *Runtime, value: Value) Thrown!Value {
    if (value_module.is_symbol(value)) return symbol_builtins.symbol_descriptive_string(rt, value);
    return conversions.to_string(rt, value);
}

//
// setMaxListeners(n): EventEmitter.setMaxListeners(n, this).
//
pub fn node_set_max_listeners(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    _ = try u.call(rt, try node_shared.state_get(rt, state, "EventEmitter"), "setMaxListeners", &.{ argument(call, 0), call.this });
    return undefined_value;
}

//
// getMaxListeners(): this[kMaxEventTargetListeners].
//
pub fn node_get_max_listeners(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    return sget(rt, state, call.this, "kMaxEventTargetListeners");
}

//
// eventNames(): ArrayFrom(this[kEvents].keys()), or [] with no listener map.
//
pub fn node_event_names(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const events = try sget(rt, state, call.this, "kEvents");
    if (events == undefined_value) return u.array(rt);
    const keys = try node_shared.call_map(rt, events, "keys", &.{});
    const array_class = runtime_state.intrinsic(rt, .array_constructor);
    return u.call(rt, array_class, "from", &.{keys});
}

//
// listenerCount(type): the size of String(type)'s list, or 0.
//
pub fn node_listener_count(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const events = try sget(rt, state, call.this, "kEvents");
    if (events == undefined_value) return value_module.from_number(0);
    const root = try node_shared.call_map(rt, events, "get", &.{try string_function(rt, argument(call, 0))});
    if (root == undefined_value) return value_module.from_number(0);
    return u.get(rt, root, "size");
}

//
// off(type, listener, options) and removeListener(type, listener, options):
// this.removeEventListener(type, listener, options), returning this.
//
pub fn node_off(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    _ = try u.call(rt, call.this, "removeEventListener", &.{ argument(call, 0), argument(call, 1), argument(call, 2) });
    return call.this;
}

//
// Adds a node-style listener through this.addEventListener with { [kIsNodeStyleListener]:
// true }, or { once: true, [kIsNodeStyleListener]: true } for once.
//
pub fn add_node_style(rt: *Runtime, call: *const NativeCall, is_once: bool) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const options = u.plain(rt);
    if (is_once) try u.put(rt, options, "once", true_value);
    _ = try object.create_data_property(rt, options, try state_key(rt, state, "kIsNodeStyleListener"), true_value);
    _ = try u.call(rt, call.this, "addEventListener", &.{ argument(call, 0), argument(call, 1), options });
    return call.this;
}

//
// on(type, listener) and addListener(type, listener).
//
pub fn node_on(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_node_style(rt, call, false);
}

//
// once(type, listener).
//
pub fn node_once(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_node_style(rt, call, true);
}

//
// emit(type, arg): checks the type is a string, runs this[kHybridDispatch](arg, type), and
// returns whether there were listeners before.
//
pub fn node_emit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const event_type = argument(call, 0);
    try validate(rt, state, "validateString", &.{ event_type, u.text(rt, "type") });
    const count = try u.call(rt, call.this, "listenerCount", &.{event_type});
    const had_listeners = try u.less(rt, value_module.from_number(0), count);
    _ = try scall(rt, state, call.this, "kHybridDispatch", &.{ argument(call, 1), event_type });
    return u.boolean(had_listeners);
}

//
// removeAllListeners(type): drops String(type)'s list, or every list when type is
// undefined, returning this.
//
pub fn node_remove_all_listeners(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const events = try sget(rt, state, call.this, "kEvents");
    if (events == undefined_value) return call.this;
    const event_type = argument(call, 0);
    if (event_type != undefined_value) {
        _ = try node_shared.call_map(rt, events, "delete", &.{try string_function(rt, event_type)});
    } else {
        _ = try node_shared.call_map(rt, events, "clear", &.{});
    }
    return call.this;
}

// ---------------------------------------------------------------------------------------
// The EventTarget API helpers
// ---------------------------------------------------------------------------------------

//
// validateEventListener(listener): true for a function or an object with a handleEvent
// function, false for null and undefined, true for any other object (handleEvent is read
// lazily), and ERR_INVALID_ARG_TYPE for anything else.
//
pub fn validate_event_listener(rt: *Runtime, state: Value, listener: Value) Thrown!bool {
    if (u.is_function(rt, listener) or u.is_function(rt, try u.optional(rt, listener, "handleEvent"))) {
        return true;
    }
    if (u.nullish(listener)) {
        return false;
    }
    if (node_shared.has_object_type(listener)) {
        return true;
    }
    return throw_code(rt, state, "ERR_INVALID_ARG_TYPE", &.{ u.text(rt, "listener"), u.text(rt, "EventListener"), listener });
}

//
// addCatch(promise): calls promise.then(undefined, function(err) {
// emitUncaughtException(err) }) when it has a then function.
//
pub fn add_catch(rt: *Runtime, state: Value, promise_value: Value) Thrown!void {
    const then = try u.get(rt, promise_value, "then");
    if (u.is_function(rt, then)) {
        const on_rejected = node_shared.make_plain_function(rt, add_catch_rejected, "", 1, state);
        _ = try function.call(rt, then, promise_value, &.{ undefined_value, on_rejected });
    }
}

//
// addCatch's rejection handler: emitUncaughtException(err).
//
pub fn add_catch_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try emit_uncaught_exception(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// emitUncaughtException(err): process.nextTick(() => { throw err; }).
//
pub fn emit_uncaught_exception(rt: *Runtime, state: Value, err: Value) Thrown!void {
    const thrower = u.closure(rt, rethrow, "", 0, state, err);
    _ = try u.call(rt, try node_shared.state_get(rt, state, "process"), "nextTick", &.{thrower});
}

//
// The tick emitUncaughtException queues: throws the error it holds.
//
pub fn rethrow(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return u.throw_value(rt, u.context_of(call));
}

//
// makeEventHandler(handler): the eventHandler function, which calls its own `handler`
// property with its this and arguments when that is a function, holding `handler` there.
//
pub fn make_event_handler(rt: *Runtime, state: Value, handler: Value) Thrown!Value {
    const made = node_shared.make_plain_function(rt, event_handler_body, "eventHandler", 0, state);
    try u.put(rt, made, "handler", handler);
    return made;
}

//
// function eventHandler(...args): ReflectApply(eventHandler.handler, this, args) when the
// handler is a function.
//
pub fn event_handler_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const handler = try u.get(rt, call.callee, "handler");
    if (!u.is_function(rt, handler)) {
        return node_shared.finish_construct(made, undefined_value);
    }
    const result = try function.call(rt, try u.get(rt, call.callee, "handler"), if (made == undefined_value) call.this else made, call.arguments);
    return node_shared.finish_construct(made, result);
}

//
// The exported defineEventHandler(emitter, name, event = name): defines on<name> on
// `emitter`, configurable and enumerable, with a getter named "get on<name>" and a setter
// named "set on<name>" that hold the event's type.
//
pub fn define_event_handler_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const emitter = argument(call, 0);
    const name = argument(call, 1);
    var event = argument(call, 2);
    if (event == undefined_value) event = name;
    const property_name = try u.concat(rt, &.{ u.text(rt, "on"), name });
    const frame = u.plain(rt);
    try u.put(rt, frame, "event", event);
    const getter = node_shared.make_plain_function(rt, event_handler_getter, "get", 0, state);
    define.slots_of(getter)[1] = frame;
    try function.set_function_name(rt, getter, try u.concat(rt, &.{ u.text(rt, "get "), property_name }), 0);
    const setter = node_shared.make_plain_function(rt, event_handler_setter, "set", 1, state);
    define.slots_of(setter)[1] = frame;
    try function.set_function_name(rt, setter, try u.concat(rt, &.{ u.text(rt, "set "), property_name }), 0);
    const descriptor = object.create_object(rt, null_value);
    try u.put(rt, descriptor, "get", getter);
    try u.put(rt, descriptor, "set", setter);
    try u.put(rt, descriptor, "configurable", true_value);
    try u.put(rt, descriptor, "enumerable", true_value);
    const object_constructor = runtime_state.intrinsic(rt, .object_constructor);
    _ = try u.call(rt, object_constructor, "defineProperty", &.{ emitter, property_name, descriptor });
    return undefined_value;
}

//
// get on<name>(): this[kHandlers]?.get(event)?.handler ?? null, after
// validateThisInternalField(this, kHandlers, 'EventTarget').
//
pub fn event_handler_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = if (made == undefined_value) call.this else made;
    const state = node_shared.state_of(call);
    const event = try u.get(rt, u.context_of(call), "event");
    try validate(rt, state, "validateThisInternalField", &.{ this, try state_key(rt, state, "kHandlers"), u.text(rt, "EventTarget") });
    const handlers = try sget(rt, state, this, "kHandlers");
    if (u.nullish(handlers)) return node_shared.finish_construct(made, null_value);
    const wrapped = try node_shared.call_map(rt, handlers, "get", &.{event});
    const handler = try u.optional(rt, wrapped, "handler");
    return node_shared.finish_construct(made, if (u.nullish(handler)) null_value else handler);
}

//
// set on<name>(value): a value that is neither callable nor an object deactivates the
// handler, as [LegacyTreatNonObjectAsNull] does. The first set adds the wrapper listener;
// a later one swaps the handler the wrapper calls, keeping its place, adjusting the type's
// size and calling the hooks, or adds the wrapper again where it was removed.
//
pub fn event_handler_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = if (made == undefined_value) call.this else made;
    const state = node_shared.state_of(call);
    const event = try u.get(rt, u.context_of(call), "event");
    try validate(rt, state, "validateThisInternalField", &.{ this, try state_key(rt, state, "kHandlers"), u.text(rt, "EventTarget") });
    var value = argument(call, 0);
    if (!u.is_function(rt, value) and (!node_shared.has_object_type(value) or value == null_value)) {
        value = null_value;
    }
    if ((try sget(rt, state, this, "kHandlers")) == undefined_value) {
        try sput(rt, state, this, "kHandlers", try node_shared.make_map(rt));
    }
    var wrapped = try node_shared.call_map(rt, try sget(rt, state, this, "kHandlers"), "get", &.{event});
    if (u.truthy(wrapped)) {
        const events_map = try get_events_map(rt, state, this);
        if (u.is_function(rt, try u.get(rt, wrapped, "handler"))) {
            const root = try node_shared.call_map(rt, events_map, "get", &.{event});
            if (root != undefined_value) {
                try u.put(rt, root, "size", value_module.from_number(try conversions.to_number(rt, try u.get(rt, root, "size")) - 1));
                _ = try scall(rt, state, this, "kRemoveListener", &.{ try u.get(rt, root, "size"), event, try u.get(rt, wrapped, "handler"), false_value });
            }
        }
        try u.put(rt, wrapped, "handler", value);
        if (u.is_function(rt, try u.get(rt, wrapped, "handler"))) {
            const root = try node_shared.call_map(rt, events_map, "get", &.{event});
            if (root != undefined_value) {
                try u.put(rt, root, "size", value_module.from_number(try conversions.to_number(rt, try u.get(rt, root, "size")) + 1));
                _ = try scall(rt, state, this, "kNewListener", &.{ try u.get(rt, root, "size"), event, value, false_value, false_value, false_value, false_value });
            } else {
                _ = try u.call(rt, this, "addEventListener", &.{ event, wrapped });
            }
        }
    } else {
        wrapped = try make_event_handler(rt, state, value);
        _ = try u.call(rt, this, "addEventListener", &.{ event, wrapped });
    }
    _ = try node_shared.call_map(rt, try sget(rt, state, this, "kHandlers"), "set", &.{ event, wrapped });
    return node_shared.finish_construct(made, undefined_value);
}

// ---------------------------------------------------------------------------------------
// undici's ErrorEvent, MessageEvent and CloseEvent
// ---------------------------------------------------------------------------------------

//
// One field of an Event subclass: its name and how its option value is converted, as
// the WebIDL dictionary member of the subclass's init options converts it.
//
pub const EventField = struct {
    name: []const u8,
    kind: enum { text, whole_number, short_number, flag, any, ports },
};

//
// The fields of ErrorEvent, in the order node defines their getters.
//
pub const error_event_fields = [_]EventField{
    .{ .name = "message", .kind = .text },
    .{ .name = "filename", .kind = .text },
    .{ .name = "lineno", .kind = .whole_number },
    .{ .name = "colno", .kind = .whole_number },
    .{ .name = "error", .kind = .any },
};

//
// The fields of MessageEvent, in the order node defines their getters. The legacy
// initMessageEvent method is left out, as CLAUDE.md leaves legacy features out.
//
pub const message_event_fields = [_]EventField{
    .{ .name = "data", .kind = .any },
    .{ .name = "origin", .kind = .text },
    .{ .name = "lastEventId", .kind = .text },
    .{ .name = "source", .kind = .any },
    .{ .name = "ports", .kind = .ports },
};

//
// The fields of CloseEvent, in the order node defines their getters.
//
pub const close_event_fields = [_]EventField{
    .{ .name = "wasClean", .kind = .flag },
    .{ .name = "code", .kind = .short_number },
    .{ .name = "reason", .kind = .text },
};

//
// Makes the ErrorEvent class, extending Event: its prototype holds the enumerable
// message, filename, lineno, colno and error getters and its Symbol.toStringTag.
//
pub fn create_error_event_class(
    rt: *Runtime,
    state: Value,
    event_constructor: Value,
) Thrown!Value {
    return create_event_subclass(rt, state, event_constructor, .{
        .name = "ErrorEvent",
        .length = 2,
        .body = construct_error_event,
        .fields = &error_event_fields,
    });
}

//
// Makes the MessageEvent class, extending Event: its prototype holds the enumerable
// data, origin, lastEventId, source and ports getters and its Symbol.toStringTag.
//
pub fn create_message_event_class(
    rt: *Runtime,
    state: Value,
    event_constructor: Value,
) Thrown!Value {
    return create_event_subclass(rt, state, event_constructor, .{
        .name = "MessageEvent",
        .length = 1,
        .body = construct_message_event,
        .fields = &message_event_fields,
    });
}

//
// Makes the CloseEvent class, extending Event: its prototype holds the enumerable
// wasClean, code and reason getters and its Symbol.toStringTag.
//
pub fn create_close_event_class(
    rt: *Runtime,
    state: Value,
    event_constructor: Value,
) Thrown!Value {
    return create_event_subclass(rt, state, event_constructor, .{
        .name = "CloseEvent",
        .length = 1,
        .body = construct_close_event,
        .fields = &close_event_fields,
    });
}

//
// What one Event subclass is made with: its name, its constructor length and body, and
// its fields.
//
pub const EventSubclass = struct {
    name: []const u8,
    length: u32,
    body: define.NativeBody,
    fields: []const EventField,
};

//
// Makes one Event subclass: a constructor extending Event whose prototype holds an
// enumerable getter for each field and the subclass's Symbol.toStringTag.
//
pub fn create_event_subclass(
    rt: *Runtime,
    state: Value,
    event_constructor: Value,
    subclass: EventSubclass,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(event_constructor));
    const event_prototype = try node_shared.property(rt, event_constructor, "prototype");
    const prototype = object.create_object(rt, event_prototype);
    const constructor = node_shared.create_class(
        rt,
        subclass.body,
        subclass.name,
        subclass.length,
        prototype,
        event_constructor,
        state,
    );
    for (subclass.fields) |field| {
        define_field_accessor(rt, prototype, field.name, state);
    }
    node_shared.define_tag(rt, prototype, subclass.name);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Defines an enumerable getter for one field of an Event subclass, holding the shared
// state and the field name in the getter's slots.
//
pub fn define_field_accessor(rt: *Runtime, prototype: Value, name: []const u8, state: Value) void {
    assert(value_module.is_object(prototype));
    assert(name.len > 0);
    const key = define.key_of(rt, name);
    const getter = define.create_function(
        rt,
        event_field_getter,
        define.accessor_name(rt, key, "get "),
        0,
    );
    define.slots_of(getter)[0] = state;
    define.slots_of(getter)[1] = node_shared.text_value(rt, name);
    object.define_accessor_with_attributes(
        rt,
        prototype,
        key,
        getter,
        undefined_value,
        attribute.enumerable | attribute.configurable,
    );
}

//
// Returns one field of the Event subclass instance `this` is, the field the getter
// holds in its second slot.
//
pub fn event_field_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name_value = define.slots_of(call.callee)[1];
    assert(value_module.is_string(name_value));
    const held = try node_shared.instance_state(rt, state, "details", call.this, "Event");
    const key = try conversions.to_property_key(rt, name_value);
    return object.get_property(rt, held, key);
}

//
// Makes an ErrorEvent: new ErrorEvent(type, options), an Event whose message, filename,
// lineno, colno and error come from the options.
//
pub fn construct_error_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return construct_event_subclass(rt, call, "ErrorEvent", &error_event_fields);
}

//
// Makes a MessageEvent: new MessageEvent(type, options), an Event whose data, origin,
// lastEventId, source and ports come from the options.
//
pub fn construct_message_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return construct_event_subclass(rt, call, "MessageEvent", &message_event_fields);
}

//
// Makes a CloseEvent: new CloseEvent(type, options), an Event whose wasClean, code and
// reason come from the options.
//
pub fn construct_close_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return construct_event_subclass(rt, call, "CloseEvent", &close_event_fields);
}

//
// Makes one Event subclass instance: an Event made through the Event constructor, with
// its fields converted from the options and kept in the details WeakMap the getters
// read. Called without new it throws, as a class constructor does, and with no argument
// it throws node's ERR_MISSING_ARGS.
//
pub fn construct_event_subclass(
    rt: *Runtime,
    call: *const NativeCall,
    name: []const u8,
    fields: []const EventField,
) Thrown!Value {
    try node_shared.require_new(rt, call, name);
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const type_name = node_shared.text_value(rt, "type");
        return node_shared.throw_node_error(rt, constructor, &.{type_name});
    }
    const event_constructor_value = try node_shared.state_get(rt, state, "Event");
    const made = try function.construct(
        rt,
        event_constructor_value,
        call.arguments,
        call.new_target,
    );
    const options = argument(call, 1);
    const held = object.create_plain_object(rt);
    for (fields) |field| {
        const value = try converted_field(rt, options, field);
        node_shared.define_data(rt, held, field.name, value, attribute.default_data);
    }
    const details = try node_shared.state_get(rt, state, "details");
    _ = try node_shared.call_weak_map(rt, details, "set", &.{ made, held });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns one field's value converted from the options, or its default when the options
// hold none: empty text, zero, false, null for data and source, undefined for error,
// and a frozen empty array for ports.
//
pub fn converted_field(rt: *Runtime, options: Value, field: EventField) Thrown!Value {
    assert(field.name.len > 0);
    var given = undefined_value;
    if (options != undefined_value and options != value_module.null_value) {
        given = try node_shared.property(rt, options, field.name);
    }
    switch (field.kind) {
        .text => {
            if (given == undefined_value) {
                return node_shared.text_value(rt, "");
            }
            return node_shared.to_string_value(rt, given);
        },
        .whole_number => {
            return value_module.from_number(try whole_number_of(rt, given, 4294967296.0));
        },
        .short_number => {
            return value_module.from_number(try whole_number_of(rt, given, 65536.0));
        },
        .flag => {
            return value_module.from_boolean(conversions.to_boolean(given));
        },
        .any => {
            if (given != undefined_value) {
                return given;
            }
            if (std.mem.eql(u8, field.name, "error")) {
                return undefined_value;
            }
            return value_module.null_value;
        },
        .ports => {
            return frozen_ports(rt, given);
        },
    }
}

//
// Converts a value as a WebIDL unsigned integer of the given range converts it: to a
// number, NaN and infinities to zero, truncated, then wrapped into the range.
//
pub fn whole_number_of(rt: *Runtime, given: Value, range: f64) Thrown!f64 {
    assert(range > 0);
    if (given == undefined_value) {
        return 0;
    }
    var number = try conversions.to_number(rt, given);
    if (std.math.isNan(number) or std.math.isInf(number)) {
        return 0;
    }
    number = @trunc(number);
    number = @mod(number, range);
    assert(number >= 0 and number < range);
    return number;
}

//
// Returns the ports option as a frozen array: a copy of the sequence given, or a frozen
// empty array when none is given. Node checks each port is a MessagePort; jsn has no
// MessagePort yet, so the entries are kept as they are.
//
pub fn frozen_ports(rt: *Runtime, given: Value) Thrown!Value {
    const array_constructor = runtime_state.intrinsic(rt, .array_constructor);
    assert(object.is_callable(array_constructor));
    var ports = undefined_value;
    if (given == undefined_value) {
        ports = try function.construct(rt, array_constructor, &.{}, array_constructor);
    } else {
        const from = try node_shared.property(rt, array_constructor, "from");
        ports = try function.call(rt, from, array_constructor, &.{given});
    }
    assert(value_module.is_object(ports));
    const object_constructor = runtime_state.intrinsic(rt, .object_constructor);
    const freeze = try node_shared.property(rt, object_constructor, "freeze");
    return function.call(rt, freeze, object_constructor, &.{ports});
}


test {
    _ = @import("node-event-target.test.zig");
}
