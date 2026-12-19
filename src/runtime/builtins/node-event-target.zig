//
// Implements node:internal/globals/event-target in Zig: the Event, EventTarget,
// CustomEvent, ErrorEvent, MessageEvent and CloseEvent globals, as node gives them.
// Each Event keeps its state in a WeakMap and
// each EventTarget its listeners in another, both only this file reaches through the
// shared state in its functions' slots, so a getter or method on another object throws
// node's ERR_INVALID_THIS. An error a listener throws is thrown again from a microtask, so
// it reaches the program as an uncaught exception, as node's does, and the other listeners
// still run. node-modules.zig evaluates the module by calling evaluate_event_target here.
// docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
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
// The event phases Event gives as constants, in node's order.
//
const phase_names = [_][]const u8{ "NONE", "CAPTURING_PHASE", "AT_TARGET", "BUBBLING_PHASE" };

//
// Defines the Event, EventTarget and CustomEvent globals, writable, not enumerable and
// configurable, as node gives them, and fills the module's exports: the three classes,
// trustEvent, which marks an event the runtime made as trusted, and targetListeners,
// which node:events reads a target's listeners through. The dependencies are
// node:internal/globals/dom-exception and node:internal/errors, in that order.
//
pub fn evaluate_event_target(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const event_constructor = try create_event_class(rt, state);
    node_shared.state_set(rt, state, "Event", event_constructor);
    const custom_constructor = try create_custom_event_class(rt, state, event_constructor);
    node_shared.state_set(rt, state, "CustomEvent", custom_constructor);
    const target_constructor = try create_event_target_class(rt, state);
    node_shared.state_set(rt, state, "EventTarget", target_constructor);
    const error_constructor = try create_error_event_class(rt, state, event_constructor);
    node_shared.state_set(rt, state, "ErrorEvent", error_constructor);
    const message_constructor = try create_message_event_class(rt, state, event_constructor);
    node_shared.state_set(rt, state, "MessageEvent", message_constructor);
    const close_constructor = try create_close_event_class(rt, state, event_constructor);
    node_shared.state_set(rt, state, "CloseEvent", close_constructor);
    node_shared.define_global(rt, "Event", event_constructor, false);
    node_shared.define_global(rt, "EventTarget", target_constructor, false);
    node_shared.define_global(rt, "CustomEvent", custom_constructor, false);
    node_shared.define_global(rt, "ErrorEvent", error_constructor, false);
    node_shared.define_global(rt, "MessageEvent", message_constructor, false);
    node_shared.define_global(rt, "CloseEvent", close_constructor, false);
    try node_modules.set_export(rt, index, "Event", event_constructor);
    const trust = define.create_function(
        rt,
        trust_event,
        node_shared.text_value(rt, "trustEvent"),
        1,
    );
    define.slots_of(trust)[0] = state;
    try node_modules.set_export(rt, index, "trustEvent", trust);
    try node_modules.set_export(rt, index, "CustomEvent", custom_constructor);
    const listeners = define.create_function(
        rt,
        target_listeners,
        node_shared.text_value(rt, "targetListeners"),
        2,
    );
    define.slots_of(listeners)[0] = state;
    try node_modules.set_export(rt, index, "targetListeners", listeners);
    try node_modules.set_export(rt, index, "EventTarget", target_constructor);
    try node_modules.set_export(rt, index, "ErrorEvent", error_constructor);
    try node_modules.set_export(rt, index, "MessageEvent", message_constructor);
    try node_modules.set_export(rt, index, "CloseEvent", close_constructor);
    try set_function_export(rt, index, state, "defineEventHandler", define_event_handler, 2);
    try set_function_export(rt, index, state, "initEventTarget", init_event_target, 1);
    try set_function_export(rt, index, state, "eventsMap", events_map, 1);
    const symbol_names = [_][]const u8{
        "kCreateEvent", "kNewListener", "kRemoveListener", "kIsNodeStyleListener",
    };
    for (symbol_names) |name| {
        try node_modules.set_export(rt, index, name, try node_shared.state_get(rt, state, name));
    }
    assert(value_module.is_object(event_constructor));
    assert(value_module.is_object(target_constructor));
}

//
// Sets export `name` of the module to a native function with the module state in its
// first slot.
//
pub fn set_function_export(
    rt: *Runtime,
    index: u64,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
) Thrown!void {
    assert(name.len > 0);
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = state;
    try node_modules.set_export(rt, index, name, made);
}

//
// initEventTarget(self): makes `self` an EventTarget with no listeners, for an object
// the runtime makes without the constructor, as node's MessagePort does.
//
pub fn init_event_target(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    assert(value_module.is_object(target));
    const targets = try node_shared.state_get(rt, state, "targets");
    _ = try node_shared.call_weak_map(rt, targets, "set", &.{ target, try node_shared.make_map(rt) });
    return undefined_value;
}

//
// eventsMap(target): the Map from event type to the listeners root of the EventTarget
// `target`, node's target[kEvents], which NodeEventTarget reads for eventNames,
// listenerCount and removeAllListeners. Each root holds `size` and `list`.
//
pub fn events_map(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return listeners_map_of(rt, state, argument(call, 0));
}

//
// defineEventHandler(emitter, name): defines the on<name> accessor on `emitter`,
// enumerable and configurable, whose setter adds a wrapper listener the first time
// and later changes the handler the wrapper calls, keeping the wrapper's place in the
// order, as node's event handler attributes do.
//
pub fn define_event_handler(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const emitter = argument(call, 0);
    assert(value_module.is_object(emitter));
    const name = try node_shared.to_string_value(rt, argument(call, 1));
    const property_name = try string.concat(rt, node_shared.text_value(rt, "on"), name);
    const key = try conversions.to_property_key(rt, property_name);
    const getter = define.create_function(rt, event_handler_getter, node_shared.text_value(rt, ""), 0);
    try function.set_function_name(rt, getter, key, 1);
    const setter = define.create_function(rt, event_handler_setter, node_shared.text_value(rt, ""), 1);
    try function.set_function_name(rt, setter, key, 2);
    for ([_]Value{ getter, setter }) |made| {
        define.slots_of(made)[0] = state;
        define.slots_of(made)[1] = name;
    }
    object.define_accessor_with_attributes(
        rt,
        emitter,
        key,
        getter,
        setter,
        attribute.configurable | attribute.enumerable,
    );
    return undefined_value;
}

