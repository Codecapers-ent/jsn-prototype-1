//
// undici's lib/web/websocket/websocket.js, constants.js and util.js, as node v26.15.0 bundles
// them (deps/undici, version 8.14.1): the WebSocket class node gives as a global and from
// node:http. Each method keeps undici's checks, conversions, order and messages. A WebSocket's
// private fields (#handler, #url, #binaryType, #parser, #sendQueue, #events, #bufferedAmount,
// #protocol, #extensions and #refed) are a record in a WeakMap only this module reaches, as
// the other undici classes keep theirs; the handler is a plain object, as undici's is.
// node-websocket-connection.zig is connection.js, and node-websocket-receiver.zig is
// receiver.js, permessage-deflate.js, sender.js and frame.js. docs/fetch.md explains how the
// undici translations fit together.
//
const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_buffer = @import("node-buffer.zig");
const node_fetch_data_url = @import("node-fetch-data-url.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_fetch_index = @import("node-fetch-index.zig");
const fb = @import("node-fetch-body.zig");
const node_fetch_formdata = @import("node-fetch-formdata.zig");
const node_shared = @import("node-shared.zig");
const node_undici_request = @import("node-undici-request.zig");
const node_webidl = @import("node-webidl.zig");
const connection = @import("node-websocket-connection.zig");
const receiver = @import("node-websocket-receiver.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");

const attribute = property_table.attribute;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// constants.js's uid, the GUID RFC 6455 appends to the key for Sec-WebSocket-Accept.
//
pub const uid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

//
// constants.js's states.
//
pub const states = struct {
    pub const connecting: f64 = 0;
    pub const open: f64 = 1;
    pub const closing: f64 = 2;
    pub const closed: f64 = 3;
};

//
// constants.js's sentCloseFrameState.
//
pub const sent_close_frame_state = struct {
    pub const sent: f64 = 1;
    pub const received: f64 = 2;
};

//
// constants.js's opcodes.
//
pub const opcodes = struct {
    pub const continuation: u8 = 0x0;
    pub const text: u8 = 0x1;
    pub const binary: u8 = 0x2;
    pub const close: u8 = 0x8;
    pub const ping: u8 = 0x9;
    pub const pong: u8 = 0xA;
};

//
// constants.js's maxUnsigned16Bit.
//
pub const max_unsigned_16_bit: usize = 65535;

//
// constants.js's sendHints.
//
pub const send_hints = struct {
    pub const text: f64 = 1;
    pub const typed_array: f64 = 2;
    pub const array_buffer: f64 = 3;
    pub const blob: f64 = 4;
};

//
// Makes the WebSocket class over the fetch module's state, which must already hold what
// fetching needs, and returns it.
//
pub fn create_websocket_class(rt: *Runtime, state: Value) Thrown!Value {
    node_shared.state_set(rt, state, "websockets", try node_shared.make_weak_map(rt));
    try receiver.setup(rt, state);
    const event_target = try u.global(rt, "EventTarget");
    const class = try u.make_class(rt, state, construct_websocket, "WebSocket", 1, event_target);
    node_shared.state_set(rt, state, "WebSocket", class);
    const prototype = try u.get(rt, class, "prototype");
    const ref_key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.ref"));
    const unref_key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.unref"));
    define_symbol_method(rt, state, prototype, ref_key, websocket_ref);
    define_symbol_method(rt, state, prototype, unref_key, websocket_unref);
    node_shared.define_kept_method(rt, prototype, "close", websocket_close, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "send", websocket_send, 1, state, true, @src());
    node_shared.define_accessor_on(rt, prototype, "readyState", get_ready_state, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "bufferedAmount", get_buffered_amount, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "url", get_url, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "extensions", get_extensions, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "protocol", get_protocol, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "onopen", get_onopen, set_onopen, state, true);
    node_shared.define_accessor_on(rt, prototype, "onerror", get_onerror, set_onerror, state, true);
    node_shared.define_accessor_on(rt, prototype, "onclose", get_onclose, set_onclose, state, true);
    node_shared.define_accessor_on(rt, prototype, "onmessage", get_onmessage, set_onmessage, state, true);
    node_shared.define_accessor_on(rt, prototype, "binaryType", get_binary_type, set_binary_type, state, true);
    // WebSocket.CONNECTING = WebSocket.prototype.CONNECTING = states.CONNECTING, and so on,
    // with staticPropertyDescriptors: enumerable, not writable, not configurable.
    const names = [_][]const u8{ "CONNECTING", "OPEN", "CLOSING", "CLOSED" };
    for (names, 0..) |name, position| {
        const value = u.number(@floatFromInt(position));
        object.define_property_with_attributes(rt, prototype, define.key_of(rt, name), value, attribute.enumerable);
        object.define_property_with_attributes(rt, class, define.key_of(rt, name), value, attribute.enumerable);
    }
    define.define_string_tag(rt, prototype, "WebSocket");
    node_shared.state_set(rt, state, "websocketPing", node_shared.make_plain_function(rt, websocket_ping, "ping", 2, state));
    return class;
}

//
// A non-enumerable method keyed by a symbol (kNonEnumerableProperty).
//
fn define_symbol_method(rt: *Runtime, state: Value, prototype: Value, key: Value, comptime body: define.NativeBody) void {
    const made = define.create_function(rt, body, define.symbol_function_name(rt, key, ""), 0);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, prototype, key, made, attribute.writable | attribute.configurable);
}

//
// The private record of a WebSocket, or undefined for anything else (webidl.is.WebSocket is
// whether it has one).
//
pub fn record_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    if (!value_module.is_object(target)) return undefined_value;
    return node_shared.call_weak_map(rt, try fb.held(rt, state, "websockets"), "get", &.{target});
}

