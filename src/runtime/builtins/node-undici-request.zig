//
// undici's lib/core/request.js and lib/core/diagnostics.js, as node v26.15.0 bundles them
// (undici 8.14.1): the Request a dispatcher sends, with its RequestController and header
// checks, and the diagnostics channels undici publishes to, with the debug logging that
// NODE_DEBUG=undici, fetch or websocket turns on. docs/fetch.md explains the design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");
const errors = @import("node-undici-errors.zig");
const util = @import("node-undici-util.zig");
const u = @import("node-undici-shared.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = u.argument;
const undefined_value = u.undefined_value;
const null_value = u.null_value;
const true_value = u.true_value;
const false_value = u.false_value;

const request_symbols = [_][2][]const u8{
    .{ "request.kHandler", "handler" },
    .{ "request.kController", "controller" },
    .{ "request.kResume", "resume" },
};

// constants.js wellknownHeaderNames.
const wellknown_header_names = [_][]const u8{
    "Accept",                          "Accept-Encoding",                     "Accept-Language",                  "Accept-Ranges",
    "Access-Control-Allow-Credentials", "Access-Control-Allow-Headers",       "Access-Control-Allow-Methods",     "Access-Control-Allow-Origin",
    "Access-Control-Expose-Headers",   "Access-Control-Max-Age",              "Access-Control-Request-Headers",   "Access-Control-Request-Method",
    "Age",                             "Allow",                               "Alt-Svc",                          "Alt-Used",
    "Authorization",                   "Cache-Control",                       "Clear-Site-Data",                  "Connection",
    "Content-Disposition",             "Content-Encoding",                    "Content-Language",                 "Content-Length",
    "Content-Location",                "Content-Range",                       "Content-Security-Policy",          "Content-Security-Policy-Report-Only",
    "Content-Type",                    "Cookie",                              "Cross-Origin-Embedder-Policy",     "Cross-Origin-Opener-Policy",
    "Cross-Origin-Resource-Policy",    "Date",                                "Device-Memory",                    "Downlink",
    "ECT",                             "ETag",                                "Expect",                           "Expect-CT",
    "Expires",                         "Forwarded",                           "From",                             "Host",
    "If-Match",                        "If-Modified-Since",                   "If-None-Match",                    "If-Range",
    "If-Unmodified-Since",             "Keep-Alive",                          "Last-Modified",                    "Link",
    "Location",                        "Max-Forwards",                        "Origin",                           "Permissions-Policy",
    "Pragma",                          "Proxy-Authenticate",                  "Proxy-Authorization",              "RTT",
    "Range",                           "Referer",                             "Referrer-Policy",                  "Refresh",
    "Retry-After",                     "Sec-WebSocket-Accept",                "Sec-WebSocket-Extensions",         "Sec-WebSocket-Key",
    "Sec-WebSocket-Protocol",          "Sec-WebSocket-Version",               "Server",                           "Server-Timing",
    "Service-Worker-Allowed",          "Service-Worker-Navigation-Preload",   "Set-Cookie",                       "SourceMap",
    "Strict-Transport-Security",       "Supports-Loading-Mode",               "TE",                               "Timing-Allow-Origin",
    "Trailer",                         "Transfer-Encoding",                   "Upgrade",                          "Upgrade-Insecure-Requests",
    "User-Agent",                      "Vary",                                "Via",                              "WWW-Authenticate",
    "X-Content-Type-Options",          "X-DNS-Prefetch-Control",              "X-Frame-Options",                  "X-Permitted-Cross-Domain-Policies",
    "X-Powered-By",                    "X-Requested-With",                    "X-XSS-Protection",
};

const channel_names = [_][2][]const u8{
    .{ "beforeConnect", "undici:client:beforeConnect" },
    .{ "connected", "undici:client:connected" },
    .{ "connectError", "undici:client:connectError" },
    .{ "sendHeaders", "undici:client:sendHeaders" },
    .{ "create", "undici:request:create" },
    .{ "bodySent", "undici:request:bodySent" },
    .{ "bodyChunkSent", "undici:request:bodyChunkSent" },
    .{ "bodyChunkReceived", "undici:request:bodyChunkReceived" },
    .{ "headers", "undici:request:headers" },
    .{ "trailers", "undici:request:trailers" },
    .{ "error", "undici:request:error" },
    .{ "open", "undici:websocket:open" },
    .{ "close", "undici:websocket:close" },
    .{ "socketError", "undici:websocket:socket_error" },
    .{ "ping", "undici:websocket:ping" },
    .{ "pong", "undici:websocket:pong" },
    .{ "proxyConnected", "undici:proxy:connected" },
};

//
// Makes the RequestController and Request classes and the channels, and turns on the debug
// logging as diagnostics.js does when it loads. state must hold diagnosticsChannel and
// util.
//
pub fn setup(rt: *Runtime, state: Value) Thrown!void {
    try u.make_symbols(rt, state, &request_symbols);
    try setup_diagnostics(rt, state);
    const object_class = try u.global(rt, "Object");
    const controller = try u.make_class(rt, state, construct_controller, "RequestController", 1, object_class);
    try u.method(rt, state, controller, "pause", controller_pause, 0);
    try u.method(rt, state, controller, "resume", controller_resume, 0);
    try u.method(rt, state, controller, "abort", controller_abort, 1);
    try u.getter(rt, state, controller, "aborted", controller_aborted);
    try u.getter(rt, state, controller, "reason", controller_reason);
    try u.getter(rt, state, controller, "paused", controller_paused);
    node_shared.state_set(rt, state, "RequestController", controller);
    node_shared.state_set(rt, state, "requestControllers", try u.construct_global(rt, "WeakMap", &.{}));

    const request = try u.make_class(rt, state, construct_request, "Request", 3, object_class);
    try u.method(rt, state, request, "onBodySent", request_on_body_sent, 1);
    try u.method(rt, state, request, "onRequestSent", request_on_request_sent, 0);
    try u.method(rt, state, request, "onRequestStart", request_on_request_start, 2);
    try u.method(rt, state, request, "onResponseStarted", request_on_response_started, 0);
    try u.method(rt, state, request, "onResponseStart", request_on_response_start, 4);
    try u.method(rt, state, request, "onResponseData", request_on_response_data, 1);
    try u.method(rt, state, request, "onRequestUpgrade", request_on_request_upgrade, 3);
    try u.method(rt, state, request, "onResponseEnd", request_on_response_end, 1);
    try u.method(rt, state, request, "onResponseError", request_on_response_error, 1);
    try u.method(rt, state, request, "onFinally", request_on_finally, 0);
    try u.method(rt, state, request, "onQueuedAbort", request_on_queued_abort, 1);
    try u.method(rt, state, request, "addHeader", request_add_header, 2);
    node_shared.state_set(rt, state, "CoreRequest", request);
}

// ---------------------------------------------------------------------------------------
// diagnostics.js

fn setup_diagnostics(rt: *Runtime, state: Value) Thrown!void {
    const channel_module = try u.held(rt, state, "diagnosticsChannel");
    const channels = u.plain(rt);
    for (channel_names) |pair| {
        try u.put(rt, channels, pair[0], try u.call(rt, channel_module, "channel", &.{u.text(rt, pair[1])}));
    }
    node_shared.state_set(rt, state, "channels", channels);
    const node_util = try u.held(rt, state, "util");
    const undici_log = try u.call(rt, node_util, "debuglog", &.{u.text(rt, "undici")});
    const fetch_log = try u.call(rt, node_util, "debuglog", &.{u.text(rt, runtime_state.label("fetch"))});
    const websocket_log = try u.call(rt, node_util, "debuglog", &.{u.text(rt, "websocket")});
    node_shared.state_set(rt, state, "trackingClientEvents", false_value);
    node_shared.state_set(rt, state, "trackingRequestEvents", false_value);
    node_shared.state_set(rt, state, "trackingWebSocketEvents", false_value);
    const undici_enabled = u.truthy(try u.get(rt, undici_log, "enabled"));
    const fetch_enabled = u.truthy(try u.get(rt, fetch_log, "enabled"));
    if (undici_enabled or fetch_enabled) {
        try track_client_events(rt, state, if (fetch_enabled) fetch_log else undici_log);
        try track_request_events(rt, state, if (fetch_enabled) fetch_log else undici_log);
    }
    if (u.truthy(try u.get(rt, websocket_log, "enabled"))) {
        try track_client_events(rt, state, if (undici_enabled) undici_log else websocket_log);
        try track_websocket_events(rt, state, websocket_log);
    }
}

fn has_subscribers(rt: *Runtime, state: Value, name: []const u8) Thrown!bool {
    return u.truthy(try u.get(rt, try u.get(rt, try u.held(rt, state, "channels"), name), "hasSubscribers"));
}

//
// channels.<name>.hasSubscribers and channels.<name>.publish(message).
//
pub fn publish(rt: *Runtime, state: Value, name: []const u8, message: Value) Thrown!void {
    const channel = try u.get(rt, try u.held(rt, state, "channels"), name);
    _ = try u.call(rt, channel, "publish", &.{message});
}

pub fn subscribed(rt: *Runtime, state: Value, name: []const u8) Thrown!bool {
    return has_subscribers(rt, state, name);
}

fn subscribe(rt: *Runtime, state: Value, name: []const u8, comptime body: u.NativeBody, debug_log: Value) Thrown!void {
    const listener = u.closure(rt, body, "", 1, state, debug_log);
    _ = try u.call(rt, try u.held(rt, state, "diagnosticsChannel"), "subscribe", &.{ u.text(rt, name), listener });
}

fn track_client_events(rt: *Runtime, state: Value, debug_log: Value) Thrown!void {
    if (u.truthy(try u.held(rt, state, "trackingClientEvents"))) return;
    if (try has_subscribers(rt, state, "beforeConnect") or try has_subscribers(rt, state, "connected") or
        try has_subscribers(rt, state, "connectError") or try has_subscribers(rt, state, "sendHeaders"))
    {
        node_shared.state_set(rt, state, "trackingClientEvents", true_value);
        return;
    }
    node_shared.state_set(rt, state, "trackingClientEvents", true_value);
    try subscribe(rt, state, "undici:client:beforeConnect", log_before_connect, debug_log);
    try subscribe(rt, state, "undici:client:connected", log_connected, debug_log);
    try subscribe(rt, state, "undici:client:connectError", log_connect_error, debug_log);
    try subscribe(rt, state, "undici:client:sendHeaders", log_send_headers, debug_log);
}

fn track_request_events(rt: *Runtime, state: Value, debug_log: Value) Thrown!void {
    if (u.truthy(try u.held(rt, state, "trackingRequestEvents"))) return;
    if (try has_subscribers(rt, state, "headers") or try has_subscribers(rt, state, "trailers") or try has_subscribers(rt, state, "error")) {
        node_shared.state_set(rt, state, "trackingRequestEvents", true_value);
        return;
    }
    node_shared.state_set(rt, state, "trackingRequestEvents", true_value);
    try subscribe(rt, state, "undici:request:headers", log_headers, debug_log);
    try subscribe(rt, state, "undici:request:trailers", log_trailers, debug_log);
    try subscribe(rt, state, "undici:request:error", log_error, debug_log);
}

fn track_websocket_events(rt: *Runtime, state: Value, debug_log: Value) Thrown!void {
    if (u.truthy(try u.held(rt, state, "trackingWebSocketEvents"))) return;
    if (try has_subscribers(rt, state, "open") or try has_subscribers(rt, state, "close") or
        try has_subscribers(rt, state, "socketError") or try has_subscribers(rt, state, "ping") or try has_subscribers(rt, state, "pong"))
    {
        node_shared.state_set(rt, state, "trackingWebSocketEvents", true_value);
        return;
    }
    node_shared.state_set(rt, state, "trackingWebSocketEvents", true_value);
    try subscribe(rt, state, "undici:websocket:open", log_websocket_open, debug_log);
    try subscribe(rt, state, "undici:websocket:close", log_websocket_close, debug_log);
    try subscribe(rt, state, "undici:websocket:socket_error", log_websocket_error, debug_log);
    try subscribe(rt, state, "undici:websocket:ping", log_websocket_ping, debug_log);
    try subscribe(rt, state, "undici:websocket:pong", log_websocket_pong, debug_log);
}

fn port_suffix(rt: *Runtime, port: Value) Thrown!Value {
    if (!u.truthy(port)) return u.text(rt, "");
    return u.concat(rt, &.{ u.text(rt, ":"), port });
}

fn log_connect_params(rt: *Runtime, call_info: *const NativeCall, format: []const u8, extra: ?Value) Thrown!Value {
    const event = argument(call_info, 0);
    const params = try u.get(rt, event, "connectParams");
    const host = try u.get(rt, params, "host");
    const port = try u.get(rt, params, "port");
    const protocol = try u.get(rt, params, "protocol");
    const version = try u.get(rt, params, "version");
    const debug_log = u.context_of(call_info);
    if (extra) |message| {
        _ = try u.invoke(rt, debug_log, undefined_value, &.{ u.text(rt, format), host, try port_suffix(rt, port), protocol, version, message });
    } else {
        _ = try u.invoke(rt, debug_log, undefined_value, &.{ u.text(rt, format), host, try port_suffix(rt, port), protocol, version });
    }
    return undefined_value;
}

fn log_before_connect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return log_connect_params(rt, call_info, "connecting to %s%s using %s%s", null);
}