//
// Returns the Map of on<event> wrappers of the EventTarget `target`, made the first
// time, after checking `target` is an EventTarget.
//
pub fn handlers_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    _ = try listeners_map_of(rt, state, target);
    const handlers = try node_shared.state_get(rt, state, "handlers");
    var found = try node_shared.call_weak_map(rt, handlers, "get", &.{target});
    if (found == undefined_value) {
        found = try node_shared.make_map(rt);
        _ = try node_shared.call_weak_map(rt, handlers, "set", &.{ target, found });
    }
    return found;
}

//
// The on<event> getter: the handler the wrapper calls, or null.
//
pub fn event_handler_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = define.slots_of(call.callee)[1];
    const handlers = try handlers_of(rt, state, call.this);
    const wrapper = try node_shared.call_map(rt, handlers, "get", &.{name});
    if (wrapper == undefined_value) {
        return value_module.null_value;
    }
    const handler = try node_shared.property(rt, wrapper, "handler");
    if (value_module.is_nullish(handler)) {
        return value_module.null_value;
    }
    return handler;
}

//
// The on<event> setter: a value that is neither a function nor an object turns the
// handler off. The first set adds a wrapper listener; a later one changes the handler
// the wrapper calls, taking one off the type's size for a function it replaces and
// adding one for a new function, with the kRemoveListener and kNewListener calls,
// and adds the wrapper again when something removed it.
//
pub fn event_handler_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = define.slots_of(call.callee)[1];
    const handlers = try handlers_of(rt, state, call.this);
    var value = argument(call, 0);
    if (!node_shared.is_function_value(rt, value) and !node_shared.has_object_type(value)) {
        value = value_module.null_value;
    }
    var wrapper = try node_shared.call_map(rt, handlers, "get", &.{name});
    if (wrapper == undefined_value) {
        wrapper = define.create_function(rt, event_handler_wrapper, node_shared.text_value(rt, "eventHandler"), 0);
        node_shared.define_data(rt, wrapper, "handler", value, attribute.default_data);
        _ = try node_shared.call_method(rt, call.this, "addEventListener", &.{ name, wrapper });
        _ = try node_shared.call_map(rt, handlers, "set", &.{ name, wrapper });
        return undefined_value;
    }
    const listeners = try listeners_map_of(rt, state, call.this);
    const old = try node_shared.property(rt, wrapper, "handler");
    if (node_shared.is_function_value(rt, old)) {
        const root = try node_shared.call_map(rt, listeners, "get", &.{name});
        if (root != undefined_value) {
            const size = try change_root_size(rt, root, -1);
            try call_listener_hook(rt, state, call.this, "kRemoveListener", &.{
                size, name, old, value_module.false_value,
            });
        }
    }
    try node_shared.set_property(rt, wrapper, "handler", value);
    if (node_shared.is_function_value(rt, value)) {
        const root = try node_shared.call_map(rt, listeners, "get", &.{name});
        if (root != undefined_value) {
            const size = try change_root_size(rt, root, 1);
            const no = value_module.false_value;
            try call_listener_hook(rt, state, call.this, "kNewListener", &.{
                size, name, value, no, no, no, no,
            });
        } else {
            _ = try node_shared.call_method(rt, call.this, "addEventListener", &.{ name, wrapper });
        }
    }
    _ = try node_shared.call_map(rt, handlers, "set", &.{ name, wrapper });
    return undefined_value;
}

//
// The wrapper listener an on<event> setter adds: calls the handler it holds, when that
// is a function, with the wrapper's `this` and arguments.
//
pub fn event_handler_wrapper(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handler = try node_shared.property(rt, call.callee, "handler");
    if (!node_shared.is_function_value(rt, handler)) {
        return undefined_value;
    }
    return function.call(rt, handler, call.this, call.arguments);
}

//
// Makes the shared state of the module: the WeakMaps of event state, target listeners and
// CustomEvent details, when the program started for each event's timeStamp, and the
// DOMException and error constructors the module took from its dependencies.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "events", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "targets", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "details", try node_shared.make_weak_map(rt));
    const started = wall_clock_milliseconds(rt);
    node_shared.state_set(rt, state, "timeOrigin", value_module.from_number(started));
    const dom_exception = try node_modules.dependency_export(rt, index, 0, "DOMException");
    node_shared.state_set(rt, state, "DOMException", dom_exception);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_MISSING_ARGS", "ERR_INVALID_THIS",
    };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 1, name);
        node_shared.state_set(rt, state, name, constructor);
    }
    assert(value_module.is_object(state));
    return state;
}

//
// Returns the wall clock in milliseconds, as Date.now gives it, for an event's timeStamp
// and the origin it is measured from.
//
pub fn wall_clock_milliseconds(rt: *Runtime) f64 {
    const nanoseconds = platform_module.wall_clock_nanoseconds(&rt.platform);
    assert(nanoseconds > 0);
    return @floor(@as(f64, @floatFromInt(nanoseconds)) / 1_000_000.0);
}

