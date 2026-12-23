//
// Implements node:internal/globals/messaging in Zig: the MessageChannel, MessagePort and
// BroadcastChannel globals, translated from node's lib/internal/worker/io.js, the
// NodeEventTarget class of lib/internal/event_target.js they build on, and the message
// passing node's C++ src/node_messaging.cc gives them. A program has one thread, so
// every port lives in it: postMessage copies the message with structuredClone and puts
// the copy on the queue of each port entangled with the sender, and the event loop
// delivers the queued messages in its poll phase, one MakeCallback each, with the ticks
// and microtasks drained after each, as node's uv_async_t callback does. A closed port
// runs its 'close' event in the loop's close phase and sends its sibling the close
// message node's SiblingGroup sends. Departures, which docs/node-modules.md lists:
// transferring a MessagePort in postMessage's transfer list is not supported, so a
// MessageEvent's ports are always empty; no worker threads exist to post to;
// moveMessagePortToContext always ends with "Invalid context argument", since jsn has no
// node:vm to make a contextified sandbox with; and util.inspect shows the ports and
// channels as plain objects, without node's custom inspection. The module also exports
// io.js's markAsUncloneable, moveMessagePortToContext and receiveMessageOnPort, which
// node:worker_threads gives a program. node-modules.zig evaluates the module by calling
// evaluate_messaging here.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_clone = @import("node-clone.zig");
const node_crypto = @import("node-crypto.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const errors = @import("../errors.zig");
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
// The states of a port's handle, as node's HandleWrap keeps them.
//
const status_open: f64 = 0;
const status_closing: f64 = 1;
const status_closed: f64 = 2;

//
// Defines the MessageChannel, MessagePort and BroadcastChannel globals, writable, not
// enumerable and configurable, fills the module's exports and sets the runtime's
// message hook. The dependencies are node:internal/errors,
// node:internal/globals/event-target, node:internal/globals/dom-exception,
// node:internal/globals/clone and node:events, in that order. The module also exports
// io.js's markAsUncloneable, moveMessagePortToContext and receiveMessageOnPort, which
// node:worker_threads gives a program.
//
pub fn evaluate_messaging(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const node_event_target = try create_node_event_target_class(rt, state);
    node_shared.state_set(rt, state, "NodeEventTarget", node_event_target);
    const port_class = try create_message_port_class(rt, state, node_event_target);
    node_shared.state_set(rt, state, "MessagePort", port_class);
    const close_event = try create_close_event_class(rt, state);
    node_shared.state_set(rt, state, "MessagePortCloseEvent", close_event);
    const channel_class = create_message_channel_class(rt, state);
    node_shared.state_set(rt, state, "MessageChannel", channel_class);
    const broadcast_class = try create_broadcast_channel_class(rt, state);
    node_shared.state_set(rt, state, "BroadcastChannel", broadcast_class);
    node_shared.define_global(rt, "MessageChannel", channel_class, false);
    node_shared.define_global(rt, "MessagePort", port_class, false);
    node_shared.define_global(rt, "BroadcastChannel", broadcast_class, false);
    try node_modules.set_export(rt, index, "MessageChannel", channel_class);
    try node_modules.set_export(rt, index, "MessagePort", port_class);
    try node_modules.set_export(rt, index, "BroadcastChannel", broadcast_class);
    try node_modules.set_export(rt, index, "NodeEventTarget", node_event_target);
    const uncloneable = node_shared.make_plain_function(rt, mark_as_uncloneable, "markAsUncloneable", 1, state);
    try node_modules.set_export(rt, index, "markAsUncloneable", uncloneable);
    const move = define.create_function(rt, move_message_port_to_context, node_shared.text_value(rt, "moveMessagePortToContext"), 0);
    define.slots_of(move)[0] = state;
    try node_modules.set_export(rt, index, "moveMessagePortToContext", move);
    const receive = node_shared.make_plain_function(rt, receive_message_on_port, "receiveMessageOnPort", 1, state);
    try node_modules.set_export(rt, index, "receiveMessageOnPort", receive);
    const hook = define.create_function(rt, message_hook, node_shared.text_value(rt, "messageHook"), 1);
    define.slots_of(hook)[0] = state;
    node_shared.state_set(rt, state, "hook", hook);
    rt.message_hook = hook;
    assert(value_module.is_object(channel_class));
}

//
// Makes the shared state of the module: what it takes from its dependencies, the
// symbols node's io.js and event_target.js key their fields by, the WeakMap of port
// records, the ports in the order they were made, the named BroadcastChannel groups,
// and the state of the loop's message and close passes.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{ "ERR_INVALID_THIS", "ERR_MISSING_ARGS", "validateString" };
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    const target_names = [_][]const u8{
        "EventTarget",          "Event",              "MessageEvent",
        "initEventTarget",      "defineEventHandler", "eventsMap",
        "kCreateEvent",         "kNewListener",       "kRemoveListener",
        "kIsNodeStyleListener",
    };
    for (target_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 1, name));
    }
    const dom_exception = try node_modules.dependency_export(rt, index, 2, "DOMException");
    node_shared.state_set(rt, state, "DOMException", dom_exception);
    const clone = try node_modules.dependency_export(rt, index, 3, "structuredClone");
    node_shared.state_set(rt, state, "structuredClone", clone);
    const emitter = try node_modules.dependency_export(rt, index, 4, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    const set_max = try node_modules.dependency_export(rt, index, 4, "setMaxListeners");
    node_shared.state_set(rt, state, "setMaxListeners", set_max);
    try fill_state(rt, state);
    return state;
}

//
// Fills the part of the module state that needs no dependency: the symbols and the port
// bookkeeping. EventEmitter must already be in the state.
//
pub fn fill_state(rt: *Runtime, state: Value) Thrown!void {
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const maximum_names = [_][]const u8{ "kMaxEventTargetListeners", "kMaxEventTargetListenersWarned" };
    for (maximum_names) |name| {
        node_shared.state_set(rt, state, name, try node_shared.property(rt, emitter, name));
    }
    const private_names = [_][]const u8{
        "kIsNodeEventTarget", "kType", "kName", "kHandle", "kOnMessage", "kOnMessageError",
    };
    for (private_names) |name| {
        node_shared.state_set(rt, state, name, symbol.create_symbol(rt, node_shared.text_value(rt, name)));
    }
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const shared_names = [_][2][]const u8{
        .{ "kHybridDispatch", "nodejs.internal.kHybridDispatch" },
        .{ "kCurrentlyReceivingPorts", "nodejs.internal.kCurrentlyReceivingPorts" },
    };
    for (shared_names) |pair| {
        const description = node_shared.text_value(rt, pair[1]);
        const made = try node_shared.call_method(rt, symbol_global, "for", &.{description});
        node_shared.state_set(rt, state, pair[0], made);
    }
    node_shared.state_set(rt, state, "ports", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "portList", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "groups", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "closeMessage", object.create_plain_object(rt));
    node_shared.state_set(rt, state, "pass", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "cursor", value_module.from_number(0));
    node_shared.state_set(rt, state, "current", undefined_value);
    node_shared.state_set(rt, state, "closingList", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "closeBatch", node_shared.make_array(rt));
}