//
// webidl.brandCheck(this, webidl.is.WebSocket): the record, or the Illegal invocation
// TypeError.
//
fn brand_check(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const record = try record_of(rt, state, target);
    if (record == undefined_value) return node_webidl.throw_illegal_invocation(rt);
    return record;
}

//
// The handler of a WebSocket's record.
//
fn handler_of(rt: *Runtime, record: Value) Thrown!Value {
    return u.get(rt, record, "handler");
}

//
// new DOMException(message, name).
//
pub fn dom_exception(rt: *Runtime, message: Value, name: []const u8) Thrown!Value {
    const class = try u.global(rt, "DOMException");
    return function.construct(rt, class, &.{ message, u.text(rt, name) }, class);
}

//
// The constructor: webidl's checks and conversions, getURLRecord, the protocols' checks, then
// establishWebSocketConnection, as undici's constructor runs them.
//
pub fn construct_websocket(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "WebSocket");
    const event_target = try u.global(rt, "EventTarget");
    const self = try u.super_construct(rt, event_target, &.{}, call_info.new_target);
    const record = u.plain(rt);
    const events = u.plain(rt);
    for ([_][]const u8{ "open", "error", "close", "message" }) |name| {
        try u.put(rt, events, name, null_value);
    }
    try u.put(rt, record, "events", events);
    try u.put(rt, record, "bufferedAmount", u.number(0));
    try u.put(rt, record, "protocol", u.text(rt, ""));
    try u.put(rt, record, "extensions", u.text(rt, ""));
    try u.put(rt, record, "refed", true_value);
    try u.put(rt, record, "sendQueue", undefined_value);
    try u.put(rt, record, "parser", undefined_value);
    try u.put(rt, record, "handler", try make_handler(rt, state, self));
    _ = try node_shared.call_weak_map(rt, try fb.held(rt, state, "websockets"), "set", &.{ self, record });
    // webidl.util.markAsUncloneable(this): jsn's structured clone refuses a WebSocket, which
    // it does not know how to copy.
    const prefix = "WebSocket constructor";
    try node_webidl.argument_length_check(rt, call_info.arguments.len, 1, prefix);
    var protocols_argument = argument(call_info, 1);
    if (call_info.arguments.len < 2) protocols_argument = u.array(rt);
    const options = try convert_protocols_or_init(rt, state, protocols_argument, prefix);
    const url = try node_webidl.usv_string(rt, argument(call_info, 0));
    var protocols = try u.get(rt, options, "protocols");
    const settings = try fb.held(rt, state, "settingsObject");
    const base_url = try u.get(rt, settings, "baseUrl");
    const url_record = try get_url_record(rt, url, base_url);
    if (value_module.is_string(protocols)) {
        const list = u.array(rt);
        try u.push(rt, list, protocols);
        protocols = list;
    }
    const count = try u.length_of(rt, protocols);
    const lowered = try u.construct_global(rt, "Set", &.{});
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        _ = try u.call(rt, lowered, "add", &.{try u.call(rt, try u.at(rt, protocols, index), "toLowerCase", &.{})});
    }
    if (@as(f64, @floatFromInt(count)) != u.num(try u.get(rt, lowered, "size"))) {
        return u.throw_value(rt, try dom_exception(rt, u.text(rt, "Invalid Sec-WebSocket-Protocol value"), "SyntaxError"));
    }
    if (count > 0) {
        index = 0;
        while (index < count) : (index += 1) {
            if (!is_valid_subprotocol(rt, try u.at(rt, protocols, index))) {
                return u.throw_value(rt, try dom_exception(rt, u.text(rt, "Invalid Sec-WebSocket-Protocol value"), "SyntaxError"));
            }
        }
    }
    try u.put(rt, record, "url", try u.construct(rt, try fb.held(rt, state, "URL"), &.{try u.get(rt, url_record, "href")}));
    const handler = try handler_of(rt, record);
    try u.put(rt, handler, "controller", try connection.establish_websocket_connection(rt, state, url_record, protocols, settings, handler, options));
    try u.put(rt, handler, "readyState", u.number(states.connecting));
    try u.put(rt, record, "binaryType", u.text(rt, "blob"));
    return self;
}

//
// #handler: undici's object of callbacks and the connection's state.
//
fn make_handler(rt: *Runtime, state: Value, self: Value) Thrown!Value {
    const handler = u.plain(rt);
    try u.put(rt, handler, "onConnectionEstablished", fb.closure(rt, handler_on_connection_established, "onConnectionEstablished", 2, state, self));
    try u.put(rt, handler, "onMessage", fb.closure(rt, handler_on_message, "onMessage", 2, state, self));
    try u.put(rt, handler, "onParserError", fb.closure(rt, handler_on_parser_error, "onParserError", 1, state, self));
    try u.put(rt, handler, "onParserDrain", fb.closure(rt, handler_on_parser_drain, "onParserDrain", 0, state, self));
    try u.put(rt, handler, "onSocketData", fb.closure(rt, handler_on_socket_data, "onSocketData", 1, state, self));
    try u.put(rt, handler, "onSocketError", fb.closure(rt, handler_on_socket_error, "onSocketError", 1, state, self));
    try u.put(rt, handler, "onSocketClose", fb.closure(rt, handler_on_socket_close, "onSocketClose", 0, state, self));
    try u.put(rt, handler, "onPing", fb.closure(rt, handler_on_ping, "onPing", 1, state, self));
    try u.put(rt, handler, "onPong", fb.closure(rt, handler_on_pong, "onPong", 1, state, self));
    try u.put(rt, handler, "readyState", u.number(states.connecting));
    try u.put(rt, handler, "socket", null_value);
    try u.put(rt, handler, "closeState", try u.construct_global(rt, "Set", &.{}));
    try u.put(rt, handler, "controller", null_value);
    try u.put(rt, handler, "wasEverConnected", false_value);
    return handler;
}