//
// Makes the Event class: its prototype with the enumerable getters, setters and methods
// node gives, its Symbol.toStringTag, and the phase constants on the constructor,
// enumerable and not writable or configurable, as the JavaScript defined them.
//
pub fn create_event_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_event,
        "Event",
        1,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "type", type_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "target", target_getter, null, state, true);
    node_shared.define_accessor_on(
        rt,
        prototype,
        "currentTarget",
        current_target_getter,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "srcElement",
        src_element_getter,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "eventPhase",
        event_phase_getter,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "bubbles", bubbles_getter, null, state, true);
    node_shared.define_accessor_on(
        rt,
        prototype,
        "cancelable",
        cancelable_getter,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "composed",
        composed_getter,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "defaultPrevented",
        default_prevented_getter,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "returnValue",
        return_value_getter,
        return_value_setter,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "cancelBubble",
        cancel_bubble_getter,
        cancel_bubble_setter,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "timeStamp",
        time_stamp_getter,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "isTrusted",
        is_trusted_getter,
        null,
        state,
        true,
    );
    _ = node_shared.define_method_on(rt, prototype, "initEvent", init_event, 1, state, true);
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "composedPath",
        composed_path,
        0,
        state,
        true,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "stopPropagation",
        stop_propagation,
        0,
        state,
        true,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "stopImmediatePropagation",
        stop_immediate_propagation,
        0,
        state,
        true,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "preventDefault",
        prevent_default,
        0,
        state,
        true,
    );
    node_shared.define_tag(rt, prototype, "Event");
    for (phase_names, 0..) |name, phase| {
        const value = value_module.from_number(@floatFromInt(phase));
        node_shared.define_data(rt, constructor, name, value, attribute.enumerable);
    }
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the CustomEvent class, extending Event: its prototype holds the enumerable detail
// getter and its Symbol.toStringTag.
//
pub fn create_custom_event_class(
    rt: *Runtime,
    state: Value,
    event_constructor: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(event_constructor));
    const event_prototype = try node_shared.property(rt, event_constructor, "prototype");
    const prototype = object.create_object(rt, event_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_custom_event,
        "CustomEvent",
        1,
        prototype,
        event_constructor,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "detail", detail_getter, null, state, true);
    node_shared.define_tag(rt, prototype, "CustomEvent");
    assert(value_module.is_object(constructor));
    return constructor;
}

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

//
// Makes the EventTarget class: its prototype with the enumerable addEventListener,
// removeEventListener and dispatchEvent methods and its Symbol.toStringTag.
//
pub fn create_event_target_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    try make_hook_symbols(rt, state);
    node_shared.state_set(rt, state, "handlers", try node_shared.make_weak_map(rt));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_event_target,
        "EventTarget",
        0,
        prototype,
        0,
        state,
    );
    try define_symbol_method(rt, prototype, state, "kNewListener", new_listener_hook, 7);
    try define_symbol_method(rt, prototype, state, "kRemoveListener", remove_listener_hook, 4);
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "addEventListener",
        add_event_listener,
        2,
        state,
        true,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "removeEventListener",
        remove_event_listener,
        2,
        state,
        true,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "dispatchEvent",
        dispatch_event,
        1,
        state,
        true,
    );
    try define_symbol_method(rt, prototype, state, "kHybridDispatch", hybrid_dispatch_method, 3);
    try define_symbol_method(rt, prototype, state, "kCreateEvent", create_event_method, 2);
    node_shared.define_tag(rt, prototype, "EventTarget");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the symbols the EventTarget methods node keys by symbol are under, and the one
// node:events-style listeners are flagged with, and keeps them in the state:
// kNewListener, kRemoveListener, kCreateEvent and kIsNodeStyleListener are private
// symbols, as node's are, and kHybridDispatch is Symbol.for('nodejs.internal.
// kHybridDispatch'), which node's per-context emitMessage reads.
//
pub fn make_hook_symbols(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const names = [_][]const u8{
        "kNewListener", "kRemoveListener", "kCreateEvent", "kIsNodeStyleListener",
    };
    for (names) |name| {
        const made = symbol.create_symbol(rt, node_shared.text_value(rt, name));
        node_shared.state_set(rt, state, name, made);
    }
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const description = node_shared.text_value(rt, "nodejs.internal.kHybridDispatch");
    const shared = try node_shared.call_method(rt, symbol_global, "for", &.{description});
    assert(value_module.is_symbol(shared));
    node_shared.state_set(rt, state, "kHybridDispatch", shared);
}

//
// Defines a method keyed by the state's symbol `name` on `prototype`, writable, not
// enumerable and configurable as a class method is, named "[description]".
//
pub fn define_symbol_method(
    rt: *Runtime,
    prototype: Value,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
) Thrown!void {
    assert(name.len > 0);
    const key = try node_shared.state_get(rt, state, name);
    assert(value_module.is_symbol(key));
    const made = define.create_function(rt, body, node_shared.text_value(rt, ""), length);
    try function.set_function_name(rt, made, key, 0);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(
        rt,
        prototype,
        key,
        made,
        attribute.writable | attribute.configurable,
    );
}

//
// EventTarget.prototype[kNewListener](size, type, listener, once, capture, passive, weak):
// called after a listener is added, with how many the type now has. Node warns here
// when a target passes its maximum listeners; jsn does not warn yet, so the method does
// nothing, which docs/node-modules.md notes. MessagePort replaces it per port.
//
pub fn new_listener_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return undefined_value;
}

//
// EventTarget.prototype[kRemoveListener](size, type, listener, capture): called after a
// listener is taken off; it does nothing, as node's does.
//
pub fn remove_listener_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return undefined_value;
}

//
// EventTarget.prototype[kHybridDispatch](nodeValue, type, event): runs the listeners of
// `type`, giving node-style listeners `nodeValue` and the others `event`, made through
// this[kCreateEvent] the first time one needs it when `event` is undefined.
//
pub fn hybrid_dispatch_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const type_text = try node_shared.to_string_value(rt, argument(call, 1));
    try hybrid_dispatch(rt, state, call.this, argument(call, 0), type_text, argument(call, 2));
    return undefined_value;
}

//
// EventTarget.prototype[kCreateEvent](nodeValue, type): makes the event a dispatch with
// no event gives its listeners, new CustomEvent(type, { detail: nodeValue }), as node's
// does.
//
pub fn create_event_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const custom = try node_shared.state_get(rt, state, "CustomEvent");
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "detail", argument(call, 0), attribute.default_data);
    return function.construct(rt, custom, &.{ argument(call, 1), options }, custom);
}

//
// Calls this[kNewListener] or this[kRemoveListener], named by `hook`, on `target` with
// `arguments`, as addEventListener, removeEventListener and the on<event> setters do.
//
pub fn call_listener_hook(
    rt: *Runtime,
    state: Value,
    target: Value,
    hook: []const u8,
    arguments: []const Value,
) Thrown!void {
    assert(arguments.len >= 4);
    const key = try node_shared.state_get(rt, state, hook);
    const method = try object.get_property(rt, target, key);
    _ = try function.call(rt, method, target, arguments);
}

