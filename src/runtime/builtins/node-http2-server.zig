//
// Implements the server half of node v26.15.0's lib/internal/http2/core.js in Zig, and
// lib/http2.js's exports, function by function, with their branches, argument checks,
// conversions, defaults, errors, events and callbacks in node's order.
//
// setup_servers translates core.js from connectionListener to the end, leaving out what
// the session file (node-http2-session.zig) translates of that range (socketOnError,
// sessionOnStream, sessionOnPriority, sessionOnError, sessionOnTimeout, setupCompat,
// releaseDetachedStream, socketOnClose and the setCallbackFunctions call) and what the
// stream file has (handleHeaderContinue): the functions connectionListener,
// validateSessionOptions, initializeOptions, closeAllSessions, connect (with its
// promisify.custom), createServer, getPackedSettings, getUnpackedSettings and
// performServerHandshake, and the class Http2Server, which extends node:net's Server, with
// its [EventEmitter.captureRejectionSymbol] method.
//
// The node:http2 files share one state record (see node-http2.zig). Everything this file
// makes is put there under node's own name, and http2.js's exports under the names
// node-http2.zig's evaluate_http2 reads: connect, constants (binding.constants),
// createServer, getDefaultSettings (util.js's), getPackedSettings, getUnpackedSettings,
// performServerHandshake and sensitiveHeaders (util.js's kSensitiveHeaders);
// Http2ServerRequest and Http2ServerResponse are compat.js's, already in the state. The
// session classes and functions (ServerHttp2Session, ClientHttp2Session, sessionOnStream,
// sessionOnError, sessionOnPriority, sessionOnTimeout, setupCompat, validateSettings) are
// read from the state when they are used, as setup_sessions makes them. The constants
// core.js destructures from the binding at load that this range uses are kept under
// "servers." and their names, and http's _connectionListener under
// "servers.httpConnectionListener". docs/http2.md explains how node:http2 works.
//
// The departures from node, each noted where it is made:
// - jsn has no node:tls yet, so Http2SecureServer, createSecureServer,
//   initializeTLSOptions and onErrorSecureServerSession are left out, and connect to an
//   https: authority, where node calls tls.connect, throws
//   ERR_HTTP2_UNSUPPORTED_PROTOCOL('https:') as node does for a protocol it cannot reach.
// - jsn has no NODE_DEBUG for http2, so core.js's debug calls, which only log when it is
//   on, are left out.
// - initializeOptions leaves out the migration of the top-level Http1IncomingMessage and
//   Http1ServerResponse options into http1Options, as node deprecates them (DEP0201).
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const exports_module = @import("../exports.zig");
const function = @import("../function.zig");
const function_builtins = @import("function.zig");
const iteration = @import("../iteration.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const NativeBody = define.NativeBody;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;
const text = node_shared.text_value;

//
// core.js's kMaxInitialWindowSize, the HTTP/2 spec's largest window, and
// kMinConnectionWindowSize, as a connection window of 0 stalls the connection.
//
const kMaxInitialWindowSize: f64 = 2147483647;
const kMinConnectionWindowSize: f64 = 1;

//
// The default unknownProtocolTimeout initializeOptions gives, in milliseconds.
//
const default_unknown_protocol_timeout: f64 = 10000;

//
// The default maxOriginSetSize connect gives.
//
const default_max_origin_set_size: f64 = 128;

//
// The text connectionListener ends a socket with when it gets no h2 protocol and nothing
// handles 'unknownProtocol'.
//
const forbidden_response = "HTTP/1.0 403 Forbidden\r\n" ++
    "Content-Type: text/plain\r\n\r\n" ++
    "Missing ALPN Protocol, expected `h2` to be available.\n" ++
    "If this is a HTTP request: The server was not " ++
    "configured with the `allowHTTP1` option or a " ++
    "listener for the `unknownProtocol` event.\n";

//
// The constants core.js destructures from binding.constants at load that this range
// uses, kept in the state under "servers." and the name.
//
const constant_names = [_][]const u8{
    "NGHTTP2_SETTINGS_HEADER_TABLE_SIZE",       "NGHTTP2_SETTINGS_ENABLE_PUSH",
    "NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS",  "NGHTTP2_SETTINGS_INITIAL_WINDOW_SIZE",
    "NGHTTP2_SETTINGS_MAX_FRAME_SIZE",          "NGHTTP2_SETTINGS_MAX_HEADER_LIST_SIZE",
    "NGHTTP2_SETTINGS_ENABLE_CONNECT_PROTOCOL", "HTTP2_HEADER_STATUS",
};

// ---------------------------------------------------------------------------------------
// Shorthands for what the JavaScript writes as member reads, assignments and calls.
// ---------------------------------------------------------------------------------------

//
// Returns target[key] for any value, as a member read does: undefined and null throw.
//
fn get(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    return conversions.get_value_property(rt, target, try conversions.to_property_key(rt, key));
}

//
// Returns target.name.
//
fn get_name(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    return conversions.get_value_property(rt, target, define.key_of(rt, name));
}

//
// Assigns target[key] = value as strict code does: undefined and null throw, and so does
// a failed assignment.
//
fn put(rt: *Runtime, target: Value, given_key: Value, value: Value) Thrown!void {
    const key = try conversions.to_property_key(rt, given_key);
    if (value_module.is_object(target)) {
        return object.set_property(rt, target, key, value);
    }
    if (value_module.is_nullish(target)) {
        return @import("../errors.zig").throw_property_of_nullish(rt, target, key, "set");
    }
    const prototype = conversions.prototype_of_primitive(rt, target);
    if (!try object.set(rt, prototype, key, value, target)) {
        return @import("../errors.zig").throw_type_error_key(rt, "Cannot create property '", key, "' on a primitive value");
    }
}

//
// Assigns target.name = value.
//
fn put_name(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    return put(rt, target, define.key_of(rt, name), value);
}

//
// Calls target[key](...arguments).
//
fn invoke(rt: *Runtime, target: Value, key: Value, arguments: []const Value) Thrown!Value {
    const method = try get(rt, target, key);
    return function.call(rt, method, target, arguments);
}

//
// Calls target.name(...arguments).
//
fn invoke_name(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    return invoke(rt, target, define.key_of(rt, name), arguments);
}

//
// Returns the value the state holds under `name`.
//
fn shared(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    return node_shared.state_get(rt, state, name);
}

//
// Returns target[symbol] for the symbol the state holds under `name`, such as kOptions.
//
fn get_sym(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!Value {
    return get(rt, target, try shared(rt, state, name));
}

//
// Assigns target[symbol] = value for the symbol the state holds under `name`.
//
fn put_sym(rt: *Runtime, state: Value, target: Value, name: []const u8, value: Value) Thrown!void {
    return put(rt, target, try shared(rt, state, name), value);
}

//
// Calls the function the state holds under `name` with `this` and `arguments`.
//
fn call_shared(rt: *Runtime, state: Value, name: []const u8, this: Value, arguments: []const Value) Thrown!Value {
    const callee = try shared(rt, state, name);
    return function.call(rt, callee, this, arguments);
}

//
// Returns `new C(...arguments)` for the constructor the state holds under `name`.
//
fn construct_shared(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const constructor = try shared(rt, state, name);
    return function.construct(rt, constructor, arguments, constructor);
}

//
// Returns the binding constant `name` core.js destructured at load.
//
fn constant(rt: *Runtime, state: Value, comptime name: []const u8) Thrown!Value {
    return shared(rt, state, "servers." ++ name);
}

//
// Throws node's coded error `name` with `arguments`.
//
fn throw_coded(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    return node_shared.throw_node_error(rt, try shared(rt, state, name), arguments);
}

//
// Returns whether `value` is the string `bytes`, as `value === 'bytes'` does.
//
fn is_text(rt: *Runtime, value: Value, bytes: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, bytes);
}

//
// Returns `typeof value === 'function'`.
//
fn is_function(value: Value) bool {
    return object.is_callable(value);
}

//
// Returns the number value of `held`.
//
fn number(held: f64) Value {
    return value_module.from_number(held);
}

//
// Returns `!!value`.
//
fn truthy(value: Value) bool {
    return conversions.to_boolean(value);
}

//
// Returns `left === right`.
//
fn same(rt: *Runtime, left: Value, right: Value) bool {
    return operators.strictly_equal(rt, left, right);
}

//
// Returns `{ ...source }`.
//
fn spread_copy(rt: *Runtime, source: Value) Thrown!Value {
    const target = object.create_plain_object(rt);
    return exports_module.__copy_data_properties(rt, target, source, &.{});
}

//
// Returns `[ ...iterable ]`.
//
fn spread_array(rt: *Runtime, iterable: Value) Thrown!Value {
    return exports_module.__array_append_spread(rt, array.create_array(rt, 0), iterable);
}

//
// Calls target.emit(name, ...arguments) and returns what it returns.
//
fn emit(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    var list: [8]Value = undefined;
    assert(arguments.len < list.len);
    list[0] = text(rt, name);
    @memcpy(list[1 .. arguments.len + 1], arguments);
    return invoke_name(rt, target, "emit", list[0 .. arguments.len + 1]);
}

//
// Calls target.on(name, listener), or once when `once` is set.
//
fn listen(rt: *Runtime, target: Value, name: []const u8, listener: Value, once: bool) Thrown!void {
    _ = try invoke_name(rt, target, if (once) "once" else "on", &.{ text(rt, name), listener });
}

//
// Calls `ReflectApply(target, this, list)`: target must be callable, and list is read as
// an array-like.
//
fn reflect_apply(rt: *Runtime, target: Value, this: Value, list: Value) Thrown!Value {
    if (!object.is_callable(target)) {
        return @import("../errors.zig").throw_not_callable(rt, target, "function");
    }
    const values = try function_builtins.create_list_from_array_like(rt, list);
    return function.call(rt, target, this, values);
}

//
// Makes a function as an arrow function makes one: not a constructor, named `name`, with
// the state in its first slot and up to two captured values in the others.
//
fn make_arrow(
    rt: *Runtime,
    comptime body: NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
    first: Value,
    second: Value,
) Value {
    const made = define.create_function(rt, body, text(rt, name), length);
    const slots = define.slots_of(made);
    slots[0] = state;
    slots[1] = first;
    slots[2] = second;
    return made;
}

//
// Returns the captured value of an arrow made with make_arrow: 1 is the first, 2 the
// second.
//
fn captured(call: *const NativeCall, comptime index: usize) Value {
    return define.slots_of(call.callee)[index];
}

//
// Defines a class method `name` on `prototype`, not enumerable.
//
fn define_method(rt: *Runtime, prototype: Value, name: []const u8, comptime body: NativeBody, length: u32, state: Value) void {
    _ = node_shared.define_method_on(rt, prototype, name, body, length, state, false);
}

//
// Defines a class method keyed by the symbol `key` on `prototype`, named "[description]"
// as a class names it, not enumerable.
//
fn define_symbol_method(rt: *Runtime, prototype: Value, key: Value, comptime body: NativeBody, length: u32, state: Value) void {
    assert(value_module.is_symbol(key));
    const made = define.create_function(rt, body, define.symbol_function_name(rt, key, ""), length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, prototype, key, made, attribute.writable | attribute.configurable);
}

// ---------------------------------------------------------------------------------------
// connectionListener and the session options.
// ---------------------------------------------------------------------------------------

//
// connectionListener(socket): the server's 'connection' listener. A socket that agreed on
// no protocol or on HTTP/1.1 goes to node:http's connection listener when allowHTTP1 is
// set, else to 'unknownProtocol' listeners, or is answered with 403 and destroyed after
// unknownProtocolTimeout. Any other socket gets a ServerHttp2Session whose streams,
// errors and priority frames are forwarded to the server, and the server emits 'session'.
//
fn connection_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const socket = argument(call, 0);
    // Departure: debug('Http2Session server: received a connection') is left out, as jsn
    // has no NODE_DEBUG for http2.
    var options = try get_sym(rt, state, this, "kOptions");
    if (!truthy(options)) {
        options = object.create_plain_object(rt);
    }
    const alpn_protocol = try get_name(rt, socket, "alpnProtocol");
    if (alpn_protocol == false_value or is_text(rt, alpn_protocol, "http/1.1")) {
        // Fallback to HTTP/1.1
        if (try get_name(rt, options, "allowHTTP1") == true_value) {
            const http_connection_listener = try shared(rt, state, "servers.httpConnectionListener");
            return invoke_name(rt, http_connection_listener, "call", &.{ this, socket });
        }
        // Let event handler deal with the socket
        // Departure: the debug calls here are left out, as jsn has no NODE_DEBUG for
        // http2.
        if (!truthy(try emit(rt, this, "unknownProtocol", &.{socket}))) {
            // Install a timeout if the socket was not successfully closed, then
            // destroy the socket to ensure that the underlying resources are
            // released.
            const on_timeout = make_arrow(rt, unknown_protocol_timeout_body, "", 0, state, socket, undefined_value);
            const timer = try call_shared(rt, state, "setTimeout", undefined_value, &.{
                on_timeout,
                try get_name(rt, options, "unknownProtocolTimeout"),
            });
            // Un-reference the timer to avoid blocking of application shutdown and
            // clear the timeout if the socket was successfully closed.
            _ = try invoke_name(rt, timer, "unref", &.{});
            const on_close = make_arrow(rt, unknown_protocol_close_body, "", 0, state, timer, undefined_value);
            try listen(rt, socket, "close", on_close, true);
            // We don't know what to do, so let's just tell the other side what's
            // going on in a format that they *might* understand.
            _ = try invoke_name(rt, socket, "end", &.{text(rt, forbidden_response)});
        }
        return undefined_value;
    }
    // Set up the Session
    const session = try construct_shared(rt, state, "ServerHttp2Session", &.{ options, socket, this });
    try listen(rt, session, "stream", try shared(rt, state, "sessionOnStream"), false);
    try listen(rt, session, "error", try shared(rt, state, "sessionOnError"), false);
    // Don't count our own internal listener.
    try listen(rt, session, "priority", try shared(rt, state, "sessionOnPriority"), false);
    const fields = try get_sym(rt, state, session, "kNativeFields");
    const index = try constant(rt, state, "kSessionPriorityListenerCount");
    const count = try get(rt, fields, index);
    try put(rt, fields, index, try operators.step_numeric(rt, count, -1));
    const timeout = try get_name(rt, this, "timeout");
    if (truthy(timeout)) {
        _ = try invoke_name(rt, session, "setTimeout", &.{
            try get_name(rt, this, "timeout"),
            try shared(rt, state, "sessionOnTimeout"),
        });
    }
    try put_sym(rt, state, socket, "kServer", this);
    _ = try emit(rt, this, "session", &.{session});
    return undefined_value;
}

