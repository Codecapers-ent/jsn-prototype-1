//
// undici's lib/web/websocket/events.js, as node v26.15.0 bundles it (deps/undici, version
// 8.14.1): MessageEvent, CloseEvent and ErrorEvent, the MessageEventInit, CloseEventInit and
// ErrorEventInit dictionary converters they use, and createFastMessageEvent, which node's
// lib/internal/worker/io.js uses for a port's 'message' events. Each function keeps undici's
// checks, conversions and messages in undici's order.
//
// How the JavaScript maps here:
//
// - Each class's #eventInit private field is a WeakMap of its own in the state, so
//   webidl.is.MessageEvent, webidl.is.CloseEvent and webidl.is.ErrorEvent, which test
//   `#eventInit in arg`, ask that class's map.
// - The classes extend node's Event, which node:internal/globals/event-target makes; that
//   module calls create_classes with its state, which holds Event, and keeps the classes in
//   it under their names.
// - webidl.dictionaryConverter sorts its members by key and converts each in that order;
//   each *_init function below is that converter with its members written out sorted.
// - webidl.is.MessagePort is MakeTypeAssertion(MessagePort): OrdinaryHasInstance of the
//   MessagePort global, which undici reads when its bundle runs. jsn reads the global when
//   a source or port is converted, since node:worker_threads' MessagePort may be evaluated
//   after this module; a program with no MessagePort global holds no MessagePort, so the
//   check is false.
//
// Departure: MessageEvent.prototype.initMessageEvent is left out, as CLAUDE.md leaves legacy
// features out; docs/scope.md lists it.
//
// docs/event-target.md explains how these classes fit node's Event.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_shared = @import("node-shared.zig");
const node_webidl = @import("node-webidl.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const MessageText = @import("../errors.zig").MessageText;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const false_value = value_module.false_value;

//
// Makes MessageEvent, CloseEvent and ErrorEvent in events.js's order, extending the state's
// Event, with createFastMessageEvent and kConstruct, keeping each in the state under its
// name.
//
pub fn create_classes(rt: *Runtime, state: Value) Thrown!void {
    const event = try node_shared.state_get(rt, state, "Event");
    assert(value_module.is_object(event));
    // const { kConstruct } = require('../../core/symbols'), Symbol('constructable').
    node_shared.state_set(rt, state, "kConstruct", symbol.create_symbol(rt, node_shared.text_value(rt, "constructable")));
    node_shared.state_set(rt, state, "messageEventInits", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "closeEventInits", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "errorEventInits", try node_shared.make_weak_map(rt));
    const event_prototype = try node_shared.property(rt, event, "prototype");

    const message_prototype = object.create_object(rt, event_prototype);
    const message = node_shared.create_class(rt, message_event_constructor, "MessageEvent", 1, message_prototype, event, state);
    node_shared.define_accessor_on(rt, message_prototype, "data", message_event_data, null, state, true);
    node_shared.define_accessor_on(rt, message_prototype, "origin", message_event_origin, null, state, true);
    node_shared.define_accessor_on(rt, message_prototype, "lastEventId", message_event_last_event_id, null, state, true);
    node_shared.define_accessor_on(rt, message_prototype, "source", message_event_source, null, state, true);
    node_shared.define_accessor_on(rt, message_prototype, "ports", message_event_ports, null, state, true);
    node_shared.define_tag(rt, message_prototype, "MessageEvent");
    node_shared.state_set(rt, state, "MessageEvent", message);
    // createFastMessageEvent = (type, init) => { ... }, from the class's static block.
    const fast = define.create_function(rt, create_fast_message_event, node_shared.text_value(rt, "createFastMessageEvent"), 2);
    define.slots_of(fast)[0] = state;
    node_shared.state_set(rt, state, "createFastMessageEvent", fast);

    const close_prototype = object.create_object(rt, event_prototype);
    const close = node_shared.create_class(rt, close_event_constructor, "CloseEvent", 1, close_prototype, event, state);
    node_shared.define_accessor_on(rt, close_prototype, "wasClean", close_event_was_clean, null, state, true);
    node_shared.define_accessor_on(rt, close_prototype, "code", close_event_code, null, state, true);
    node_shared.define_accessor_on(rt, close_prototype, "reason", close_event_reason, null, state, true);
    node_shared.define_tag(rt, close_prototype, "CloseEvent");
    node_shared.state_set(rt, state, "CloseEvent", close);

    const error_prototype = object.create_object(rt, event_prototype);
    const error_class = node_shared.create_class(rt, error_event_constructor, "ErrorEvent", 2, error_prototype, event, state);
    node_shared.define_accessor_on(rt, error_prototype, "message", error_event_message, null, state, true);
    node_shared.define_accessor_on(rt, error_prototype, "filename", error_event_filename, null, state, true);
    node_shared.define_accessor_on(rt, error_prototype, "lineno", error_event_lineno, null, state, true);
    node_shared.define_accessor_on(rt, error_prototype, "colno", error_event_colno, null, state, true);
    node_shared.define_accessor_on(rt, error_prototype, "error", error_event_error, null, state, true);
    node_shared.define_tag(rt, error_prototype, "ErrorEvent");
    node_shared.state_set(rt, state, "ErrorEvent", error_class);
}

// ---------------------------------------------------------------------------------------
// MessageEvent
// ---------------------------------------------------------------------------------------

//
// constructor(type, eventInitDict = {}): for kConstruct, super(arguments[1], arguments[2])
// and markAsUncloneable alone; otherwise the argument count, type as a DOMString,
// eventInitDict through MessageEventInit, super(type, eventInitDict), then this.#eventInit
// and markAsUncloneable.
//
pub fn message_event_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "MessageEvent");
    const state = node_shared.state_of(call);
    const event = try node_shared.state_get(rt, state, "Event");
    var type_value = argument(call, 0);
    var init = argument(call, 1);
    if (init == undefined_value) {
        init = object.create_plain_object(rt);
    }
    if (type_value == try node_shared.state_get(rt, state, "kConstruct")) {
        const made = try function.construct(rt, event, &.{ argument(call, 1), argument(call, 2) }, call.new_target);
        try node_fetch_headers.mark_uncloneable(rt, made);
        return made;
    }
    const prefix = "MessageEvent constructor";
    try node_webidl.argument_length_check(rt, call.arguments.len, 1, prefix);
    type_value = try node_webidl.dom_string(rt, type_value, prefix, "type");
    init = try message_event_init(rt, init, prefix, "eventInitDict");
    const made = try function.construct(rt, event, &.{ type_value, init }, call.new_target);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "messageEventInits"), "set", &.{ made, init });
    try node_fetch_headers.mark_uncloneable(rt, made);
    return made;
}