//
// Returns the state object of the Event `this` is, or throws ERR_INVALID_THIS naming
// `name` when `this` is no Event this module made.
//
pub fn event_state_of(rt: *Runtime, state: Value, this: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    return node_shared.instance_state(rt, state, "events", this, name);
}

//
// Returns the listeners Map of the EventTarget `this` is, or throws ERR_INVALID_THIS when
// `this` is no EventTarget this module made.
//
pub fn listeners_map_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const held = try node_shared.instance_state(rt, state, "targets", this, "EventTarget");
    assert(value_module.is_object(held));
    return held;
}

//
// Makes an Event: new Event(type, options), where options holds bubbles, cancelable and
// composed. Called without new it throws, as a class constructor does, and with no
// argument it throws node's ERR_MISSING_ARGS.
//
pub fn construct_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Event");
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const name = node_shared.text_value(rt, "type");
        return node_shared.throw_node_error(rt, constructor, &.{name});
    }
    const options = argument(call, 1);
    if (options != undefined_value and options != value_module.null_value) {
        if (!node_shared.has_object_type(options)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
            const name = node_shared.text_value(rt, "options");
            const kind = node_shared.text_value(rt, "object");
            return node_shared.throw_node_error(rt, constructor, &.{ name, kind, options });
        }
    }
    const event_constructor_value = try node_shared.state_get(rt, state, "Event");
    const fallback = try node_shared.property(rt, event_constructor_value, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const held = object.create_plain_object(rt);
    const type_text = try node_shared.to_string_value(rt, argument(call, 0));
    node_shared.define_data(rt, held, "type", type_text, attribute.default_data);
    try define_option_flag(rt, held, options, "bubbles");
    try define_option_flag(rt, held, options, "cancelable");
    try define_option_flag(rt, held, options, "composed");
    node_shared.define_data(rt, held, "target", value_module.null_value, attribute.default_data);
    node_shared.define_data(
        rt,
        held,
        "currentTarget",
        value_module.null_value,
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        held,
        "eventPhase",
        value_module.from_number(0),
        attribute.default_data,
    );
    const flags = [_][]const u8{
        "defaultPrevented", "inPassiveListener", "stopPropagation",
        "stopImmediatePropagation", "dispatching", "isTrusted",
    };
    for (flags) |name| {
        node_shared.define_data(rt, held, name, value_module.false_value, attribute.default_data);
    }
    const origin = try node_shared.state_get(rt, state, "timeOrigin");
    const now = wall_clock_milliseconds(rt);
    const stamp = now - value_module.to_number_unchecked(origin);
    node_shared.define_data(
        rt,
        held,
        "timeStamp",
        value_module.from_number(stamp),
        attribute.default_data,
    );
    const events = try node_shared.state_get(rt, state, "events");
    _ = try node_shared.call_weak_map(rt, events, "set", &.{ made, held });
    assert(value_module.is_object(made));
    return made;
}

//
// Defines flag `name` of an event's state from the options object: Boolean(options[name]),
// false when options is undefined or null, as the JavaScript read it with `?.`.
//
pub fn define_option_flag(
    rt: *Runtime,
    held: Value,
    options: Value,
    name: []const u8,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(held));
    var flag = value_module.false_value;
    if (options != undefined_value and options != value_module.null_value) {
        const given = try node_shared.property(rt, options, name);
        flag = value_module.from_boolean(conversions.to_boolean(given));
    }
    node_shared.define_data(rt, held, name, flag, attribute.default_data);
}

//
// Makes a CustomEvent: new CustomEvent(type, options), an Event whose detail is
// options.detail, or null when the options hold none.
//
pub fn construct_custom_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "CustomEvent");
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const name = node_shared.text_value(rt, "type");
        return node_shared.throw_node_error(rt, constructor, &.{name});
    }
    const event_constructor_value = try node_shared.state_get(rt, state, "Event");
    const made = try function.construct(
        rt,
        event_constructor_value,
        call.arguments,
        call.new_target,
    );
    const options = argument(call, 1);
    var detail = value_module.null_value;
    if (options != undefined_value and options != value_module.null_value) {
        const given = try node_shared.property(rt, options, "detail");
        if (given != undefined_value and given != value_module.null_value) {
            detail = given;
        }
    }
    const held = object.create_plain_object(rt);
    node_shared.define_data(rt, held, "detail", detail, attribute.default_data);
    const details = try node_shared.state_get(rt, state, "details");
    _ = try node_shared.call_weak_map(rt, details, "set", &.{ made, held });
    assert(value_module.is_object(made));
    return made;
}

//
// Makes an EventTarget: new EventTarget(), with no listeners yet.
//
pub fn construct_event_target(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "EventTarget");
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "EventTarget");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const listeners = try node_shared.make_map(rt);
    const targets = try node_shared.state_get(rt, state, "targets");
    _ = try node_shared.call_weak_map(rt, targets, "set", &.{ made, listeners });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the type of the Event `this` is.
//
pub fn type_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "type");
}

//
// Returns the target of the Event `this` is, or null before a dispatch sets it.
//
pub fn target_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "target");
}

//
// Returns the currentTarget of the Event `this` is, or null outside a dispatch.
//
pub fn current_target_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "currentTarget");
}

//
// Returns the srcElement of the Event `this` is, its target under the legacy name.
//
pub fn src_element_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "target");
}

//
// Returns the eventPhase of the Event `this` is.
//
pub fn event_phase_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "eventPhase");
}

//
// Returns whether the Event `this` is bubbles.
//
pub fn bubbles_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "bubbles");
}

//
// Returns whether the Event `this` is is cancelable.
//
pub fn cancelable_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "cancelable");
}

//
// Returns whether the Event `this` is is composed.
//
pub fn composed_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "composed");
}