fn self_record(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return u.get(rt, try record_of(rt, state, fb.context_of(call_info)), "handler");
}

fn handler_on_connection_established(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try on_connection_established(rt, node_shared.state_of(call_info), fb.context_of(call_info), argument(call_info, 0), argument(call_info, 1));
    return undefined_value;
}

fn handler_on_message(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try on_message(rt, node_shared.state_of(call_info), fb.context_of(call_info), argument(call_info, 0), argument(call_info, 1));
    return undefined_value;
}

//
// onParserError: (err) => failWebsocketConnection(this.#handler, null, err.message).
//
fn handler_on_parser_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const handler = try self_record(rt, call_info);
    try connection.fail_websocket_connection(rt, state, handler, null_value, try u.get(rt, argument(call_info, 0), "message"), undefined_value);
    return undefined_value;
}

//
// #onParserDrain: this.#handler.socket.resume().
//
fn handler_on_parser_drain(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const handler = try self_record(rt, call_info);
    _ = try u.call(rt, try u.get(rt, handler, "socket"), "resume", &.{});
    return undefined_value;
}

//
// onSocketData: (chunk) => { if (!this.#parser.write(chunk)) this.#handler.socket.pause() }.
//
fn handler_on_socket_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try record_of(rt, state, fb.context_of(call_info));
    const parser = try u.get(rt, record, "parser");
    if (!u.truthy(try u.call(rt, parser, "write", &.{argument(call_info, 0)}))) {
        _ = try u.call(rt, try u.get(rt, try handler_of(rt, record), "socket"), "pause", &.{});
    }
    return undefined_value;
}

//
// onSocketError: the ready state becomes CLOSING, the socketError channel hears the error,
// and the socket is destroyed.
//
fn handler_on_socket_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const handler = try self_record(rt, call_info);
    try u.put(rt, handler, "readyState", u.number(states.closing));
    if (try node_undici_request.subscribed(rt, state, "socketError")) {
        try node_undici_request.publish(rt, state, "socketError", argument(call_info, 0));
    }
    _ = try u.call(rt, try u.get(rt, handler, "socket"), "destroy", &.{});
    return undefined_value;
}

fn handler_on_socket_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try on_socket_close(rt, node_shared.state_of(call_info), fb.context_of(call_info));
    return undefined_value;
}

//
// onPing and onPong: the ping or pong channel hears { payload, websocket }.
//
fn publish_payload(rt: *Runtime, call_info: *const NativeCall, channel: []const u8) Thrown!Value {
    const state = node_shared.state_of(call_info);
    if (try node_undici_request.subscribed(rt, state, channel)) {
        const message = u.plain(rt);
        try u.put(rt, message, "payload", argument(call_info, 0));
        try u.put(rt, message, "websocket", fb.context_of(call_info));
        try node_undici_request.publish(rt, state, channel, message);
    }
    return undefined_value;
}

fn handler_on_ping(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return publish_payload(rt, call_info, "ping");
}

fn handler_on_pong(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return publish_payload(rt, call_info, "pong");
}

//
// [kRef]() and [kUnref](): mark the WebSocket and ref or unref its socket.
//
fn websocket_ref(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return set_refed(rt, call_info, true);
}

fn websocket_unref(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return set_refed(rt, call_info, false);
}

fn set_refed(rt: *Runtime, call_info: *const NativeCall, refed: bool) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try brand_check(rt, state, call_info.this);
    try u.put(rt, record, "refed", u.boolean(refed));
    const socket = try u.get(rt, try handler_of(rt, record), "socket");
    if (!u.nullish(socket)) {
        const method = try u.get(rt, socket, if (refed) "ref" else "unref");
        if (!u.nullish(method)) _ = try u.invoke(rt, method, socket, &.{});
    }
    return undefined_value;
}

//
// close(code, reason): webidl's [Clamp] unsigned short and USVString, then
// closeWebSocketConnection with validation.
//
fn websocket_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try brand_check(rt, state, call_info.this);
    var code = argument(call_info, 0);
    var reason = argument(call_info, 1);
    if (code != undefined_value) {
        code = u.number(try convert_to_int_clamp(rt, code, 16));
    }
    if (reason != undefined_value) {
        reason = try node_webidl.usv_string(rt, reason);
    }
    if (u.nullish(code)) code = null_value;
    if (u.nullish(reason)) reason = u.text(rt, "");
    try connection.close_websocket_connection(rt, state, try handler_of(rt, record), code, reason, true);
    return undefined_value;
}

//
// webidl.util.ConvertToInt(V, bitLength, 'unsigned', webidl.attributes.Clamp), with undici's
// rounding: floor when floor(x) is even, ceil otherwise.
//
pub fn convert_to_int_clamp(rt: *Runtime, value: Value, bits: u7) Thrown!f64 {
    const upper = std.math.pow(f64, 2, @floatFromInt(bits)) - 1;
    var x = try conversions.to_number(rt, value);
    if (x == 0) x = 0;
    if (!std.math.isNan(x)) {
        x = @min(@max(x, 0), upper);
        if (@mod(@floor(x), 2) == 0) {
            x = @floor(x);
        } else {
            x = @ceil(x);
        }
        return x;
    }
    return 0;
}