//
// createFastMessageEvent(type, init): new MessageEvent(kConstruct, type, init), then
// #eventInit = init with data, origin, lastEventId, source and ports set by ??= to their
// defaults.
//
pub fn create_fast_message_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const class = try node_shared.state_get(rt, state, "MessageEvent");
    const init = argument(call, 1);
    const made = try function.construct(rt, class, &.{ try node_shared.state_get(rt, state, "kConstruct"), argument(call, 0), init }, class);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "messageEventInits"), "set", &.{ made, init });
    try default_member(rt, init, "data", null_value);
    try default_member(rt, init, "origin", node_shared.text_value(rt, ""));
    try default_member(rt, init, "lastEventId", node_shared.text_value(rt, ""));
    try default_member(rt, init, "source", null_value);
    if (value_module.is_nullish(try node_shared.property(rt, init, "ports"))) {
        try node_shared.set_property(rt, init, "ports", node_shared.make_array(rt));
    }
    return made;
}

//
// init[name] ??= value.
//
pub fn default_member(rt: *Runtime, init: Value, name: []const u8, value: Value) Thrown!void {
    if (value_module.is_nullish(try node_shared.property(rt, init, name))) {
        try node_shared.set_property(rt, init, name, value);
    }
}

//
// webidl.brandCheck(this, is) for the class whose #eventInit map the state holds under
// `map_name`, returning this.#eventInit: a TypeError "Illegal invocation" with code
// ERR_INVALID_THIS when `this` has none.
//
pub fn event_init(rt: *Runtime, call: *const NativeCall, map_name: []const u8) Thrown!Value {
    const map = try node_shared.state_get(rt, node_shared.state_of(call), map_name);
    if (value_module.is_object(call.this)) {
        if (conversions.to_boolean(try node_shared.call_weak_map(rt, map, "has", &.{call.this}))) {
            return node_shared.call_weak_map(rt, map, "get", &.{call.this});
        }
    }
    return node_webidl.throw_illegal_invocation(rt);
}