//
// Reads the state's symbol `name` as a property of `target`.
//
pub fn get_keyed(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!Value {
    const key = try node_shared.state_get(rt, state, name);
    return object.get_property(rt, target, key);
}

//
// Sets the state's symbol `name` on `target` as an own data property, writable,
// enumerable and configurable, as an assignment or node's setOwnProperty makes it.
//
pub fn set_keyed(rt: *Runtime, state: Value, target: Value, name: []const u8, value: Value) Thrown!void {
    const key = try node_shared.state_get(rt, state, name);
    try object.create_data_property_or_throw(rt, target, key, value);
}

//
// Defines a method on a prototype, enumerable as node's kEnumerableProperty or a C++
// template method makes it when `enumerable` is set.
//
fn method(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
    enumerable: bool,
) void {
    _ = node_shared.define_method_on(rt, prototype, name, body, length, state, enumerable);
}

//
// Makes the NodeEventTarget class: an EventTarget with node:events-style methods,
// enumerable as node defines them, a static defaultMaxListeners of 10 and the static
// kIsNodeEventTarget flag its methods check `this` by.
//
pub fn create_node_event_target_class(rt: *Runtime, state: Value) Thrown!Value {
    const target_class = try node_shared.state_get(rt, state, "EventTarget");
    const target_prototype = try node_shared.property(rt, target_class, "prototype");
    const prototype = object.create_object(rt, target_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_node_event_target,
        "NodeEventTarget",
        0,
        prototype,
        target_class,
        state,
    );
    const flag = try node_shared.state_get(rt, state, "kIsNodeEventTarget");
    try object.create_data_property_or_throw(rt, constructor, flag, value_module.true_value);
    const ten = value_module.from_number(10);
    node_shared.define_data(rt, constructor, "defaultMaxListeners", ten, attribute.default_data);
    method(rt, prototype, "setMaxListeners", set_max_listeners, 1, state, true);
    method(rt, prototype, "getMaxListeners", get_max_listeners, 0, state, true);
    method(rt, prototype, "eventNames", event_names, 0, state, true);
    method(rt, prototype, "listenerCount", listener_count, 1, state, true);
    method(rt, prototype, "off", remove_listener, 3, state, true);
    method(rt, prototype, "removeListener", remove_listener, 3, state, true);
    method(rt, prototype, "on", add_listener, 2, state, true);
    method(rt, prototype, "addListener", add_listener, 2, state, true);
    method(rt, prototype, "emit", emit, 2, state, true);
    method(rt, prototype, "once", once, 2, state, true);
    method(rt, prototype, "removeAllListeners", remove_all_listeners, 1, state, true);
    return constructor;
}

//
// new NodeEventTarget(): an EventTarget, made by EventTarget's constructor with
// new.target, with node's initNodeEventTarget fields.
//
pub fn construct_node_event_target(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "NodeEventTarget");
    const state = node_shared.state_of(call);
    const target_class = try node_shared.state_get(rt, state, "EventTarget");
    const made = try function.construct(rt, target_class, &.{}, call.new_target);
    try init_node_event_target(rt, state, made);
    return made;
}

//
// node's initNodeEventTarget: the most listeners before node warns, from
// EventEmitter.defaultMaxListeners, and the warned mark, under node:events' symbols.
//
pub fn init_node_event_target(rt: *Runtime, state: Value, target: Value) Thrown!void {
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const most = try node_shared.property(rt, emitter, "defaultMaxListeners");
    try set_keyed(rt, state, target, "kMaxEventTargetListeners", most);
    try set_keyed(rt, state, target, "kMaxEventTargetListenersWarned", value_module.false_value);
}

//
// Throws ERR_INVALID_THIS naming NodeEventTarget unless `this`'s constructor carries
// the kIsNodeEventTarget flag, as node's isNodeEventTarget reads it with `?.`.
//
pub fn check_node_event_target(rt: *Runtime, state: Value, this: Value) Thrown!void {
    if (!value_module.is_nullish(this)) {
        const constructor = try object.get_property(rt, this, runtime_state.name_value(rt, .constructor));
        if (!value_module.is_nullish(constructor)) {
            const flag = try get_keyed(rt, state, constructor, "kIsNodeEventTarget");
            if (conversions.to_boolean(flag)) {
                return;
            }
        }
    }
    const invalid = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
    return node_shared.throw_node_error(rt, invalid, &.{node_shared.text_value(rt, "NodeEventTarget")});
}

//
// setMaxListeners(n): EventEmitter.setMaxListeners(n, this).
//
pub fn set_max_listeners(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const set_max = try node_shared.state_get(rt, state, "setMaxListeners");
    _ = try function.call(rt, set_max, undefined_value, &.{ argument(call, 0), call.this });
    return undefined_value;
}

//
// getMaxListeners(): this[kMaxEventTargetListeners].
//
pub fn get_max_listeners(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    return get_keyed(rt, state, call.this, "kMaxEventTargetListeners");
}

//
// Returns the Map of listener roots of the EventTarget `target`, node's
// target[kEvents].
//
pub fn events_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const events_map = try node_shared.state_get(rt, state, "eventsMap");
    return function.call(rt, events_map, undefined_value, &.{target});
}

//
// eventNames(): the types with listeners, in the order they were first added.
//
pub fn event_names(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const events = try events_of(rt, state, call.this);
    const keys = try node_shared.call_map(rt, events, "keys", &.{});
    const array_global = try node_shared.read_global(rt, "Array");
    return node_shared.call_method(rt, array_global, "from", &.{keys});
}

//
// listenerCount(type): how many listeners of String(type) count.
//
pub fn listener_count(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const events = try events_of(rt, state, call.this);
    const name = try conversions.to_string(rt, argument(call, 0));
    const root = try node_shared.call_map(rt, events, "get", &.{name});
    if (root == undefined_value) {
        return value_module.from_number(0);
    }
    return node_shared.property(rt, root, "size");
}

//
// off(type, listener, options) and removeListener(type, listener, options):
// this.removeEventListener(type, listener, options), returning this.
//
pub fn remove_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const given = [_]Value{ argument(call, 0), argument(call, 1), argument(call, 2) };
    _ = try node_shared.call_method(rt, call.this, "removeEventListener", &given);
    return call.this;
}

//
// Adds a node-style listener through this.addEventListener, once when `is_once`, as
// on, addListener and once do.
//
pub fn add_node_style(rt: *Runtime, call: *const NativeCall, is_once: bool) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const options = object.create_plain_object(rt);
    if (is_once) {
        node_shared.define_data(rt, options, "once", value_module.true_value, attribute.default_data);
    }
    try set_keyed(rt, state, options, "kIsNodeStyleListener", value_module.true_value);
    const given = [_]Value{ argument(call, 0), argument(call, 1), options };
    _ = try node_shared.call_method(rt, call.this, "addEventListener", &given);
    return call.this;
}

//
// on(type, listener) and addListener(type, listener): add a node-style listener, which
// gets the value emitted rather than an event, and return this.
//
pub fn add_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_node_style(rt, call, false);
}

//
// once(type, listener): adds a node-style listener that comes off after one call.
//
pub fn once(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_node_style(rt, call, true);
}