fn log_connected(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return log_connect_params(rt, call_info, "connected to %s%s using %s%s", null);
}

fn log_connect_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const failure = try u.get(rt, argument(call_info, 0), "error");
    return log_connect_params(rt, call_info, "connection to %s%s using %s%s errored - %s", try u.get(rt, failure, "message"));
}

fn request_fields(rt: *Runtime, event: Value) Thrown![3]Value {
    const request = try u.get(rt, event, "request");
    return .{ try u.get(rt, request, "method"), try u.get(rt, request, "path"), try u.get(rt, request, "origin") };
}

fn log_send_headers(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const fields = try request_fields(rt, argument(call_info, 0));
    _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{ u.text(rt, "sending request to %s %s%s"), fields[0], fields[2], fields[1] });
    return undefined_value;
}

fn log_headers(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const event = argument(call_info, 0);
    const fields = try request_fields(rt, event);
    const status = try u.get(rt, try u.get(rt, event, "response"), "statusCode");
    _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{ u.text(rt, "received response to %s %s%s - HTTP %d"), fields[0], fields[2], fields[1], status });
    return undefined_value;
}

fn log_trailers(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const fields = try request_fields(rt, argument(call_info, 0));
    _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{ u.text(rt, "trailers received from %s %s%s"), fields[0], fields[2], fields[1] });
    return undefined_value;
}