//
// send(data): webidl's WebSocketSendData, the CONNECTING check, then the frame for a
// string, an ArrayBuffer, a view or a Blob, with bufferedAmount kept as undici keeps it.
//
fn websocket_send(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try brand_check(rt, state, call_info.this);
    const prefix = "WebSocket.send";
    try node_webidl.argument_length_check(rt, call_info.arguments.len, 1, prefix);
    const data = try convert_send_data(rt, state, argument(call_info, 0));
    const handler = try handler_of(rt, record);
    const ready_state = u.num(try u.get(rt, handler, "readyState"));
    if (ready_state == states.connecting) {
        return u.throw_value(rt, try dom_exception(rt, u.text(rt, "Sent before connected."), "InvalidStateError"));
    }
    if (ready_state != states.open or ready_state == states.closing) {
        return undefined_value;
    }
    const queue = try u.get(rt, record, "sendQueue");
    if (value_module.is_string(data)) {
        const buffer = try u.call(rt, try fb.held(rt, state, "Buffer"), "from", &.{data});
        const length = u.num(try u.get(rt, buffer, "byteLength"));
        try add_buffered(rt, record, length);
        try receiver.send_queue_add(rt, state, queue, buffer, try buffered_callback(rt, state, record, length), send_hints.text);
    } else if (try is_array_buffer(rt, state, data)) {
        const length = u.num(try u.get(rt, data, "byteLength"));
        try add_buffered(rt, record, length);
        try receiver.send_queue_add(rt, state, queue, data, try buffered_callback(rt, state, record, length), send_hints.array_buffer);
    } else if (u.truthy(try u.call(rt, try u.global(rt, "ArrayBuffer"), "isView", &.{data}))) {
        const length = u.num(try u.get(rt, data, "byteLength"));
        try add_buffered(rt, record, length);
        try receiver.send_queue_add(rt, state, queue, data, try buffered_callback(rt, state, record, length), send_hints.typed_array);
    } else if (try is_blob(rt, state, data)) {
        const length = u.num(try u.get(rt, data, "size"));
        try add_buffered(rt, record, length);
        try receiver.send_queue_add(rt, state, queue, data, try buffered_callback(rt, state, record, length), send_hints.blob);
    }
    return undefined_value;
}

fn add_buffered(rt: *Runtime, record: Value, length: f64) Thrown!void {
    try u.put(rt, record, "bufferedAmount", u.number(u.num(try u.get(rt, record, "bufferedAmount")) + length));
}

//
// () => { this.#bufferedAmount -= length }, the callback each queued frame calls once it is
// written.
//
fn buffered_callback(rt: *Runtime, state: Value, record: Value, length: f64) Thrown!Value {
    const context = u.plain(rt);
    try u.put(rt, context, "record", record);
    try u.put(rt, context, "length", u.number(length));
    return fb.closure(rt, buffered_written, "", 0, state, context);
}

fn buffered_written(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = fb.context_of(call_info);
    const record = try u.get(rt, context, "record");
    try u.put(rt, record, "bufferedAmount", u.number(u.num(try u.get(rt, record, "bufferedAmount")) - u.num(try u.get(rt, context, "length"))));
    return undefined_value;
}

//
// util/types' isArrayBuffer.
//
fn is_array_buffer(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    const types = try fb.held(rt, state, "types");
    return u.truthy(try u.call(rt, types, "isArrayBuffer", &.{value}));
}

//
// webidl.is.Blob: an instance of node:buffer's Blob.
//
fn is_blob(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    return node_fetch_formdata.is_instance(rt, state, "Blob", value);
}

fn get_ready_state(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = try brand_check(rt, node_shared.state_of(call_info), call_info.this);
    return u.get(rt, try handler_of(rt, record), "readyState");
}

fn get_buffered_amount(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = try brand_check(rt, node_shared.state_of(call_info), call_info.this);
    return u.get(rt, record, "bufferedAmount");
}

fn get_url(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = try brand_check(rt, node_shared.state_of(call_info), call_info.this);
    return node_fetch_data_url.url_serializer(rt, try u.get(rt, record, "url"), false);
}

fn get_extensions(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = try brand_check(rt, node_shared.state_of(call_info), call_info.this);
    return u.get(rt, record, "extensions");
}

fn get_protocol(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = try brand_check(rt, node_shared.state_of(call_info), call_info.this);
    return u.get(rt, record, "protocol");
}

//
// The on<event> getters: the handler held for the event, or null.
//
fn get_event_handler(rt: *Runtime, call_info: *const NativeCall, name: []const u8) Thrown!Value {
    const record = try brand_check(rt, node_shared.state_of(call_info), call_info.this);
    return u.get(rt, try u.get(rt, record, "events"), name);
}

//
// The on<event> setters: removes the listener added before, converts the new one with
// EventHandlerNonNull, and adds it, holding the value given.
//
fn set_event_handler(rt: *Runtime, call_info: *const NativeCall, name: []const u8) Thrown!Value {
    const record = try brand_check(rt, node_shared.state_of(call_info), call_info.this);
    const events = try u.get(rt, record, "events");
    const self = call_info.this;
    const old = try u.get(rt, events, name);
    if (u.truthy(old)) {
        _ = try u.call(rt, self, "removeEventListener", &.{ u.text(rt, name), old });
    }
    const given = argument(call_info, 0);
    const listener = event_handler_non_null(rt, node_shared.state_of(call_info), given);
    if (listener != null_value) {
        _ = try u.call(rt, self, "addEventListener", &.{ u.text(rt, name), listener });
        try u.put(rt, events, name, given);
    } else {
        try u.put(rt, events, name, null_value);
    }
    return undefined_value;
}