//
// emit(type, arg): checks type is a string, runs the listeners of `type` through
// this[kHybridDispatch](arg, type), and returns whether any were there before.
//
pub fn emit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const type_text = argument(call, 0);
    const validate = try node_shared.state_get(rt, state, "validateString");
    _ = try function.call(rt, validate, undefined_value, &.{ type_text, node_shared.text_value(rt, "type") });
    const count = try node_shared.call_method(rt, call.this, "listenerCount", &.{type_text});
    const had = try conversions.to_number(rt, count) > 0;
    const dispatch = try get_keyed(rt, state, call.this, "kHybridDispatch");
    _ = try function.call(rt, dispatch, call.this, &.{ argument(call, 1), type_text });
    return value_module.from_boolean(had);
}

//
// removeAllListeners(type): takes every listener of String(type) off, or of every type
// when type is undefined, and returns this.
//
pub fn remove_all_listeners(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_node_event_target(rt, state, call.this);
    const events = try events_of(rt, state, call.this);
    const type_text = argument(call, 0);
    if (type_text != undefined_value) {
        const name = try conversions.to_string(rt, type_text);
        _ = try node_shared.call_map(rt, events, "delete", &.{name});
    } else {
        _ = try node_shared.call_map(rt, events, "clear", &.{});
    }
    return call.this;
}

//
// Makes the MessagePort class as node leaves it: a constructor that always throws, its
// prototype inheriting from NodeEventTarget.prototype, with the C++ methods postMessage
// and start, the constructor, ref, unref and hasRef, the on<event> handlers, io.js's
// close, the kCreateEvent that makes MessageEvents and the toStringTag, in node's order.
//
pub fn create_message_port_class(rt: *Runtime, state: Value, node_event_target: Value) Thrown!Value {
    const parent_prototype = try node_shared.property(rt, node_event_target, "prototype");
    const prototype = object.create_object(rt, parent_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_message_port,
        "MessagePort",
        0,
        prototype,
        node_event_target,
        state,
    );
    const constructor_key = runtime_state.name_value(rt, .constructor);
    _ = try object.delete(rt, prototype, constructor_key);
    method(rt, prototype, "postMessage", post_message, 0, state, true);
    const start = node_shared.define_method_on(rt, prototype, "start", start_port, 0, state, true);
    node_shared.state_set(rt, state, "start", start);
    object.define_property_with_attributes(
        rt,
        prototype,
        constructor_key,
        constructor,
        attribute.writable | attribute.configurable,
    );
    method(rt, prototype, "ref", ref_port, 0, state, true);
    method(rt, prototype, "unref", unref_port, 0, state, true);
    method(rt, prototype, "hasRef", has_ref, 0, state, true);
    const define_handler = try node_shared.state_get(rt, state, "defineEventHandler");
    for ([_][]const u8{ "message", "messageerror" }) |name| {
        _ = try function.call(rt, define_handler, undefined_value, &.{ prototype, node_shared.text_value(rt, name) });
    }
    method(rt, prototype, "close", close_port, 1, state, true);
    const create_key = try node_shared.state_get(rt, state, "kCreateEvent");
    const target_class = try node_shared.state_get(rt, state, "EventTarget");
    const target_prototype = try node_shared.property(rt, target_class, "prototype");
    node_shared.state_set(rt, state, "originalCreateEvent", try object.get_property(rt, target_prototype, create_key));
    const create = define.create_function(rt, create_port_event, node_shared.text_value(rt, ""), 2);
    try function.set_function_name(rt, create, create_key, 0);
    define.slots_of(create)[0] = state;
    object.define_property_with_attributes(rt, prototype, create_key, create, 0);
    node_shared.define_tag(rt, prototype, "MessagePort");
    return constructor;
}

//
// new MessagePort() and MessagePort(): node's C++ constructor, which always throws
// ERR_CONSTRUCT_CALL_INVALID; ports come from MessageChannel and BroadcastChannel.
//
pub fn construct_message_port(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return node_crypto.throw_coded_error(rt, "TypeError", "ERR_CONSTRUCT_CALL_INVALID", "Constructor cannot be called");
}

//
// Returns the record of the port `this` is, or undefined when it is no port this module
// made, as node's Unwrap gives a null pointer.
//
pub fn record_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    if (!value_module.is_object(this)) {
        return undefined_value;
    }
    const ports = try node_shared.state_get(rt, state, "ports");
    return node_shared.call_weak_map(rt, ports, "get", &.{this});
}

//
// Returns the record of the port `this` is, or throws the TypeError "Illegal
// invocation" V8 throws when a method of node's C++ MessagePort template is called on
// another object.
//
pub fn port_record_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const record = try record_of(rt, state, this);
    if (record == undefined_value) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Illegal invocation");
        return errors.throw_built(rt, .type_error, &message);
    }
    return record;
}

//
// Returns the status of a port record: open, closing or closed.
//
pub fn status_of(rt: *Runtime, record: Value) Thrown!f64 {
    const held = try node_shared.property(rt, record, "status");
    return value_module.to_number_unchecked(held);
}

//
// Returns boolean field `name` of a port record.
//
pub fn flag_of(rt: *Runtime, record: Value, name: []const u8) Thrown!bool {
    return conversions.to_boolean(try node_shared.property(rt, record, name));
}

//
// Makes a port as node's MessagePort::New does: an object with MessagePort.prototype,
// its record, open and referenced, then io.js's oninit: initNodeEventTarget, the
// reference counting setupPortReferencing adds, which unreferences it, and the
// kCurrentlyReceivingPorts field.
//
pub fn new_port(rt: *Runtime, state: Value) Thrown!Value {
    const port_class = try node_shared.state_get(rt, state, "MessagePort");
    const prototype = try node_shared.property(rt, port_class, "prototype");
    const port = object.create_object(rt, prototype);
    const record = object.create_plain_object(rt);
    node_shared.define_data(rt, record, "port", port, attribute.default_data);
    node_shared.define_data(rt, record, "queue", node_shared.make_array(rt), attribute.default_data);
    node_shared.define_data(rt, record, "receiving", value_module.false_value, attribute.default_data);
    node_shared.define_data(rt, record, "refed", value_module.true_value, attribute.default_data);
    node_shared.define_data(rt, record, "pending", value_module.false_value, attribute.default_data);
    node_shared.define_data(rt, record, "status", value_module.from_number(status_open), attribute.default_data);
    node_shared.define_data(rt, record, "group", undefined_value, attribute.default_data);
    node_shared.define_data(rt, record, "named", value_module.false_value, attribute.default_data);
    const ports = try node_shared.state_get(rt, state, "ports");
    _ = try node_shared.call_weak_map(rt, ports, "set", &.{ port, record });
    const port_list = try node_shared.state_get(rt, state, "portList");
    _ = try node_shared.array_push(rt, port_list, port);
    const init = try node_shared.state_get(rt, state, "initEventTarget");
    _ = try function.call(rt, init, undefined_value, &.{port});
    try init_node_event_target(rt, state, port);
    try setup_port_referencing(rt, state, port);
    try set_keyed(rt, state, port, "kCurrentlyReceivingPorts", undefined_value);
    try update_counts(rt, state);
    return port;
}