//
// The unknown protocol timer's callback, `() => { if (!socket.destroyed) socket.destroy(); }`,
// with the socket captured.
//
fn unknown_protocol_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const socket = captured(call, 1);
    if (!truthy(try get_name(rt, socket, "destroyed"))) {
        // Departure: debug('UnknownProtocol socket timeout, destroy socket') is left out,
        // as jsn has no NODE_DEBUG for http2.
        _ = try invoke_name(rt, socket, "destroy", &.{});
    }
    return undefined_value;
}

//
// The socket's 'close' listener, `() => clearTimeout(timer)`, with the timer captured.
//
fn unknown_protocol_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return call_shared(rt, state, "clearTimeout", undefined_value, &.{captured(call, 1)});
}

//
// validateSessionOptions(options): validates the session options that apply to both
// client and server sessions, copying remoteCustomSettings and defaulting
// strictSingleValueFields to true.
//
fn validate_session_options(rt: *Runtime, state: Value, options: Value) Thrown!void {
    _ = try call_shared(rt, state, "assertIsArray", undefined_value, &.{
        try get_name(rt, options, "remoteCustomSettings"),
        text(rt, "options.remoteCustomSettings"),
    });
    if (truthy(try get_name(rt, options, "remoteCustomSettings"))) {
        try put_name(rt, options, "remoteCustomSettings", try spread_array(rt, try get_name(rt, options, "remoteCustomSettings")));
        const length = try get_name(rt, try get_name(rt, options, "remoteCustomSettings"), "length");
        if (try operators.compare(rt, .greater, length, try shared(rt, state, "MAX_ADDITIONAL_SETTINGS"))) {
            return throw_coded(rt, state, "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS", &.{});
        }
    }
    if (try get_name(rt, options, "strictSingleValueFields") != undefined_value) {
        _ = try call_shared(rt, state, "validateBoolean", undefined_value, &.{
            try get_name(rt, options, "strictSingleValueFields"),
            text(rt, "options.strictSingleValueFields"),
        });
    } else {
        try put_name(rt, options, "strictSingleValueFields", true_value);
    }
    if (try get_name(rt, options, "connectionWindowSize") != undefined_value) {
        _ = try call_shared(rt, state, "validateInt32", undefined_value, &.{
            try get_name(rt, options, "connectionWindowSize"),
            text(rt, "options.connectionWindowSize"),
            number(kMinConnectionWindowSize),
            number(kMaxInitialWindowSize),
        });
    }
}