//
// Returns whether the Event `this` is had its default prevented: its cancelable flag and
// its prevented flag together, as the JavaScript combined them.
//
pub fn default_prevented_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try event_state_of(rt, state, call.this, "Event");
    const cancelable = try node_shared.property(rt, held, "cancelable");
    const prevented = try node_shared.property(rt, held, "defaultPrevented");
    const both = conversions.to_boolean(cancelable) and conversions.to_boolean(prevented);
    return value_module.from_boolean(both);
}

//
// Returns the returnValue of the Event `this` is: false once its default is prevented,
// true until then.
//
pub fn return_value_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const prevented = try node_shared.property(rt, call.this, "defaultPrevented");
    return value_module.from_boolean(!conversions.to_boolean(prevented));
}

//
// Sets the returnValue of the Event `this` is: a falsy value prevents its default, as the
// legacy setter does, and a truthy one leaves it.
//
pub fn return_value_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!conversions.to_boolean(argument(call, 0))) {
        _ = try node_shared.call_method(rt, call.this, "preventDefault", &.{});
    }
    return undefined_value;
}

//
// Returns the cancelBubble of the Event `this` is: whether stopPropagation was called.
//
pub fn cancel_bubble_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "stopPropagation");
}

//
// Sets the cancelBubble of the Event `this` is: a truthy value stops its propagation, as
// the legacy setter does, and a falsy one leaves it.
//
pub fn cancel_bubble_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (conversions.to_boolean(argument(call, 0))) {
        const held = try event_state_of(rt, state, call.this, "Event");
        try node_shared.set_property(rt, held, "stopPropagation", value_module.true_value);
    }
    return undefined_value;
}

//
// Returns the timeStamp of the Event `this` is, in milliseconds since the program
// started.
//
pub fn time_stamp_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "timeStamp");
}

//
// Returns whether the Event `this` is is trusted: made by the runtime, not the program.
//
pub fn is_trusted_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return event_field(rt, call, "isTrusted");
}

//
// Returns field `name` of the state of the Event `this` is, for the getters that read one
// field each.
//
pub fn event_field(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const state = node_shared.state_of(call);
    const held = try event_state_of(rt, state, call.this, "Event");
    return node_shared.property(rt, held, name);
}

//
// Returns the detail of the CustomEvent `this` is, or throws ERR_INVALID_THIS when `this`
// is no CustomEvent this module made.
//
pub fn detail_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try node_shared.instance_state(rt, state, "details", call.this, "CustomEvent");
    return node_shared.property(rt, held, "detail");
}

//
// initEvent(type, bubbles, cancelable): gives the Event `this` is a new type and flags,
// the legacy way to set an event up, unless it is being dispatched, when it does nothing.
//
pub fn init_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const name = node_shared.text_value(rt, "type");
        return node_shared.throw_node_error(rt, constructor, &.{name});
    }
    const held = try event_state_of(rt, state, call.this, "Event");
    const dispatching = try node_shared.property(rt, held, "dispatching");
    if (conversions.to_boolean(dispatching)) {
        return undefined_value;
    }
    const type_text = try node_shared.to_string_value(rt, argument(call, 0));
    try node_shared.set_property(rt, held, "type", type_text);
    const bubbles = value_module.from_boolean(conversions.to_boolean(argument(call, 1)));
    try node_shared.set_property(rt, held, "bubbles", bubbles);
    const cancelable = value_module.from_boolean(conversions.to_boolean(argument(call, 2)));
    try node_shared.set_property(rt, held, "cancelable", cancelable);
    return undefined_value;
}

//
// composedPath(): the objects the Event `this` is is passing through: its currentTarget
// while it is being dispatched, and an empty array at any other time, as a target with no
// ancestors gives.
//
pub fn composed_path(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try event_state_of(rt, state, call.this, "Event");
    const dispatching = try node_shared.property(rt, held, "dispatching");
    const path = node_shared.make_array(rt);
    if (conversions.to_boolean(dispatching)) {
        const current = try node_shared.property(rt, held, "currentTarget");
        _ = try node_shared.array_push(rt, path, current);
    }
    assert(value_module.is_object(path));
    return path;
}

//
// stopPropagation(): marks the Event `this` is so no ancestor hears it, which a target
// with no ancestors never reaches.
//
pub fn stop_propagation(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try event_state_of(rt, state, call.this, "Event");
    try node_shared.set_property(rt, held, "stopPropagation", value_module.true_value);
    return undefined_value;
}

//
// stopImmediatePropagation(): marks the Event `this` is so no listener after the current
// one hears it.
//
pub fn stop_immediate_propagation(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try event_state_of(rt, state, call.this, "Event");
    try node_shared.set_property(rt, held, "stopPropagation", value_module.true_value);
    try node_shared.set_property(rt, held, "stopImmediatePropagation", value_module.true_value);
    return undefined_value;
}

//
// preventDefault(): marks the Event `this` is default-prevented when it is cancelable and
// the current listener is not passive.
//
pub fn prevent_default(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try event_state_of(rt, state, call.this, "Event");
    const cancelable = try node_shared.property(rt, held, "cancelable");
    const passive = try node_shared.property(rt, held, "inPassiveListener");
    if (conversions.to_boolean(cancelable) and !conversions.to_boolean(passive)) {
        try node_shared.set_property(rt, held, "defaultPrevented", value_module.true_value);
    }
    return undefined_value;
}

//
// Marks an event made by the runtime, such as a signal's "abort" event, as trusted, and
// returns it. The abort module calls this through the module's trustEvent export.
//
pub fn trust_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const event = argument(call, 0);
    const held = try event_state_of(rt, state, event, "Event");
    try node_shared.set_property(rt, held, "isTrusted", value_module.true_value);
    assert(value_module.is_object(event));
    return event;
}