fn log_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const event = argument(call_info, 0);
    const fields = try request_fields(rt, event);
    const message = try u.get(rt, try u.get(rt, event, "error"), "message");
    _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{ u.text(rt, "request to %s %s%s errored - %s"), fields[0], fields[2], fields[1], message });
    return undefined_value;
}

fn log_websocket_open(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const event = argument(call_info, 0);
    const address = try u.get(rt, event, "address");
    if (!u.nullish(address)) {
        _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{ u.text(rt, "connection opened %s%s"), try u.get(rt, address, "address"), try port_suffix(rt, try u.get(rt, address, "port")) });
    } else {
        _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{u.text(rt, "connection opened")});
    }
    return undefined_value;
}

fn log_websocket_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const event = argument(call_info, 0);
    const websocket = try u.get(rt, event, "websocket");
    _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{ u.text(rt, "closed connection to %s - %s %s"), try u.get(rt, websocket, "url"), try u.get(rt, event, "code"), try u.get(rt, event, "reason") });
    return undefined_value;
}

fn log_websocket_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{ u.text(rt, "connection errored - %s"), try u.get(rt, argument(call_info, 0), "message") });
    return undefined_value;
}

fn log_websocket_ping(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{u.text(rt, "ping received")});
    return undefined_value;
}

fn log_websocket_pong(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try u.invoke(rt, u.context_of(call_info), undefined_value, &.{u.text(rt, "pong received")});
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// RequestController: #paused, #reason, #aborted and #abort live in a record in the
// requestControllers WeakMap.

fn controller_record(rt: *Runtime, state: Value, controller: Value) Thrown!Value {
    const record = try u.call(rt, try u.held(rt, state, "requestControllers"), "get", &.{controller});
    if (record == undefined_value) {
        return @import("../errors.zig").throw_type_error(rt, "Cannot read private member from an object whose class did not declare it");
    }
    return record;
}

pub fn construct_controller(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "RequestController");
    const prototype = try node_shared.prototype_from_new_target(rt, call_info, try u.get(rt, try u.held(rt, state, "RequestController"), "prototype"));
    const made = object.create_object(rt, prototype);
    return init_controller(rt, state, made, argument(call_info, 0));
}

fn init_controller(rt: *Runtime, state: Value, made: Value, abort: Value) Thrown!Value {
    const record = u.plain(rt);
    try u.put(rt, record, "paused", false_value);
    try u.put(rt, record, "reason", null_value);
    try u.put(rt, record, "aborted", false_value);
    try u.put(rt, record, "abort", abort);
    _ = try u.call(rt, try u.held(rt, state, "requestControllers"), "set", &.{ made, record });
    try u.sput(rt, state, made, "request.kResume", null_value);
    try u.put(rt, made, "rawHeaders", null_value);
    try u.put(rt, made, "rawTrailers", null_value);
    return made;
}