fn validate_session_options_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try validate_session_options(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Validates the Uint32 option `name` of `options` when it is not undefined, as
// initializeOptions does for each such option.
//
fn validate_uint32_option(rt: *Runtime, state: Value, options: Value, comptime name: []const u8) Thrown!bool {
    if (try get_name(rt, options, name) == undefined_value) {
        return false;
    }
    _ = try call_shared(rt, state, "validateUint32", undefined_value, &.{
        try get_name(rt, options, name),
        text(rt, "options." ++ name),
    });
    return true;
}

//
// initializeOptions(options): a validated copy of the server session options, with a
// copy of its settings, the defaults for unknownProtocolTimeout, http1Options and the
// compat request and response classes.
//
fn initialize_options(rt: *Runtime, state: Value, given: Value) Thrown!Value {
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ given, text(rt, "options") });
    const options = try spread_copy(rt, given);
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{
        try get_name(rt, options, "settings"),
        text(rt, "options.settings"),
    });
    try put_name(rt, options, "settings", try spread_copy(rt, try get_name(rt, options, "settings")));
    try validate_session_options(rt, state, options);
    _ = try validate_uint32_option(rt, state, options, "maxSessionInvalidFrames");
    _ = try validate_uint32_option(rt, state, options, "maxSessionRejectedStreams");
    if (!try validate_uint32_option(rt, state, options, "unknownProtocolTimeout")) {
        // TODO(danbev): is this a good default value?
        try put_name(rt, options, "unknownProtocolTimeout", number(default_unknown_protocol_timeout));
    }
    // Initialize http1Options bag for HTTP/1 fallback when allowHTTP1 is true.
    // This bag is passed to storeHTTPOptions() to configure HTTP/1 server
    // behavior (timeouts, IncomingMessage/ServerResponse classes, etc.).
    try put_name(rt, options, "http1Options", try spread_copy(rt, try get_name(rt, options, "http1Options")));
    // Departure: node migrates the top-level Http1IncomingMessage and Http1ServerResponse
    // options into http1Options here; node deprecates them (DEP0201), so jsn leaves them
    // out.
    if (!truthy(try get_name(rt, options, "Http2ServerRequest"))) {
        try put_name(rt, options, "Http2ServerRequest", try shared(rt, state, "Http2ServerRequest"));
    }
    if (!truthy(try get_name(rt, options, "Http2ServerResponse"))) {
        try put_name(rt, options, "Http2ServerResponse", try shared(rt, state, "Http2ServerResponse"));
    }
    return options;
}