//
// Returns the listeners of `type` on `target`, an EventTarget, in the order they were
// added, or null when `target` is no EventTarget, for node:events's getEventListeners and
// listenerCount, which call this through the module's targetListeners export.
//
pub fn target_listeners(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return value_module.null_value;
    }
    const targets = try node_shared.state_get(rt, state, "targets");
    const listeners = try node_shared.call_weak_map(rt, targets, "get", &.{target});
    if (listeners == undefined_value) {
        return value_module.null_value;
    }
    const type_text = try node_shared.to_string_value(rt, argument(call, 1));
    const root = try node_shared.call_map(rt, listeners, "get", &.{type_text});
    const found = node_shared.make_array(rt);
    if (root == undefined_value) {
        return found;
    }
    const records = try node_shared.property(rt, root, "list");
    const length = try node_shared.array_length(rt, records);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const record = try node_shared.array_at(rt, records, index);
        const listener = try node_shared.property(rt, record, "listener");
        _ = try node_shared.array_push(rt, found, listener);
    }
    assert(value_module.is_object(found));
    return found;
}

//
// Reads the capture flag of the options of addEventListener and removeEventListener: a
// boolean, or an object with `capture`, read as the JavaScript read it with `?.`.
//
pub fn capture_of(rt: *Runtime, options: Value) Thrown!bool {
    if (value_module.is_boolean(options)) {
        return options == value_module.true_value;
    }
    if (options == undefined_value or options == value_module.null_value) {
        return false;
    }
    const capture = try node_shared.property(rt, options, "capture");
    return conversions.to_boolean(capture);
}

//
// Returns flag `name` of listener options: true only when options is an object holding a
// truthy `name`, as the JavaScript read once and passive.
//
pub fn option_flag(rt: *Runtime, options: Value, name: []const u8) Thrown!bool {
    assert(name.len > 0);
    if (!node_shared.has_object_type(options)) {
        return false;
    }
    const given = try node_shared.property(rt, options, name);
    return conversions.to_boolean(given);
}

//
// addEventListener(type, listener, options): adds `listener` for events of `type` on the
// EventTarget `this` is, once for a given listener and capture flag, with the once,
// passive and signal options node gives. A signal that has aborted adds nothing, and a
// signal that aborts later removes the listener.
//
pub fn add_event_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (call.arguments.len < 2) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const type_name = node_shared.text_value(rt, "type");
        const listener_name = node_shared.text_value(rt, "listener");
        return node_shared.throw_node_error(rt, constructor, &.{ type_name, listener_name });
    }
    const listeners = try listeners_map_of(rt, state, call.this);
    const listener = argument(call, 1);
    if (listener == value_module.null_value or listener == undefined_value) {
        return undefined_value;
    }
    const is_function = node_shared.is_function_value(rt, listener);
    if (!is_function and !node_shared.has_object_type(listener)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "listener");
        const kind = node_shared.text_value(rt, "EventListener");
        return node_shared.throw_node_error(rt, constructor, &.{ name, kind, listener });
    }
    const options = argument(call, 2);
    const capture = try capture_of(rt, options);
    const once = try option_flag(rt, options, "once");
    const passive = try option_flag(rt, options, "passive");
    var signal = undefined_value;
    var node_style = false;
    var weak = value_module.false_value;
    if (node_shared.has_object_type(options)) {
        signal = try node_shared.property(rt, options, "signal");
        const flag = try node_shared.state_get(rt, state, "kIsNodeStyleListener");
        node_style = conversions.to_boolean(try object.get_property(rt, options, flag));
        weak = undefined_value;
    }
    if (signal != undefined_value and signal != value_module.null_value) {
        const aborted = try node_shared.property(rt, signal, "aborted");
        if (conversions.to_boolean(aborted)) {
            return undefined_value;
        }
    }
    const name = try node_shared.to_string_value(rt, argument(call, 0));
    var root = try node_shared.call_map(rt, listeners, "get", &.{name});
    if (root == undefined_value) {
        root = make_root(rt);
        _ = try node_shared.call_map(rt, listeners, "set", &.{ name, root });
    }
    const records = try node_shared.property(rt, root, "list");
    const length = try node_shared.array_length(rt, records);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const record = try node_shared.array_at(rt, records, index);
        const held_listener = try node_shared.property(rt, record, "listener");
        const held_capture = try node_shared.property(rt, record, "capture");
        if (held_listener == listener) {
            if (conversions.to_boolean(held_capture) == capture) {
                return undefined_value;
            }
        }
    }
    const record = object.create_plain_object(rt);
    node_shared.define_data(rt, record, "listener", listener, attribute.default_data);
    const capture_value = value_module.from_boolean(capture);
    node_shared.define_data(rt, record, "capture", capture_value, attribute.default_data);
    const once_value = value_module.from_boolean(once);
    node_shared.define_data(rt, record, "once", once_value, attribute.default_data);
    const passive_value = value_module.from_boolean(passive);
    node_shared.define_data(rt, record, "passive", passive_value, attribute.default_data);
    const node_style_value = value_module.from_boolean(node_style);
    node_shared.define_data(rt, record, "nodeStyle", node_style_value, attribute.default_data);
    node_shared.define_data(
        rt,
        record,
        "removed",
        value_module.false_value,
        attribute.default_data,
    );
    _ = try node_shared.array_push(rt, records, record);
    const size = try change_root_size(rt, root, 1);
    if (signal != undefined_value) {
        try watch_signal(rt, state, call.this, name, listener, capture, signal);
    }
    try call_listener_hook(rt, state, call.this, "kNewListener", &.{
        size, name, listener, once_value, capture_value, passive_value, weak,
    });
    return undefined_value;
}

//
// Makes the root of the listeners of one type: how many count, which the on<event>
// setters change without adding or removing their wrapper, as node's root.size, and
// the list of listener records in the order they were added.
//
pub fn make_root(rt: *Runtime) Value {
    const root = object.create_plain_object(rt);
    node_shared.define_data(rt, root, "size", value_module.from_number(0), attribute.default_data);
    node_shared.define_data(rt, root, "list", node_shared.make_array(rt), attribute.default_data);
    assert(value_module.is_object(root));
    return root;
}

//
// Adds `change` to the size of a listeners root and returns the new size.
//
pub fn change_root_size(rt: *Runtime, root: Value, change: f64) Thrown!Value {
    assert(value_module.is_object(root));
    const held = try node_shared.property(rt, root, "size");
    const size = value_module.from_number(value_module.to_number_unchecked(held) + change);
    try node_shared.set_property(rt, root, "size", size);
    return size;
}