//
// webidl.converters.EventHandlerNonNull: null for a value that is not an object, the value
// itself when it is a function, and a function that does nothing otherwise.
//
fn event_handler_non_null(rt: *Runtime, state: Value, value: Value) Value {
    if (!value_module.is_object(value)) return null_value;
    if (object.is_callable(value)) return value;
    return node_shared.make_plain_function(rt, do_nothing, "", 0, state);
}

fn do_nothing(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

fn get_onopen(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return get_event_handler(rt, call_info, "open");
}

fn set_onopen(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return set_event_handler(rt, call_info, "open");
}

fn get_onerror(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return get_event_handler(rt, call_info, "error");
}

fn set_onerror(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return set_event_handler(rt, call_info, "error");
}

fn get_onclose(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return get_event_handler(rt, call_info, "close");
}

fn set_onclose(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return set_event_handler(rt, call_info, "close");
}

fn get_onmessage(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return get_event_handler(rt, call_info, "message");
}

fn set_onmessage(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return set_event_handler(rt, call_info, "message");
}

fn get_binary_type(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = try brand_check(rt, node_shared.state_of(call_info), call_info.this);
    return u.get(rt, record, "binaryType");
}

//
// binaryType's setter: 'blob' or 'arraybuffer', and 'blob' for anything else.
//
fn set_binary_type(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = try brand_check(rt, node_shared.state_of(call_info), call_info.this);
    const given = argument(call_info, 0);
    if (!u.is_text(rt, given, "blob") and !u.is_text(rt, given, "arraybuffer")) {
        try u.put(rt, record, "binaryType", u.text(rt, "blob"));
    } else {
        try u.put(rt, record, "binaryType", given);
    }
    return undefined_value;
}

//
// #onConnectionEstablished(response, parsedExtensions): the parser and send queue, the OPEN
// state, the extensions and protocol the response gives, the open event and the open channel.
//
fn on_connection_established(rt: *Runtime, state: Value, self: Value, response: Value, parsed_extensions: Value) Thrown!void {
    const record = try record_of(rt, state, self);
    const handler = try handler_of(rt, record);
    const socket = try u.get(rt, response, "socket");
    try u.put(rt, handler, "socket", socket);
    if (!u.truthy(try u.get(rt, record, "refed"))) {
        const unref = try u.get(rt, socket, "unref");
        if (!u.nullish(unref)) _ = try u.invoke(rt, unref, socket, &.{});
    }
    var max_fragments = undefined_value;
    var max_payload_size = undefined_value;
    const dispatcher = try u.get(rt, try u.get(rt, handler, "controller"), "dispatcher");
    if (!u.nullish(dispatcher)) {
        const options = try u.get(rt, dispatcher, "webSocketOptions");
        if (!u.nullish(options)) {
            max_fragments = try u.get(rt, options, "maxFragments");
            max_payload_size = try u.get(rt, options, "maxPayloadSize");
        }
    }
    const parser_options = u.plain(rt);
    try u.put(rt, parser_options, "maxFragments", max_fragments);
    try u.put(rt, parser_options, "maxPayloadSize", max_payload_size);
    const parser = try u.construct(rt, try fb.held(rt, state, "ByteParser"), &.{ handler, parsed_extensions, parser_options });
    _ = try u.call(rt, parser, "on", &.{ u.text(rt, "drain"), fb.closure(rt, parser_drained, "", 0, state, self) });
    _ = try u.call(rt, parser, "on", &.{ u.text(rt, "error"), fb.closure(rt, parser_errored, "", 1, state, self) });
    try u.put(rt, record, "parser", parser);
    try u.put(rt, record, "sendQueue", try receiver.make_send_queue(rt, state, socket));
    try u.put(rt, handler, "readyState", u.number(states.open));
    const headers_list = try u.get(rt, response, "headersList");
    const extensions = try node_fetch_headers.list_get(rt, headers_list, u.text(rt, "sec-websocket-extensions"), false);
    if (extensions != null_value) try u.put(rt, record, "extensions", extensions);
    const protocol = try node_fetch_headers.list_get(rt, headers_list, u.text(rt, "sec-websocket-protocol"), false);
    if (protocol != null_value) try u.put(rt, record, "protocol", protocol);
    try fire_event(rt, "open", self, null, undefined_value);
    if (try node_undici_request.subscribed(rt, state, "open")) {
        const message = u.plain(rt);
        try u.put(rt, message, "address", try get_socket_address(rt, socket));
        try u.put(rt, message, "protocol", try u.get(rt, record, "protocol"));
        try u.put(rt, message, "extensions", try u.get(rt, record, "extensions"));
        try u.put(rt, message, "websocket", self);
        const handshake = u.plain(rt);
        try u.put(rt, handshake, "status", try u.get(rt, response, "status"));
        try u.put(rt, handshake, "statusText", try u.get(rt, response, "statusText"));
        try u.put(rt, handshake, "headers", try u.get(rt, headers_list, "entries"));
        try u.put(rt, message, "handshakeResponse", handshake);
        try node_undici_request.publish(rt, state, "open", message);
    }
}

//
// parser.on('drain', () => this.#handler.onParserDrain()).
//
fn parser_drained(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const handler = try self_record(rt, call_info);
    _ = try u.call(rt, handler, "onParserDrain", &.{});
    return undefined_value;
}

//
// parser.on('error', (err) => this.#handler.onParserError(err)).
//
fn parser_errored(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const handler = try self_record(rt, call_info);
    _ = try u.call(rt, handler, "onParserError", &.{argument(call_info, 0)});
    return undefined_value;
}

//
// getSocketAddress(socket): socket.address(), or the HTTP/2 session socket's, or null.
//
fn get_socket_address(rt: *Runtime, socket: Value) Thrown!Value {
    if (!u.nullish(socket)) {
        const address = try u.get(rt, socket, "address");
        if (object.is_callable(address)) return u.invoke(rt, address, socket, &.{});
        const session = try u.get(rt, socket, "session");
        if (!u.nullish(session)) {
            const session_socket = try u.get(rt, session, "socket");
            if (!u.nullish(session_socket)) {
                const session_address = try u.get(rt, session_socket, "address");
                if (object.is_callable(session_address)) return u.invoke(rt, session_address, session_socket, &.{});
            }
        }
    }
    return null_value;
}

//
// #onMessage(type, data): a message event with the text, Blob or ArrayBuffer, or a failed
// connection for text that is not UTF-8.
//
fn on_message(rt: *Runtime, state: Value, self: Value, kind: Value, data: Value) Thrown!void {
    const record = try record_of(rt, state, self);
    const handler = try handler_of(rt, record);
    if (u.num(try u.get(rt, handler, "readyState")) != states.open) return;
    var data_for_event = undefined_value;
    const type_number = u.num(kind);
    if (type_number == opcodes.text) {
        data_for_event = utf8_decode(rt, state, data) catch {
            _ = u.take_exception(rt);
            try connection.fail_websocket_connection(rt, state, handler, u.number(1007), u.text(rt, "Received invalid UTF-8 in text frame."), undefined_value);
            return;
        };
    } else if (type_number == opcodes.binary) {
        if (u.is_text(rt, try u.get(rt, record, "binaryType"), "blob")) {
            const parts = u.array(rt);
            try u.push(rt, parts, data);
            data_for_event = try u.construct(rt, try fb.held(rt, state, "Blob"), &.{parts});
        } else {
            data_for_event = try to_array_buffer(rt, data);
        }
    }
    const init = u.plain(rt);
    try u.put(rt, init, "origin", try u.get(rt, try u.get(rt, record, "url"), "origin"));
    try u.put(rt, init, "data", data_for_event);
    try fire_event(rt, "message", self, "MessageEvent", init);
}

//
// #onSocketClose: whether the close was clean, the code and reason the parser received, the
// CLOSED state, an error event when no close frame came, the close event and the close
// channel.
//
fn on_socket_close(rt: *Runtime, state: Value, self: Value) Thrown!void {
    const record = try record_of(rt, state, self);
    const handler = try handler_of(rt, record);
    const close_state = try u.get(rt, handler, "closeState");
    const was_clean = u.truthy(try u.call(rt, close_state, "has", &.{u.number(sent_close_frame_state.sent)})) and
        u.truthy(try u.call(rt, close_state, "has", &.{u.number(sent_close_frame_state.received)}));
    var code = u.number(1005);
    var reason = u.text(rt, "");
    const parser = try u.get(rt, record, "parser");
    if (!u.nullish(parser)) {
        const result = try u.get(rt, parser, "closingInfo");
        if (u.truthy(result) and !u.truthy(try u.get(rt, result, "error"))) {
            const result_code = try u.get(rt, result, "code");
            code = if (u.nullish(result_code)) u.number(1005) else result_code;
            reason = try u.get(rt, result, "reason");
        }
    }
    try u.put(rt, handler, "readyState", u.number(states.closed));
    if (!u.truthy(try u.call(rt, close_state, "has", &.{u.number(sent_close_frame_state.received)}))) {
        code = u.number(1006);
        const init = u.plain(rt);
        const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
        try u.put(rt, init, "error", try function.construct(rt, type_error, &.{reason}, type_error));
        try fire_event(rt, "error", self, "ErrorEvent", init);
    }
    const init = u.plain(rt);
    try u.put(rt, init, "wasClean", u.boolean(was_clean));
    try u.put(rt, init, "code", code);
    try u.put(rt, init, "reason", reason);
    try fire_event(rt, "close", self, "CloseEvent", init);
    if (try node_undici_request.subscribed(rt, state, "close")) {
        const message = u.plain(rt);
        try u.put(rt, message, "websocket", self);
        try u.put(rt, message, "code", code);
        try u.put(rt, message, "reason", reason);
        try node_undici_request.publish(rt, state, "close", message);
    }
}

//
// The static block's ping(ws, buffer): a ping frame for an open WebSocket, with a body of at
// most 125 bytes.
//
fn websocket_ping(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const ws = argument(call_info, 0);
    const buffer = argument(call_info, 1);
    const buffer_class = try fb.held(rt, state, "Buffer");
    if (u.truthy(try u.call(rt, buffer_class, "isBuffer", &.{buffer}))) {
        if (u.num(try u.get(rt, buffer, "length")) > 125) {
            return u.throw_value(rt, try type_error_value(rt, "A PING frame cannot have a body larger than 125 bytes."));
        }
    } else if (buffer != undefined_value) {
        return u.throw_value(rt, try type_error_value(rt, "Expected buffer payload"));
    }
    const record = try record_of(rt, state, ws);
    const handler = try handler_of(rt, record);
    const ready_state = u.num(try u.get(rt, handler, "readyState"));
    if (ready_state == states.open) {
        const frame = try receiver.create_frame(rt, state, buffer, opcodes.ping);
        _ = try u.call(rt, try u.get(rt, handler, "socket"), "write", &.{frame});
    }
    return undefined_value;
}

//
// new TypeError(message) with the intrinsic TypeError.
//
pub fn type_error_value(rt: *Runtime, message: []const u8) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .type_error_constructor);
    return function.construct(rt, constructor, &.{u.text(rt, message)}, constructor);
}