fn initialize_options_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try initialize_options(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, result);
}

//
// closeAllSessions(server): closes all of the server's active sessions gracefully.
//
fn close_all_sessions(rt: *Runtime, state: Value, server: Value) Thrown!void {
    const sessions = try get_sym(rt, state, server, "kSessions");
    if (try operators.compare(rt, .greater, try get_name(rt, sessions, "size"), number(0))) {
        // for (const session of sessions): a SafeSet iterates with the intrinsic Set
        // iterator.
        const set_prototype = runtime_state.intrinsic(rt, .set_prototype);
        const values = try object.get_property(rt, set_prototype, define.key_of(rt, "values"));
        const iterator = try function.call(rt, values, sessions, &.{});
        const next_method = try get_name(rt, iterator, "next");
        const record = iteration.create_record(rt, iterator, next_method, 0);
        while (true) {
            const session = try iteration.step(rt, record);
            if (session == value_module.empty_value) {
                break;
            }
            _ = invoke_name(rt, session, "close", &.{}) catch |failure| {
                iteration.close_on_throw(rt, record);
                return failure;
            };
        }
    }
}

fn close_all_sessions_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try close_all_sessions(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

// ---------------------------------------------------------------------------------------
// class Http2Server extends NETServer.
// ---------------------------------------------------------------------------------------

//
// constructor(options, requestListener): a net.Server whose connections go to
// connectionListener, holding the initialized options and the set of its sessions, with
// setupCompat watching for a 'request' listener and requestListener, when a function,
// listening for 'request'.
//
fn http2_server_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Http2Server");
    const state = node_shared.state_of(call);
    const options = try initialize_options(rt, state, argument(call, 0));
    const request_listener = argument(call, 1);
    const parent = try object.get_prototype_of(rt, call.callee);
    const this = try function.construct(rt, parent, &.{ options, try shared(rt, state, "connectionListener") }, call.new_target);
    try put_sym(rt, state, this, "kOptions", options);
    const set_class = runtime_state.intrinsic(rt, .set_constructor);
    try put_sym(rt, state, this, "kSessions", try function.construct(rt, set_class, &.{}, set_class));
    try put_name(rt, this, "timeout", number(0));
    try listen(rt, this, "newListener", try shared(rt, state, "setupCompat"), false);
    if (is_function(request_listener)) {
        try listen(rt, this, "request", request_listener, false);
    }
    return this;
}

