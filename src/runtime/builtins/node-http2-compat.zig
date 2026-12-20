//
// Implements lib/internal/http2/compat.js of node v26.15.0 in Zig: the compatibility
// layer that gives an HTTP/2 server node:http's request and response API. It holds
// Http2ServerRequest (a Readable over the server stream), Http2ServerResponse (a legacy
// Stream that answers on the server stream), the handler of the Proxy their `socket`
// getters return, the module's listener functions and onServerStream, the 'stream'
// listener core.js binds to the server. Each function is translated from node's
// JavaScript with its branches, checks, errors, warnings and events in node's order.
//
// The four node:http2 files share one state record (see node-http2.zig). setup_compat
// reads what compat.js imports from the state: the coded errors, validateString,
// validateFunction and validateObject, Stream, Readable and process, which
// evaluate_http2 put there, and binding (for binding.constants), kSocket, kRequest,
// kProxySocket, kConsumeInbound, assertValidPseudoHeader, getAuthority,
// checkIsHttpToken and validateLinkHeaderValue, which setup_util put there. It puts
// Http2ServerRequest, Http2ServerResponse and onServerStream in the state under those
// names, and keeps the module's own values (its symbols, the constants it destructured
// at load, its listener functions, the Proxy handler and its two warned flags) in the
// state under names starting "compat.", which no other file reads. docs/http2.md
// explains how node:http2 works.
//
// The departures from node, each noted where it is made:
// - assertValidHeader is wrapped in node's hideStackFrames, which recaptures the stack
//   of an error it throws, and throws each error's HideStackFramesError variant, made
//   with Error.stackTraceLimit at 0. jsn's errors have no such variant, so the error's
//   own class is used when the variant is missing, and the stack is left as made.
// - Http2ServerRequest.prototype._read checks `!state.closed` with node's internal
//   assert, which throws ERR_INTERNAL_ASSERTION; here it is a Zig assertion.
//
// compat.js's `process` is the one node's loader passes every internal module, not the
// global's current value, so the process object in the state is node's own.
//

const std = @import("std");
const array = @import("../array.zig");
const builtin_function = @import("function.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const exports_module = @import("../exports.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_builtins = @import("object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const proxy = @import("../proxy.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const NativeBody = define.NativeBody;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// The module's own symbols, as compat.js makes them at its top level: each state name
// (after "compat.") and the symbol's description.
//
const symbol_names = [_]struct { name: []const u8, description: []const u8 }{
    .{ .name = "kBeginSend", .description = "begin-send" },
    .{ .name = "kState", .description = "state" },
    .{ .name = "kStream", .description = "stream" },
    .{ .name = "kResponse", .description = "response" },
    .{ .name = "kHeaders", .description = "headers" },
    .{ .name = "kRawHeaders", .description = "rawHeaders" },
    .{ .name = "kTrailers", .description = "trailers" },
    .{ .name = "kRawTrailers", .description = "rawTrailers" },
    .{ .name = "kSetHeader", .description = "setHeader" },
    .{ .name = "kAppendHeader", .description = "appendHeader" },
    .{ .name = "kAborted", .description = "aborted" },
};

//
// The constants compat.js destructures from internalBinding('http2').constants when it
// loads, kept under "compat." and their names.
//
const constant_names = [_][]const u8{
    "HTTP2_HEADER_AUTHORITY",         "HTTP2_HEADER_CONNECTION",
    "HTTP2_HEADER_METHOD",            "HTTP2_HEADER_PATH",
    "HTTP2_HEADER_SCHEME",            "HTTP2_HEADER_STATUS",
    "HTTP_STATUS_CONTINUE",           "HTTP_STATUS_EARLY_HINTS",
    "HTTP_STATUS_EXPECTATION_FAILED", "HTTP_STATUS_METHOD_NOT_ALLOWED",
    "HTTP_STATUS_OK",
};

//
// The module's listener and helper functions, made once as compat.js declares them, so
// the same function is added and removed as a listener: state name, body and length.
//
const listener_functions = [_]struct { name: []const u8, body: NativeBody, length: u32 }{
    .{ .name = "onStreamData", .body = on_stream_data_body, .length = 1 },
    .{ .name = "onStreamTrailers", .body = on_stream_trailers_body, .length = 3 },
    .{ .name = "onStreamEnd", .body = on_stream_end_body, .length = 0 },
    .{ .name = "onStreamError", .body = on_stream_error_body, .length = 1 },
    .{ .name = "onRequestPause", .body = on_request_pause_body, .length = 0 },
    .{ .name = "onRequestResume", .body = on_request_resume_body, .length = 0 },
    .{ .name = "onStreamDrain", .body = on_stream_drain_body, .length = 0 },
    .{ .name = "onStreamAbortedRequest", .body = on_stream_aborted_request_body, .length = 0 },
    .{ .name = "onStreamAbortedResponse", .body = on_stream_aborted_response_body, .length = 0 },
    .{ .name = "resumeStream", .body = resume_stream_body, .length = 1 },
    .{ .name = "onStreamCloseRequest", .body = on_stream_close_request_body, .length = 0 },
    .{ .name = "onStreamTimeoutRequest", .body = on_stream_timeout_request_body, .length = 0 },
    .{ .name = "onStreamTimeoutResponse", .body = on_stream_timeout_response_body, .length = 0 },
    .{ .name = "onRequestClose", .body = on_request_close_body, .length = 0 },
    .{ .name = "onStreamTrailersReady", .body = on_stream_trailers_ready_body, .length = 0 },
    .{ .name = "onStreamCloseResponse", .body = on_stream_close_response_body, .length = 0 },
};

//
// Shorthands.
//
const text = node_shared.text_value;

//
// Returns the state value under `name` with the module's "compat." prefix.
//
fn own(rt: *Runtime, state: Value, comptime name: []const u8) Thrown!Value {
    return node_shared.state_get(rt, state, "compat." ++ name);
}

//
// Stores `value` in the state under `name` with the module's "compat." prefix.
//
fn set_own(rt: *Runtime, state: Value, comptime name: []const u8, value: Value) void {
    node_shared.state_set(rt, state, "compat." ++ name, value);
}

//
// Returns target[key] for any value, as a member read does: undefined and null throw.
//
fn get(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    return conversions.get_value_property(rt, target, key);
}

//
// Returns target.name, as a member read does.
//
fn get_name(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    return conversions.get_value_property(rt, target, define.key_of(rt, name));
}

//
// Returns target[symbol] for the module's own symbol `name`.
//
fn get_own_key(rt: *Runtime, state: Value, target: Value, comptime name: []const u8) Thrown!Value {
    return get(rt, target, try own(rt, state, name));
}

//
// Returns target[symbol] for the shared symbol `name` util.js made, such as kRequest.
//
fn get_shared_key(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!Value {
    return get(rt, target, try node_shared.state_get(rt, state, name));
}

//
// Assigns target[key] = value as strict code does: undefined and null throw, and so does
// an assignment that fails, such as one to a primitive.
//
fn put(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    if (value_module.is_object(target)) {
        return object.set_property(rt, target, key, value);
    }
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
    }
    const prototype = conversions.prototype_of_primitive(rt, target);
    if (!try object.set(rt, prototype, key, value, target)) {
        return errors.throw_type_error_key(rt, "Cannot create property '", key, "' on a primitive value");
    }
}

//
// Assigns target.name = value.
//
fn put_name(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    return put(rt, target, define.key_of(rt, name), value);
}

//
// Calls target[key](...arguments), as a method call does.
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
// Calls the function the state holds under `name`, such as validateString, with
// undefined as `this`.
//
fn call_shared(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const callee = try node_shared.state_get(rt, state, name);
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Calls the module's own function `name`, such as onStreamCloseResponse, with `this`.
//
fn call_own(rt: *Runtime, state: Value, comptime name: []const u8, this: Value, arguments: []const Value) Thrown!Value {
    const callee = try own(rt, state, name);
    return function.call(rt, callee, this, arguments);
}

//
// Makes node's coded error `name`, such as ERR_HTTP2_HEADERS_SENT, with `arguments`.
//
fn make_coded(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const constructor = try node_shared.state_get(rt, state, name);
    return node_shared.make_node_error(rt, constructor, arguments);
}

//
// Throws node's coded error `name` with `arguments`.
//
fn throw_coded(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, name);
    return node_shared.throw_node_error(rt, constructor, arguments);
}

//
// Throws `new ERR_X.HideStackFramesError(...arguments)`, as assertValidHeader does.
// Departure: jsn's errors have no HideStackFramesError variant, so the code's own class
// is used when the variant is missing.
//
fn throw_hidden(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    var constructor = try node_shared.state_get(rt, state, name);
    const variant = try get_name(rt, constructor, "HideStackFramesError");
    if (value_module.is_object(variant)) {
        constructor = variant;
    }
    return node_shared.throw_node_error(rt, constructor, arguments);
}

//
// Calls process.nextTick(...arguments).
//
fn next_tick(rt: *Runtime, state: Value, arguments: []const Value) Thrown!void {
    const process = try node_shared.state_get(rt, state, "process");
    _ = try invoke_name(rt, process, "nextTick", arguments);
}

//
// Returns whether `value` is the string `bytes`, as `value === 'bytes'` does.
//
fn is_text(rt: *Runtime, value: Value, bytes: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, bytes);
}

//
// Returns `typeof value === 'object'`: null and objects that are not functions.
//
fn is_object_type(value: Value) bool {
    return value == null_value or node_shared.has_object_type(value);
}

//
// Returns `typeof value === 'function'`.
//
fn is_function(value: Value) bool {
    return object.is_callable(value);
}

//
// Returns name.trim().toLowerCase(), calling the string methods as compat.js does.
//
fn trim_lower(rt: *Runtime, name: Value) Thrown!Value {
    const trimmed = try invoke_name(rt, name, "trim", &.{});
    return invoke_name(rt, trimmed, "toLowerCase", &.{});
}

//
// ObjectKeys(value): Object.keys with the original function, as primordials hold it.
//
fn object_keys(rt: *Runtime, value: Value) Thrown!Value {
    const target = try conversions.to_object(rt, value);
    return object_builtins.enumerable_own_properties(rt, target, .keys);
}

//
// ObjectHasOwn(target, key).
//
fn has_own(rt: *Runtime, target: Value, key: Value) Thrown!bool {
    const made = try conversions.to_object(rt, target);
    const property_key = try conversions.to_property_key(rt, key);
    var descriptor: PropertyDescriptor = .{};
    return object.get_own_property(rt, made, property_key, &descriptor);
}

//
// Returns the length of the array `list` as a number, as `list.length` reads it.
//
fn length_of(rt: *Runtime, list: Value) Thrown!f64 {
    return conversions.to_number(rt, try get_name(rt, list, "length"));
}

//
// Returns list[index].
//
fn at(rt: *Runtime, list: Value, index: f64) Thrown!Value {
    return get(rt, list, object.key_from_number(rt, index));
}

//
// Makes an object with a null prototype, as `{ __proto__: null }` does.
//
fn null_object(rt: *Runtime) Value {
    return object.create_object(rt, null_value);
}

//
// Defines the data property `name` of an object literal: enumerable, writable and
// configurable.
//
fn literal_field(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    node_shared.define_data(rt, target, name, value, attribute.default_data);
}

//
// Makes a function as a method of an object literal or an arrow function makes one: not
// a constructor, named `name`, with the state in its first slot.
//
fn make_method(rt: *Runtime, comptime body: NativeBody, name: []const u8, length: u32, state: Value) Value {
    const made = define.create_function(rt, body, text(rt, name), length);
    define.slots_of(made)[0] = state;
    return made;
}

//
// Defines a class method keyed by the module's symbol `key` on `prototype`, named
// "[description]" as a class names it, not enumerable.
//
fn define_symbol_method(
    rt: *Runtime,
    prototype: Value,
    key: Value,
    comptime body: NativeBody,
    length: u32,
    state: Value,
) void {
    assert(value_module.is_symbol(key));
    const made = define.create_function(rt, body, define.symbol_function_name(rt, key, ""), length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, prototype, key, made, attribute.writable | attribute.configurable);
}

//
// const assertValidHeader = hideStackFrames((name, value) => {...}): throws when `name`
// is not a header name a response may set, when it is a pseudo-header, or when `value` is
// missing, and warns once about a connection header other than `trailers`.
// Departure: node's hideStackFrames wrapper recaptures the thrown error's stack; the
// stack is left as made here.
//
fn assert_valid_header(rt: *Runtime, state: Value, name: Value, value: Value) Thrown!void {
    var invalid = is_text(rt, name, "") or !value_module.is_string(name);
    if (!invalid) {
        invalid = conversions.to_boolean(try invoke_name(rt, name, "includes", &.{text(rt, " ")}));
    }
    if (invalid) {
        return throw_hidden(rt, state, "ERR_INVALID_HTTP_TOKEN", &.{ text(rt, "Header name"), name });
    }
    if (try is_pseudo_header(rt, state, name)) {
        return throw_hidden(rt, state, "ERR_HTTP2_PSEUDOHEADER_NOT_ALLOWED", &.{});
    }
    if (value_module.is_nullish(value)) {
        return throw_hidden(rt, state, "ERR_HTTP2_INVALID_HEADER_VALUE", &.{ value, name });
    }
    if (!try is_connection_header_allowed(rt, state, name, value)) {
        try connection_header_message_warn(rt, state);
    }
}

//
// isPseudoHeader(name): whether `name` is :status, :method, :path, :authority or :scheme.
//
fn is_pseudo_header(rt: *Runtime, state: Value, name: Value) Thrown!bool {
    const names = [_][]const u8{
        "HTTP2_HEADER_STATUS",    "HTTP2_HEADER_METHOD", "HTTP2_HEADER_PATH",
        "HTTP2_HEADER_AUTHORITY", "HTTP2_HEADER_SCHEME",
    };
    inline for (names) |constant| {
        if (operators.strictly_equal(rt, name, try own(rt, state, constant))) {
            return true;
        }
    }
    return false;
}

//
// statusMessageWarn(): warns once that HTTP/2 has no status message.
//
fn status_message_warn(rt: *Runtime, state: Value) Thrown!void {
    if (try own(rt, state, "statusMessageWarned") == false_value) {
        const process = try node_shared.state_get(rt, state, "process");
        _ = try invoke_name(rt, process, "emitWarning", &.{
            text(rt, "Status message is not supported by HTTP/2 (RFC7540 8.1.2.4)"),
            text(rt, "UnsupportedWarning"),
        });
        set_own(rt, state, "statusMessageWarned", true_value);
    }
}

//
// isConnectionHeaderAllowed(name, value): a connection header is allowed only with the
// value 'trailers'.
//
fn is_connection_header_allowed(rt: *Runtime, state: Value, name: Value, value: Value) Thrown!bool {
    const connection = try own(rt, state, "HTTP2_HEADER_CONNECTION");
    return !operators.strictly_equal(rt, name, connection) or is_text(rt, value, "trailers");
}

//
// connectionHeaderMessageWarn(): warns once that a connection header is dropped.
//
fn connection_header_message_warn(rt: *Runtime, state: Value) Thrown!void {
    if (try own(rt, state, "statusConnectionHeaderWarned") == false_value) {
        const process = try node_shared.state_get(rt, state, "process");
        _ = try invoke_name(rt, process, "emitWarning", &.{
            text(rt, "The provided connection header is not valid, " ++
                "the value will be dropped from the header and " ++
                "will never be in use."),
            text(rt, "UnsupportedWarning"),
        });
        set_own(rt, state, "statusConnectionHeaderWarned", true_value);
    }
}

//
// onStreamData(chunk), a stream's 'data' listener: pushes the chunk to the request and
// pauses the stream when the request's buffer is full.
//
pub fn on_stream_data_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const request = try get_shared_key(rt, state, call.this, "kRequest");
    if (request == undefined_value) {
        return undefined_value;
    }
    const can_continue = try invoke_name(rt, request, "push", &.{argument(call, 0)});
    if (!conversions.to_boolean(can_continue)) {
        _ = try invoke_name(rt, call.this, "pause", &.{});
    }
    return undefined_value;
}