//
// get data().
//
pub fn message_event_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "messageEventInits"), "data");
}

//
// get origin().
//
pub fn message_event_origin(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "messageEventInits"), "origin");
}

//
// get lastEventId().
//
pub fn message_event_last_event_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "messageEventInits"), "lastEventId");
}

//
// get source().
//
pub fn message_event_source(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "messageEventInits"), "source");
}

//
// get ports(): this.#eventInit.ports, frozen with Object.freeze the first time it is read
// unfrozen.
//
pub fn message_event_ports(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const init = try event_init(rt, call, "messageEventInits");
    const object_class = runtime_state.intrinsic(rt, .object_constructor);
    const frozen = try node_shared.call_method(rt, object_class, "isFrozen", &.{try node_shared.property(rt, init, "ports")});
    if (!conversions.to_boolean(frozen)) {
        _ = try node_shared.call_method(rt, object_class, "freeze", &.{try node_shared.property(rt, init, "ports")});
    }
    return node_shared.property(rt, init, "ports");
}

// ---------------------------------------------------------------------------------------
// CloseEvent
// ---------------------------------------------------------------------------------------

//
// constructor(type, eventInitDict = {}): the argument count, type as a DOMString,
// eventInitDict through CloseEventInit (called with no prefix or argument), super(type,
// eventInitDict), then this.#eventInit and markAsUncloneable.
//
pub fn close_event_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "CloseEvent");
    const state = node_shared.state_of(call);
    const event = try node_shared.state_get(rt, state, "Event");
    var init = argument(call, 1);
    if (init == undefined_value) {
        init = object.create_plain_object(rt);
    }
    const prefix = "CloseEvent constructor";
    try node_webidl.argument_length_check(rt, call.arguments.len, 1, prefix);
    const type_value = try node_webidl.dom_string(rt, argument(call, 0), prefix, "type");
    init = try close_event_init(rt, init);
    const made = try function.construct(rt, event, &.{ type_value, init }, call.new_target);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "closeEventInits"), "set", &.{ made, init });
    try node_fetch_headers.mark_uncloneable(rt, made);
    return made;
}

//
// get wasClean().
//
pub fn close_event_was_clean(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "closeEventInits"), "wasClean");
}

//
// get code().
//
pub fn close_event_code(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "closeEventInits"), "code");
}

//
// get reason().
//
pub fn close_event_reason(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "closeEventInits"), "reason");
}

// ---------------------------------------------------------------------------------------
// ErrorEvent
// ---------------------------------------------------------------------------------------

//
// constructor(type, eventInitDict): the argument count, super(type, eventInitDict) with the
// arguments as given, markAsUncloneable, type as a DOMString, then this.#eventInit from
// ErrorEventInit(eventInitDict ?? {}), called with no prefix or argument.
//
pub fn error_event_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ErrorEvent");
    const state = node_shared.state_of(call);
    const event = try node_shared.state_get(rt, state, "Event");
    const prefix = "ErrorEvent constructor";
    try node_webidl.argument_length_check(rt, call.arguments.len, 1, prefix);
    const made = try function.construct(rt, event, &.{ argument(call, 0), argument(call, 1) }, call.new_target);
    try node_fetch_headers.mark_uncloneable(rt, made);
    _ = try node_webidl.dom_string(rt, argument(call, 0), prefix, "type");
    var given = argument(call, 1);
    if (value_module.is_nullish(given)) {
        given = object.create_plain_object(rt);
    }
    const init = try error_event_init(rt, given);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "errorEventInits"), "set", &.{ made, init });
    return made;
}