//
// Adds the abort listener that removes a listener added with a signal option: when the
// signal aborts, the listener comes off the target, once only, as the JavaScript added
// it.
//
pub fn watch_signal(
    rt: *Runtime,
    state: Value,
    target: Value,
    name: Value,
    listener: Value,
    capture: bool,
    signal: Value,
) Thrown!void {
    assert(value_module.is_object(target));
    assert(value_module.is_string(name));
    const held = object.create_plain_object(rt);
    node_shared.define_data(rt, held, "target", target, attribute.default_data);
    node_shared.define_data(rt, held, "name", name, attribute.default_data);
    node_shared.define_data(rt, held, "listener", listener, attribute.default_data);
    const capture_value = value_module.from_boolean(capture);
    node_shared.define_data(rt, held, "capture", capture_value, attribute.default_data);
    const remove = define.create_function(
        rt,
        remove_on_abort,
        node_shared.text_value(rt, ""),
        0,
    );
    define.slots_of(remove)[0] = state;
    define.slots_of(remove)[1] = held;
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "once", value_module.true_value, attribute.default_data);
    const type_text = node_shared.text_value(rt, "abort");
    _ = try node_shared.call_method(
        rt,
        signal,
        "addEventListener",
        &.{ type_text, remove, options },
    );
}

//
// Removes the listener a signal option tied to the signal that aborted, reading the
// target, type, listener and capture flag from the closure's second slot.
//
pub fn remove_on_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[1];
    assert(value_module.is_object(held));
    const target = try node_shared.property(rt, held, "target");
    const name = try node_shared.property(rt, held, "name");
    const listener = try node_shared.property(rt, held, "listener");
    const capture = try node_shared.property(rt, held, "capture");
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "capture", capture, attribute.default_data);
    _ = try node_shared.call_method(
        rt,
        target,
        "removeEventListener",
        &.{ name, listener, options },
    );
    return undefined_value;
}

//
// removeEventListener(type, listener, options): takes the listener added for `type` with
// the same capture flag off the EventTarget `this` is, marking its record removed so a
// dispatch already running skips it.
//
pub fn remove_event_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (call.arguments.len < 2) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const type_name = node_shared.text_value(rt, "type");
        const listener_name = node_shared.text_value(rt, "listener");
        return node_shared.throw_node_error(rt, constructor, &.{ type_name, listener_name });
    }
    const listeners = try listeners_map_of(rt, state, call.this);
    const name = try node_shared.to_string_value(rt, argument(call, 0));
    const root = try node_shared.call_map(rt, listeners, "get", &.{name});
    if (root == undefined_value) {
        return undefined_value;
    }
    const records = try node_shared.property(rt, root, "list");
    const capture = try capture_of(rt, argument(call, 2));
    const listener = argument(call, 1);
    const length = try node_shared.array_length(rt, records);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const record = try node_shared.array_at(rt, records, index);
        const held_listener = try node_shared.property(rt, record, "listener");
        const held_capture = try node_shared.property(rt, record, "capture");
        if (held_listener != listener) {
            continue;
        }
        if (conversions.to_boolean(held_capture) != capture) {
            continue;
        }
        try node_shared.set_property(rt, record, "removed", value_module.true_value);
        _ = try node_shared.array_remove_at(rt, records, index);
        const size = try change_root_size(rt, root, -1);
        if (value_module.to_number_unchecked(size) == 0) {
            _ = try node_shared.call_map(rt, listeners, "delete", &.{name});
        }
        const capture_value = value_module.from_boolean(capture);
        try call_listener_hook(rt, state, call.this, "kRemoveListener", &.{
            size, name, listener, capture_value,
        });
        return undefined_value;
    }
    return undefined_value;
}

//
// dispatchEvent(event): runs the listeners of the event's type on the EventTarget `this`
// is, in the order they were added, and returns whether the event's default was left
// alone. A listener that throws does not stop the others: its error is thrown again from
// a microtask.
//
pub fn dispatch_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try listeners_map_of(rt, state, call.this);
    const event = argument(call, 0);
    const events = try node_shared.state_get(rt, state, "events");
    var known = value_module.false_value;
    if (value_module.is_object(event)) {
        known = try node_shared.call_weak_map(rt, events, "has", &.{event});
    }
    if (!conversions.to_boolean(known)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "event");
        const kind = node_shared.text_value(rt, "Event");
        return node_shared.throw_node_error(rt, constructor, &.{ name, kind, event });
    }
    const held = try event_state_of(rt, state, event, "Event");
    const dispatching = try node_shared.property(rt, held, "dispatching");
    if (conversions.to_boolean(dispatching)) {
        const dom_exception = try node_shared.state_get(rt, state, "DOMException");
        const message = node_shared.text_value(rt, "The event is already being dispatched");
        const name = node_shared.text_value(rt, "InvalidStateError");
        return node_shared.throw_node_error(rt, dom_exception, &.{ message, name });
    }
    const type_text = try node_shared.property(rt, held, "type");
    try hybrid_dispatch(rt, state, call.this, event, type_text, event);
    const prevented = try node_shared.property(rt, event, "defaultPrevented");
    return value_module.from_boolean(!conversions.to_boolean(prevented));
}

//
// Marks an event as being dispatched at `target`, with `target` as its target and
// current target and phase AT_TARGET, as a dispatch starts.
//
pub fn begin_dispatch(rt: *Runtime, state: Value, target: Value, event: Value) Thrown!Value {
    assert(value_module.is_object(target));
    const held = try event_state_of(rt, state, event, "Event");
    try node_shared.set_property(rt, held, "dispatching", value_module.true_value);
    try node_shared.set_property(rt, held, "target", target);
    try node_shared.set_property(rt, held, "currentTarget", target);
    try node_shared.set_property(rt, held, "eventPhase", value_module.from_number(2));
    return held;
}

//
// Marks an event as no longer being dispatched, with no current target and phase NONE.
//
pub fn end_dispatch(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    try node_shared.set_property(rt, held, "dispatching", value_module.false_value);
    try node_shared.set_property(rt, held, "currentTarget", value_module.null_value);
    try node_shared.set_property(rt, held, "eventPhase", value_module.from_number(0));
}