//
// onStreamTrailers(trailers, flags, rawTrailers), a stream's 'trailers' listener: copies
// the trailers onto the request's trailers and raw trailers.
//
pub fn on_stream_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const request = try get_shared_key(rt, state, call.this, "kRequest");
    if (request != undefined_value) {
        const trailers = try get_own_key(rt, state, request, "kTrailers");
        // ObjectAssign(request[kTrailers], trailers)
        const assign_arguments = [_]Value{ trailers, argument(call, 0) };
        const assign_call: NativeCall = .{
            .callee = call.callee,
            .this = undefined_value,
            .arguments = &assign_arguments,
            .new_target = undefined_value,
        };
        _ = try object_builtins.assign(rt, &assign_call);
        // request[kRawTrailers].push(...rawTrailers)
        const raw = try get_own_key(rt, state, request, "kRawTrailers");
        const push = try get_name(rt, raw, "push");
        const spread = array.create_array(rt, 0);
        const record = try iteration.get_iterator(rt, argument(call, 2), false);
        while (true) {
            const next = try iteration.step(rt, record);
            if (next == value_module.empty_value) {
                break;
            }
            array.append(rt, spread, next);
        }
        const values = try builtin_function.create_list_from_array_like(rt, spread);
        _ = try function.call(rt, push, raw, values);
    }
    return undefined_value;
}

//
// onStreamEnd(), a stream's 'end' listener: ends the request too.
//
pub fn on_stream_end_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const request = try get_shared_key(rt, state, call.this, "kRequest");
    if (request != undefined_value) {
        const again = try get_shared_key(rt, state, call.this, "kRequest");
        _ = try invoke_name(rt, again, "push", &.{null_value});
    }
    return undefined_value;
}

//
// onStreamError(error), a stream's 'error' listener: left blank on purpose, since errors
// in compatibility mode are not forwarded to the request and response.
//
pub fn on_stream_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// onRequestPause(), a request's 'pause' listener: pauses the stream.
//
pub fn on_request_pause_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try get_own_key(rt, state, call.this, "kStream");
    _ = try invoke_name(rt, stream, "pause", &.{});
    return undefined_value;
}

//
// onRequestResume(), a request's 'resume' listener: resumes the stream.
//
pub fn on_request_resume_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try get_own_key(rt, state, call.this, "kStream");
    _ = try invoke_name(rt, stream, "resume", &.{});
    return undefined_value;
}

//
// onStreamDrain(), a stream's 'drain' listener: the response emits 'drain'.
//
pub fn on_stream_drain_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const response = try get_own_key(rt, state, call.this, "kResponse");
    if (response != undefined_value) {
        _ = try invoke_name(rt, response, "emit", &.{text(rt, "drain")});
    }
    return undefined_value;
}

//
// onStreamAbortedRequest(), a stream's 'aborted' listener: marks an open request aborted
// and emits its 'aborted'.
//
pub fn on_stream_aborted_request_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const request = try get_shared_key(rt, state, call.this, "kRequest");
    if (request != undefined_value) {
        const request_state = try get_own_key(rt, state, request, "kState");
        if (try get_name(rt, request_state, "closed") == false_value) {
            try put(rt, request, try own(rt, state, "kAborted"), true_value);
            _ = try invoke_name(rt, request, "emit", &.{text(rt, "aborted")});
        }
    }
    return undefined_value;
}

//
// onStreamAbortedResponse(), a stream's 'aborted' listener for the response: does
// nothing, as node's does for now.
//
pub fn on_stream_aborted_response_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// resumeStream(stream): resumes the stream, on the next tick after a later _read.
//
pub fn resume_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try invoke_name(rt, argument(call, 0), "resume", &.{});
    return undefined_value;
}