//
// new RequestController(abort), from native code.
//
pub fn new_controller(rt: *Runtime, state: Value, abort: Value) Thrown!Value {
    const class = try u.held(rt, state, "RequestController");
    return u.construct(rt, class, &.{abort});
}

fn controller_pause(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = try controller_record(rt, node_shared.state_of(call_info), call_info.this);
    try u.put(rt, record, "paused", true_value);
    return undefined_value;
}

fn controller_resume(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try controller_record(rt, state, call_info.this);
    if (u.truthy(try u.get(rt, record, "paused"))) {
        try u.put(rt, record, "paused", false_value);
        const resume_fn = try u.sget(rt, state, call_info.this, "request.kResume");
        if (!u.nullish(resume_fn)) _ = try u.invoke(rt, resume_fn, call_info.this, &.{});
    }
    return undefined_value;
}

fn controller_abort(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = try controller_record(rt, node_shared.state_of(call_info), call_info.this);
    if (!u.truthy(try u.get(rt, record, "aborted"))) {
        const reason = argument(call_info, 0);
        try u.put(rt, record, "aborted", true_value);
        try u.put(rt, record, "reason", reason);
        _ = try u.invoke(rt, try u.get(rt, record, "abort"), call_info.this, &.{reason});
    }
    return undefined_value;
}

fn controller_aborted(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.get(rt, try controller_record(rt, node_shared.state_of(call_info), call_info.this), "aborted");
}

fn controller_reason(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.get(rt, try controller_record(rt, node_shared.state_of(call_info), call_info.this), "reason");
}

fn controller_paused(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.get(rt, try controller_record(rt, node_shared.state_of(call_info), call_info.this), "paused");
}

fn noop(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

//
// createAbortedController(reason).
//
pub fn create_aborted_controller(rt: *Runtime, state: Value, reason: Value) Thrown!Value {
    const controller = try new_controller(rt, state, node_shared.make_plain_function(rt, noop, "noop", 0, state));
    _ = try u.call(rt, controller, "abort", &.{reason});
    return controller;
}

// ---------------------------------------------------------------------------------------
// Request

fn is_valid_content_length_header_value(rt: *Runtime, value: Value) bool {
    if (!value_module.is_string(value)) return false;
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    if (length == 0) return false;
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        if (unit < 48 or unit > 57) return false;
    }
    return true;
}

// /[^\u0021-\u00ff]/ matches nothing.
fn is_valid_path(rt: *Runtime, path: Value) bool {
    const units = string.units_of(rt, path);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        if (unit < 0x21 or unit > 0xff) return false;
    }
    return true;
}

fn is_normalized_method(rt: *Runtime, method: Value) bool {
    for ([_][]const u8{ "delete", "DELETE", "get", "GET", "head", "HEAD", "options", "OPTIONS", "post", "POST", "put", "PUT", "query", "QUERY", "patch", "PATCH" }) |name| {
        if (u.is_text(rt, method, name)) return true;
    }
    return false;
}

fn invalid(rt: *Runtime, state: Value, message: []const u8) Thrown {
    return errors.throw(rt, state, "InvalidArgumentError", message);
}

fn invalid_value(rt: *Runtime, state: Value, message: Value) Thrown {
    return u.throw_value(rt, try errors.make(rt, state, "InvalidArgumentError", &.{message}));
}

fn is_finite_number(rt: *Runtime, value: Value) Thrown!bool {
    return u.truthy(try u.call(rt, try u.global(rt, "Number"), "isFinite", &.{value}));
}

fn starts_with(rt: *Runtime, value: Value, prefix: []const u8) Thrown!bool {
    return u.truthy(try u.call(rt, value, "startsWith", &.{u.text(rt, prefix)}));
}