//
// Runs the listeners of `type_text` on `target`, as node's kHybridDispatch: node-style
// listeners get `node_value` and the others an event, `given_event` or, when that is
// undefined, the one target[kCreateEvent](node_value, type) makes the first time a
// listener needs it. The listeners run from a copy of the list, so a listener added or
// removed during the dispatch takes effect as node's linked list makes it: a removed
// one is skipped, a once one comes off before it runs, and stopImmediatePropagation
// ends the run after the current listener.
//
pub fn hybrid_dispatch(
    rt: *Runtime,
    state: Value,
    target: Value,
    node_value: Value,
    type_text: Value,
    given_event: Value,
) Thrown!void {
    assert(value_module.is_string(type_text));
    const listeners = try listeners_map_of(rt, state, target);
    var event = given_event;
    var held = undefined_value;
    if (event != undefined_value) {
        held = try begin_dispatch(rt, state, target, event);
    }
    const root = try node_shared.call_map(rt, listeners, "get", &.{type_text});
    if (root != undefined_value) {
        const records = try node_shared.property(rt, root, "list");
        const copy = try node_shared.array_copy(rt, records);
        const length = try node_shared.array_length(rt, copy);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const record = try node_shared.array_at(rt, copy, index);
            const removed = try node_shared.property(rt, record, "removed");
            if (conversions.to_boolean(removed)) {
                continue;
            }
            const once = try node_shared.property(rt, record, "once");
            if (conversions.to_boolean(once)) {
                try remove_once_listener(rt, state, target, type_text, root, record);
            }
            const node_style = try node_shared.property(rt, record, "nodeStyle");
            if (conversions.to_boolean(node_style)) {
                try run_listener(rt, state, target, node_value, record);
                continue;
            }
            if (event == undefined_value) {
                const key = try node_shared.state_get(rt, state, "kCreateEvent");
                const create = try object.get_property(rt, target, key);
                event = try function.call(rt, create, target, &.{ node_value, type_text });
                held = try begin_dispatch(rt, state, target, event);
            }
            const passive = try node_shared.property(rt, record, "passive");
            try node_shared.set_property(rt, held, "inPassiveListener", passive);
            try run_listener(rt, state, target, event, record);
            try node_shared.set_property(rt, held, "inPassiveListener", value_module.false_value);
            const stopped = try node_shared.property(rt, held, "stopImmediatePropagation");
            if (conversions.to_boolean(stopped)) {
                break;
            }
        }
    }
    if (held != undefined_value) {
        try end_dispatch(rt, held);
    }
}

//
// Takes a once listener off its target before it runs, as node's dispatch does: the
// record is marked removed and leaves the list, the type's size goes down and
// target[kRemoveListener] is called, while the type stays in the target's map even when
// no listener is left.
//
pub fn remove_once_listener(
    rt: *Runtime,
    state: Value,
    target: Value,
    type_text: Value,
    root: Value,
    record: Value,
) Thrown!void {
    assert(value_module.is_object(target));
    assert(value_module.is_object(record));
    try node_shared.set_property(rt, record, "removed", value_module.true_value);
    const records = try node_shared.property(rt, root, "list");
    const length = try node_shared.array_length(rt, records);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        if (try node_shared.array_at(rt, records, index) == record) {
            _ = try node_shared.array_remove_at(rt, records, index);
            break;
        }
    }
    const size = try change_root_size(rt, root, -1);
    const listener = try node_shared.property(rt, record, "listener");
    const capture = try node_shared.property(rt, record, "capture");
    try call_listener_hook(rt, state, target, "kRemoveListener", &.{ size, type_text, listener, capture });
}

//
// Runs one listener: a function with the target as `this`, or an object's handleEvent
// with the object as `this`. An error it throws is queued to be thrown again from a
// microtask, so the remaining listeners still run.
//
pub fn run_listener(
    rt: *Runtime,
    state: Value,
    target: Value,
    event: Value,
    record: Value,
) Thrown!void {
    assert(value_module.is_object(target));
    assert(value_module.is_object(record));
    const listener = try node_shared.property(rt, record, "listener");
    const result = call_listener(rt, target, event, listener);
    if (result) |_| {
        return;
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        try queue_rethrow(rt, state, thrown);
    }
}

//
// Calls a listener the way dispatch does and returns what it returns, or the error it
// threw for run_listener to queue again.
//
pub fn call_listener(
    rt: *Runtime,
    target: Value,
    event: Value,
    listener: Value,
) Thrown!Value {
    assert(value_module.is_object(target));
    if (node_shared.is_function_value(rt, listener)) {
        return function.call(rt, listener, target, &.{event});
    }
    const handle = try node_shared.property(rt, listener, "handleEvent");
    if (node_shared.is_function_value(rt, handle)) {
        return function.call(rt, handle, listener, &.{event});
    }
    return undefined_value;
}

//
// Queues a microtask that throws `thrown` again, reading queueMicrotask from the global
// object as the JavaScript called it, so the error reaches the program as an uncaught
// exception once the dispatch has finished.
//
pub fn queue_rethrow(rt: *Runtime, state: Value, thrown: Value) Thrown!void {
    assert(value_module.is_object(state));
    const queue_microtask = try node_shared.read_global(rt, "queueMicrotask");
    const rethrow = define.create_function(
        rt,
        rethrow_error,
        node_shared.text_value(rt, ""),
        0,
    );
    define.slots_of(rethrow)[0] = state;
    define.slots_of(rethrow)[1] = thrown;
    _ = try function.call(rt, queue_microtask, undefined_value, &.{rethrow});
}

//
// Throws the error a listener threw, from the microtask queue_rethrow queued, reading it
// from the closure's second slot.
//
pub fn rethrow_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const thrown = define.slots_of(call.callee)[1];
    assert(thrown != value_module.empty_value);
    return runtime_state.throw_value(rt, thrown);
}

test {
    _ = @import("node-event-target.test.zig");
}