//
// Returns the socket a proxy forwards to, as the handler's
// `stream.session !== undefined ? stream.session[kSocket] : stream` reads it, reading
// stream.session twice as node does.
//
fn proxy_reference(rt: *Runtime, state: Value, stream: Value) Thrown!Value {
    if (try get_name(rt, stream, "session") != undefined_value) {
        const session = try get_name(rt, stream, "session");
        return get_shared_key(rt, state, session, "kSocket");
    }
    return stream;
}

//
// Returns `stream[prop].bind(stream)`.
//
fn bound(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    const method = try get(rt, target, key);
    return invoke_name(rt, method, "bind", &.{target});
}

//
// proxySocketHandler.has(stream, prop): whether the stream or the socket it stands for
// has the property.
//
pub fn proxy_has_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const prop = argument(call, 1);
    const reference = try proxy_reference(rt, state, stream);
    if (try operators.has_property_operator(rt, prop, stream)) {
        return true_value;
    }
    return value_module.from_boolean(try operators.has_property_operator(rt, prop, reference));
}

//
// proxySocketHandler.get(stream, prop): the stream's own event, end, emit and destroy
// methods bound to it, its writable, destroyed and readable state, the session's or the
// stream's setTimeout, ERR_HTTP2_NO_SOCKET_MANIPULATION for write, read, pause and
// resume, and any other property from the session's socket, a function bound to it.
//
pub fn proxy_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const prop = argument(call, 1);
    const key = try conversions.to_property_key(rt, prop);
    if (is_text(rt, prop, "on") or is_text(rt, prop, "once") or is_text(rt, prop, "end") or
        is_text(rt, prop, "emit") or is_text(rt, prop, "destroy"))
    {
        return bound(rt, stream, key);
    }
    if (is_text(rt, prop, "writable") or is_text(rt, prop, "destroyed")) {
        return get(rt, stream, key);
    }
    if (is_text(rt, prop, "readable")) {
        if (conversions.to_boolean(try get_name(rt, stream, "destroyed"))) {
            return false_value;
        }
        const request = try get_shared_key(rt, state, stream, "kRequest");
        if (conversions.to_boolean(request)) {
            return get_name(rt, request, "readable");
        }
        return get_name(rt, stream, "readable");
    }
    if (is_text(rt, prop, "setTimeout")) {
        const session = try get_name(rt, stream, "session");
        if (session != undefined_value) {
            return bound(rt, session, key);
        }
        return bound(rt, stream, key);
    }
    if (is_text(rt, prop, "write") or is_text(rt, prop, "read") or is_text(rt, prop, "pause") or
        is_text(rt, prop, "resume"))
    {
        return throw_coded(rt, state, "ERR_HTTP2_NO_SOCKET_MANIPULATION", &.{});
    }
    const reference = try proxy_reference(rt, state, stream);
    const value = try get(rt, reference, key);
    if (is_function(value)) {
        return invoke_name(rt, value, "bind", &.{reference});
    }
    return value;
}

//
// ReflectGetPrototypeOf(target): the prototype of an object, a TypeError for anything
// else.
//
fn reflect_get_prototype_of(rt: *Runtime, target: Value) Thrown!Value {
    if (!value_module.is_object(target)) {
        return errors.throw_type_error(rt, "Reflect.getPrototypeOf called on non-object");
    }
    return object.get_prototype_of(rt, target);
}

//
// proxySocketHandler.getPrototypeOf(stream): the prototype of the session's socket, or of
// the stream when it has no session.
//
pub fn proxy_get_prototype_of_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    if (try get_name(rt, stream, "session") != undefined_value) {
        const session = try get_name(rt, stream, "session");
        return reflect_get_prototype_of(rt, try get_shared_key(rt, state, session, "kSocket"));
    }
    return reflect_get_prototype_of(rt, stream);
}

//
// proxySocketHandler.set(stream, prop, value): sets the stream's own state and event
// methods, the session's or the stream's setTimeout, throws
// ERR_HTTP2_NO_SOCKET_MANIPULATION for write, read, pause and resume, and sets any other
// property on the session's socket.
//
pub fn proxy_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const prop = argument(call, 1);
    const value = argument(call, 2);
    const key = try conversions.to_property_key(rt, prop);
    const own_names = [_][]const u8{ "writable", "readable", "destroyed", "on", "once", "end", "emit", "destroy" };
    for (own_names) |name| {
        if (is_text(rt, prop, name)) {
            try put(rt, stream, key, value);
            return true_value;
        }
    }
    if (is_text(rt, prop, "setTimeout")) {
        const session = try get_name(rt, stream, "session");
        if (session != undefined_value) {
            try put(rt, session, key, value);
        } else {
            try put(rt, stream, key, value);
        }
        return true_value;
    }
    if (is_text(rt, prop, "write") or is_text(rt, prop, "read") or is_text(rt, prop, "pause") or
        is_text(rt, prop, "resume"))
    {
        return throw_coded(rt, state, "ERR_HTTP2_NO_SOCKET_MANIPULATION", &.{});
    }
    const reference = try proxy_reference(rt, state, stream);
    try put(rt, reference, key, value);
    return true_value;
}

//
// onStreamCloseRequest(), a stream's 'close' listener for the request: marks the request
// closed, ends it, dumps unread data as node:http does, drops the stream's references
// and emits the request's 'close'.
//
pub fn on_stream_close_request_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const request = try get_shared_key(rt, state, call.this, "kRequest");
    if (request == undefined_value) {
        return undefined_value;
    }
    const request_state = try get_own_key(rt, state, request, "kState");
    try put_name(rt, request_state, "closed", true_value);
    _ = try invoke_name(rt, request, "push", &.{null_value});
    // If the user didn't interact with incoming data and didn't pipe it,
    // dump it for compatibility with http1
    if (!conversions.to_boolean(try get_name(rt, request_state, "didRead"))) {
        const readable_state = try get_name(rt, request, "_readableState");
        if (!conversions.to_boolean(try get_name(rt, readable_state, "resumeScheduled"))) {
            _ = try invoke_name(rt, request, "resume", &.{});
        }
    }
    try put(rt, call.this, try node_shared.state_get(rt, state, "kProxySocket"), null_value);
    try put(rt, call.this, try node_shared.state_get(rt, state, "kRequest"), undefined_value);
    _ = try invoke_name(rt, request, "emit", &.{text(rt, "close")});
    return undefined_value;
}

//
// onStreamTimeoutRequest(), a stream's 'timeout' listener: the request emits 'timeout'.
//
pub fn on_stream_timeout_request_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const request = try get_shared_key(rt, state, call.this, "kRequest");
    _ = try invoke_name(rt, request, "emit", &.{text(rt, "timeout")});
    return undefined_value;
}

//
// onStreamTimeoutResponse(), a stream's 'timeout' listener: the response emits 'timeout'.
//
pub fn on_stream_timeout_response_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const response = try get_own_key(rt, state, call.this, "kResponse");
    _ = try invoke_name(rt, response, "emit", &.{text(rt, "timeout")});
    return undefined_value;
}

//
// onRequestClose(), a request's 'close' listener: lets the stream take more inbound data.
//
pub fn on_request_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try get_own_key(rt, state, call.this, "kStream");
    _ = try invoke(rt, stream, try node_shared.state_get(rt, state, "kConsumeInbound"), &.{});
    return undefined_value;
}

//
// Returns the proxy the request's and response's socket getters give for `stream`,
// making it the first time: `stream[kProxySocket]`, or a new Proxy of the stream with
// proxySocketHandler stored there when it is null.
//
fn proxy_socket(rt: *Runtime, state: Value, stream: Value) Thrown!Value {
    const proxy_key = try node_shared.state_get(rt, state, "kProxySocket");
    const proxy_socket_value = try get(rt, stream, proxy_key);
    if (proxy_socket_value == null_value) {
        const handler = try own(rt, state, "proxySocketHandler");
        const made = try proxy.create(rt, stream, handler);
        try put(rt, stream, proxy_key, made);
        return made;
    }
    return proxy_socket_value;
}

//
// class Http2ServerRequest extends Readable, constructor(stream, headers, options,
// rawHeaders): a Readable with autoDestroy off, holding the stream, the headers and the
// raw headers, registered on the stream as its request, with the stream's listeners and
// its own pause, resume and close listeners added in node's order.
//
pub fn request_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Http2ServerRequest");
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const headers = argument(call, 1);
    const options = argument(call, 2);
    const raw_headers = argument(call, 3);
    // super({ autoDestroy: false, ...options });
    const super_options = object.create_plain_object(rt);
    literal_field(rt, super_options, "autoDestroy", false_value);
    _ = try exports_module.__copy_data_properties(rt, super_options, options, &.{});
    const parent = try object.get_prototype_of(rt, call.callee);
    const this = try function.construct(rt, parent, &.{super_options}, call.new_target);
    const request_state = object.create_plain_object(rt);
    literal_field(rt, request_state, "closed", false_value);
    literal_field(rt, request_state, "didRead", false_value);
    try put(rt, this, try own(rt, state, "kState"), request_state);
    // Headers in HTTP/1 are not initialized using Object.create(null) which,
    // although preferable, would simply break too much code. Ergo header
    // initialization using Object.create(null) in HTTP/2 is intentional.
    try put(rt, this, try own(rt, state, "kHeaders"), headers);
    try put(rt, this, try own(rt, state, "kRawHeaders"), raw_headers);
    try put(rt, this, try own(rt, state, "kTrailers"), object.create_plain_object(rt));
    try put(rt, this, try own(rt, state, "kRawTrailers"), node_shared.make_array(rt));
    try put(rt, this, try own(rt, state, "kStream"), stream);
    try put(rt, this, try own(rt, state, "kAborted"), false_value);
    try put(rt, stream, try node_shared.state_get(rt, state, "kProxySocket"), null_value);
    try put(rt, stream, try node_shared.state_get(rt, state, "kRequest"), this);
    // Pause the stream..
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "trailers"), try own(rt, state, "onStreamTrailers") });
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "end"), try own(rt, state, "onStreamEnd") });
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "error"), try own(rt, state, "onStreamError") });
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "aborted"), try own(rt, state, "onStreamAbortedRequest") });
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "close"), try own(rt, state, "onStreamCloseRequest") });
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "timeout"), try own(rt, state, "onStreamTimeoutRequest") });
    _ = try invoke_name(rt, this, "on", &.{ text(rt, "pause"), try own(rt, state, "onRequestPause") });
    _ = try invoke_name(rt, this, "on", &.{ text(rt, "resume"), try own(rt, state, "onRequestResume") });
    _ = try invoke_name(rt, this, "on", &.{ text(rt, "close"), try own(rt, state, "onRequestClose") });
    return this;
}