//
// node's setupPortReferencing(port, port, 'message'): unreferences the port, adds the
// node-style 'newListener' and 'removeListener' listeners, and replaces the port's
// kNewListener and kRemoveListener with own ones that reference and start the port
// when its first 'message' listener comes and stop and unreference it when the last
// goes.
//
pub fn setup_port_referencing(rt: *Runtime, state: Value, port: Value) Thrown!void {
    _ = try node_shared.call_method(rt, port, "unref", &.{});
    const added = make_closure(rt, state, port, undefined_value, on_new_listener_event, 1);
    _ = try node_shared.call_method(rt, port, "on", &.{ node_shared.text_value(rt, "newListener"), added });
    const removed = make_closure(rt, state, port, undefined_value, on_remove_listener_event, 1);
    _ = try node_shared.call_method(rt, port, "on", &.{ node_shared.text_value(rt, "removeListener"), removed });
    const original_new = try get_keyed(rt, state, port, "kNewListener");
    const new_hook = make_closure(rt, state, port, original_new, port_new_listener, 2);
    try set_keyed(rt, state, port, "kNewListener", new_hook);
    const original_remove = try get_keyed(rt, state, port, "kRemoveListener");
    const remove_hook = make_closure(rt, state, port, original_remove, port_remove_listener, 2);
    try set_keyed(rt, state, port, "kRemoveListener", remove_hook);
}

//
// Makes an anonymous function holding the state, a port and `extra` in its slots.
//
fn make_closure(
    rt: *Runtime,
    state: Value,
    port: Value,
    extra: Value,
    comptime body: define.NativeBody,
    length: u32,
) Value {
    const made = define.create_function(rt, body, node_shared.text_value(rt, ""), length);
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = port;
    define.slots_of(made)[2] = extra;
    return made;
}

//
// Returns whether `value` is the string "message".
//
fn is_message_type(rt: *Runtime, value: Value) bool {
    return is_text(rt, value, "message");
}

//
// Returns whether `value` is the string `text`.
//
fn is_text(rt: *Runtime, value: Value, text: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, text);
}

//
// The node-style 'newListener' listener: function(name) { if (name === 'message')
// newListener(port.listenerCount(name)); }.
//
pub fn on_new_listener_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const port = define.slots_of(call.callee)[1];
    const name = argument(call, 0);
    if (is_message_type(rt, name)) {
        const count = try node_shared.call_method(rt, port, "listenerCount", &.{name});
        try listener_added(rt, state, port, count);
    }
    return undefined_value;
}

//
// The node-style 'removeListener' listener: function(name) { if (name === 'message')
// removeListener(port.listenerCount(name)); }.
//
pub fn on_remove_listener_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const port = define.slots_of(call.callee)[1];
    const name = argument(call, 0);
    if (is_message_type(rt, name)) {
        const count = try node_shared.call_method(rt, port, "listenerCount", &.{name});
        try listener_removed(rt, state, port, count);
    }
    return undefined_value;
}

//
// The port's own kNewListener(size, type, ...args): for a 'message' listener,
// newListener(size - 1), then the original kNewListener with the same arguments.
//
pub fn port_new_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const port = define.slots_of(call.callee)[1];
    if (is_message_type(rt, argument(call, 1))) {
        const size = try conversions.to_number(rt, argument(call, 0));
        try listener_added(rt, state, port, value_module.from_number(size - 1));
    }
    return function.call(rt, define.slots_of(call.callee)[2], call.this, call.arguments);
}

//
// The port's own kRemoveListener(size, type, ...args): for a 'message' listener,
// removeListener(size), then the original kRemoveListener with the same arguments.
//
pub fn port_remove_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const port = define.slots_of(call.callee)[1];
    if (is_message_type(rt, argument(call, 1))) {
        try listener_removed(rt, state, port, argument(call, 0));
    }
    return function.call(rt, define.slots_of(call.callee)[2], call.this, call.arguments);
}

//
// setupPortReferencing's newListener(size): the first 'message' listener references
// the port, through port.ref(), and starts it with the C++ start.
//
pub fn listener_added(rt: *Runtime, state: Value, port: Value, size: Value) Thrown!void {
    if (!value_module.is_number(size) or value_module.to_number_unchecked(size) != 0) {
        return;
    }
    _ = try node_shared.call_method(rt, port, "ref", &.{});
    const start = try node_shared.state_get(rt, state, "start");
    _ = try function.call(rt, start, port, &.{});
}

//
// setupPortReferencing's removeListener(size): when no 'message' listener is left, the
// port stops receiving, as node's stopMessagePort, and is unreferenced through
// port.unref().
//
pub fn listener_removed(rt: *Runtime, state: Value, port: Value, size: Value) Thrown!void {
    if (!value_module.is_number(size) or value_module.to_number_unchecked(size) != 0) {
        return;
    }
    const record = try record_of(rt, state, port);
    if (record != undefined_value and try status_of(rt, record) != status_closed) {
        try node_shared.set_property(rt, record, "receiving", value_module.false_value);
    }
    _ = try node_shared.call_method(rt, port, "unref", &.{});
}

//
// Counts, for the event loop, the open ports with messages to look at, the open
// referenced ones and the closing ones.
//
pub fn update_counts(rt: *Runtime, state: Value) Thrown!void {
    const port_list = try node_shared.state_get(rt, state, "portList");
    const length = try node_shared.array_length(rt, port_list);
    var pending: u32 = 0;
    var referenced: u32 = 0;
    var closing: u32 = 0;
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const port = try node_shared.array_at(rt, port_list, index);
        const record = try record_of(rt, state, port);
        const status = try status_of(rt, record);
        if (status == status_closing) {
            closing += 1;
            continue;
        }
        if (try flag_of(rt, record, "pending")) {
            pending += 1;
        }
        if (try flag_of(rt, record, "refed")) {
            referenced += 1;
        }
    }
    rt.message_pending = pending;
    rt.message_referenced = referenced;
    rt.message_closing = closing;
}

//
// node's TriggerAsync: marks an open port as having messages to look at; a closing or
// closed port is left alone.
//
pub fn trigger_async(rt: *Runtime, state: Value, record: Value) Thrown!void {
    if (try status_of(rt, record) != status_open) {
        return;
    }
    try node_shared.set_property(rt, record, "pending", value_module.true_value);
    try update_counts(rt, state);
}

//
// node's AddToIncomingQueue: puts `message` on the port's queue and, while the port
// still owns its data (it is not closed), triggers its async handle.
//
pub fn add_to_incoming_queue(rt: *Runtime, state: Value, record: Value, message: Value) Thrown!void {
    const queue = try node_shared.property(rt, record, "queue");
    _ = try node_shared.array_push(rt, queue, message);
    if (try status_of(rt, record) == status_closed) {
        return;
    }
    try trigger_async(rt, state, record);
}

//
// Entangles port records in `group`, an array shared by its members, as node's
// SiblingGroup::Entangle.
//
pub fn entangle(rt: *Runtime, group: Value, record: Value) Thrown!void {
    _ = try node_shared.array_push(rt, group, record);
    try node_shared.set_property(rt, record, "group", group);
}