//
// util.js's fireEvent(e, target, eventFactory, eventInitDict): makes the event, an Event or
// the named global event class, and dispatches it at the target.
//
pub fn fire_event(rt: *Runtime, name: []const u8, target: Value, class_name: ?[]const u8, init: Value) Thrown!void {
    const event_init = if (init == undefined_value) u.plain(rt) else init;
    const class = try u.global(rt, class_name orelse "Event");
    const event = try u.construct(rt, class, &.{ u.text(rt, name), event_init });
    _ = try u.call(rt, target, "dispatchEvent", &.{event});
}

//
// util.js's toArrayBuffer(buffer): the buffer's ArrayBuffer when the view covers all of it,
// else a copy.
//
pub fn to_array_buffer(rt: *Runtime, buffer: Value) Thrown!Value {
    const whole = try u.get(rt, buffer, "buffer");
    if (u.num(try u.get(rt, buffer, "byteLength")) == u.num(try u.get(rt, whole, "byteLength"))) {
        return whole;
    }
    const copy = try u.construct_global(rt, "Uint8Array", &.{buffer});
    return u.get(rt, copy, "buffer");
}

//
// util.js's utf8Decode: a fatal TextDecoder's decode, since node has ICU.
//
pub fn utf8_decode(rt: *Runtime, state: Value, buffer: Value) Thrown!Value {
    var decoder = try node_shared.state_get(rt, state, "fatalDecoder");
    if (decoder == undefined_value) {
        const options = u.plain(rt);
        try u.put(rt, options, "fatal", true_value);
        decoder = try u.construct_global(rt, "TextDecoder", &.{ u.text(rt, "utf-8"), options });
        node_shared.state_set(rt, state, "fatalDecoder", decoder);
    }
    return u.call(rt, decoder, "decode", &.{buffer});
}