//
// get aborted(): whether the stream was aborted while the request was open.
//
pub fn request_aborted_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return get_own_key(rt, state, call.this, "kAborted");
}

//
// get complete(): the first truthy of aborted, readableEnded, the request's closed state
// and the stream's destroyed, or the last of them, as `||` gives.
//
pub fn request_complete_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const aborted = try get_own_key(rt, state, call.this, "kAborted");
    if (conversions.to_boolean(aborted)) {
        return aborted;
    }
    const ended = try get_name(rt, call.this, "readableEnded");
    if (conversions.to_boolean(ended)) {
        return ended;
    }
    const closed = try get_name(rt, try get_own_key(rt, state, call.this, "kState"), "closed");
    if (conversions.to_boolean(closed)) {
        return closed;
    }
    return get_name(rt, try get_own_key(rt, state, call.this, "kStream"), "destroyed");
}

//
// get stream(): the server stream.
//
pub fn request_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_own_key(rt, node_shared.state_of(call), call.this, "kStream");
}

//
// get headers(): the request's headers object.
//
pub fn request_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_own_key(rt, node_shared.state_of(call), call.this, "kHeaders");
}

//
// get rawHeaders(): the request's raw headers array.
//
pub fn request_raw_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_own_key(rt, node_shared.state_of(call), call.this, "kRawHeaders");
}

//
// get trailers(): the request's trailers object.
//
pub fn request_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_own_key(rt, node_shared.state_of(call), call.this, "kTrailers");
}

//
// get rawTrailers(): the request's raw trailers array.
//
pub fn request_raw_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_own_key(rt, node_shared.state_of(call), call.this, "kRawTrailers");
}

//
// get httpVersionMajor(): 2.
//
pub fn http_version_major_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(2);
}

//
// get httpVersionMinor(): 0.
//
pub fn http_version_minor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(0);
}

//
// get httpVersion(): '2.0'.
//
pub fn http_version_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return text(rt, "2.0");
}

//
// Http2ServerRequest's get socket(): the proxy standing for the stream's socket.
//
pub fn request_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try get_own_key(rt, state, call.this, "kStream");
    return proxy_socket(rt, state, stream);
}

//
// get connection(): this.socket, for both classes.
//
pub fn connection_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_name(rt, call.this, "socket");
}

//
// _read(nread): starts the data flowing from the stream the first time, and resumes the
// stream on the next tick after that.
// Departure: node checks `!state.closed` with its internal assert, which throws
// ERR_INTERNAL_ASSERTION; here it is a Zig assertion.
//
pub fn request_read_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const request_state = try get_own_key(rt, state, call.this, "kState");
    assert(!conversions.to_boolean(try get_name(rt, request_state, "closed")));
    if (!conversions.to_boolean(try get_name(rt, request_state, "didRead"))) {
        try put_name(rt, request_state, "didRead", true_value);
        const stream = try get_own_key(rt, state, call.this, "kStream");
        _ = try invoke_name(rt, stream, "on", &.{ text(rt, "data"), try own(rt, state, "onStreamData") });
    } else {
        const stream = try get_own_key(rt, state, call.this, "kStream");
        try next_tick(rt, state, &.{ try own(rt, state, "resumeStream"), stream });
    }
    return undefined_value;
}

//
// read(n): Readable's read through `super`, letting the stream take more inbound data
// when a chunk came out.
//
pub fn request_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    // super.read(n): the home object is Http2ServerRequest.prototype.
    const home = try own(rt, state, "requestPrototype");
    const base = try object.get_prototype_of(rt, home);
    if (!value_module.is_object(base)) {
        return errors.throw_property_of_nullish(rt, base, define.key_of(rt, "read"), "read");
    }
    const method = try object.get(rt, base, define.key_of(rt, "read"), call.this);
    const chunk = try function.call(rt, method, call.this, &.{argument(call, 0)});
    if (chunk != null_value) {
        const stream = try get_own_key(rt, state, call.this, "kStream");
        _ = try invoke(rt, stream, try node_shared.state_get(rt, state, "kConsumeInbound"), &.{});
    }
    return chunk;
}

//
// get method(): the request's :method header.
//
pub fn request_method_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    return get(rt, headers, try conversions.to_property_key(rt, try own(rt, state, "HTTP2_HEADER_METHOD")));
}

//
// set method(method): checks the method is a string that is not blank and sets the
// :method header.
//
pub fn request_method_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const method = argument(call, 0);
    _ = try call_shared(rt, state, "validateString", &.{ method, text(rt, "method") });
    const trimmed = try invoke_name(rt, method, "trim", &.{});
    if (is_text(rt, trimmed, "")) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "method"), method });
    }
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    const key = try conversions.to_property_key(rt, try own(rt, state, "HTTP2_HEADER_METHOD"));
    try put(rt, headers, key, method);
    return undefined_value;
}

//
// get authority(): getAuthority(headers), util.js's reading of :authority or host.
//
pub fn request_authority_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    return call_shared(rt, state, "getAuthority", &.{headers});
}

//
// get scheme(): the request's :scheme header.
//
pub fn request_scheme_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    return get(rt, headers, try conversions.to_property_key(rt, try own(rt, state, "HTTP2_HEADER_SCHEME")));
}

//
// get url(): the request's :path header.
//
pub fn request_url_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    return get(rt, headers, try conversions.to_property_key(rt, try own(rt, state, "HTTP2_HEADER_PATH")));
}

//
// set url(url): sets the request's :path header.
//
pub fn request_url_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    const key = try conversions.to_property_key(rt, try own(rt, state, "HTTP2_HEADER_PATH"));
    try put(rt, headers, key, argument(call, 0));
    return undefined_value;
}

//
// Http2ServerRequest's setTimeout(msecs, callback): sets the stream's timeout while the
// request is open, and returns the request.
//
pub fn request_set_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const request_state = try get_own_key(rt, state, call.this, "kState");
    if (!conversions.to_boolean(try get_name(rt, request_state, "closed"))) {
        const stream = try get_own_key(rt, state, call.this, "kStream");
        _ = try invoke_name(rt, stream, "setTimeout", &.{ argument(call, 0), argument(call, 1) });
    }
    return call.this;
}

//
// onStreamTrailersReady(), a stream's 'wantTrailers' listener: sends the response's
// trailers.
//
pub fn on_stream_trailers_ready_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const response = try get_own_key(rt, state, call.this, "kResponse");
    const trailers = try get_own_key(rt, state, response, "kTrailers");
    _ = try invoke_name(rt, call.this, "sendTrailers", &.{trailers});
    return undefined_value;
}

//
// onStreamCloseResponse(), a stream's 'close' listener for the response: unless the
// stream's headRequest no longer matches the response's, marks the response closed,
// drops the stream's references and wantTrailers listener, and emits the response's
// 'finish' and 'close'.
//
pub fn on_stream_close_response_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const response = try get_own_key(rt, state, call.this, "kResponse");
    if (response == undefined_value) {
        return undefined_value;
    }
    const response_state = try get_own_key(rt, state, response, "kState");
    const head_request = try get_name(rt, call.this, "headRequest");
    if (!operators.strictly_equal(rt, head_request, try get_name(rt, response_state, "headRequest"))) {
        return undefined_value;
    }
    try put_name(rt, response_state, "closed", true_value);
    try put(rt, call.this, try node_shared.state_get(rt, state, "kProxySocket"), null_value);
    _ = try invoke_name(rt, call.this, "removeListener", &.{
        text(rt, "wantTrailers"),
        try own(rt, state, "onStreamTrailersReady"),
    });
    try put(rt, call.this, try own(rt, state, "kResponse"), undefined_value);
    _ = try invoke_name(rt, response, "emit", &.{text(rt, "finish")});
    _ = try invoke_name(rt, response, "emit", &.{text(rt, "close")});
    return undefined_value;
}

//
// class Http2ServerResponse extends Stream, constructor(stream, options): a legacy
// Stream holding the stream, its headers, trailers and state, registered on the stream as
// its response, with the stream's listeners added in node's order.
//
pub fn response_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Http2ServerResponse");
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const parent = try object.get_prototype_of(rt, call.callee);
    const this = try function.construct(rt, parent, &.{argument(call, 1)}, call.new_target);
    const response_state = object.create_plain_object(rt);
    literal_field(rt, response_state, "closed", false_value);
    literal_field(rt, response_state, "ending", false_value);
    literal_field(rt, response_state, "destroyed", false_value);
    literal_field(rt, response_state, "headRequest", false_value);
    literal_field(rt, response_state, "sendDate", true_value);
    literal_field(rt, response_state, "statusCode", try own(rt, state, "HTTP_STATUS_OK"));
    try put(rt, this, try own(rt, state, "kState"), response_state);
    try put(rt, this, try own(rt, state, "kHeaders"), null_object(rt));
    try put(rt, this, try own(rt, state, "kTrailers"), null_object(rt));
    try put(rt, this, try own(rt, state, "kStream"), stream);
    try put(rt, stream, try node_shared.state_get(rt, state, "kProxySocket"), null_value);
    try put(rt, stream, try own(rt, state, "kResponse"), this);
    try put_name(rt, this, "writable", true_value);
    try put_name(rt, this, "req", try get_shared_key(rt, state, stream, "kRequest"));
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "drain"), try own(rt, state, "onStreamDrain") });
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "aborted"), try own(rt, state, "onStreamAbortedResponse") });
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "close"), try own(rt, state, "onStreamCloseResponse") });
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "wantTrailers"), try own(rt, state, "onStreamTrailersReady") });
    _ = try invoke_name(rt, stream, "on", &.{ text(rt, "timeout"), try own(rt, state, "onStreamTimeoutResponse") });
    return this;
}