//
// get message().
//
pub fn error_event_message(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "errorEventInits"), "message");
}

//
// get filename().
//
pub fn error_event_filename(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "errorEventInits"), "filename");
}

//
// get lineno().
//
pub fn error_event_lineno(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "errorEventInits"), "lineno");
}

//
// get colno().
//
pub fn error_event_colno(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "errorEventInits"), "colno");
}

//
// get error().
//
pub fn error_event_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try event_init(rt, call, "errorEventInits"), "error");
}

// ---------------------------------------------------------------------------------------
// The dictionary converters
// ---------------------------------------------------------------------------------------

//
// One step of webidl.dictionaryConverter for a member with a default value: dictionary?.[key],
// the default when it is undefined, then the converted value on dict.
//
pub fn member_or_default(rt: *Runtime, dictionary: Value, key: []const u8, default_value: Value) Thrown!Value {
    const value = try node_webidl.member(rt, dictionary, key);
    if (value == undefined_value) {
        return default_value;
    }
    return value;
}

//
// `${argument}.${key}`, the name a member's converter is given.
//
pub fn member_name(buffer: []u8, argument_name: []const u8, key: []const u8) []const u8 {
    return std.fmt.bufPrint(buffer, "{s}.{s}", .{ argument_name, key }) catch unreachable;
}

//
// eventInit's three members, which every dictionary below starts with, in sorted order:
// bubbles, cancelable and composed through webidl.converters.boolean, each false by
// default.
//
pub fn convert_event_init(rt: *Runtime, dictionary: Value, dict: Value, key: []const u8) Thrown!void {
    const value = try member_or_default(rt, dictionary, key, false_value);
    try node_shared.set_property(rt, dict, key, value_module.from_boolean(conversions.to_boolean(value)));
}

//
// webidl.converters.MessageEventInit(dictionary, prefix, argument), its members sorted:
// bubbles, cancelable, composed, data (any, null), lastEventId (DOMString, ''), origin
// (USVString, ''), ports (sequence<MessagePort>, []) and source (MessagePort or null, null).
//
pub fn message_event_init(rt: *Runtime, dictionary: Value, prefix: []const u8, argument_name: []const u8) Thrown!Value {
    try node_webidl.check_dictionary(rt, dictionary, prefix);
    const dict = object.create_plain_object(rt);
    var buffer: [64]u8 = undefined;
    try convert_event_init(rt, dictionary, dict, "bubbles");
    try convert_event_init(rt, dictionary, dict, "cancelable");
    try convert_event_init(rt, dictionary, dict, "composed");
    try node_shared.set_property(rt, dict, "data", try member_or_default(rt, dictionary, "data", null_value));
    const last = try member_or_default(rt, dictionary, "lastEventId", node_shared.text_value(rt, ""));
    try node_shared.set_property(rt, dict, "lastEventId", try node_webidl.dom_string(rt, last, prefix, member_name(&buffer, argument_name, "lastEventId")));
    const origin = try member_or_default(rt, dictionary, "origin", node_shared.text_value(rt, ""));
    try node_shared.set_property(rt, dict, "origin", try node_webidl.usv_string(rt, origin));
    const ports = try member_or_default(rt, dictionary, "ports", node_shared.make_array(rt));
    try node_shared.set_property(rt, dict, "ports", try node_webidl.sequence(rt, ports, prefix, member_name(&buffer, argument_name, "ports"), null, message_port_converter));
    const source = try member_or_default(rt, dictionary, "source", null_value);
    var converted = source;
    if (source != null_value) {
        converted = try message_port_converter(rt, source, prefix, member_name(&buffer, argument_name, "source"));
    }
    try node_shared.set_property(rt, dict, "source", converted);
    return dict;
}