pub fn construct_request(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Request");
    const prototype = try node_shared.prototype_from_new_target(rt, call_info, try u.get(rt, try u.held(rt, state, "CoreRequest"), "prototype"));
    const self = object.create_object(rt, prototype);
    const origin = argument(call_info, 0);
    const options = argument(call_info, 1);
    const handler = argument(call_info, 2);
    if (u.nullish(options)) return @import("../errors.zig").throw_type_error(rt, "Cannot destructure the options of a Request as it is undefined or null.");
    const path = try u.get(rt, options, "path");
    const method = try u.get(rt, options, "method");
    const body = try u.get(rt, options, "body");
    const headers = try u.get(rt, options, "headers");
    const query = try u.get(rt, options, "query");
    const idempotent = try u.get(rt, options, "idempotent");
    const blocking = try u.get(rt, options, "blocking");
    const upgrade = try u.get(rt, options, "upgrade");
    const headers_timeout = try u.get(rt, options, "headersTimeout");
    const body_timeout = try u.get(rt, options, "bodyTimeout");
    const reset = try u.get(rt, options, "reset");
    const expect_continue = try u.get(rt, options, "expectContinue");
    const servername = try u.get(rt, options, "servername");
    const throw_on_error = try u.get(rt, options, "throwOnError");
    const max_redirections = try u.get(rt, options, "maxRedirections");
    const type_of_service = try u.get(rt, options, "typeOfService");

    if (!value_module.is_string(path)) {
        return invalid(rt, state, "path must be a string");
    } else if (!u.is_text(rt, try u.at_string(rt, path, 0), "/") and
        !(try starts_with(rt, path, "http://") or try starts_with(rt, path, "https://")) and
        !u.is_text(rt, method, "CONNECT"))
    {
        return invalid(rt, state, "path must be an absolute URL or start with a slash");
    } else if (!is_valid_path(rt, path)) {
        return invalid(rt, state, "invalid request path");
    }

    if (!value_module.is_string(method)) {
        return invalid(rt, state, "method must be a string");
    } else if (!is_normalized_method(rt, method) and !util.is_valid_http_token(rt, method)) {
        return invalid(rt, state, "invalid request method");
    }
    if (u.truthy(upgrade) and !value_module.is_string(upgrade)) return invalid(rt, state, "upgrade must be a string");
    if (u.truthy(upgrade) and !util.is_valid_header_value(rt, upgrade)) return invalid(rt, state, "invalid upgrade header");
    if (!u.nullish(headers_timeout) and (!try is_finite_number(rt, headers_timeout) or u.num(headers_timeout) < 0)) return invalid(rt, state, "invalid headersTimeout");
    if (!u.nullish(body_timeout) and (!try is_finite_number(rt, body_timeout) or u.num(body_timeout) < 0)) return invalid(rt, state, "invalid bodyTimeout");
    if (!u.nullish(reset) and !value_module.is_boolean(reset)) return invalid(rt, state, "invalid reset");
    if (!u.nullish(expect_continue) and !value_module.is_boolean(expect_continue)) return invalid(rt, state, "invalid expectContinue");
    if (!u.nullish(throw_on_error)) return invalid(rt, state, "invalid throwOnError");
    if (!u.nullish(max_redirections) and !(value_module.is_number(max_redirections) and u.num(max_redirections) == 0)) {
        return invalid(rt, state, "maxRedirections is not supported, use the redirect interceptor");
    }
    if (!u.nullish(type_of_service)) {
        const is_integer = u.truthy(try u.call(rt, try u.global(rt, "Number"), "isInteger", &.{type_of_service}));
        if (!is_integer or u.num(type_of_service) < 0 or u.num(type_of_service) > 255) return invalid(rt, state, "typeOfService must be an integer between 0 and 255");
    }

    try u.put(rt, self, "headersTimeout", headers_timeout);
    try u.put(rt, self, "bodyTimeout", body_timeout);
    try u.put(rt, self, "method", method);
    try u.put(rt, self, "typeOfService", type_of_service);
    try u.put(rt, self, "abort", null_value);

    const buffer_class = try u.held(rt, state, "Buffer");
    if (u.nullish(body)) {
        try u.put(rt, self, "body", null_value);
    } else if (try util.is_stream(rt, body)) {
        try u.put(rt, self, "body", body);
        const readable_state = try u.get(rt, body, "_readableState");
        if (!u.truthy(readable_state) or !u.truthy(try u.get(rt, readable_state, "autoDestroy"))) {
            const end_handler = node_shared.make_plain_function(rt, auto_destroy, "autoDestroy", 0, state);
            try u.put(rt, self, "endHandler", end_handler);
            _ = try u.call(rt, body, "on", &.{ u.text(rt, "end"), end_handler });
        }
        const error_handler = u.closure(rt, body_error_handler, "errorHandler", 1, state, self);
        try u.put(rt, self, "errorHandler", error_handler);
        _ = try u.call(rt, body, "on", &.{ u.text(rt, "error"), error_handler });
    } else if (try util.is_buffer(rt, state, body)) {
        try u.put(rt, self, "body", if (u.num(try u.get(rt, body, "byteLength")) != 0) body else null_value);
    } else if (u.truthy(try u.call(rt, try u.global(rt, "ArrayBuffer"), "isView", &.{body}))) {
        const buffer = try u.get(rt, body, "buffer");
        try u.put(rt, self, "body", if (u.num(try u.get(rt, buffer, "byteLength")) != 0)
            try u.call(rt, buffer_class, "from", &.{ buffer, try u.get(rt, body, "byteOffset"), try u.get(rt, body, "byteLength") })
        else
            null_value);
    } else if (try operators.instance_of(rt, body, try u.global(rt, "ArrayBuffer"))) {
        try u.put(rt, self, "body", if (u.num(try u.get(rt, body, "byteLength")) != 0) try u.call(rt, buffer_class, "from", &.{body}) else null_value);
    } else if (value_module.is_string(body)) {
        try u.put(rt, self, "body", if (string.units_length(string.units_of(rt, body)) != 0) try u.call(rt, buffer_class, "from", &.{body}) else null_value);
    } else if (try util.is_form_data_like(rt, body)) {
        if (!try is_undici_form_data(rt, state, body)) {
            return invalid(rt, state, "body must be a FormData created by this undici package instance; FormData from other sources, such as the built-in FormData provided by Node.js, is not supported");
        }
        try u.put(rt, self, "body", body);
    } else if (try util.is_iterable(rt, body) or try util.is_blob_like(rt, body)) {
        try u.put(rt, self, "body", body);
    } else {
        return invalid(rt, state, "body must be a string, a Buffer, a Readable stream, an iterable, or an async iterable");
    }

    try u.put(rt, self, "completed", false_value);
    try u.put(rt, self, "aborted", false_value);
    try u.put(rt, self, "upgrade", if (u.truthy(upgrade)) upgrade else null_value);
    try u.put(rt, self, "path", if (u.truthy(query)) try serialize_path_with_query(rt, state, path, query) else path);
    try u.put(rt, self, "origin", origin);
    try u.put(rt, self, "protocol", try util.get_protocol_from_url_string(rt, try conversions.to_string(rt, origin)));
    try u.put(rt, self, "idempotent", if (u.nullish(idempotent))
        u.boolean(u.is_text(rt, method, "HEAD") or u.is_text(rt, method, "GET") or u.is_text(rt, method, "QUERY"))
    else
        idempotent);
    try u.put(rt, self, "blocking", if (u.nullish(blocking)) u.boolean(!u.is_text(rt, try u.get(rt, self, "method"), "HEAD")) else blocking);
    try u.put(rt, self, "reset", if (u.nullish(reset)) null_value else reset);
    try u.put(rt, self, "host", null_value);
    try u.put(rt, self, "contentLength", null_value);
    try u.put(rt, self, "contentType", null_value);
    try u.put(rt, self, "headers", u.array(rt));
    try u.put(rt, self, "expectContinue", if (!u.nullish(expect_continue)) expect_continue else false_value);

    const array_class = try u.global(rt, "Array");
    if (u.truthy(try u.call(rt, array_class, "isArray", &.{headers}))) {
        const length = try u.length_of(rt, headers);
        if (length % 2 != 0) return invalid(rt, state, "headers array must be even");
        var index: u64 = 0;
        while (index < length) : (index += 2) {
            try process_header(rt, state, self, try u.at(rt, headers, index), try u.at(rt, headers, index + 1));
        }
    } else if (u.truthy(headers) and value_module.is_object(headers) and !u.is_function(rt, headers)) {
        if (try util.has_safe_iterator(rt, headers)) {
            const pairs = try u.call(rt, array_class, "from", &.{headers});
            const length = try u.length_of(rt, pairs);
            var index: u64 = 0;
            while (index < length) : (index += 1) {
                const header = try u.at(rt, pairs, index);
                if (!u.truthy(try u.call(rt, array_class, "isArray", &.{header})) or try u.length_of(rt, header) != 2) {
                    return invalid(rt, state, "headers must be in key-value pair format");
                }
                try process_header(rt, state, self, try u.at(rt, header, 0), try u.at(rt, header, 1));
            }
        } else {
            const keys = try u.call(rt, try u.global(rt, "Object"), "keys", &.{headers});
            const length = try u.length_of(rt, keys);
            var index: u64 = 0;
            while (index < length) : (index += 1) {
                const key = try u.at(rt, keys, index);
                try process_header(rt, state, self, key, try object.get_property(rt, headers, try conversions.to_property_key(rt, key)));
            }
        }
    } else if (!u.nullish(headers)) {
        return invalid(rt, state, "headers must be an object or an array");
    }

    try util.assert_request_handler(rt, state, handler, method, upgrade);
    var chosen_servername = servername;
    if (!u.truthy(chosen_servername)) chosen_servername = try util.get_server_name(rt, state, try u.get(rt, self, "host"));
    if (!u.truthy(chosen_servername)) chosen_servername = null_value;
    try u.put(rt, self, "servername", chosen_servername);
    try u.sput(rt, state, self, "request.kHandler", handler);
    if (try subscribed(rt, state, "create")) {
        const message = u.plain(rt);
        try u.put(rt, message, "request", self);
        try publish(rt, state, "create", message);
    }
    return self;
}