//
// Returns this[kState].name for the response or request a method runs on.
//
fn state_field(rt: *Runtime, state: Value, this: Value, name: []const u8) Thrown!Value {
    return get_name(rt, try get_own_key(rt, state, this, "kState"), name);
}

//
// Returns this[kStream].name.
//
fn stream_field(rt: *Runtime, state: Value, this: Value, name: []const u8) Thrown!Value {
    return get_name(rt, try get_own_key(rt, state, this, "kStream"), name);
}

//
// get _header(): this.headersSent, which user-land modules such as finalhandler test.
//
pub fn response_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_name(rt, call.this, "headersSent");
}

//
// get writableEnded() and get finished(): whether end was called.
//
pub fn response_ending_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, node_shared.state_of(call), call.this, "ending");
}

//
// Http2ServerResponse's get socket(): undefined once the response is closed, as node:http
// drops the response's socket, and otherwise the proxy standing for the stream's socket.
//
pub fn response_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    // This is compatible with http1 which removes socket reference
    // only from ServerResponse but not IncomingMessage
    if (conversions.to_boolean(try state_field(rt, state, call.this, "closed"))) {
        return undefined_value;
    }
    const stream = try get_own_key(rt, state, call.this, "kStream");
    return proxy_socket(rt, state, stream);
}

//
// get stream(): the server stream.
//
pub fn response_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_own_key(rt, node_shared.state_of(call), call.this, "kStream");
}

//
// get headersSent(): the stream's headersSent.
//
pub fn response_headers_sent_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stream_field(rt, node_shared.state_of(call), call.this, "headersSent");
}

//
// get sendDate(): whether a date header is sent.
//
pub fn response_send_date_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, node_shared.state_of(call), call.this, "sendDate");
}

//
// set sendDate(bool): stores Boolean(bool).
//
pub fn response_send_date_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const response_state = try get_own_key(rt, state, call.this, "kState");
    const flag = value_module.from_boolean(conversions.to_boolean(argument(call, 0)));
    try put_name(rt, response_state, "sendDate", flag);
    return undefined_value;
}

//
// get statusCode(): the status code the response will send.
//
pub fn response_status_code_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, node_shared.state_of(call), call.this, "statusCode");
}

//
// set statusCode(code): takes code | 0, refusing an informational code with
// ERR_HTTP2_INFO_STATUS_NOT_ALLOWED and one out of 100 to 599 with
// ERR_HTTP2_STATUS_INVALID.
//
pub fn response_status_code_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const code = try conversions.to_int32(rt, argument(call, 0));
    if (code >= 100 and code < 200) {
        return throw_coded(rt, state, "ERR_HTTP2_INFO_STATUS_NOT_ALLOWED", &.{});
    }
    const code_value = value_module.from_number(@floatFromInt(code));
    if (code < 100 or code > 599) {
        return throw_coded(rt, state, "ERR_HTTP2_STATUS_INVALID", &.{code_value});
    }
    const response_state = try get_own_key(rt, state, call.this, "kState");
    try put_name(rt, response_state, "statusCode", code_value);
    return undefined_value;
}

//
// The writable getters a response passes through to its stream: writableCorked,
// writableHighWaterMark, writableObjectMode, writableFinished, writableLength and
// writableNeedDrain.
//
fn stream_getter(comptime name: []const u8) NativeBody {
    return struct {
        //
        // get name(): this[kStream].name.
        //
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return stream_field(rt, node_shared.state_of(call), call.this, name);
        }
    }.body;
}

//
// setTrailer(name, value): checks the name and value and stores the trailer under the
// trimmed, lower-case name.
//
pub fn set_trailer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var name = argument(call, 0);
    const value = argument(call, 1);
    _ = try call_shared(rt, state, "validateString", &.{ name, text(rt, "name") });
    name = try trim_lower(rt, name);
    try assert_valid_header(rt, state, name, value);
    const trailers = try get_own_key(rt, state, call.this, "kTrailers");
    try put(rt, trailers, try conversions.to_property_key(rt, name), value);
    return undefined_value;
}

//
// addTrailers(headers): this.setTrailer for each own enumerable key of `headers`.
//
pub fn add_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const headers = argument(call, 0);
    const keys = try object_keys(rt, headers);
    var index: f64 = 0;
    while (index < try length_of(rt, keys)) : (index += 1) {
        const key = try at(rt, keys, index);
        const value = try get(rt, headers, try conversions.to_property_key(rt, key));
        _ = try invoke_name(rt, call.this, "setTrailer", &.{ key, value });
    }
    return undefined_value;
}

//
// getHeader(name): the header set under the trimmed, lower-case name.
//
pub fn get_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var name = argument(call, 0);
    _ = try call_shared(rt, state, "validateString", &.{ name, text(rt, "name") });
    name = try trim_lower(rt, name);
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    return get(rt, headers, try conversions.to_property_key(rt, name));
}

//
// getHeaderNames(): the names of the headers set.
//
pub fn get_header_names_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return object_keys(rt, try get_own_key(rt, state, call.this, "kHeaders"));
}

//
// getHeaders(): a null-prototype copy of the headers set.
//
pub fn get_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const headers = null_object(rt);
    const source = try get_own_key(rt, state, call.this, "kHeaders");
    const keys = try object_keys(rt, source);
    var index: f64 = 0;
    while (index < try length_of(rt, keys)) : (index += 1) {
        const key = try conversions.to_property_key(rt, try at(rt, keys, index));
        try put(rt, headers, key, try get(rt, source, key));
    }
    return headers;
}

//
// hasHeader(name): whether a header is set under the trimmed, lower-case name.
//
pub fn has_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var name = argument(call, 0);
    _ = try call_shared(rt, state, "validateString", &.{ name, text(rt, "name") });
    name = try trim_lower(rt, name);
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    return value_module.from_boolean(try has_own(rt, headers, name));
}

//
// Throws ERR_HTTP2_HEADERS_SENT when the stream's headers are sent.
//
fn check_headers_not_sent(rt: *Runtime, state: Value, this: Value) Thrown!void {
    if (conversions.to_boolean(try stream_field(rt, state, this, "headersSent"))) {
        return throw_coded(rt, state, "ERR_HTTP2_HEADERS_SENT", &.{});
    }
}

//
// removeHeader(name): removes the header under the trimmed, lower-case name, or turns
// off the date header for 'date', refusing once the headers are sent.
//
pub fn remove_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var name = argument(call, 0);
    _ = try call_shared(rt, state, "validateString", &.{ name, text(rt, "name") });
    try check_headers_not_sent(rt, state, call.this);
    name = try trim_lower(rt, name);
    if (is_text(rt, name, "date")) {
        const response_state = try get_own_key(rt, state, call.this, "kState");
        try put_name(rt, response_state, "sendDate", false_value);
        return undefined_value;
    }
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    const key = try conversions.to_property_key(rt, name);
    // delete this[kHeaders][name], in strict code.
    const target = try conversions.to_object(rt, headers);
    if (!try object.delete(rt, target, key)) {
        return errors.throw_type_error_key(rt, "Cannot delete property '", key, "' of [object Object]");
    }
    return undefined_value;
}

//
// setHeader(name, value): sets a header through this[kSetHeader], refusing once the
// headers are sent.
//
pub fn set_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = argument(call, 0);
    _ = try call_shared(rt, state, "validateString", &.{ name, text(rt, "name") });
    try check_headers_not_sent(rt, state, call.this);
    _ = try invoke(rt, call.this, try own(rt, state, "kSetHeader"), &.{ name, argument(call, 1) });
    return undefined_value;
}

//
// The checks [kSetHeader] and [kAppendHeader] share: the trimmed, lower-case name, or
// null when a connection header is dropped. A pseudo-header is checked with util.js's
// assertValidPseudoHeader, and a name that is not an HTTP token destroys the response
// with ERR_INVALID_HTTP_TOKEN, as node does, and is still set.
//
fn checked_header_name(rt: *Runtime, state: Value, this: Value, given: Value, value: Value) Thrown!?Value {
    const name = try trim_lower(rt, given);
    try assert_valid_header(rt, state, name, value);
    if (!try is_connection_header_allowed(rt, state, name, value)) {
        return null;
    }
    const first = try get(rt, name, object.index_key(0));
    if (is_text(rt, first, ":")) {
        _ = try call_shared(rt, state, "assertValidPseudoHeader", &.{name});
    } else if (!conversions.to_boolean(try call_shared(rt, state, "checkIsHttpToken", &.{name}))) {
        const made = try make_coded(rt, state, "ERR_INVALID_HTTP_TOKEN", &.{ text(rt, "Header name"), name });
        _ = try invoke_name(rt, this, "destroy", &.{made});
    }
    return name;
}

//
// [kSetHeader](name, value): checks the header and stores it under the trimmed,
// lower-case name.
//
pub fn set_header_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 1);
    const name = try checked_header_name(rt, state, call.this, argument(call, 0), value) orelse {
        return undefined_value;
    };
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    try put(rt, headers, try conversions.to_property_key(rt, name), value);
    return undefined_value;
}

//
// appendHeader(name, value): appends a header value through this[kAppendHeader],
// refusing once the headers are sent.
//
pub fn append_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = argument(call, 0);
    _ = try call_shared(rt, state, "validateString", &.{ name, text(rt, "name") });
    try check_headers_not_sent(rt, state, call.this);
    _ = try invoke(rt, call.this, try own(rt, state, "kAppendHeader"), &.{ name, argument(call, 1) });
    return undefined_value;
}