//
// webidl.converters.MessagePort, webidl.interfaceConverter(webidl.is.MessagePort,
// 'MessagePort'): the value itself when it is a MessagePort, otherwise undici's TypeError.
//
pub fn message_port_converter(rt: *Runtime, value: Value, prefix: []const u8, argument_name: []const u8) Thrown!Value {
    if (try is_message_port(rt, value)) {
        return value;
    }
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    node_webidl.add(rt, &message, "Expected ");
    node_webidl.add(rt, &message, argument_name);
    node_webidl.add(rt, &message, " (\"");
    try node_webidl.add_stringified(rt, &message, value);
    node_webidl.add(rt, &message, "\") to be an instance of MessagePort.");
    return node_webidl.exception(rt, prefix, &message);
}

//
// webidl.is.MessagePort(value): FunctionPrototypeSymbolHasInstance(MessagePort, value).
//
pub fn is_message_port(rt: *Runtime, value: Value) Thrown!bool {
    const global = runtime_state.intrinsic(rt, .global_object);
    const port_class = try object.get_property(rt, global, define.key_of(rt, "MessagePort"));
    return operators.ordinary_has_instance(rt, port_class, value);
}

//
// webidl.converters.CloseEventInit(dictionary), called with no prefix or argument, its
// members sorted: bubbles, cancelable, code (unsigned short, 0), composed, reason
// (USVString, '') and wasClean (boolean, false).
//
pub fn close_event_init(rt: *Runtime, dictionary: Value) Thrown!Value {
    try node_webidl.check_dictionary(rt, dictionary, "undefined");
    const dict = object.create_plain_object(rt);
    try convert_event_init(rt, dictionary, dict, "bubbles");
    try convert_event_init(rt, dictionary, dict, "cancelable");
    const code = try member_or_default(rt, dictionary, "code", value_module.from_number(0));
    try node_shared.set_property(rt, dict, "code", value_module.from_number(try node_webidl.unsigned_short(rt, code)));
    try convert_event_init(rt, dictionary, dict, "composed");
    const reason = try member_or_default(rt, dictionary, "reason", node_shared.text_value(rt, ""));
    try node_shared.set_property(rt, dict, "reason", try node_webidl.usv_string(rt, reason));
    try convert_event_init(rt, dictionary, dict, "wasClean");
    return dict;
}

//
// webidl.converters.ErrorEventInit(dictionary), called with no prefix or argument, its
// members sorted: bubbles, cancelable, colno (unsigned long, 0), composed, error (any, no
// default, so set only when given), filename (USVString, ''), lineno (unsigned long, 0) and
// message (DOMString, '').
//
pub fn error_event_init(rt: *Runtime, dictionary: Value) Thrown!Value {
    try node_webidl.check_dictionary(rt, dictionary, "undefined");
    const dict = object.create_plain_object(rt);
    try convert_event_init(rt, dictionary, dict, "bubbles");
    try convert_event_init(rt, dictionary, dict, "cancelable");
    const colno = try member_or_default(rt, dictionary, "colno", value_module.from_number(0));
    try node_shared.set_property(rt, dict, "colno", value_module.from_number(try node_webidl.convert_to_int(rt, colno, 32, false)));
    try convert_event_init(rt, dictionary, dict, "composed");
    const err = try node_webidl.member(rt, dictionary, "error");
    if (err != undefined_value) {
        try node_shared.set_property(rt, dict, "error", err);
    }
    const filename = try member_or_default(rt, dictionary, "filename", node_shared.text_value(rt, ""));
    try node_shared.set_property(rt, dict, "filename", try node_webidl.usv_string(rt, filename));
    const lineno = try member_or_default(rt, dictionary, "lineno", value_module.from_number(0));
    try node_shared.set_property(rt, dict, "lineno", value_module.from_number(try node_webidl.convert_to_int(rt, lineno, 32, false)));
    const message = try member_or_default(rt, dictionary, "message", node_shared.text_value(rt, ""));
    try node_shared.set_property(rt, dict, "message", try node_webidl.dom_string(rt, message, "undefined", "undefined.message"));
    return dict;
}

test {
    _ = @import("node-undici-websocket-events.test.zig");
}