fn auto_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try util.destroy(rt, node_shared.state_of(call_info), call_info.this, undefined_value);
    return undefined_value;
}

fn body_error_handler(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const self = u.context_of(call_info);
    const failure = argument(call_info, 0);
    const abort = try u.get(rt, self, "abort");
    if (u.truthy(abort)) {
        _ = try u.call(rt, self, "abort", &.{failure});
    } else {
        try u.put(rt, self, "error", failure);
    }
    return undefined_value;
}

fn is_undici_form_data(rt: *Runtime, state: Value, body: Value) Thrown!bool {
    return operators.instance_of(rt, body, try u.held(rt, state, "FormData"));
}

//
// serializePathWithQuery(url, queryParams).
//
fn serialize_path_with_query(rt: *Runtime, state: Value, url: Value, query: Value) Thrown!Value {
    if (u.truthy(try u.call(rt, url, "includes", &.{u.text(rt, "?")})) or u.truthy(try u.call(rt, url, "includes", &.{u.text(rt, "#")}))) {
        const failure = try u.construct_global(rt, "Error", &.{u.text(rt, "Query params cannot be passed when url already contains \"?\" or \"#\".")});
        return u.throw_value(rt, failure);
    }
    const stringified = try u.call(rt, try u.held(rt, state, "querystring"), "stringify", &.{query});
    if (u.truthy(stringified)) return u.concat(rt, &.{ url, u.text(rt, "?"), stringified });
    return url;
}

fn message_for(rt: *Runtime, key: Value, suffix: []const u8) Thrown!Value {
    return u.concat(rt, &.{ u.text(rt, "invalid "), key, u.text(rt, suffix) });
}

//
// headerNameLowerCasedRecord[key]: the lowercase name of a well-known name, in its own
// case or in lowercase.
//
fn wellknown_lowercase(rt: *Runtime, key: Value) Thrown!?Value {
    const name = try conversions.to_string(rt, key);
    for (wellknown_header_names) |header| {
        if (u.is_text(rt, name, header)) return try u.call(rt, name, "toLowerCase", &.{});
        const lower = try u.call(rt, u.text(rt, header), "toLowerCase", &.{});
        if (operators.strictly_equal(rt, lower, name)) return lower;
    }
    return null;
}

fn coerce_header_value(rt: *Runtime, state: Value, key: Value, value: Value) Thrown!Value {
    const coerced = try conversions.to_string(rt, value);
    if (!util.is_valid_header_value(rt, coerced)) return invalid_value(rt, state, try message_for(rt, key, " header"));
    return coerced;
}