//
// util.js's isValidSubprotocol: a non-empty token of visible ASCII without separators.
//
pub fn is_valid_subprotocol(rt: *Runtime, protocol: Value) bool {
    const units = string.units_of(rt, protocol);
    const length = string.units_length(units);
    if (length == 0) return false;
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const code = string.unit_at(units, index);
        if (code < 0x21 or code > 0x7E or code == 0x22 or code == 0x28 or code == 0x29 or code == 0x2C or
            code == 0x2F or code == 0x3A or code == 0x3B or code == 0x3C or code == 0x3D or code == 0x3E or
            code == 0x3F or code == 0x40 or code == 0x5B or code == 0x5C or code == 0x5D or code == 0x7B or code == 0x7D)
        {
            return false;
        }
    }
    return true;
}

//
// util.js's isValidStatusCode.
//
pub fn is_valid_status_code(code: f64) bool {
    if (code >= 1000 and code < 1015) {
        return code != 1004 and code != 1005 and code != 1006;
    }
    return code >= 3000 and code <= 4999;
}

//
// util.js's isControlFrame, isContinuationFrame, isTextBinaryFrame and isValidOpcode.
//
pub fn is_control_frame(opcode: u8) bool {
    return opcode == opcodes.close or opcode == opcodes.ping or opcode == opcodes.pong;
}

pub fn is_continuation_frame(opcode: u8) bool {
    return opcode == opcodes.continuation;
}

pub fn is_text_binary_frame(opcode: u8) bool {
    return opcode == opcodes.text or opcode == opcodes.binary;
}

pub fn is_valid_opcode(opcode: u8) bool {
    return is_text_binary_frame(opcode) or is_continuation_frame(opcode) or is_control_frame(opcode);
}

//
// util.js's parseExtensions: a Map of each `;`-separated name to its value, the HTTP
// whitespace removed as undici removes it.
//
pub fn parse_extensions(rt: *Runtime, extensions: Value) Thrown!Value {
    const list = try u.construct_global(rt, "Map", &.{});
    const units = node_fetch_data_url.units_copy(rt, extensions);
    defer node_fetch_data_url.allocator_of(rt).free(units);
    var position: usize = 0;
    while (position < units.len) {
        const pair = node_fetch_data_url.collect_until(units, ';', &position);
        var name: []const u16 = pair;
        var value: []const u16 = &.{};
        if (std.mem.indexOfScalar(u16, pair, '=')) |at| {
            name = pair[0..at];
            const rest = pair[at + 1 ..];
            // pair.split('=', 2) keeps only the text up to a second '='.
            value = if (std.mem.indexOfScalar(u16, rest, '=')) |second| rest[0..second] else rest;
        }
        const trimmed_name = node_fetch_data_url.remove_chars(name, true, false, node_fetch_data_url.is_http_whitespace);
        const trimmed_value = node_fetch_data_url.remove_chars(value, false, true, node_fetch_data_url.is_http_whitespace);
        _ = try u.call(rt, list, "set", &.{ node_fetch_data_url.string_of(rt, trimmed_name), node_fetch_data_url.string_of(rt, trimmed_value) });
        position += 1;
    }
    return list;
}

//
// util.js's isValidClientWindowBits: decimal digits naming 8 to 15.
//
pub fn is_valid_client_window_bits(rt: *Runtime, value: Value) bool {
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    if (length == 0) return false;
    var number: f64 = 0;
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const byte = string.unit_at(units, index);
        if (byte < 0x30 or byte > 0x39) return false;
        number = number * 10 + @as(f64, @floatFromInt(byte - 0x30));
    }
    return number >= 8 and number <= 15;
}