//
// node's SiblingGroup::Disentangle: takes the record out of its group, sends it the
// close message, and, for a MessageChannel's group left with one port, sends that port
// the close message too. A named group left empty is forgotten.
//
pub fn disentangle(rt: *Runtime, state: Value, record: Value) Thrown!void {
    // A port leaves its group once, in its close callback, so it is still in one.
    const group = try node_shared.property(rt, record, "group");
    assert(value_module.is_object(group));
    const length = try node_shared.array_length(rt, group);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        if (try node_shared.array_at(rt, group, index) == record) {
            _ = try node_shared.array_remove_at(rt, group, index);
            break;
        }
    }
    try node_shared.set_property(rt, record, "group", undefined_value);
    const close_message = try node_shared.state_get(rt, state, "closeMessage");
    try add_to_incoming_queue(rt, state, record, close_message);
    const left = try node_shared.array_length(rt, group);
    const named = try flag_of(rt, record, "named");
    if (left == 1 and !named) {
        const sibling = try node_shared.array_at(rt, group, 0);
        try add_to_incoming_queue(rt, state, sibling, close_message);
    }
    if (left == 0 and named) {
        const groups = try node_shared.state_get(rt, state, "groups");
        const name = try node_shared.property(rt, record, "name");
        _ = try node_shared.call_map(rt, groups, "delete", &.{name});
    }
}

//
// postMessage(value, transferList): node's MessagePort::PostMessage. With no argument
// it throws ERR_MISSING_ARGS; the transfer list must be null, undefined, an iterable or
// an object whose `transfer` is one. The value is copied with structuredClone even when
// `this` is no open port, which then returns undefined. Otherwise the copy goes to each
// other port of the group, a fresh copy for each, and true is returned, false when no
// other port is there, and undefined when a transfer list would go to more than one
// port.
//
pub fn post_message(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try port_record_of(rt, state, call.this);
    if (call.arguments.len == 0) {
        return node_crypto.throw_coded_error(rt, "TypeError", "ERR_MISSING_ARGS", "Not enough arguments to MessagePort.postMessage");
    }
    const transfer = try transfer_list_of(rt, argument(call, 1));
    const copy = try clone_message(rt, state, argument(call, 0), transfer);
    if (try status_of(rt, record) != status_open) {
        return undefined_value;
    }
    return dispatch_message(rt, state, record, copy, transfer != undefined_value);
}

//
// Copies `message` as node's Message::Serialize does, through node-clone.zig's
// clone_for_message, checking the transfer list `transfer` (an array, or undefined for
// none) as node does and moving its buffers.
//
pub fn clone_message(rt: *Runtime, state: Value, message: Value, transfer: Value) Thrown!Value {
    const clone = try node_shared.state_get(rt, state, "structuredClone");
    return node_clone.clone_for_message(rt, clone, message, transfer);
}

//
// node's GetTransferList: undefined for null or undefined, the list as an array for an
// iterable, or the `transfer` option of an object read the same way. Anything else
// throws node's C++ ERR_INVALID_ARG_TYPE.
//
pub fn transfer_list_of(rt: *Runtime, given: Value) Thrown!Value {
    if (value_module.is_nullish(given)) {
        return undefined_value;
    }
    if (!node_shared.has_object_type(given) and !node_shared.is_function_value(rt, given)) {
        return node_crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", "Optional transferList argument must be an iterable");
    }
    if (try iterable_list(rt, given)) |list| {
        return list;
    }
    const option = try node_shared.property(rt, given, "transfer");
    if (option == undefined_value) {
        return undefined_value;
    }
    if (try iterable_list(rt, option)) |list| {
        return list;
    }
    return node_crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", "Optional options.transfer argument must be an iterable");
}

//
// node's ReadIterable: the entries of `given` as an array when it is an object with a
// Symbol.iterator method, read by iterating it, or null when it is not one.
//
pub fn iterable_list(rt: *Runtime, given: Value) Thrown!?Value {
    if (!value_module.is_object(given)) {
        return null;
    }
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    const iterator_method = try object.get_property(rt, given, iterator_key);
    if (!node_shared.is_function_value(rt, iterator_method)) {
        return null;
    }
    const array_global = try node_shared.read_global(rt, "Array");
    return try node_shared.call_method(rt, array_global, "from", &.{given});
}

//
// node's MessagePortData::Dispatch and SiblingGroup::Dispatch: queues the copy on each
// other port of the record's group.
//
pub fn dispatch_message(rt: *Runtime, state: Value, record: Value, copy: Value, transfers: bool) Thrown!Value {
    // An open port is always entangled: it leaves its group only once it has closed.
    const group = try node_shared.property(rt, record, "group");
    assert(value_module.is_object(group));
    const length = try node_shared.array_length(rt, group);
    if (length <= 1) {
        return value_module.false_value;
    }
    if (length > 2 and transfers) {
        return undefined_value;
    }
    const members = try node_shared.array_copy(rt, group);
    var first = true;
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const member = try node_shared.array_at(rt, members, index);
        if (member == record) {
            continue;
        }
        var message = copy;
        if (!first) {
            message = try clone_message(rt, state, copy, undefined_value);
        }
        first = false;
        const entry = object.create_plain_object(rt);
        node_shared.define_data(rt, entry, "data", message, attribute.default_data);
        try add_to_incoming_queue(rt, state, member, entry);
    }
    return value_module.true_value;
}

//
// start(): node's MessagePort::Start: the port receives messages, and its async handle
// is triggered when some wait. A closed port or another object is left alone.
//
pub fn start_port(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try port_record_of(rt, state, call.this);
    if (try status_of(rt, record) == status_closed) {
        return undefined_value;
    }
    try node_shared.set_property(rt, record, "receiving", value_module.true_value);
    const queue = try node_shared.property(rt, record, "queue");
    if (try node_shared.array_length(rt, queue) > 0) {
        try trigger_async(rt, state, record);
    }
    return undefined_value;
}

//
// Sets whether a port keeps the event loop alive, as HandleWrap's ref and unref do for
// a handle not yet closed.
//
pub fn set_referenced(rt: *Runtime, call: *const NativeCall, referenced: bool) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try port_record_of(rt, state, call.this);
    if (try status_of(rt, record) == status_closed) {
        return undefined_value;
    }
    try node_shared.set_property(rt, record, "refed", value_module.from_boolean(referenced));
    try update_counts(rt, state);
    return undefined_value;
}

//
// ref(): the port keeps the event loop alive.
//
pub fn ref_port(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_referenced(rt, call, true);
}

//
// unref(): the port no longer keeps the event loop alive.
//
pub fn unref_port(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_referenced(rt, call, false);
}

//
// hasRef(): whether the port is referenced and not yet closed, false for another
// object, as io.js's !!HandleWrap.hasRef.
//
pub fn has_ref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try port_record_of(rt, state, call.this);
    if (try status_of(rt, record) == status_closed) {
        return value_module.false_value;
    }
    return value_module.from_boolean(try flag_of(rt, record, "refed"));
}

//
// close(cb): adds cb as a once listener for 'close' when it is a function, then closes
// the port's handle: the port stops taking messages, and its close callback runs in the
// loop's close phase. Closing a port again does nothing.
//
pub fn close_port(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const callback = argument(call, 0);
    if (node_shared.is_function_value(rt, callback)) {
        _ = try node_shared.call_method(rt, call.this, "once", &.{ node_shared.text_value(rt, "close"), callback });
    }
    const record = try port_record_of(rt, state, call.this);
    try begin_close(rt, state, record);
    return undefined_value;
}

//
// HandleWrap::Close: an open port becomes closing and waits for the close phase, which
// runs closing handles last first, as libuv's list of closing handles does.
//
pub fn begin_close(rt: *Runtime, state: Value, record: Value) Thrown!void {
    if (try status_of(rt, record) != status_open) {
        return;
    }
    try node_shared.set_property(rt, record, "status", value_module.from_number(status_closing));
    try node_shared.set_property(rt, record, "pending", value_module.false_value);
    const closing = try node_shared.state_get(rt, state, "closingList");
    _ = try node_shared.array_push(rt, closing, record);
    try update_counts(rt, state);
}