//
// setTimeout(msecs, callback): sets the idle timeout new sessions get, adding callback as
// a 'timeout' listener, and returns the server.
//
fn set_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const callback = argument(call, 1);
    try put_name(rt, this, "timeout", argument(call, 0));
    if (callback != undefined_value) {
        _ = try call_shared(rt, state, "validateFunction", undefined_value, &.{ callback, text(rt, "callback") });
        try listen(rt, this, "timeout", callback, false);
    }
    return this;
}

//
// updateSettings(settings): validates the settings and merges them into the settings new
// sessions get.
//
fn update_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const settings = argument(call, 0);
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ settings, text(rt, "settings") });
    _ = try call_shared(rt, state, "validateSettings", undefined_value, &.{settings});
    const options = try get_sym(rt, state, this, "kOptions");
    const merged = try spread_copy(rt, try get_name(rt, try get_sym(rt, state, this, "kOptions"), "settings"));
    _ = try exports_module.__copy_data_properties(rt, merged, settings, &.{});
    try put_name(rt, options, "settings", merged);
    return undefined_value;
}

//
// close(...arguments): net.Server's close with the same arguments, then closes every
// session gracefully.
//
fn close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const net_server = try get_name(rt, try shared(rt, state, "net"), "Server");
    const net_close = try get_name(rt, try get_name(rt, net_server, "prototype"), "close");
    // ReflectApply(NETServer.prototype.close, this, arguments)
    if (!object.is_callable(net_close)) {
        return @import("../errors.zig").throw_not_callable(rt, net_close, "function");
    }
    _ = try function.call(rt, net_close, call.this, call.arguments);
    try close_all_sessions(rt, state, call.this);
    return undefined_value;
}

//
// async [SymbolAsyncDispose](): awaits promisify(super.close).call(this). A native body
// cannot suspend, so it returns the async function's promise itself: rejected with what
// the synchronous part throws, else resolved with undefined once the awaited promise
// fulfills (one job after it, as the await's reaction is), or rejected with its reason.
//
fn async_dispose_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const outer = promise.create_intrinsic_promise(rt);
    const pending = async_dispose_start(rt, state, call.this) catch {
        promise.reject_promise(rt, outer, promise.take_exception(rt));
        return outer;
    };
    const promise_constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const awaited = promise.promise_resolve(rt, promise_constructor, pending) catch {
        promise.reject_promise(rt, outer, promise.take_exception(rt));
        return outer;
    };
    const on_fulfilled = make_arrow(rt, async_dispose_fulfilled_body, "", 1, state, outer, undefined_value);
    const on_rejected = make_arrow(rt, async_dispose_rejected_body, "", 1, state, outer, undefined_value);
    promise.perform_then(rt, awaited, on_fulfilled, on_rejected, null, undefined_value);
    return outer;
}

//
// The synchronous part of [SymbolAsyncDispose]: promisify(super.close).call(this), with
// the home object Http2Server.prototype.
//
fn async_dispose_start(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const home = try shared(rt, state, "servers.Http2ServerPrototype");
    const base = try object.get_prototype_of(rt, home);
    var super_close = undefined_value;
    if (value_module.is_object(base)) {
        super_close = try object.get(rt, base, define.key_of(rt, "close"), this);
    } else {
        super_close = try get_name(rt, base, "close");
    }
    const promised = try call_shared(rt, state, "promisify", undefined_value, &.{super_close});
    return invoke_name(rt, promised, "call", &.{this});
}

//
// Resumes [SymbolAsyncDispose] after its await fulfilled: the async function returns
// undefined.
//
fn async_dispose_fulfilled_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    promise.resolve_promise(rt, captured(call, 1), undefined_value);
    return undefined_value;
}

//
// Resumes [SymbolAsyncDispose] after its await rejected: the async function throws the
// reason.
//
fn async_dispose_rejected_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    promise.reject_promise(rt, captured(call, 1), argument(call, 0));
    return undefined_value;
}

//
// Http2Server.prototype[EventEmitter.captureRejectionSymbol](err, event, ...args): a
// rejected 'stream' listener answers the stream with 500, or destroys it when headers
// went out; a rejected 'request' listener answers with 500 and no headers, or destroys
// the response when it was sent; any other event goes to net.Server's handler.
//
fn capture_rejection_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try capture_rejection(rt, call);
    return node_shared.finish_construct(made, result);
}