//
// [kAppendHeader](name, value): checks the header, then sets it through setHeader when
// there is no value yet, or adds the value, or each value of an array, to the header's
// values, as OutgoingMessage.appendHeader does.
//
pub fn append_header_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 1);
    const name = try checked_header_name(rt, state, call.this, argument(call, 0), value) orelse {
        return undefined_value;
    };
    const key = try conversions.to_property_key(rt, name);
    // Handle various possible cases the same as OutgoingMessage.appendHeader:
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    if (headers == null_value or !conversions.to_boolean(try get(rt, headers, key))) {
        return invoke_name(rt, call.this, "setHeader", &.{ name, value });
    }
    if (!try object.is_array_or_throw(rt, try get(rt, headers, key))) {
        const list = node_shared.make_array(rt);
        array.append(rt, list, try get(rt, headers, key));
        try put(rt, headers, key, list);
    }
    const existing_values = try get(rt, headers, key);
    if (try object.is_array_or_throw(rt, value)) {
        const length = try length_of(rt, value);
        var index: f64 = 0;
        while (index < length) : (index += 1) {
            _ = try invoke_name(rt, existing_values, "push", &.{try at(rt, value, index)});
        }
    } else {
        _ = try invoke_name(rt, existing_values, "push", &.{value});
    }
    return undefined_value;
}

//
// get statusMessage(): warns once that HTTP/2 has no status message, and returns ''.
//
pub fn status_message_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try status_message_warn(rt, node_shared.state_of(call));
    return text(rt, "");
}

//
// set statusMessage(msg): warns once that HTTP/2 has no status message.
//
pub fn status_message_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try status_message_warn(rt, node_shared.state_of(call));
    return undefined_value;
}

//
// flushHeaders(): sends the headers with the status code set, unless the response is
// closed or they are sent.
//
pub fn flush_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const response_state = try get_own_key(rt, state, call.this, "kState");
    if (!conversions.to_boolean(try get_name(rt, response_state, "closed")) and
        !conversions.to_boolean(try stream_field(rt, state, call.this, "headersSent")))
    {
        const code = try get_name(rt, response_state, "statusCode");
        _ = try invoke_name(rt, call.this, "writeHead", &.{code});
    }
    return undefined_value;
}

//
// writeHead(statusCode, statusMessage, headers): adds the headers given, as an object,
// an array of pairs or a flat array of names and values, sets the status code and sends
// the headers. Does nothing once the response or the stream is closed, and refuses once
// the headers are sent.
//
pub fn write_head_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const status_code = argument(call, 0);
    const status_message = argument(call, 1);
    var headers = argument(call, 2);
    const response_state = try get_own_key(rt, state, this, "kState");
    if (conversions.to_boolean(try get_name(rt, response_state, "closed")) or
        conversions.to_boolean(try get_name(rt, try get_name(rt, this, "stream"), "destroyed")) or
        conversions.to_boolean(try get_name(rt, try get_name(rt, this, "stream"), "closed")))
    {
        return this;
    }
    try check_headers_not_sent(rt, state, this);
    if (value_module.is_string(status_message)) {
        try status_message_warn(rt, state);
    }
    if (headers == undefined_value and is_object_type(status_message)) {
        headers = status_message;
    }
    if (try object.is_array_or_throw(rt, headers)) {
        if (conversions.to_boolean(try get_own_key(rt, state, this, "kHeaders"))) {
            // Headers in obj should override previous headers but still
            // allow explicit duplicates. To do so, we first remove any
            // existing conflicts, then use appendHeader. This is the
            // slow path, which only applies when you use setHeader and
            // then pass headers in writeHead too.

            // We need to handle both the tuple and flat array formats, just
            // like the logic further below.
            if (try is_tuple_list(rt, headers)) {
                var n: f64 = 0;
                while (n < try length_of(rt, headers)) : (n += 1) {
                    const key = try at(rt, try at(rt, headers, n + 0), 0);
                    _ = try invoke_name(rt, this, "removeHeader", &.{key});
                }
            } else {
                var n: f64 = 0;
                while (n < try length_of(rt, headers)) : (n += 2) {
                    const key = try at(rt, headers, n + 0);
                    _ = try invoke_name(rt, this, "removeHeader", &.{key});
                }
            }
        }
        // Append all the headers provided in the array:
        const append_key = try own(rt, state, "kAppendHeader");
        if (try is_tuple_list(rt, headers)) {
            var i: f64 = 0;
            while (i < try length_of(rt, headers)) : (i += 1) {
                const header = try at(rt, headers, i);
                _ = try invoke(rt, this, append_key, &.{ try at(rt, header, 0), try at(rt, header, 1) });
            }
        } else {
            if (operators.number_remainder(try length_of(rt, headers), 2) != 0) {
                return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "headers"), headers });
            }
            var i: f64 = 0;
            while (i < try length_of(rt, headers)) : (i += 2) {
                _ = try invoke(rt, this, append_key, &.{ try at(rt, headers, i), try at(rt, headers, i + 1) });
            }
        }
    } else if (is_object_type(headers)) {
        const keys = try object_keys(rt, headers);
        const set_key = try own(rt, state, "kSetHeader");
        var i: f64 = 0;
        while (i < try length_of(rt, keys)) : (i += 1) {
            const key = try at(rt, keys, i);
            const value = try get(rt, headers, try conversions.to_property_key(rt, key));
            _ = try invoke(rt, this, set_key, &.{ key, value });
        }
    }
    try put_name(rt, response_state, "statusCode", status_code);
    _ = try invoke(rt, this, try own(rt, state, "kBeginSend"), &.{});
    return this;
}

//
// Returns `headers.length && ArrayIsArray(headers[0])`, which writeHead uses to tell an
// array of [name, value] pairs from a flat array.
//
fn is_tuple_list(rt: *Runtime, headers: Value) Thrown!bool {
    if (!conversions.to_boolean(try get_name(rt, headers, "length"))) {
        return false;
    }
    return object.is_array_or_throw(rt, try at(rt, headers, 0));
}

//
// cork(): corks the stream.
//
pub fn cork_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try invoke_name(rt, try get_own_key(rt, state, call.this, "kStream"), "cork", &.{});
    return undefined_value;
}

//
// uncork(): uncorks the stream.
//
pub fn uncork_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try invoke_name(rt, try get_own_key(rt, state, call.this, "kStream"), "uncork", &.{});
    return undefined_value;
}

//
// write(chunk, encoding, cb): writes to the stream, sending the headers first when they
// are not sent. After end it fails with ERR_STREAM_WRITE_AFTER_END, once closed with
// ERR_HTTP2_INVALID_STREAM (passed to the callback on the next tick and destroying the
// response), and once destroyed it returns false.
//
pub fn write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const chunk = argument(call, 0);
    var encoding = argument(call, 1);
    var cb = argument(call, 2);
    const response_state = try get_own_key(rt, state, call.this, "kState");
    if (is_function(encoding)) {
        cb = encoding;
        encoding = text(rt, "utf8");
    }
    var err = undefined_value;
    if (conversions.to_boolean(try get_name(rt, response_state, "ending"))) {
        err = try make_coded(rt, state, "ERR_STREAM_WRITE_AFTER_END", &.{});
    } else if (conversions.to_boolean(try get_name(rt, response_state, "closed"))) {
        err = try make_coded(rt, state, "ERR_HTTP2_INVALID_STREAM", &.{});
    } else if (conversions.to_boolean(try get_name(rt, response_state, "destroyed"))) {
        return false_value;
    }
    if (conversions.to_boolean(err)) {
        if (is_function(cb)) {
            try next_tick(rt, state, &.{ cb, err });
        }
        _ = try invoke_name(rt, call.this, "destroy", &.{err});
        return false_value;
    }
    const stream = try get_own_key(rt, state, call.this, "kStream");
    if (!conversions.to_boolean(try get_name(rt, stream, "headersSent"))) {
        _ = try invoke_name(rt, call.this, "writeHead", &.{try get_name(rt, response_state, "statusCode")});
    }
    return invoke_name(rt, stream, "write", &.{ chunk, encoding, cb });
}

//
// end(chunk, encoding, cb): writes the last chunk, marks the response ending, sends the
// headers when they are not sent and ends the stream, or runs the close handling when
// the response or the stream is already closed. The callback runs on 'finish'.
//
pub fn end_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var chunk = argument(call, 0);
    var encoding = argument(call, 1);
    var cb = argument(call, 2);
    const stream = try get_own_key(rt, state, this, "kStream");
    const response_state = try get_own_key(rt, state, this, "kState");
    if (is_function(chunk)) {
        cb = chunk;
        chunk = null_value;
    } else if (is_function(encoding)) {
        cb = encoding;
        encoding = text(rt, "utf8");
    }
    var done = conversions.to_boolean(try get_name(rt, response_state, "closed"));
    if (!done) {
        done = conversions.to_boolean(try get_name(rt, response_state, "ending"));
    }
    if (done) {
        const own_head = try get_name(rt, response_state, "headRequest");
        done = operators.strictly_equal(rt, own_head, try get_name(rt, stream, "headRequest"));
    }
    if (done) {
        if (is_function(cb)) {
            try next_tick(rt, state, &.{cb});
        }
        return this;
    }
    if (!value_module.is_nullish(chunk)) {
        _ = try invoke_name(rt, this, "write", &.{ chunk, encoding });
    }
    try put_name(rt, response_state, "headRequest", try get_name(rt, stream, "headRequest"));
    try put_name(rt, response_state, "ending", true_value);
    if (is_function(cb)) {
        if (conversions.to_boolean(try get_name(rt, stream, "writableEnded"))) {
            _ = try invoke_name(rt, this, "once", &.{ text(rt, "finish"), cb });
        } else {
            _ = try invoke_name(rt, stream, "once", &.{ text(rt, "finish"), cb });
        }
    }
    if (!conversions.to_boolean(try get_name(rt, stream, "headersSent"))) {
        _ = try invoke_name(rt, this, "writeHead", &.{try state_field(rt, state, this, "statusCode")});
    }
    if (conversions.to_boolean(try state_field(rt, state, this, "closed")) or
        conversions.to_boolean(try get_name(rt, stream, "destroyed")))
    {
        _ = try call_own(rt, state, "onStreamCloseResponse", stream, &.{});
    } else {
        _ = try invoke_name(rt, stream, "end", &.{});
    }
    return this;
}