//
// util.js's getURLRecord(url, baseURL): the URL with http: and https: made ws: and wss:,
// refusing another scheme or a fragment with a SyntaxError DOMException.
//
pub fn get_url_record(rt: *Runtime, url: Value, base_url: Value) Thrown!Value {
    const url_class = try u.global(rt, "URL");
    const record = function.construct(rt, url_class, &.{ url, base_url }, url_class) catch {
        const caught = u.take_exception(rt);
        return u.throw_value(rt, try dom_exception(rt, caught, "SyntaxError"));
    };
    const protocol = try u.get(rt, record, "protocol");
    if (u.is_text(rt, protocol, "http:")) {
        try u.put(rt, record, "protocol", u.text(rt, "ws:"));
    } else if (u.is_text(rt, protocol, "https:")) {
        try u.put(rt, record, "protocol", u.text(rt, "wss:"));
    }
    const scheme = try u.get(rt, record, "protocol");
    if (!u.is_text(rt, scheme, "ws:") and !u.is_text(rt, scheme, "wss:")) {
        return u.throw_value(rt, try dom_exception(rt, u.text(rt, "expected a ws: or wss: url"), "SyntaxError"));
    }
    const hash = try u.get(rt, record, "hash");
    const href = try u.get(rt, record, "href");
    if (string.length_of(hash) > 0 or u.truthy(try u.call(rt, href, "endsWith", &.{u.text(rt, "#")}))) {
        return u.throw_value(rt, try dom_exception(rt, u.text(rt, "hash"), "SyntaxError"));
    }
    return record;
}

//
// util.js's validateCloseCodeAndReason: 1000 or 3000 to 4999, and a reason of at most 123
// bytes of UTF-8.
//
pub fn validate_close_code_and_reason(rt: *Runtime, state: Value, code: Value, reason: Value) Thrown!void {
    if (code != null_value) {
        const number = u.num(code);
        if (number != 1000 and (number < 3000 or number > 4999)) {
            return u.throw_value(rt, try dom_exception(rt, u.text(rt, "invalid code"), "InvalidAccessError"));
        }
    }
    if (reason != null_value) {
        const length = u.num(try u.call(rt, try fb.held(rt, state, "Buffer"), "byteLength", &.{reason}));
        if (length > 123) {
            var buffer: [80]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, "Reason must be less than 123 bytes; received {d}", .{@as(u64, @intFromFloat(length))}) catch unreachable;
            return u.throw_value(rt, try dom_exception(rt, u.text(rt, message), "SyntaxError"));
        }
    }
}

//
// webidl.converters['DOMString or sequence<DOMString> or WebSocketInit']: a dictionary for an
// object that is not iterable, otherwise { protocols } of the string or sequence.
//
fn convert_protocols_or_init(rt: *Runtime, state: Value, value: Value, prefix: []const u8) Thrown!Value {
    if (value_module.is_object(value) and !object.is_callable(value) and !try has_iterator(rt, value)) {
        return convert_websocket_init(rt, state, value, prefix);
    }
    const result = u.plain(rt);
    try u.put(rt, result, "protocols", try convert_string_or_sequence(rt, value, prefix, "options"));
    return result;
}

//
// Symbol.iterator in V.
//
fn has_iterator(rt: *Runtime, value: Value) Thrown!bool {
    const key = runtime_state.well_known_symbol(rt, .iterator);
    return object.has_property(rt, value, key);
}

//
// webidl.converters['DOMString or sequence<DOMString>']: a sequence of DOMStrings for an
// iterable object, else a DOMString.
//
fn convert_string_or_sequence(rt: *Runtime, value: Value, prefix: []const u8, name: []const u8) Thrown!Value {
    if (value_module.is_object(value) and try has_iterator(rt, value)) {
        return node_webidl.sequence(rt, value, prefix, name, null, node_webidl.dom_string);
    }
    return node_webidl.dom_string(rt, value, prefix, name);
}

//
// webidl.converters.WebSocketInit: the dictionary's keys in lexicographical order,
// dispatcher (any, defaulting to the global dispatcher), headers (nullable HeadersInit, no
// default) and protocols (defaulting to []).
//
fn convert_websocket_init(rt: *Runtime, state: Value, dictionary: Value, prefix: []const u8) Thrown!Value {
    try node_webidl.check_dictionary(rt, dictionary, prefix);
    const result = u.plain(rt);
    var dispatcher = try node_webidl.member(rt, dictionary, "dispatcher");
    if (dispatcher == undefined_value) dispatcher = try node_fetch_index.get_global_dispatcher(rt, state);
    try u.put(rt, result, "dispatcher", dispatcher);
    const headers = try node_webidl.member(rt, dictionary, "headers");
    if (headers != undefined_value) {
        if (headers == null_value) {
            try u.put(rt, result, "headers", null_value);
        } else {
            try u.put(rt, result, "headers", try node_fetch_headers.convert_headers_init(rt, state, headers));
        }
    }
    var protocols = try node_webidl.member(rt, dictionary, "protocols");
    if (protocols == undefined_value) protocols = u.array(rt);
    try u.put(rt, result, "protocols", try convert_string_or_sequence(rt, protocols, prefix, "options.protocols"));
    return result;
}

//
// webidl.converters.WebSocketSendData: a Blob or a BufferSource as it is, else a USVString.
//
fn convert_send_data(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    if (value_module.is_object(value)) {
        if (try is_blob(rt, state, value)) return value;
        if (try fb.is_buffer_source(rt, state, value)) return value;
    }
    return node_webidl.usv_string(rt, value);
}

test {
    _ = @import("node-websocket.test.zig");
}