fn capture_rejection(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const err = argument(call, 0);
    const event = argument(call, 1);
    var rest: []const Value = &.{};
    if (call.arguments.len > 2) {
        rest = call.arguments[2..];
    }
    const args = array.create_array_from(rt, rest);
    if (is_text(rt, event, "stream")) {
        // TODO(mcollina): we might want to match this with what we do on
        // the compat side.
        const stream = try get(rt, args, number(0));
        if (truthy(try get_name(rt, stream, "sentHeaders"))) {
            _ = try invoke_name(rt, stream, "destroy", &.{err});
        } else {
            const headers = object.create_plain_object(rt);
            _ = try exports_module.__define_data_property(rt, headers, try constant(rt, state, "HTTP2_HEADER_STATUS"), number(500));
            _ = try invoke_name(rt, stream, "respond", &.{headers});
            _ = try invoke_name(rt, stream, "end", &.{});
        }
        return undefined_value;
    }
    if (is_text(rt, event, "request")) {
        const res = try get(rt, args, number(1));
        if (!truthy(try get_name(rt, res, "headersSent")) and !truthy(try get_name(rt, res, "finished"))) {
            // Don't leak headers.
            const names = try invoke_name(rt, res, "getHeaderNames", &.{});
            const record = try iteration.get_iterator(rt, names, false);
            while (true) {
                const name = try iteration.step(rt, record);
                if (name == value_module.empty_value) {
                    break;
                }
                _ = invoke_name(rt, res, "removeHeader", &.{name}) catch |failure| {
                    iteration.close_on_throw(rt, record);
                    return failure;
                };
            }
            try put_name(rt, res, "statusCode", number(500));
            const codes = try get_name(rt, try shared(rt, state, "http"), "STATUS_CODES");
            _ = try invoke_name(rt, res, "end", &.{try get(rt, codes, number(500))});
        } else {
            _ = try invoke_name(rt, res, "destroy", &.{});
        }
        return undefined_value;
    }
    _ = try invoke_name(rt, args, "unshift", &.{ err, event });
    const net_server = try get_name(rt, try shared(rt, state, "net"), "Server");
    const capture_symbol = try get_name(rt, try shared(rt, state, "EventEmitter"), "captureRejectionSymbol");
    const handler = try get(rt, try get_name(rt, net_server, "prototype"), capture_symbol);
    _ = try reflect_apply(rt, handler, this, args);
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// connect, createServer and the settings functions.
// ---------------------------------------------------------------------------------------

//
// connect(authority, options, listener): a ClientHttp2Session over a connection to the
// authority, made by options.createConnection or by net.connect for http:, with listener
// as its 'connect' listener.
//
fn connect(rt: *Runtime, state: Value, authority_argument: Value, options_argument: Value, listener_argument: Value) Thrown!Value {
    var authority = authority_argument;
    var options = options_argument;
    var listener = listener_argument;
    if (is_function(options)) {
        listener = options;
        options = undefined_value;
    }
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ options, text(rt, "options") });
    options = try spread_copy(rt, options);
    var max_origin_set_size = try get_name(rt, options, "maxOriginSetSize");
    if (!value_module.is_nullish(max_origin_set_size)) {
        _ = try call_shared(rt, state, "validateNumber", undefined_value, &.{
            max_origin_set_size,
            text(rt, "options.maxOriginSetSize"),
            number(0),
        });
    } else {
        max_origin_set_size = number(default_max_origin_set_size);
    }
    try validate_session_options(rt, state, options);
    if (value_module.is_string(authority)) {
        authority = try construct_shared(rt, state, "URL", &.{authority});
    }
    const expected = array.create_array_from(rt, &.{ text(rt, "string"), text(rt, "Object"), text(rt, "URL") });
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ authority, text(rt, "authority"), expected });
    var protocol = try get_name(rt, authority, "protocol");
    if (!truthy(protocol)) {
        protocol = try get_name(rt, options, "protocol");
        if (!truthy(protocol)) {
            protocol = text(rt, "https:");
        }
    }
    var port_value = try get_name(rt, authority, "port");
    if (is_text(rt, port_value, "")) {
        port_value = if (is_text(rt, try get_name(rt, authority, "protocol"), "http:")) number(80) else number(443);
    } else {
        port_value = try get_name(rt, authority, "port");
    }
    const port = try operators.add(rt, text(rt, ""), port_value);
    var host = text(rt, "localhost");
    if (truthy(try get_name(rt, authority, "hostname"))) {
        host = try get_name(rt, authority, "hostname");
        if (is_text(rt, try get(rt, host, number(0)), "[")) {
            host = try invoke_name(rt, host, "slice", &.{ number(1), number(-1) });
        }
    } else if (truthy(try get_name(rt, authority, "host"))) {
        host = try get_name(rt, authority, "host");
    }
    var socket = undefined_value;
    if (is_function(try get_name(rt, options, "createConnection"))) {
        socket = try invoke_name(rt, options, "createConnection", &.{ authority, options });
    } else if (is_text(rt, protocol, "http:")) {
        const connect_options = object.create_plain_object(rt);
        node_shared.define_data(rt, connect_options, "port", port, attribute.default_data);
        node_shared.define_data(rt, connect_options, "host", host, attribute.default_data);
        _ = try exports_module.__copy_data_properties(rt, connect_options, options, &.{});
        socket = try invoke_name(rt, try shared(rt, state, "net"), "connect", &.{connect_options});
    } else if (is_text(rt, protocol, "https:")) {
        // Departure: node connects with tls.connect(port, host,
        // initializeTLSOptions(options, ...)) here; jsn has no node:tls, so https: throws
        // ERR_HTTP2_UNSUPPORTED_PROTOCOL as an unreachable protocol does.
        return throw_coded(rt, state, "ERR_HTTP2_UNSUPPORTED_PROTOCOL", &.{protocol});
    } else {
        return throw_coded(rt, state, "ERR_HTTP2_UNSUPPORTED_PROTOCOL", &.{protocol});
    }
    const session = try construct_shared(rt, state, "ClientHttp2Session", &.{ options, socket });
    // `${options.servername || host}:${port}`
    var servername = try get_name(rt, options, "servername");
    if (!truthy(servername)) {
        servername = host;
    }
    var authority_text = try conversions.to_string(rt, servername);
    authority_text = try string.concat(rt, authority_text, text(rt, ":"));
    authority_text = try string.concat(rt, authority_text, try conversions.to_string(rt, port));
    try put_sym(rt, state, session, "kAuthority", authority_text);
    try put_sym(rt, state, session, "kProtocol", protocol);
    try put_sym(rt, state, session, "kMaxOriginSetSize", max_origin_set_size);
    if (is_function(listener)) {
        try listen(rt, session, "connect", listener, true);
    }
    return session;
}

fn connect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try connect(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), argument(call, 2));
    return node_shared.finish_construct(made, result);
}

//
// connect[promisify.custom](authority, options): a promise of the session connect makes,
// fulfilled on its 'connect' and rejected on its first 'error'.
//
fn connect_promisified_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    // new Promise((resolve, reject) => { ... })
    const executor = make_arrow(rt, connect_executor_body, "", 2, state, argument(call, 0), argument(call, 1));
    const promise_constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const result = try function.construct(rt, promise_constructor, &.{executor}, promise_constructor);
    return node_shared.finish_construct(made, result);
}