//
// destroy(err): destroys the stream with `err`, once.
//
pub fn response_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const response_state = try get_own_key(rt, state, call.this, "kState");
    if (conversions.to_boolean(try get_name(rt, response_state, "destroyed"))) {
        return undefined_value;
    }
    try put_name(rt, response_state, "destroyed", true_value);
    const stream = try get_own_key(rt, state, call.this, "kStream");
    _ = try invoke_name(rt, stream, "destroy", &.{argument(call, 0)});
    return undefined_value;
}

//
// Http2ServerResponse's setTimeout(msecs, callback): sets the stream's timeout unless
// the response is closed.
//
pub fn response_set_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (conversions.to_boolean(try state_field(rt, state, call.this, "closed"))) {
        return undefined_value;
    }
    const stream = try get_own_key(rt, state, call.this, "kStream");
    _ = try invoke_name(rt, stream, "setTimeout", &.{ argument(call, 0), argument(call, 1) });
    return undefined_value;
}

//
// createPushResponse(headers, callback): pushes a stream with `headers` and passes the
// callback a response for it, or ERR_HTTP2_INVALID_STREAM on the next tick once the
// response is closed.
//
pub fn create_push_response_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const headers = argument(call, 0);
    const callback = argument(call, 1);
    _ = try call_shared(rt, state, "validateFunction", &.{ callback, text(rt, "callback") });
    if (conversions.to_boolean(try state_field(rt, state, call.this, "closed"))) {
        const err = try make_coded(rt, state, "ERR_HTTP2_INVALID_STREAM", &.{});
        try next_tick(rt, state, &.{ callback, err });
        return undefined_value;
    }
    const done = make_method(rt, push_done_body, "", 4, state);
    define.slots_of(done)[1] = callback;
    const stream = try get_own_key(rt, state, call.this, "kStream");
    _ = try invoke_name(rt, stream, "pushStream", &.{ headers, object.create_plain_object(rt), done });
    return undefined_value;
}

//
// The arrow function createPushResponse passes pushStream, (err, stream, headers,
// options): passes the error to the callback, or a new Http2ServerResponse for the
// pushed stream.
//
pub fn push_done_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const callback = define.slots_of(call.callee)[1];
    const err = argument(call, 0);
    if (conversions.to_boolean(err)) {
        _ = try function.call(rt, callback, undefined_value, &.{err});
        return undefined_value;
    }
    const constructor = try own(rt, state, "Http2ServerResponse");
    const response = try function.construct(rt, constructor, &.{argument(call, 1)}, constructor);
    _ = try function.call(rt, callback, undefined_value, &.{ null_value, response });
    return undefined_value;
}

//
// [kBeginSend](): sends the headers with the status code, asking for trailers, ending
// the stream when the response is ending and sending a date when sendDate is set.
//
pub fn begin_send_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const response_state = try get_own_key(rt, state, call.this, "kState");
    const headers = try get_own_key(rt, state, call.this, "kHeaders");
    const status_key = try conversions.to_property_key(rt, try own(rt, state, "HTTP2_HEADER_STATUS"));
    try put(rt, headers, status_key, try get_name(rt, response_state, "statusCode"));
    const options = object.create_plain_object(rt);
    literal_field(rt, options, "endStream", try get_name(rt, response_state, "ending"));
    literal_field(rt, options, "waitForTrailers", true_value);
    literal_field(rt, options, "sendDate", try get_name(rt, response_state, "sendDate"));
    const stream = try get_own_key(rt, state, call.this, "kStream");
    _ = try invoke_name(rt, stream, "respond", &.{ headers, options });
    return undefined_value;
}

//
// writeInformation(statusCode, headers): sends an informational (1xx) response with the
// headers given, refusing a code out of 100 to 199 and 101 with ERR_HTTP2_STATUS_INVALID,
// and returns whether it was sent.
//
pub fn write_information_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const status_code = argument(call, 0);
    const headers = argument(call, 1);
    var invalid = !value_module.is_number(status_code);
    if (!invalid) {
        const code = value_module.to_number_unchecked(status_code);
        invalid = code < 100 or code > 199;
    }
    if (invalid) {
        return throw_coded(rt, state, "ERR_HTTP2_STATUS_INVALID", &.{status_code});
    }
    if (value_module.to_number_unchecked(status_code) == 101) {
        return throw_coded(rt, state, "ERR_HTTP2_STATUS_INVALID", &.{status_code});
    }
    const stream = try get_own_key(rt, state, call.this, "kStream");
    if (conversions.to_boolean(try get_name(rt, stream, "headersSent")) or
        conversions.to_boolean(try state_field(rt, state, call.this, "closed")))
    {
        return false_value;
    }
    const out_headers = null_object(rt);
    if (!value_module.is_nullish(headers)) {
        _ = try call_shared(rt, state, "validateObject", &.{ headers, text(rt, "headers") });
        const keys = try object_keys(rt, headers);
        var i: f64 = 0;
        while (i < try length_of(rt, keys)) : (i += 1) {
            const key = try conversions.to_property_key(rt, try at(rt, keys, i));
            try put(rt, out_headers, key, try get(rt, headers, key));
        }
    }
    const status_key = try conversions.to_property_key(rt, try own(rt, state, "HTTP2_HEADER_STATUS"));
    try put(rt, out_headers, status_key, status_code);
    _ = try invoke_name(rt, stream, "additionalHeaders", &.{out_headers});
    return true_value;
}

//
// writeContinue(): sends a 100 Continue. Like node's, it takes no callback.
//
pub fn write_continue_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return invoke_name(rt, call.this, "writeInformation", &.{try own(rt, state, "HTTP_STATUS_CONTINUE")});
}

//
// writeEarlyHints(hints): sends a 103 Early Hints with the hints' link header and its
// other headers checked, and returns false when the link header is empty.
//
pub fn write_early_hints_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const hints = argument(call, 0);
    _ = try call_shared(rt, state, "validateObject", &.{ hints, text(rt, "hints") });
    const headers = null_object(rt);
    const link_header_value = try call_shared(rt, state, "validateLinkHeaderValue", &.{try get_name(rt, hints, "link")});
    // for (const key of ObjectKeys(hints)): ObjectKeys gives a fresh array, which the
    // loop walks in order.
    const keys = try object_keys(rt, hints);
    const count = try length_of(rt, keys);
    var i: f64 = 0;
    while (i < count) : (i += 1) {
        const key = try at(rt, keys, i);
        if (!is_text(rt, key, "link")) {
            const name = try trim_lower(rt, key);
            const property_key = try conversions.to_property_key(rt, key);
            try assert_valid_header(rt, state, name, try get(rt, hints, property_key));
            if (!conversions.to_boolean(try call_shared(rt, state, "checkIsHttpToken", &.{name}))) {
                return throw_coded(rt, state, "ERR_INVALID_HTTP_TOKEN", &.{ text(rt, "Header name"), name });
            }
            try put(rt, headers, try conversions.to_property_key(rt, name), try get(rt, hints, property_key));
        }
    }
    const link_length = try get_name(rt, link_header_value, "length");
    if (operators.strictly_equal(rt, link_length, value_module.from_number(0))) {
        return false_value;
    }
    try put_name(rt, headers, "Link", link_header_value);
    return invoke_name(rt, call.this, "writeInformation", &.{
        try own(rt, state, "HTTP_STATUS_EARLY_HINTS"),
        headers,
    });
}

//
// onServerStream(ServerRequest, ServerResponse, stream, headers, flags, rawHeaders), the
// server's 'stream' listener core.js binds to the server and the two classes: makes the
// request and response, then emits 'connect' for CONNECT (answering 405 when nobody
// listens), 'checkContinue' or 'request' for `expect: 100-continue` (sending 100
// Continue before 'request'), 'checkExpectation' for other expectations (answering 417
// when nobody listens), and 'request' otherwise.
//
pub fn on_server_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const server = call.this;
    const server_request = argument(call, 0);
    const server_response = argument(call, 1);
    const stream = argument(call, 2);
    const headers = argument(call, 3);
    const raw_headers = argument(call, 5);
    const request = try function.construct(rt, server_request, &.{ stream, headers, undefined_value, raw_headers }, server_request);
    const response = try function.construct(rt, server_response, &.{stream}, server_response);
    // Check for the CONNECT method
    const method_key = try conversions.to_property_key(rt, try own(rt, state, "HTTP2_HEADER_METHOD"));
    const method = try get(rt, headers, method_key);
    if (is_text(rt, method, "CONNECT")) {
        const heard = try invoke_name(rt, server, "emit", &.{ text(rt, "connect"), request, response });
        if (!conversions.to_boolean(heard)) {
            try put_name(rt, response, "statusCode", try own(rt, state, "HTTP_STATUS_METHOD_NOT_ALLOWED"));
            _ = try invoke_name(rt, response, "end", &.{});
        }
        return undefined_value;
    }
    // Check for Expectations
    if (try get_name(rt, headers, "expect") != undefined_value) {
        if (is_text(rt, try get_name(rt, headers, "expect"), "100-continue")) {
            const count = try invoke_name(rt, server, "listenerCount", &.{text(rt, "checkContinue")});
            if (conversions.to_boolean(count)) {
                _ = try invoke_name(rt, server, "emit", &.{ text(rt, "checkContinue"), request, response });
            } else {
                _ = try invoke_name(rt, response, "writeContinue", &.{});
                _ = try invoke_name(rt, server, "emit", &.{ text(rt, "request"), request, response });
            }
        } else if (conversions.to_boolean(try invoke_name(rt, server, "listenerCount", &.{text(rt, "checkExpectation")}))) {
            _ = try invoke_name(rt, server, "emit", &.{ text(rt, "checkExpectation"), request, response });
        } else {
            try put_name(rt, response, "statusCode", try own(rt, state, "HTTP_STATUS_EXPECTATION_FAILED"));
            _ = try invoke_name(rt, response, "end", &.{});
        }
        return undefined_value;
    }
    _ = try invoke_name(rt, server, "emit", &.{ text(rt, "request"), request, response });
    return undefined_value;
}