//
// MessagePort.prototype[kCreateEvent](data, type): a MessageEvent with the data and the
// ports being received for 'message' and 'messageerror', and EventTarget's own
// kCreateEvent for any other type.
//
pub fn create_port_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const type_text = argument(call, 1);
    const is_message = is_message_type(rt, type_text) or is_text(rt, type_text, "messageerror");
    if (!is_message) {
        const original = try node_shared.state_get(rt, state, "originalCreateEvent");
        return function.call(rt, original, call.this, call.arguments);
    }
    const ports = try get_keyed(rt, state, call.this, "kCurrentlyReceivingPorts");
    try set_keyed(rt, state, call.this, "kCurrentlyReceivingPorts", undefined_value);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "data", argument(call, 0), attribute.default_data);
    node_shared.define_data(rt, options, "ports", ports, attribute.default_data);
    const message_event = try node_shared.state_get(rt, state, "MessageEvent");
    return function.construct(rt, message_event, &.{ type_text, options }, message_event);
}

//
// Makes io.js's MessagePortCloseEvent: class extends Event { constructor() {
// super('close'); } }.
//
pub fn create_close_event_class(rt: *Runtime, state: Value) Thrown!Value {
    const event_class = try node_shared.state_get(rt, state, "Event");
    const event_prototype = try node_shared.property(rt, event_class, "prototype");
    const prototype = object.create_object(rt, event_prototype);
    return node_shared.create_class(rt, construct_close_event, "MessagePortCloseEvent", 0, prototype, event_class, state);
}

//
// new MessagePortCloseEvent(): an Event of type 'close'.
//
pub fn construct_close_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "MessagePortCloseEvent");
    const state = node_shared.state_of(call);
    const event_class = try node_shared.state_get(rt, state, "Event");
    return function.construct(rt, event_class, &.{node_shared.text_value(rt, "close")}, call.new_target);
}

//
// Makes the MessageChannel class as node's C++ template makes it, with only the
// constructor and the toStringTag io.js adds on its prototype.
//
pub fn create_message_channel_class(rt: *Runtime, state: Value) Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(rt, construct_message_channel, "MessageChannel", 0, prototype, 0, state);
    node_shared.define_tag(rt, prototype, "MessageChannel");
    return constructor;
}

//
// new MessageChannel(): two new ports, entangled, as port1 and port2. Called without
// new it throws node's C++ ERR_CONSTRUCT_CALL_REQUIRED.
//
pub fn construct_message_channel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return node_crypto.throw_coded_error(rt, "TypeError", "ERR_CONSTRUCT_CALL_REQUIRED", "Cannot call constructor without `new`");
    }
    const state = node_shared.state_of(call);
    const channel_class = try node_shared.state_get(rt, state, "MessageChannel");
    const fallback = try node_shared.property(rt, channel_class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const first = try new_port(rt, state);
    const second = try new_port(rt, state);
    const group = node_shared.make_array(rt);
    try entangle(rt, group, try record_of(rt, state, first));
    try entangle(rt, group, try record_of(rt, state, second));
    try node_shared.set_property(rt, made, "port1", first);
    try node_shared.set_property(rt, made, "port2", second);
    return made;
}

//
// node's broadcastChannel(name): a new port entangled in the group of every port
// made for the same name.
//
pub fn broadcast_port(rt: *Runtime, state: Value, name: Value) Thrown!Value {
    const port = try new_port(rt, state);
    const record = try record_of(rt, state, port);
    try node_shared.set_property(rt, record, "named", value_module.true_value);
    try node_shared.set_property(rt, record, "name", name);
    const groups = try node_shared.state_get(rt, state, "groups");
    var group = try node_shared.call_map(rt, groups, "get", &.{name});
    if (group == undefined_value) {
        group = node_shared.make_array(rt);
        _ = try node_shared.call_map(rt, groups, "set", &.{ name, group });
    }
    try entangle(rt, group, record);
    return port;
}

//
// Makes the BroadcastChannel class of io.js: an EventTarget with the name getter, close
// and postMessage enumerable, ref and unref, the on<event> handlers and the
// toStringTag.
//
pub fn create_broadcast_channel_class(rt: *Runtime, state: Value) Thrown!Value {
    const target_class = try node_shared.state_get(rt, state, "EventTarget");
    const target_prototype = try node_shared.property(rt, target_class, "prototype");
    const prototype = object.create_object(rt, target_prototype);
    const constructor = node_shared.create_class(rt, construct_broadcast_channel, "BroadcastChannel", 1, prototype, target_class, state);
    node_shared.define_accessor_on(rt, prototype, "name", broadcast_name, null, state, true);
    method(rt, prototype, "close", broadcast_close, 0, state, true);
    method(rt, prototype, "postMessage", broadcast_post_message, 1, state, true);
    method(rt, prototype, "ref", broadcast_ref, 0, state, false);
    method(rt, prototype, "unref", broadcast_unref, 0, state, false);
    const define_handler = try node_shared.state_get(rt, state, "defineEventHandler");
    for ([_][]const u8{ "message", "messageerror" }) |name| {
        _ = try function.call(rt, define_handler, undefined_value, &.{ prototype, node_shared.text_value(rt, name) });
    }
    node_shared.define_tag(rt, prototype, "BroadcastChannel");
    return constructor;
}

//
// new BroadcastChannel(name): throws ERR_MISSING_ARGS with no argument, then makes the
// EventTarget, keeps `${name}`, makes its port and listens on it for 'message' and
// 'messageerror' with onMessageEvent bound to the channel, which references and
// starts the port.
//
pub fn construct_broadcast_channel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "BroadcastChannel");
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const missing = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        return node_shared.throw_node_error(rt, missing, &.{node_shared.text_value(rt, "name")});
    }
    const target_class = try node_shared.state_get(rt, state, "EventTarget");
    const made = try function.construct(rt, target_class, &.{}, call.new_target);
    try set_keyed(rt, state, made, "kType", node_shared.text_value(rt, "BroadcastChannel"));
    const name = try conversions.to_string(rt, argument(call, 0));
    try set_keyed(rt, state, made, "kName", name);
    const handle = try broadcast_port(rt, state, name);
    try set_keyed(rt, state, made, "kHandle", handle);
    const on_message = define.create_function(rt, on_message_event, node_shared.text_value(rt, "onMessageEvent"), 2);
    define.slots_of(on_message)[0] = state;
    const pairs = [_][2][]const u8{ .{ "kOnMessage", "message" }, .{ "kOnMessageError", "messageerror" } };
    for (pairs) |pair| {
        const bound = try node_shared.call_method(rt, on_message, "bind", &.{ made, node_shared.text_value(rt, pair[1]) });
        try set_keyed(rt, state, made, pair[0], bound);
    }
    for (pairs) |pair| {
        const bound = try get_keyed(rt, state, made, pair[0]);
        _ = try node_shared.call_method(rt, handle, "on", &.{ node_shared.text_value(rt, pair[1]), bound });
    }
    return made;
}