//
// The executor of connect[promisify.custom]'s promise, with the authority and options
// captured: connects with a listener that takes the reject 'error' listener off and
// resolves with the session, and adds reject as a once 'error' listener.
//
fn connect_executor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const resolve = argument(call, 0);
    const reject = argument(call, 1);
    // The listener reads `server` when called, after connect returned it; it is kept in a
    // record the arrow captures, as the closure shares the binding.
    const record = object.create_object(rt, null_value);
    node_shared.define_data(rt, record, "resolve", resolve, attribute.default_data);
    node_shared.define_data(rt, record, "reject", reject, attribute.default_data);
    node_shared.define_data(rt, record, "server", undefined_value, attribute.default_data);
    const on_connect = make_arrow(rt, connect_resolve_body, "", 0, state, record, undefined_value);
    const server = try connect(rt, state, captured(call, 1), captured(call, 2), on_connect);
    try node_shared.set_property(rt, record, "server", server);
    try listen(rt, server, "error", reject, true);
    return undefined_value;
}

//
// The connect listener of connect[promisify.custom]: takes reject off the session's
// 'error' listeners and resolves with the session.
//
fn connect_resolve_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = captured(call, 1);
    const server = try node_shared.property(rt, record, "server");
    _ = try invoke_name(rt, server, "removeListener", &.{ text(rt, "error"), try node_shared.property(rt, record, "reject") });
    return function.call(rt, try node_shared.property(rt, record, "resolve"), undefined_value, &.{server});
}

//
// createServer(options, handler): a new Http2Server; a function as the first argument is
// the handler, with no options.
//
fn create_server_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    var handler = argument(call, 1);
    if (is_function(options)) {
        handler = options;
        options = try shared(rt, state, "kEmptyObject");
    }
    const result = try construct_shared(rt, state, "Http2Server", &.{ options, handler });
    return node_shared.finish_construct(made, result);
}

//
// getPackedSettings(settings): the payload of a SETTINGS frame holding the given
// settings, as a Buffer, suitable for the HTTP2-Settings header.
//
fn get_packed_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const settings = argument(call, 0);
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ settings, text(rt, "settings") });
    _ = try call_shared(rt, state, "validateSettings", undefined_value, &.{settings});
    _ = try call_shared(rt, state, "updateSettingsBuffer", undefined_value, &.{try spread_copy(rt, settings)});
    const result = try invoke_name(rt, try shared(rt, state, "binding"), "packSettings", &.{});
    return node_shared.finish_construct(made, result);
}

//
// getUnpackedSettings(buf, options = kEmptyObject): the settings a SETTINGS frame payload
// holds, by name, with unknown ids under customSettings, validated when options.validate
// is set.
//
fn get_unpacked_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try get_unpacked_settings(rt, call);
    return node_shared.finish_construct(made, result);
}

fn get_unpacked_settings(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const buf = argument(call, 0);
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = try shared(rt, state, "kEmptyObject");
    }
    const is_view = truthy(try call_shared(rt, state, "isArrayBufferView", undefined_value, &.{buf}));
    if (!is_view or try get_name(rt, buf, "length") == undefined_value) {
        const expected = array.create_array_from(rt, &.{ text(rt, "Buffer"), text(rt, "TypedArray") });
        return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "buf"), expected, buf });
    }
    const remainder = try operators.numeric(rt, .remainder, try get_name(rt, buf, "length"), number(6));
    if (!same(rt, remainder, number(0))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_PACKED_SETTINGS_LENGTH", &.{});
    }
    const settings = object.create_plain_object(rt);
    var offset: f64 = 0;
    while (try operators.compare(rt, .less, number(offset), try get_name(rt, buf, "length"))) {
        const id = try call_shared(rt, state, "readUInt16BE", undefined_value, &.{ buf, number(offset) });
        offset += 2;
        const value = try call_shared(rt, state, "readUInt32BE", undefined_value, &.{ buf, number(offset) });
        if (same(rt, id, try constant(rt, state, "NGHTTP2_SETTINGS_HEADER_TABLE_SIZE"))) {
            try put_name(rt, settings, "headerTableSize", value);
        } else if (same(rt, id, try constant(rt, state, "NGHTTP2_SETTINGS_ENABLE_PUSH"))) {
            try put_name(rt, settings, "enablePush", if (same(rt, value, number(0))) false_value else true_value);
        } else if (same(rt, id, try constant(rt, state, "NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS"))) {
            try put_name(rt, settings, "maxConcurrentStreams", value);
        } else if (same(rt, id, try constant(rt, state, "NGHTTP2_SETTINGS_INITIAL_WINDOW_SIZE"))) {
            try put_name(rt, settings, "initialWindowSize", value);
        } else if (same(rt, id, try constant(rt, state, "NGHTTP2_SETTINGS_MAX_FRAME_SIZE"))) {
            try put_name(rt, settings, "maxFrameSize", value);
        } else if (same(rt, id, try constant(rt, state, "NGHTTP2_SETTINGS_MAX_HEADER_LIST_SIZE"))) {
            // settings.maxHeaderListSize = settings.maxHeaderSize = value: the inner
            // assignment runs first.
            try put_name(rt, settings, "maxHeaderSize", value);
            try put_name(rt, settings, "maxHeaderListSize", value);
        } else if (same(rt, id, try constant(rt, state, "NGHTTP2_SETTINGS_ENABLE_CONNECT_PROTOCOL"))) {
            try put_name(rt, settings, "enableConnectProtocol", if (same(rt, value, number(0))) false_value else true_value);
        } else {
            if (!truthy(try get_name(rt, settings, "customSettings"))) {
                try put_name(rt, settings, "customSettings", object.create_plain_object(rt));
            }
            try put(rt, try get_name(rt, settings, "customSettings"), id, value);
        }
        offset += 4;
    }
    if (!value_module.is_nullish(options) and truthy(try get_name(rt, options, "validate"))) {
        _ = try call_shared(rt, state, "validateSettings", undefined_value, &.{settings});
    }
    return settings;
}