//
// processHeader(request, key, val).
//
pub fn process_header(rt: *Runtime, state: Value, request: Value, key: Value, given: Value) Thrown!void {
    const array_class = try u.global(rt, "Array");
    var val = given;
    const is_array = u.truthy(try u.call(rt, array_class, "isArray", &.{val}));
    if (u.truthy(val) and (value_module.is_object(val) and !u.is_function(rt, val) and !is_array)) {
        return invalid_value(rt, state, try message_for(rt, key, " header"));
    } else if (val == undefined_value) {
        return;
    }
    var header_name: Value = undefined;
    if (try wellknown_lowercase(rt, key)) |lower| {
        header_name = lower;
    } else {
        header_name = try u.call(rt, key, "toLowerCase", &.{});
        if ((try wellknown_lowercase(rt, header_name)) == null and !util.is_valid_http_token(rt, header_name)) {
            return invalid(rt, state, "invalid header key");
        }
    }
    if (is_array) {
        const made = u.array(rt);
        const length = try u.length_of(rt, val);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const item = try u.at(rt, val, index);
            if (value_module.is_string(item)) {
                if (!util.is_valid_header_value(rt, item)) return invalid_value(rt, state, try message_for(rt, key, " header"));
                try u.push(rt, made, item);
            } else if (item == null_value) {
                try u.push(rt, made, u.text(rt, ""));
            } else if (value_module.is_object(item) and !u.is_function(rt, item)) {
                return invalid_value(rt, state, try message_for(rt, key, " header"));
            } else {
                try u.push(rt, made, try coerce_header_value(rt, state, key, item));
            }
        }
        val = made;
    } else if (value_module.is_string(val)) {
        if (!util.is_valid_header_value(rt, val)) return invalid_value(rt, state, try message_for(rt, key, " header"));
    } else if (val == null_value) {
        val = u.text(rt, "");
    } else {
        val = try coerce_header_value(rt, state, key, val);
    }

    const request_headers = try u.get(rt, request, "headers");
    if (u.is_text(rt, header_name, "host")) {
        if (try u.get(rt, request, "host") != null_value) return invalid(rt, state, "duplicate host header");
        if (!value_module.is_string(val)) return invalid(rt, state, "invalid host header");
        try u.put(rt, request, "host", val);
    } else if (u.is_text(rt, header_name, "content-length")) {
        if (try u.get(rt, request, "contentLength") != null_value) return invalid(rt, state, "duplicate content-length header");
        if (!is_valid_content_length_header_value(rt, val)) return invalid(rt, state, "invalid content-length header");
        try u.put(rt, request, "contentLength", try u.invoke(rt, try u.global(rt, "parseInt"), undefined_value, &.{ val, u.number(10) }));
    } else if (try u.get(rt, request, "contentType") == null_value and u.is_text(rt, header_name, "content-type")) {
        try u.put(rt, request, "contentType", val);
        try u.push(rt, request_headers, key);
        try u.push(rt, request_headers, val);
    } else if (u.is_text(rt, header_name, "transfer-encoding") or u.is_text(rt, header_name, "keep-alive") or u.is_text(rt, header_name, "upgrade")) {
        return invalid_value(rt, state, try message_for(rt, header_name, " header"));
    } else if (u.is_text(rt, header_name, "connection")) {
        if (!value_module.is_string(val)) return invalid(rt, state, "invalid connection header");
        const tokens = try u.call(rt, try u.call(rt, val, "toLowerCase", &.{}), "split", &.{u.text(rt, ",")});
        const count = try u.length_of(rt, tokens);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const trimmed = try u.call(rt, try u.at(rt, tokens, index), "trim", &.{});
            if (!util.is_valid_http_token(rt, trimmed)) return invalid(rt, state, "invalid connection header");
            if (u.is_text(rt, trimmed, "close")) try u.put(rt, request, "reset", true_value);
        }
    } else if (u.is_text(rt, header_name, "expect")) {
        return errors.throw(rt, state, "NotSupportedError", "expect header not supported");
    } else {
        try u.push(rt, request_headers, key);
        try u.push(rt, request_headers, val);
    }
}

fn handler_of(rt: *Runtime, state: Value, self: Value) Thrown!Value {
    return u.sget(rt, state, self, "request.kHandler");
}

fn assert_true(rt: *Runtime, state: Value, value: bool) Thrown!void {
    _ = try u.invoke(rt, try u.held(rt, state, "assert"), undefined_value, &.{u.boolean(value)});
}

fn request_message(rt: *Runtime, self: Value) Value {
    const message = u.plain(rt);
    u.put(rt, message, "request", self) catch {};
    return message;
}

fn call_handler_or_abort(rt: *Runtime, state: Value, self: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const handler = try handler_of(rt, state, self);
    if (u.truthy(try u.get(rt, handler, name))) {
        return u.call(rt, handler, name, arguments) catch {
            const failure = u.take_exception(rt);
            _ = try u.call(rt, self, "abort", &.{failure});
            return undefined_value;
        };
    }
    return undefined_value;
}

fn request_on_body_sent(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const chunk = argument(call_info, 0);
    if (try subscribed(rt, state, "bodyChunkSent")) {
        const message = request_message(rt, self);
        try u.put(rt, message, "chunk", chunk);
        try publish(rt, state, "bodyChunkSent", message);
    }
    return call_handler_or_abort(rt, state, self, "onBodySent", &.{chunk});
}

fn request_on_request_sent(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    if (try subscribed(rt, state, "bodySent")) try publish(rt, state, "bodySent", request_message(rt, self));
    return call_handler_or_abort(rt, state, self, "onRequestSent", &.{});
}

fn request_on_request_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const abort = argument(call_info, 0);
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "aborted")));
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "completed")));
    const controller = try new_controller(rt, state, abort);
    try u.sput(rt, state, self, "request.kController", controller);
    const pending_error = try u.get(rt, self, "error");
    if (u.truthy(pending_error)) {
        _ = try u.call(rt, controller, "abort", &.{pending_error});
        return undefined_value;
    }
    try u.put(rt, self, "abort", abort);
    return u.call(rt, try handler_of(rt, state, self), "onRequestStart", &.{ controller, argument(call_info, 1) });
}

fn request_on_response_started(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const handler = try handler_of(rt, state, call_info.this);
    const started = try u.get(rt, handler, "onResponseStarted");
    if (u.nullish(started)) return undefined_value;
    return u.invoke(rt, started, handler, &.{});
}

fn response_message(rt: *Runtime, self: Value, status_code: Value, headers: Value, status_text: Value) Thrown!Value {
    const message = request_message(rt, self);
    const response = u.plain(rt);
    try u.put(rt, response, "statusCode", status_code);
    try u.put(rt, response, "headers", headers);
    try u.put(rt, response, "statusText", status_text);
    try u.put(rt, message, "response", response);
    return message;
}

fn parse_if_array(rt: *Runtime, headers: Value) Thrown!Value {
    if (u.truthy(try u.call(rt, try u.global(rt, "Array"), "isArray", &.{headers}))) return util.parse_headers(rt, headers, undefined_value);
    return headers;
}

fn paused_of(rt: *Runtime, controller: Value) Thrown!bool {
    if (u.nullish(controller)) return false;
    return u.truthy(try u.get(rt, controller, "paused"));
}