//
// onMessageEvent(type, data): this.dispatchEvent(new MessageEvent(type, { data })).
//
pub fn on_message_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "data", argument(call, 1), attribute.default_data);
    const message_event = try node_shared.state_get(rt, state, "MessageEvent");
    const event = try function.construct(rt, message_event, &.{ argument(call, 0), options }, message_event);
    _ = try node_shared.call_method(rt, call.this, "dispatchEvent", &.{event});
    return undefined_value;
}

//
// Throws ERR_INVALID_THIS naming BroadcastChannel unless this[kType] is
// 'BroadcastChannel', as io.js's isBroadcastChannel reads it with `?.`.
//
pub fn check_broadcast_channel(rt: *Runtime, state: Value, this: Value) Thrown!void {
    if (!value_module.is_nullish(this)) {
        const kind = try get_keyed(rt, state, this, "kType");
        if (is_text(rt, kind, "BroadcastChannel")) {
            return;
        }
    }
    const invalid = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
    return node_shared.throw_node_error(rt, invalid, &.{node_shared.text_value(rt, "BroadcastChannel")});
}

//
// The name getter: the name the channel was made with.
//
pub fn broadcast_name(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_broadcast_channel(rt, state, call.this);
    return get_keyed(rt, state, call.this, "kName");
}

//
// close(): takes the channel's listeners off its port, closes the port and forgets it;
// closing again does nothing.
//
pub fn broadcast_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_broadcast_channel(rt, state, call.this);
    const handle = try get_keyed(rt, state, call.this, "kHandle");
    if (handle == undefined_value) {
        return undefined_value;
    }
    const pairs = [_][2][]const u8{ .{ "kOnMessage", "message" }, .{ "kOnMessageError", "messageerror" } };
    for (pairs) |pair| {
        const bound = try get_keyed(rt, state, call.this, pair[0]);
        _ = try node_shared.call_method(rt, handle, "off", &.{ node_shared.text_value(rt, pair[1]), bound });
    }
    for (pairs) |pair| {
        try set_keyed(rt, state, call.this, pair[0], undefined_value);
    }
    _ = try node_shared.call_method(rt, handle, "close", &.{});
    try set_keyed(rt, state, call.this, "kHandle", undefined_value);
    return undefined_value;
}

//
// postMessage(message): throws ERR_MISSING_ARGS with no argument and an
// InvalidStateError DOMException once closed, then posts through the port, throwing a
// DOMException when the port could not post.
//
pub fn broadcast_post_message(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_broadcast_channel(rt, state, call.this);
    if (call.arguments.len == 0) {
        const missing = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        return node_shared.throw_node_error(rt, missing, &.{node_shared.text_value(rt, "message")});
    }
    const handle = try get_keyed(rt, state, call.this, "kHandle");
    const dom_exception = try node_shared.state_get(rt, state, "DOMException");
    if (handle == undefined_value) {
        const message = node_shared.text_value(rt, "BroadcastChannel is closed.");
        return node_shared.throw_node_error(rt, dom_exception, &.{ message, node_shared.text_value(rt, "InvalidStateError") });
    }
    const posted = try node_shared.call_method(rt, handle, "postMessage", &.{argument(call, 0)});
    if (posted == undefined_value) {
        return node_shared.throw_node_error(rt, dom_exception, &.{node_shared.text_value(rt, "Message could not be posted.")});
    }
    return undefined_value;
}

//
// ref() and unref(): reference or unreference the channel's port while it has one, and
// return the channel.
//
pub fn broadcast_set_referenced(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_broadcast_channel(rt, state, call.this);
    const handle = try get_keyed(rt, state, call.this, "kHandle");
    if (conversions.to_boolean(handle)) {
        _ = try node_shared.call_method(rt, handle, name, &.{});
    }
    return call.this;
}

//
// ref(): the channel keeps the event loop alive.
//
pub fn broadcast_ref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return broadcast_set_referenced(rt, call, "ref");
}

//
// unref(): the channel no longer keeps the event loop alive.
//
pub fn broadcast_unref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return broadcast_set_referenced(rt, call, "unref");
}

//
// The runtime's message hook, which the event loop calls: 0 starts a pass over the
// ports in the order they were made, as libuv walks its async handles; 1 delivers the
// next message of the pass and returns true, or false once the pass is done; 2 starts
// a pass over the ports closing, last closed first; 3 runs the next close callback
// and returns true, or false once none is left.
//
pub fn message_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const phase = value_module.to_number_unchecked(argument(call, 0));
    if (phase == 0) {
        const port_list = try node_shared.state_get(rt, state, "portList");
        node_shared.state_set(rt, state, "pass", try node_shared.array_copy(rt, port_list));
        node_shared.state_set(rt, state, "cursor", value_module.from_number(0));
        node_shared.state_set(rt, state, "current", undefined_value);
        return value_module.false_value;
    }
    if (phase == 1) {
        return value_module.from_boolean(try step_messages(rt, state));
    }
    if (phase == 2) {
        const closing = try node_shared.state_get(rt, state, "closingList");
        const batch = node_shared.make_array(rt);
        var left = try node_shared.array_length(rt, closing);
        while (left > 0) : (left -= 1) {
            _ = try node_shared.array_push(rt, batch, try node_shared.array_at(rt, closing, left - 1));
        }
        node_shared.state_set(rt, state, "closeBatch", batch);
        node_shared.state_set(rt, state, "closingList", node_shared.make_array(rt));
        return value_module.false_value;
    }
    assert(phase == 3);
    return value_module.from_boolean(try step_closes(rt, state));
}

//
// Delivers the next message of the pass, as node's MessagePort::OnMessage: a port whose
// async handle was triggered gives its queued messages one at a time while it
// receives, and the close message closes it even when it does not. Returns false when
// the pass has no more.
//
pub fn step_messages(rt: *Runtime, state: Value) Thrown!bool {
    while (true) {
        const current = try node_shared.state_get(rt, state, "current");
        if (current == undefined_value) {
            const pass = try node_shared.state_get(rt, state, "pass");
            const cursor = value_module.to_number_unchecked(try node_shared.state_get(rt, state, "cursor"));
            const at: u64 = @intFromFloat(cursor);
            if (at >= try node_shared.array_length(rt, pass)) {
                return false;
            }
            node_shared.state_set(rt, state, "cursor", value_module.from_number(cursor + 1));
            const port = try node_shared.array_at(rt, pass, at);
            const record = try record_of(rt, state, port);
            if (try status_of(rt, record) == status_open and try flag_of(rt, record, "pending")) {
                try node_shared.set_property(rt, record, "pending", value_module.false_value);
                try update_counts(rt, state);
                node_shared.state_set(rt, state, "current", record);
            }
            continue;
        }
        const message = try receive_message(rt, state, current);
        if (message == undefined_value) {
            node_shared.state_set(rt, state, "current", undefined_value);
            continue;
        }
        emit_message(rt, state, current, message) catch |thrown| {
            node_shared.state_set(rt, state, "current", undefined_value);
            try trigger_async(rt, state, current);
            return thrown;
        };
        return true;
    }
}