//
// performServerHandshake(socket, options = kEmptyObject): a ServerHttp2Session over the
// socket, with no server.
//
fn perform_server_handshake_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = try shared(rt, state, "kEmptyObject");
    }
    options = try initialize_options(rt, state, options);
    const result = try construct_shared(rt, state, "ServerHttp2Session", &.{ options, argument(call, 0), undefined_value });
    return node_shared.finish_construct(made, result);
}

// ---------------------------------------------------------------------------------------
// Setting up.
// ---------------------------------------------------------------------------------------

//
// Makes class Http2Server extends NETServer with its members in node's order, and the
// [EventEmitter.captureRejectionSymbol] method core.js assigns after it.
//
fn create_http2_server_class(rt: *Runtime, state: Value) Thrown!Value {
    const net_server = try get_name(rt, try shared(rt, state, "net"), "Server");
    const prototype = object.create_object(rt, try get_name(rt, net_server, "prototype"));
    const constructor = node_shared.create_class(rt, http2_server_constructor_body, "Http2Server", 2, prototype, net_server, state);
    define_method(rt, prototype, "setTimeout", set_timeout_body, 2, state);
    define_method(rt, prototype, "updateSettings", update_settings_body, 1, state);
    define_method(rt, prototype, "close", close_body, 0, state);
    define_symbol_method(rt, prototype, runtime_state.well_known_symbol(rt, .async_dispose), async_dispose_body, 0, state);
    node_shared.state_set(rt, state, "servers.Http2ServerPrototype", prototype);
    // Http2Server.prototype[EventEmitter.captureRejectionSymbol] = function(err, event,
    // ...args) { ... }: an anonymous function expression, assigned.
    const capture_symbol = try get_name(rt, try shared(rt, state, "EventEmitter"), "captureRejectionSymbol");
    const capture = node_shared.make_plain_function(rt, capture_rejection_body, "", 2, state);
    try put(rt, prototype, capture_symbol, capture);
    return constructor;
}

//
// Sets up core.js from connectionListener to the end, after setup_sessions: reads the
// binding constants and http's connection listener the range uses, makes its functions
// and the Http2Server class and puts each in the state under node's name, then puts
// http2.js's exports there.
//
pub fn setup_servers(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const binding = try shared(rt, state, "binding");
    const constants = try get_name(rt, binding, "constants");
    inline for (constant_names) |name| {
        node_shared.state_set(rt, state, "servers." ++ name, try get_name(rt, constants, name));
    }
    node_shared.state_set(rt, state, "servers.kSessionPriorityListenerCount", try get_name(rt, binding, "kSessionPriorityListenerCount"));
    // const { _connectionListener: httpConnectionListener } = http;
    node_shared.state_set(rt, state, "servers.httpConnectionListener", try get_name(rt, try shared(rt, state, "http"), "_connectionListener"));
    const functions = [_]struct { name: []const u8, body: NativeBody, length: u32 }{
        .{ .name = "connectionListener", .body = connection_listener_body, .length = 1 },
        .{ .name = "validateSessionOptions", .body = validate_session_options_body, .length = 1 },
        .{ .name = "initializeOptions", .body = initialize_options_body, .length = 1 },
        .{ .name = "closeAllSessions", .body = close_all_sessions_body, .length = 1 },
        .{ .name = "connect", .body = connect_body, .length = 3 },
        .{ .name = "createServer", .body = create_server_body, .length = 2 },
        .{ .name = "getPackedSettings", .body = get_packed_settings_body, .length = 1 },
        .{ .name = "getUnpackedSettings", .body = get_unpacked_settings_body, .length = 1 },
        .{ .name = "performServerHandshake", .body = perform_server_handshake_body, .length = 1 },
    };
    inline for (functions) |entry| {
        node_shared.state_set(rt, state, entry.name, node_shared.make_plain_function(rt, entry.body, entry.name, entry.length, state));
    }
    node_shared.state_set(rt, state, "Http2Server", try create_http2_server_class(rt, state));
    // ObjectDefineProperty(connect, promisify.custom, { value: assignFunctionName(
    // 'connect', function(authority, options) { ... }) }): not writable, enumerable or
    // configurable; the function expression is named 'connect'.
    const promisify_custom = try get_name(rt, try shared(rt, state, "promisify"), "custom");
    const promisified = node_shared.make_plain_function(rt, connect_promisified_body, "connect", 2, state);
    object.define_property_with_attributes(rt, try shared(rt, state, "connect"), promisify_custom, promisified, 0);
    // module.exports: the names http2.js re-exports that are not already in the state
    // under them.
    node_shared.state_set(rt, state, "constants", constants);
    node_shared.state_set(rt, state, "sensitiveHeaders", try shared(rt, state, "kSensitiveHeaders"));
    assert(try shared(rt, state, "getDefaultSettings") != undefined_value);
    assert(try shared(rt, state, "Http2ServerRequest") != undefined_value);
    assert(try shared(rt, state, "Http2ServerResponse") != undefined_value);
}

test {
    _ = @import("node-http2-server.test.zig");
}