fn call_optional(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const callee = try u.get(rt, target, name);
    if (u.nullish(callee)) return undefined_value;
    return u.invoke(rt, callee, target, arguments);
}

fn request_on_response_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const status_code = argument(call_info, 0);
    const headers = argument(call_info, 1);
    const resume_fn = argument(call_info, 2);
    const status_text = argument(call_info, 3);
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "aborted")));
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "completed")));
    if (try subscribed(rt, state, "headers")) try publish(rt, state, "headers", try response_message(rt, self, status_code, headers, status_text));
    const controller = try u.sget(rt, state, self, "request.kController");
    if (u.truthy(controller)) {
        try u.sput(rt, state, controller, "request.kResume", resume_fn);
        try u.put(rt, controller, "rawHeaders", headers);
    }
    const parsed = try parse_if_array(rt, headers);
    response_start_try(rt, state, self, controller, status_code, parsed, status_text) catch {
        const failure = u.take_exception(rt);
        _ = try u.call(rt, self, "abort", &.{failure});
        return false_value;
    };
    return u.boolean(!try paused_of(rt, controller));
}

fn response_start_try(rt: *Runtime, state: Value, self: Value, controller: Value, status_code: Value, parsed: Value, status_text: Value) Thrown!void {
    _ = try call_optional(rt, try handler_of(rt, state, self), "onResponseStart", &.{ controller, status_code, parsed, status_text });
}

fn request_on_response_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const chunk = argument(call_info, 0);
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "aborted")));
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "completed")));
    if (try subscribed(rt, state, "bodyChunkReceived")) {
        const message = request_message(rt, self);
        try u.put(rt, message, "chunk", chunk);
        try publish(rt, state, "bodyChunkReceived", message);
    }
    const controller = try u.sget(rt, state, self, "request.kController");
    _ = call_optional(rt, try handler_of(rt, state, self), "onResponseData", &.{ controller, chunk }) catch {
        const failure = u.take_exception(rt);
        _ = try u.call(rt, self, "abort", &.{failure});
        return false_value;
    };
    return u.boolean(!try paused_of(rt, controller));
}

fn request_on_request_upgrade(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const status_code = argument(call_info, 0);
    const headers = argument(call_info, 1);
    const socket = argument(call_info, 2);
    const status_text = if (call_info.arguments.len > 3 and argument(call_info, 3) != undefined_value) argument(call_info, 3) else u.text(rt, "");
    _ = try u.call(rt, self, "onFinally", &.{});
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "aborted")));
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "completed")));
    if (try subscribed(rt, state, "headers")) try publish(rt, state, "headers", try response_message(rt, self, status_code, headers, status_text));
    const controller = try u.sget(rt, state, self, "request.kController");
    if (u.truthy(controller)) try u.put(rt, controller, "rawHeaders", headers);
    const parsed = try parse_if_array(rt, headers);
    const result = try call_optional(rt, try handler_of(rt, state, self), "onRequestUpgrade", &.{ controller, status_code, parsed, socket });
    if (!u.truthy(try u.get(rt, self, "aborted"))) {
        try u.put(rt, self, "completed", true_value);
        if (try subscribed(rt, state, "trailers")) {
            const message = request_message(rt, self);
            try u.put(rt, message, "trailers", u.array(rt));
            try publish(rt, state, "trailers", message);
        }
    }
    return result;
}

fn request_on_response_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const trailers = argument(call_info, 0);
    _ = try u.call(rt, self, "onFinally", &.{});
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "aborted")));
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "completed")));
    try u.put(rt, self, "completed", true_value);
    if (try subscribed(rt, state, "trailers")) {
        const message = request_message(rt, self);
        try u.put(rt, message, "trailers", trailers);
        try publish(rt, state, "trailers", message);
    }
    const controller = try u.sget(rt, state, self, "request.kController");
    if (u.truthy(controller)) try u.put(rt, controller, "rawTrailers", trailers);
    const parsed = try parse_if_array(rt, trailers);
    return call_optional(rt, try handler_of(rt, state, self), "onResponseEnd", &.{ controller, parsed }) catch {
        const failure = u.take_exception(rt);
        _ = try u.call(rt, self, "onResponseError", &.{failure});
        return undefined_value;
    };
}

fn request_on_response_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const failure = argument(call_info, 0);
    _ = try u.call(rt, self, "onFinally", &.{});
    if (try subscribed(rt, state, "error")) {
        const message = request_message(rt, self);
        try u.put(rt, message, "error", failure);
        try publish(rt, state, "error", message);
    }
    if (u.truthy(try u.get(rt, self, "aborted"))) return undefined_value;
    try u.put(rt, self, "aborted", true_value);
    const controller = try u.sget(rt, state, self, "request.kController");
    return call_optional(rt, try handler_of(rt, state, self), "onResponseError", &.{ controller, failure });
}

fn request_on_finally(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const self = call_info.this;
    const error_handler = try u.get(rt, self, "errorHandler");
    if (u.truthy(error_handler)) {
        _ = try u.call(rt, try u.get(rt, self, "body"), "off", &.{ u.text(rt, "error"), error_handler });
        try u.put(rt, self, "errorHandler", null_value);
    }
    const end_handler = try u.get(rt, self, "endHandler");
    if (u.truthy(end_handler)) {
        _ = try u.call(rt, try u.get(rt, self, "body"), "off", &.{ u.text(rt, "end"), end_handler });
        try u.put(rt, self, "endHandler", null_value);
    }
    return undefined_value;
}

fn request_on_queued_abort(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const reason = argument(call_info, 0);
    try u.sput(rt, state, call_info.this, "request.kController", try create_aborted_controller(rt, state, reason));
    return u.call(rt, call_info.this, "onResponseError", &.{reason});
}

fn request_add_header(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try process_header(rt, node_shared.state_of(call_info), call_info.this, argument(call_info, 0), argument(call_info, 1));
    return call_info.this;
}

test {
    _ = std;
}