//
// node's MessagePort::ReceiveMessage for a port being processed: the data of the next
// message, or undefined when the port is closing, has none, or does not receive and
// the next is not the close message, which closes the port instead.
//
pub fn receive_message(rt: *Runtime, state: Value, record: Value) Thrown!Value {
    if (try status_of(rt, record) != status_open) {
        return undefined_value;
    }
    const queue = try node_shared.property(rt, record, "queue");
    if (try node_shared.array_length(rt, queue) == 0) {
        return undefined_value;
    }
    const close_message = try node_shared.state_get(rt, state, "closeMessage");
    const front = try node_shared.array_at(rt, queue, 0);
    if (!try flag_of(rt, record, "receiving") and front != close_message) {
        return undefined_value;
    }
    _ = try node_shared.array_remove_at(rt, queue, 0);
    if (front == close_message) {
        try begin_close(rt, state, record);
        return undefined_value;
    }
    return node_shared.property(rt, front, "data");
}

//
// node's per-context emitMessage(data, ports, type) for a 'message': through
// this[kHybridDispatch] with kCurrentlyReceivingPorts set while it runs, or, when the
// port has no such function, by calling a function onmessage with a plain message
// event.
//
pub fn emit_message(rt: *Runtime, state: Value, record: Value, data: Value) Thrown!void {
    const port = try node_shared.property(rt, record, "port");
    const type_text = node_shared.text_value(rt, "message");
    const dispatch = try get_keyed(rt, state, port, "kHybridDispatch");
    if (node_shared.is_function_value(rt, dispatch)) {
        try set_keyed(rt, state, port, "kCurrentlyReceivingPorts", undefined_value);
        const result = function.call(rt, dispatch, port, &.{ data, type_text, undefined_value });
        try set_keyed(rt, state, port, "kCurrentlyReceivingPorts", undefined_value);
        _ = try result;
        return;
    }
    const event = object.create_plain_object(rt);
    node_shared.define_data(rt, event, "data", data, attribute.default_data);
    node_shared.define_data(rt, event, "target", port, attribute.default_data);
    node_shared.define_data(rt, event, "type", type_text, attribute.default_data);
    node_shared.define_data(rt, event, "ports", node_shared.make_array(rt), attribute.default_data);
    const handler = try node_shared.property(rt, port, "onmessage");
    if (node_shared.is_function_value(rt, handler)) {
        _ = try function.call(rt, handler, port, &.{event});
    }
}

//
// Runs the next close callback of the close pass, as libuv's closing handles and
// node's HandleWrap::OnClose: the port is closed, leaves its group, which sends the
// close message, and dispatches io.js's MessagePortCloseEvent. Returns false when
// none is left.
//
pub fn step_closes(rt: *Runtime, state: Value) Thrown!bool {
    const batch = try node_shared.state_get(rt, state, "closeBatch");
    if (try node_shared.array_length(rt, batch) == 0) {
        return false;
    }
    const record = try node_shared.array_remove_at(rt, batch, 0);
    try node_shared.set_property(rt, record, "status", value_module.from_number(status_closed));
    const port = try node_shared.property(rt, record, "port");
    const port_list = try node_shared.state_get(rt, state, "portList");
    const length = try node_shared.array_length(rt, port_list);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        if (try node_shared.array_at(rt, port_list, index) == port) {
            _ = try node_shared.array_remove_at(rt, port_list, index);
            break;
        }
    }
    try disentangle(rt, state, record);
    try update_counts(rt, state);
    const close_event = try node_shared.state_get(rt, state, "MessagePortCloseEvent");
    const event = try function.construct(rt, close_event, &.{}, close_event);
    _ = try node_shared.call_method(rt, port, "dispatchEvent", &.{event});
    return true;
}

//
// markAsUncloneable(obj): io.js's, which clears kCloneable from the object's transfer
// mode, kept on node's transfer_mode_private_symbol; jsn keeps the mark in the
// runtime's WeakSet of uncloneable objects, which node-clone.zig reads, so cloning the
// object with structuredClone or postMessage throws node's DataCloneError. A primitive
// is left alone.
//
pub fn mark_as_uncloneable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const obj = argument(call, 0);
    if (!value_module.is_object(obj)) {
        return node_shared.finish_construct(made, undefined_value);
    }
    _ = try node_shared.call_marked(rt, .uncloneable, "add", obj);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Throws node's C++ ERR_INVALID_ARG_TYPE for a `port` argument that is no MessagePort.
//
pub fn throw_not_a_port(rt: *Runtime) Thrown {
    return node_crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"port\" argument must be a MessagePort instance");
}

//
// moveMessagePortToContext(port, contextifiedSandbox): node's C++ MessagePort::MoveToContext.
// Its checks come in node's order: a `port` that is no MessagePort throws
// ERR_INVALID_ARG_TYPE, a port that is closing or closed throws
// ERR_CLOSED_MESSAGE_PORT, and a second argument that is not a contextified sandbox
// throws ERR_INVALID_ARG_TYPE "Invalid context argument". Departure: jsn has no
// node:vm, which runs source text and so is left out, so no value is a contextified
// sandbox and a call that passes the first two checks always throws that last error,
// as node does for an object that is no context.
//
pub fn move_message_port_to_context(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try record_of(rt, state, argument(call, 0));
    if (record == undefined_value) {
        return throw_not_a_port(rt);
    }
    if (try status_of(rt, record) != status_open) {
        return node_crypto.throw_coded_error(rt, "Error", "ERR_CLOSED_MESSAGE_PORT", "Cannot send data on closed MessagePort");
    }
    return node_crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid context argument");
}

//
// receiveMessageOnPort(port): io.js's, which calls the C++ receiveMessageOnPort on
// port?.[kHandle] ?? port, so a BroadcastChannel gives its own port's messages, and
// returns undefined for no message and { message } otherwise.
//
pub fn receive_message_on_port(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const port = argument(call, 0);
    var handle = undefined_value;
    if (value_module.is_object(port)) {
        handle = try get_keyed(rt, state, port, "kHandle");
    }
    if (value_module.is_nullish(handle)) {
        handle = port;
    }
    const message = try receive_message_now(rt, state, handle);
    if (message == value_module.empty_value) {
        return node_shared.finish_construct(made, undefined_value);
    }
    const result = object.create_plain_object(rt);
    node_shared.define_data(rt, result, "message", message, attribute.default_data);
    return node_shared.finish_construct(made, result);
}

//
// node's C++ MessagePort::ReceiveMessage binding: throws ERR_INVALID_ARG_TYPE for a
// value that is no MessagePort, gives no message (the empty value, node's
// no_message_symbol) for a port whose handle has closed, and otherwise takes the next
// message off the port's queue with kForceReadMessages, so a port that is not receiving
// or is closing still gives it. The close message closes the port and gives no message.
//
pub fn receive_message_now(rt: *Runtime, state: Value, handle: Value) Thrown!Value {
    const record = try record_of(rt, state, handle);
    if (record == undefined_value) {
        return throw_not_a_port(rt);
    }
    if (try status_of(rt, record) == status_closed) {
        return value_module.empty_value;
    }
    const queue = try node_shared.property(rt, record, "queue");
    if (try node_shared.array_length(rt, queue) == 0) {
        return value_module.empty_value;
    }
    const front = try node_shared.array_remove_at(rt, queue, 0);
    const close_message = try node_shared.state_get(rt, state, "closeMessage");
    if (front == close_message) {
        try begin_close(rt, state, record);
        return value_module.empty_value;
    }
    return node_shared.property(rt, front, "data");
}

test {
    _ = @import("node-messaging.test.zig");
}