//
// Defines the class methods `methods` on `prototype` in order: not enumerable, as a
// class defines them.
//
fn define_methods(
    rt: *Runtime,
    prototype: Value,
    comptime methods: []const struct { name: []const u8, body: NativeBody, length: u32 },
    state: Value,
) void {
    inline for (methods) |method| {
        _ = node_shared.define_method_on(rt, prototype, method.name, method.body, method.length, state, false);
    }
}

//
// Defines a class accessor on `prototype`: not enumerable, as a class defines it.
//
fn define_accessor(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime getter: NativeBody,
    comptime setter: ?NativeBody,
    state: Value,
) void {
    node_shared.define_accessor_on(rt, prototype, name, getter, setter, state, false);
}

//
// Makes class Http2ServerRequest extends Readable, with its members in node's order.
//
fn create_request_class(rt: *Runtime, state: Value) Thrown!Value {
    const readable = try node_shared.state_get(rt, state, "Readable");
    const prototype = object.create_object(rt, try get_name(rt, readable, "prototype"));
    const constructor = node_shared.create_class(rt, request_constructor_body, "Http2ServerRequest", 4, prototype, readable, state);
    define_accessor(rt, prototype, "aborted", request_aborted_body, null, state);
    define_accessor(rt, prototype, "complete", request_complete_body, null, state);
    define_accessor(rt, prototype, "stream", request_stream_body, null, state);
    define_accessor(rt, prototype, "headers", request_headers_body, null, state);
    define_accessor(rt, prototype, "rawHeaders", request_raw_headers_body, null, state);
    define_accessor(rt, prototype, "trailers", request_trailers_body, null, state);
    define_accessor(rt, prototype, "rawTrailers", request_raw_trailers_body, null, state);
    define_accessor(rt, prototype, "httpVersionMajor", http_version_major_body, null, state);
    define_accessor(rt, prototype, "httpVersionMinor", http_version_minor_body, null, state);
    define_accessor(rt, prototype, "httpVersion", http_version_body, null, state);
    define_accessor(rt, prototype, "socket", request_socket_body, null, state);
    define_accessor(rt, prototype, "connection", connection_body, null, state);
    define_methods(rt, prototype, &.{
        .{ .name = "_read", .body = request_read_internal_body, .length = 1 },
        .{ .name = "read", .body = request_read_body, .length = 1 },
    }, state);
    define_accessor(rt, prototype, "method", request_method_get_body, request_method_set_body, state);
    define_accessor(rt, prototype, "authority", request_authority_body, null, state);
    define_accessor(rt, prototype, "scheme", request_scheme_body, null, state);
    define_accessor(rt, prototype, "url", request_url_get_body, request_url_set_body, state);
    define_methods(rt, prototype, &.{
        .{ .name = "setTimeout", .body = request_set_timeout_body, .length = 2 },
    }, state);
    set_own(rt, state, "requestPrototype", prototype);
    return constructor;
}

//
// Makes class Http2ServerResponse extends Stream, with its members in node's order.
//
fn create_response_class(rt: *Runtime, state: Value) Thrown!Value {
    const stream_class = try node_shared.state_get(rt, state, "Stream");
    const prototype = object.create_object(rt, try get_name(rt, stream_class, "prototype"));
    const constructor = node_shared.create_class(rt, response_constructor_body, "Http2ServerResponse", 2, prototype, stream_class, state);
    define_accessor(rt, prototype, "_header", response_header_body, null, state);
    define_accessor(rt, prototype, "writableEnded", response_ending_body, null, state);
    define_accessor(rt, prototype, "finished", response_ending_body, null, state);
    define_accessor(rt, prototype, "socket", response_socket_body, null, state);
    define_accessor(rt, prototype, "connection", connection_body, null, state);
    define_accessor(rt, prototype, "stream", response_stream_body, null, state);
    define_accessor(rt, prototype, "headersSent", response_headers_sent_body, null, state);
    define_accessor(rt, prototype, "sendDate", response_send_date_get_body, response_send_date_set_body, state);
    define_accessor(rt, prototype, "statusCode", response_status_code_get_body, response_status_code_set_body, state);
    define_accessor(rt, prototype, "writableCorked", stream_getter("writableCorked"), null, state);
    define_accessor(rt, prototype, "writableHighWaterMark", stream_getter("writableHighWaterMark"), null, state);
    define_accessor(rt, prototype, "writableObjectMode", stream_getter("writableObjectMode"), null, state);
    define_accessor(rt, prototype, "writableFinished", stream_getter("writableFinished"), null, state);
    define_accessor(rt, prototype, "writableLength", stream_getter("writableLength"), null, state);
    define_accessor(rt, prototype, "writableNeedDrain", stream_getter("writableNeedDrain"), null, state);
    define_methods(rt, prototype, &.{
        .{ .name = "setTrailer", .body = set_trailer_body, .length = 2 },
        .{ .name = "addTrailers", .body = add_trailers_body, .length = 1 },
        .{ .name = "getHeader", .body = get_header_body, .length = 1 },
        .{ .name = "getHeaderNames", .body = get_header_names_body, .length = 0 },
        .{ .name = "getHeaders", .body = get_headers_body, .length = 0 },
        .{ .name = "hasHeader", .body = has_header_body, .length = 1 },
        .{ .name = "removeHeader", .body = remove_header_body, .length = 1 },
        .{ .name = "setHeader", .body = set_header_body, .length = 2 },
    }, state);
    define_symbol_method(rt, prototype, try own(rt, state, "kSetHeader"), set_header_internal_body, 2, state);
    define_methods(rt, prototype, &.{
        .{ .name = "appendHeader", .body = append_header_body, .length = 2 },
    }, state);
    define_symbol_method(rt, prototype, try own(rt, state, "kAppendHeader"), append_header_internal_body, 2, state);
    define_accessor(rt, prototype, "statusMessage", status_message_get_body, status_message_set_body, state);
    define_methods(rt, prototype, &.{
        .{ .name = "flushHeaders", .body = flush_headers_body, .length = 0 },
        .{ .name = "writeHead", .body = write_head_body, .length = 3 },
        .{ .name = "cork", .body = cork_body, .length = 0 },
        .{ .name = "uncork", .body = uncork_body, .length = 0 },
        .{ .name = "write", .body = write_body, .length = 3 },
        .{ .name = "end", .body = end_body, .length = 3 },
        .{ .name = "destroy", .body = response_destroy_body, .length = 1 },
        .{ .name = "setTimeout", .body = response_set_timeout_body, .length = 2 },
        .{ .name = "createPushResponse", .body = create_push_response_body, .length = 2 },
    }, state);
    define_symbol_method(rt, prototype, try own(rt, state, "kBeginSend"), begin_send_body, 0, state);
    define_methods(rt, prototype, &.{
        .{ .name = "writeInformation", .body = write_information_body, .length = 2 },
        .{ .name = "writeContinue", .body = write_continue_body, .length = 0 },
        .{ .name = "writeEarlyHints", .body = write_early_hints_body, .length = 1 },
    }, state);
    return constructor;
}

//
// Makes proxySocketHandler, the object literal with the has, get, getPrototypeOf and set
// traps of the Proxy the socket getters return.
//
fn create_proxy_socket_handler(rt: *Runtime, state: Value) Value {
    const handler = object.create_plain_object(rt);
    literal_field(rt, handler, "has", make_method(rt, proxy_has_body, "has", 2, state));
    literal_field(rt, handler, "get", make_method(rt, proxy_get_body, "get", 2, state));
    literal_field(rt, handler, "getPrototypeOf", make_method(rt, proxy_get_prototype_of_body, "getPrototypeOf", 1, state));
    literal_field(rt, handler, "set", make_method(rt, proxy_set_body, "set", 3, state));
    return handler;
}

//
// Sets up compat.js, after setup_util: makes its symbols, reads the constants it
// destructures from binding.constants, makes its listener functions, the Proxy handler,
// the two classes and onServerStream, and puts Http2ServerRequest, Http2ServerResponse
// and onServerStream in the state.
//
pub fn setup_compat(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    inline for (symbol_names) |entry| {
        set_own(rt, state, entry.name, symbol.create_symbol(rt, text(rt, entry.description)));
    }
    const binding = try node_shared.state_get(rt, state, "binding");
    const constants = try get_name(rt, binding, "constants");
    inline for (constant_names) |name| {
        set_own(rt, state, name, try get_name(rt, constants, name));
    }
    set_own(rt, state, "statusMessageWarned", false_value);
    set_own(rt, state, "statusConnectionHeaderWarned", false_value);
    inline for (listener_functions) |entry| {
        set_own(rt, state, entry.name, node_shared.make_plain_function(rt, entry.body, entry.name, entry.length, state));
    }
    set_own(rt, state, "proxySocketHandler", create_proxy_socket_handler(rt, state));
    const request_class = try create_request_class(rt, state);
    const response_class = try create_response_class(rt, state);
    set_own(rt, state, "Http2ServerResponse", response_class);
    const on_server_stream = node_shared.make_plain_function(rt, on_server_stream_body, "onServerStream", 6, state);
    node_shared.state_set(rt, state, "onServerStream", on_server_stream);
    node_shared.state_set(rt, state, "Http2ServerRequest", request_class);
    node_shared.state_set(rt, state, "Http2ServerResponse", response_class);
}

test {
    _ = @import("node-http2-compat.test.zig");
}
