//
// undici's lib/dispatcher/client.js, as node v26.15.0 bundles it (undici 8.14.1): the
// Client, which keeps one connection to an origin and the queue of its requests, connects
// through its connector and hands each request to the HTTP/1.1 context of
// node-undici-client-h1.zig. docs/fetch.md explains the design.
//
// Departure: a socket that negotiates HTTP/2 (alpnProtocol 'h2') would go to client-h2.js,
// which needs node:tls's ALPN or an h2c connection; jsn leaves client-h2.js out for now, so
// such a connection fails with a NotSupportedError where undici calls connectH2.
//

const std = @import("std");
const define = @import("define.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");
const errors = @import("node-undici-errors.zig");
const dispatchers = @import("node-undici.zig");
const connect_module = @import("node-undici-connect.zig");
const client_h1 = @import("node-undici-client-h1.zig");
const request_module = @import("node-undici-request.zig");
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

const client_symbols = [_][2][]const u8{
    .{ "client.kClosedResolve", "kClosedResolve" },
    .{ "client.kCancelConnect", "kCancelConnect" },
};

pub fn create_client_class(rt: *Runtime, state: Value) Thrown!void {
    try u.make_symbols(rt, state, &client_symbols);
    node_shared.state_set(rt, state, "h2NamespaceOptsWarning", false_value);
    const client = try u.make_class(rt, state, construct_client, "Client", 1, try u.held(rt, state, "DispatcherBase"));
    node_shared.define_accessor_on(rt, try u.get(rt, client, "prototype"), "pipelining", get_pipelining_option, set_pipelining_option, state, false);
    try u.getter(rt, state, client, "stats", client_stats);
    try u.symbol_getter(rt, state, client, "kPending", client_pending);
    try u.symbol_getter(rt, state, client, "kRunning", client_running);
    try u.symbol_getter(rt, state, client, "kSize", client_size);
    try u.symbol_getter(rt, state, client, "kConnected", client_connected);
    try u.symbol_getter(rt, state, client, "kBusy", client_busy);
    try u.symbol_method(rt, state, client, "kConnect", client_connect_method, 1);
    try u.symbol_method(rt, state, client, "kDispatch", client_dispatch, 2);
    try u.symbol_method(rt, state, client, "kClose", client_close, 0);
    try u.symbol_method(rt, state, client, "kDestroy", client_destroy, 1);
    node_shared.state_set(rt, state, "Client", client);
}

fn noop(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

fn noop_function(rt: *Runtime, state: Value) Value {
    return node_shared.make_plain_function(rt, noop, "noop", 0, state);
}

fn num_of(rt: *Runtime, state: Value, self: Value, name: []const u8) Thrown!f64 {
    return u.num(try u.sget(rt, state, self, name));
}

fn is_integer(rt: *Runtime, value: Value) Thrown!bool {
    return u.truthy(try u.call(rt, try u.global(rt, "Number"), "isInteger", &.{value}));
}

fn is_finite(rt: *Runtime, value: Value) Thrown!bool {
    return u.truthy(try u.call(rt, try u.global(rt, "Number"), "isFinite", &.{value}));
}

fn invalid(rt: *Runtime, state: Value, message: []const u8) Thrown {
    return errors.throw(rt, state, "InvalidArgumentError", message);
}

fn assert_true(rt: *Runtime, state: Value, value: bool) Thrown!void {
    _ = try u.invoke(rt, try u.held(rt, state, "assert"), undefined_value, &.{u.boolean(value)});
}

//
// getPipelining(client) and getMaxConcurrent(client).
//
fn get_pipelining(rt: *Runtime, state: Value, client: Value) Thrown!f64 {
    const pipelining = try u.sget(rt, state, client, "kPipelining");
    if (!u.nullish(pipelining)) return u.num(pipelining);
    const context = try u.sget(rt, state, client, "kHTTPContext");
    if (!u.nullish(context)) {
        const default = try u.get(rt, context, "defaultPipelining");
        if (!u.nullish(default)) return u.num(default);
    }
    return 1;
}

fn get_max_concurrent(rt: *Runtime, state: Value, client: Value) Thrown!f64 {
    const context = try u.sget(rt, state, client, "kHTTPContext");
    if (!u.nullish(context) and u.is_text(rt, try u.get(rt, context, "version"), "h2")) {
        return num_of(rt, state, client, "kMaxConcurrentStreams");
    }
    return get_pipelining(rt, state, client);
}

fn or_one(value: f64) f64 {
    return if (value == 0 or std.math.isNan(value)) 1 else value;
}

fn emit_h2_options_namespace_warning(rt: *Runtime, state: Value, name: []const u8) Thrown!void {
    if (try u.held(rt, state, "h2NamespaceOptsWarning") == true_value) return;
    const options = u.plain(rt);
    try u.put(rt, options, "code", u.text(rt, "UNDICI-H2-OPTIONS"));
    const message = try u.concat(rt, &.{ u.text(rt, "Use h2Options."), u.text(rt, name), u.text(rt, " instead. "), u.text(rt, name), u.text(rt, " for H2 will be deprecated in future major.") });
    _ = try u.call(rt, try u.global(rt, "process"), "emitWarning", &.{ message, options });
    node_shared.state_set(rt, state, "h2NamespaceOptsWarning", true_value);
}

const option_names = [_][]const u8{
    "maxHeaderSize",       "headersTimeout",     "socketTimeout",          "requestTimeout",                 "connectTimeout",
    "bodyTimeout",         "idleTimeout",        "keepAlive",              "keepAliveTimeout",               "maxKeepAliveTimeout",
    "keepAliveMaxTimeout", "keepAliveTimeoutThreshold", "socketPath",      "pipelining",                     "tls",
    "strictContentLength", "maxCachedSessions",  "connect",                "maxRequestsPerClient",           "localAddress",
    "maxResponseSize",     "autoSelectFamily",   "autoSelectFamilyAttemptTimeout", "maxConcurrentStreams",   "allowH2",
    "useH2c",              "initialWindowSize",  "connectionWindowSize",   "pingInterval",                   "useMilo",
    "webSocket",           "h2Options",          "eventSource",
};

fn option_index(comptime name: []const u8) usize {
    inline for (option_names, 0..) |candidate, index| {
        if (comptime std.mem.eql(u8, candidate, name)) return index;
    }
    @compileError("no option " ++ name);
}

fn nested(rt: *Runtime, value: Value, name: []const u8) Thrown!Value {
    if (u.nullish(value)) return undefined_value;
    return u.get(rt, value, name);
}

fn first_defined(values: []const Value) Value {
    for (values) |value| if (!u.nullish(value)) return value;
    return undefined_value;
}

pub fn construct_client(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Client");
    const url = argument(call_info, 0);
    var given = argument(call_info, 1);
    if (given == undefined_value) given = u.plain(rt);
    if (given == null_value) return @import("../errors.zig").throw_type_error(rt, "Cannot destructure the options of a Client as they are null.");
    var o: [option_names.len]Value = undefined;
    for (option_names, 0..) |name, index| o[index] = try u.get(rt, given, name);
    const get = struct {
        fn at(values: []Value, comptime name: []const u8) Value {
            return values[option_index(name)];
        }
    }.at;

    if (get(&o, "keepAlive") != undefined_value) return invalid(rt, state, "unsupported keepAlive, use pipelining=0 instead");
    if (get(&o, "socketTimeout") != undefined_value) return invalid(rt, state, "unsupported socketTimeout, use headersTimeout & bodyTimeout instead");
    if (get(&o, "requestTimeout") != undefined_value) return invalid(rt, state, "unsupported requestTimeout, use headersTimeout & bodyTimeout instead");
    if (get(&o, "idleTimeout") != undefined_value) return invalid(rt, state, "unsupported idleTimeout, use keepAliveTimeout instead");
    if (get(&o, "maxKeepAliveTimeout") != undefined_value) return invalid(rt, state, "unsupported maxKeepAliveTimeout, use keepAliveMaxTimeout instead");

    var max_header_size = get(&o, "maxHeaderSize");
    if (!u.nullish(max_header_size)) {
        if (!try is_integer(rt, max_header_size) or u.num(max_header_size) < 1) return invalid(rt, state, "invalid maxHeaderSize");
    } else {
        const http = try u.held(rt, state, "http");
        const size = if (u.truthy(http)) try u.get(rt, http, "maxHeaderSize") else undefined_value;
        if (!u.truthy(size) or !try is_integer(rt, size) or u.num(size) <= 0) return invalid(rt, state, "http module not available or http.maxHeaderSize invalid");
        max_header_size = size;
    }
    const socket_path = get(&o, "socketPath");
    if (!u.nullish(socket_path) and !value_module.is_string(socket_path)) return invalid(rt, state, "invalid socketPath");
    const connect_timeout = get(&o, "connectTimeout");
    if (!u.nullish(connect_timeout) and (!try is_finite(rt, connect_timeout) or u.num(connect_timeout) < 0)) return invalid(rt, state, "invalid connectTimeout");
    const keep_alive_timeout = get(&o, "keepAliveTimeout");
    if (!u.nullish(keep_alive_timeout) and (!try is_finite(rt, keep_alive_timeout) or u.num(keep_alive_timeout) <= 0)) return invalid(rt, state, "invalid keepAliveTimeout");
    const keep_alive_max_timeout = get(&o, "keepAliveMaxTimeout");
    if (!u.nullish(keep_alive_max_timeout) and (!try is_finite(rt, keep_alive_max_timeout) or u.num(keep_alive_max_timeout) <= 0)) return invalid(rt, state, "invalid keepAliveMaxTimeout");
    const threshold = get(&o, "keepAliveTimeoutThreshold");
    if (!u.nullish(threshold) and !try is_finite(rt, threshold)) return invalid(rt, state, "invalid keepAliveTimeoutThreshold");
    const headers_timeout = get(&o, "headersTimeout");
    if (!u.nullish(headers_timeout) and (!try is_integer(rt, headers_timeout) or u.num(headers_timeout) < 0)) return invalid(rt, state, "headersTimeout must be a positive integer or zero");
    const body_timeout = get(&o, "bodyTimeout");
    if (!u.nullish(body_timeout) and (!try is_integer(rt, body_timeout) or u.num(body_timeout) < 0)) return invalid(rt, state, "bodyTimeout must be a positive integer or zero");
    var connect = get(&o, "connect");
    if (!u.nullish(connect) and !u.is_function(rt, connect) and !value_module.is_object(connect)) return invalid(rt, state, "connect must be a function or an object");
    const max_requests = get(&o, "maxRequestsPerClient");
    if (!u.nullish(max_requests) and (!try is_integer(rt, max_requests) or u.num(max_requests) < 0)) return invalid(rt, state, "maxRequestsPerClient must be a positive number");
    const local_address = get(&o, "localAddress");
    if (!u.nullish(local_address) and (!value_module.is_string(local_address) or u.num(try u.call(rt, try u.held(rt, state, "net"), "isIP", &.{local_address})) == 0)) {
        return invalid(rt, state, "localAddress must be valid string IP address");
    }
    const max_response_size = get(&o, "maxResponseSize");
    if (!u.nullish(max_response_size) and (!try is_integer(rt, max_response_size) or u.num(max_response_size) < -1)) return invalid(rt, state, "maxResponseSize must be a positive number");
    const attempt_timeout = get(&o, "autoSelectFamilyAttemptTimeout");
    if (!u.nullish(attempt_timeout) and (!try is_integer(rt, attempt_timeout) or u.num(attempt_timeout) < -1)) return invalid(rt, state, "autoSelectFamilyAttemptTimeout must be a positive number");

    const allow_h2 = get(&o, "allowH2");
    if (!u.nullish(allow_h2) and !value_module.is_boolean(allow_h2)) return invalid(rt, state, "allowH2 must be a valid boolean value");
    const h2_options = get(&o, "h2Options");
    const use_h2c = get(&o, "useH2c");
    const max_concurrent_streams = get(&o, "maxConcurrentStreams");
    const initial_window_size = get(&o, "initialWindowSize");
    const connection_window_size = get(&o, "connectionWindowSize");
    const ping_interval = get(&o, "pingInterval");
    if (allow_h2 != false_value) {
        if (!u.nullish(h2_options)) {
            const h2_use = try u.get(rt, h2_options, "useH2c");
            if (!u.nullish(h2_use) and !value_module.is_boolean(h2_use)) return invalid(rt, state, "h2Options.useH2c must be a valid boolean value");
            const window = try nested(rt, try u.get(rt, h2_options, "settings"), "initialWindowSize");
            if (!u.nullish(window) and (!try is_integer(rt, window) or u.num(window) < 1)) return invalid(rt, state, "h2Options.settings.initialWindowSize must be a positive integer, greater than 0");
            const streams = try u.get(rt, h2_options, "maxConcurrentStreams");
            if (!u.nullish(streams) and (!try is_integer(rt, streams) or u.num(streams) < 1)) return invalid(rt, state, "h2Options.maxConcurrentStreams must be a positive integer, greater than 0");
            const connection_window = try u.get(rt, h2_options, "connectionWindowSize");
            if (!u.nullish(connection_window) and (!try is_integer(rt, connection_window) or u.num(connection_window) < 1)) return invalid(rt, state, "h2Options.connectionWindowSize must be a positive integer, greater than 0");
            const ping = try u.get(rt, h2_options, "pingInterval");
            if (!u.nullish(ping) and (!value_module.is_number(ping) or !try is_integer(rt, ping) or u.num(ping) < 0)) return invalid(rt, state, "h2Options.pingInterval must be a positive integer, greater or equal to 0");
        } else {
            if (!u.nullish(use_h2c) and !value_module.is_boolean(use_h2c)) {
                try emit_h2_options_namespace_warning(rt, state, "useH2c");
                return invalid(rt, state, "useH2c must be a valid boolean value");
            }
            if (!u.nullish(max_concurrent_streams) and (!value_module.is_number(max_concurrent_streams) or u.num(max_concurrent_streams) < 1)) {
                try emit_h2_options_namespace_warning(rt, state, "maxConcurrentStreams");
                return invalid(rt, state, "maxConcurrentStreams must be a positive integer, greater than 0");
            }
            if (!u.nullish(initial_window_size) and (!try is_integer(rt, initial_window_size) or u.num(initial_window_size) < 1)) {
                try emit_h2_options_namespace_warning(rt, state, "initialWindowSize");
                return invalid(rt, state, "initialWindowSize must be a positive integer, greater than 0");
            }
            if (!u.nullish(connection_window_size) and (!try is_integer(rt, connection_window_size) or u.num(connection_window_size) < 1)) {
                try emit_h2_options_namespace_warning(rt, state, "connectionWindowSize");
                return invalid(rt, state, "connectionWindowSize must be a positive integer, greater than 0");
            }
            if (!u.nullish(ping_interval) and (!value_module.is_number(ping_interval) or !try is_integer(rt, ping_interval) or u.num(ping_interval) < 0)) {
                try emit_h2_options_namespace_warning(rt, state, "pingInterval");
                return invalid(rt, state, "pingInterval must be a positive integer, greater or equal to 0");
            }
        }
    }

    const base_options = u.plain(rt);
    try u.put(rt, base_options, "webSocket", get(&o, "webSocket"));
    try u.put(rt, base_options, "eventSource", get(&o, "eventSource"));
    const self = try dispatchers.super_dispatcher_base(rt, state, base_options, call_info.new_target);

    if (!u.is_function(rt, connect)) {
        const fields = u.plain(rt);
        try u.put(rt, fields, "maxCachedSessions", get(&o, "maxCachedSessions"));
        try u.put(rt, fields, "allowH2", allow_h2);
        try u.put(rt, fields, "socketPath", socket_path);
        try u.put(rt, fields, "useH2c", first_defined(&.{ try nested(rt, h2_options, "useH2c"), use_h2c }));
        try u.put(rt, fields, "timeout", connect_timeout);
        var family = undefined_value;
        const auto_select_family = get(&o, "autoSelectFamily");
        if (value_module.is_boolean(auto_select_family)) {
            family = u.plain(rt);
            try u.put(rt, family, "autoSelectFamily", auto_select_family);
            try u.put(rt, family, "autoSelectFamilyAttemptTimeout", attempt_timeout);
        }
        connect = try connect_module.build_connector(rt, state, try u.spread(rt, &.{ get(&o, "tls"), fields, family, connect }));
    } else {
        const context = u.plain(rt);
        try u.put(rt, context, "customConnect", connect);
        try u.put(rt, context, "socketPath", socket_path);
        try u.put(rt, context, "allowH2", allow_h2);
        connect = u.closure(rt, custom_connect, "connect", 2, state, context);
    }

    const parsed = try util.parse_origin(rt, state, url);
    try u.sput(rt, state, self, "kUrl", parsed);
    const port = try u.get(rt, parsed, "port");
    const authority = try u.concat(rt, &.{ try u.get(rt, parsed, "hostname"), if (u.truthy(port)) try u.concat(rt, &.{ u.text(rt, ":"), port }) else u.text(rt, "") });
    try u.sput(rt, state, self, "kHostAuthority", authority);
    try u.sput(rt, state, self, "kConnector", connect);
    const pipelining = get(&o, "pipelining");
    try u.sput(rt, state, self, "kPipelining", if (!u.nullish(pipelining)) pipelining else u.number(1));
    try u.sput(rt, state, self, "kMaxHeadersSize", max_header_size);
    try u.sput(rt, state, self, "kKeepAliveDefaultTimeout", if (u.nullish(keep_alive_timeout)) u.number(4e3) else keep_alive_timeout);
    try u.sput(rt, state, self, "kKeepAliveMaxTimeout", if (u.nullish(keep_alive_max_timeout)) u.number(600e3) else keep_alive_max_timeout);
    try u.sput(rt, state, self, "kKeepAliveTimeoutThreshold", if (u.nullish(threshold)) u.number(2e3) else threshold);
    try u.sput(rt, state, self, "kKeepAliveTimeoutValue", try u.sget(rt, state, self, "kKeepAliveDefaultTimeout"));
    try u.sput(rt, state, self, "kServerName", null_value);
    try u.sput(rt, state, self, "kLocalAddress", if (!u.nullish(local_address)) local_address else null_value);
    try u.sput(rt, state, self, "kResuming", u.number(0));
    try u.sput(rt, state, self, "kNeedDrain", u.number(0));
    try u.sput(rt, state, self, "kHostHeader", try u.concat(rt, &.{ u.text(rt, "host: "), authority, u.text(rt, "\r\n") }));
    try u.sput(rt, state, self, "kBodyTimeout", if (!u.nullish(body_timeout)) body_timeout else u.number(300e3));
    try u.sput(rt, state, self, "kHeadersTimeout", if (!u.nullish(headers_timeout)) headers_timeout else u.number(300e3));
    const strict = get(&o, "strictContentLength");
    try u.sput(rt, state, self, "kStrictContentLength", if (u.nullish(strict)) true_value else strict);
    try u.sput(rt, state, self, "kMaxRequests", max_requests);
    try u.sput(rt, state, self, "client.kClosedResolve", null_value);
    const response_size = if (try u.less(rt, u.number(-1), max_response_size)) max_response_size else u.number(-1);
    try u.sput(rt, state, self, "kMaxResponseSize", response_size);
    try u.sput(rt, state, self, "kHTTPContext", null_value);
    try u.sput(rt, state, self, "client.kCancelConnect", null_value);

    const http2 = u.plain(rt);
    try u.put(rt, http2, "pingInterval", first_defined(&.{ try nested(rt, h2_options, "pingInterval"), ping_interval, u.number(60e3) }));
    try u.put(rt, http2, "connectionWindowSize", first_defined(&.{ try nested(rt, h2_options, "connectionWindowSize"), connection_window_size, u.number(524288) }));
    try u.put(rt, http2, "maxConcurrentStreams", first_defined(&.{ try nested(rt, h2_options, "maxConcurrentStreams"), max_concurrent_streams, u.number(100) }));
    const session_options = u.plain(rt);
    try u.put(rt, session_options, "initialWindowSize", first_defined(&.{ try nested(rt, h2_options, "initialWindowSize"), initial_window_size, u.number(262144) }));
    try u.put(rt, http2, "sessionOptions", session_options);
    try u.sput(rt, state, self, "kHTTP2Options", http2);
    try u.sput(rt, state, self, "kUseMilo", get(&o, "useMilo"));

    try u.sput(rt, state, self, "kQueue", u.array(rt));
    try u.sput(rt, state, self, "kRunningIdx", u.number(0));
    try u.sput(rt, state, self, "kPendingIdx", u.number(0));
    try u.sput(rt, state, self, "kResume", u.closure(rt, resume_closure, "", 1, state, self));
    try u.sput(rt, state, self, "kOnError", u.closure(rt, on_error_closure, "", 1, state, self));
    return self;
}

fn custom_connect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    const socket_path = try u.get(rt, context, "socketPath");
    const allow_h2 = try u.get(rt, context, "allowH2");
    var socket_part = null_value;
    if (!u.nullish(socket_path)) {
        socket_part = u.plain(rt);
        try u.put(rt, socket_part, "socketPath", socket_path);
    }
    var allow_part = null_value;
    if (!u.nullish(allow_h2)) {
        allow_part = u.plain(rt);
        try u.put(rt, allow_part, "allowH2", allow_h2);
    }
    const options = try u.spread(rt, &.{ argument(call_info, 0), socket_part, allow_part });
    return u.invoke(rt, try u.get(rt, context, "customConnect"), undefined_value, &.{ options, argument(call_info, 1) });
}

fn resume_closure(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try resume_client(rt, node_shared.state_of(call_info), u.context_of(call_info), u.truthy(argument(call_info, 0)));
    return undefined_value;
}

fn on_error_closure(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try on_error(rt, node_shared.state_of(call_info), u.context_of(call_info), argument(call_info, 0));
    return undefined_value;
}

fn call_resume(rt: *Runtime, state: Value, client: Value, sync: ?bool) Thrown!void {
    const resume_fn = try u.sget(rt, state, client, "kResume");
    if (sync) |value| {
        _ = try u.invoke(rt, resume_fn, undefined_value, &.{u.boolean(value)});
    } else {
        _ = try u.invoke(rt, resume_fn, undefined_value, &.{});
    }
}

fn get_pipelining_option(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.sget(rt, node_shared.state_of(call_info), call_info.this, "kPipelining");
}

fn set_pipelining_option(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try u.sput(rt, state, call_info.this, "kPipelining", argument(call_info, 0));
    try call_resume(rt, state, call_info.this, true);
    return undefined_value;
}

fn client_stats(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return u.construct(rt, try u.held(rt, state, "ClientStats"), &.{call_info.this});
}

fn queue_length(rt: *Runtime, state: Value, client: Value) Thrown!f64 {
    return @floatFromInt(try u.length_of(rt, try u.sget(rt, state, client, "kQueue")));
}

fn pending_of(rt: *Runtime, state: Value, client: Value) Thrown!f64 {
    return try queue_length(rt, state, client) - try num_of(rt, state, client, "kPendingIdx");
}

fn running_of(rt: *Runtime, state: Value, client: Value) Thrown!f64 {
    return try num_of(rt, state, client, "kPendingIdx") - try num_of(rt, state, client, "kRunningIdx");
}

fn size_of(rt: *Runtime, state: Value, client: Value) Thrown!f64 {
    return try queue_length(rt, state, client) - try num_of(rt, state, client, "kRunningIdx");
}

fn client_pending(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.number(try pending_of(rt, node_shared.state_of(call_info), call_info.this));
}

fn client_running(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.number(try running_of(rt, node_shared.state_of(call_info), call_info.this));
}

fn client_size(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.number(try size_of(rt, node_shared.state_of(call_info), call_info.this));
}

fn client_connected(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = try u.sget(rt, state, call_info.this, "kHTTPContext");
    return u.boolean(u.truthy(context) and !u.truthy(try u.sget(rt, state, call_info.this, "kConnecting")) and !u.truthy(try u.get(rt, context, "destroyed")));
}

fn is_busy(rt: *Runtime, state: Value, client: Value) Thrown!bool {
    const context = try u.sget(rt, state, client, "kHTTPContext");
    const allows_mux = !u.nullish(context) and u.is_text(rt, try u.get(rt, context, "version"), "h2");
    if (!u.nullish(context) and u.truthy(try u.call(rt, context, "busy", &.{null_value}))) return true;
    if (try size_of(rt, state, client) >= or_one(try get_max_concurrent(rt, state, client))) return true;
    return try pending_of(rt, state, client) > 0 and !allows_mux;
}

fn client_busy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.boolean(try is_busy(rt, node_shared.state_of(call_info), call_info.this));
}

fn client_connect_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try connect_client(rt, state, call_info.this);
    try u.sput(rt, state, call_info.this, "client.kCancelConnect", null_value);
    _ = try u.call(rt, call_info.this, "once", &.{ u.text(rt, "connect"), argument(call_info, 0) });
    return undefined_value;
}

fn client_dispatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const opts = argument(call_info, 0);
    const handler = argument(call_info, 1);
    const origin = try u.get(rt, try u.sget(rt, state, self, "kUrl"), "origin");
    const request = try u.construct(rt, try u.held(rt, state, "CoreRequest"), &.{ origin, opts, handler });
    try u.push(rt, try u.sget(rt, state, self, "kQueue"), request);
    const body = try u.get(rt, request, "body");
    if (u.truthy(try u.sget(rt, state, self, "kResuming"))) {
        // Do nothing.
    } else if (try util.body_length(rt, state, body) == null_value and try util.is_iterable(rt, body)) {
        try u.sput(rt, state, self, "kResuming", u.number(1));
        try u.queue_microtask(rt, u.closure(rt, resume_later, "", 0, state, self));
    } else {
        try call_resume(rt, state, self, true);
    }
    if (try u.get(rt, request, "abort") == null_value and !u.truthy(try u.get(rt, request, "aborted"))) {
        const on_queued = try u.sget(rt, state, opts, "kQueuedAbort");
        if (on_queued != undefined_value) {
            const context = u.plain(rt);
            try u.put(rt, context, "client", self);
            try u.put(rt, context, "request", request);
            _ = try u.invoke(rt, on_queued, undefined_value, &.{u.closure(rt, abort_pending_closure, "", 1, state, context)});
        }
    }
    if (u.truthy(try u.sget(rt, state, self, "kResuming")) and try num_of(rt, state, self, "kNeedDrain") != 2 and try is_busy(rt, state, self)) {
        try u.sput(rt, state, self, "kNeedDrain", u.number(2));
    }
    return u.boolean(try num_of(rt, state, self, "kNeedDrain") < 2);
}

fn resume_later(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try resume_client(rt, node_shared.state_of(call_info), u.context_of(call_info), false);
    return undefined_value;
}

fn abort_pending_closure(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    try abort_pending_request(rt, node_shared.state_of(call_info), try u.get(rt, context, "client"), try u.get(rt, context, "request"), argument(call_info, 0));
    return undefined_value;
}

fn client_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.plain(rt);
    try u.put(rt, context, "client", call_info.this);
    return u.construct_global(rt, "Promise", &.{u.closure(rt, close_executor, "", 1, state, context)});
}

fn close_executor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const client = try u.get(rt, u.context_of(call_info), "client");
    const resolve = argument(call_info, 0);
    if (try size_of(rt, state, client) != 0) {
        try u.sput(rt, state, client, "client.kClosedResolve", resolve);
    } else {
        _ = try u.invoke(rt, resolve, undefined_value, &.{null_value});
    }
    return undefined_value;
}

fn client_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.plain(rt);
    try u.put(rt, context, "client", call_info.this);
    try u.put(rt, context, "error", argument(call_info, 0));
    return u.construct_global(rt, "Promise", &.{u.closure(rt, destroy_executor, "", 1, state, context)});
}

fn destroy_executor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    const client = try u.get(rt, context, "client");
    const failure = try u.get(rt, context, "error");
    try u.put(rt, context, "resolve", argument(call_info, 0));
    const requests = try u.call(rt, try u.sget(rt, state, client, "kQueue"), "splice", &.{try u.sget(rt, state, client, "kPendingIdx")});
    const count = try u.length_of(rt, requests);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const request = try u.at(rt, requests, index);
        if (!u.nullish(request)) try util.error_request(rt, state, client, request, failure);
    }
    const callback = u.closure(rt, destroy_callback, "callback", 0, state, context);
    const http_context = try u.sget(rt, state, client, "kHTTPContext");
    if (u.truthy(http_context)) {
        _ = try u.call(rt, http_context, "destroy", &.{ failure, callback });
        try u.sput(rt, state, client, "kHTTPContext", null_value);
    } else {
        try u.queue_microtask(rt, callback);
    }
    try call_resume(rt, state, client, null);
    return undefined_value;
}

fn destroy_callback(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    const client = try u.get(rt, context, "client");
    const closed = try u.sget(rt, state, client, "client.kClosedResolve");
    if (u.truthy(closed)) {
        _ = try u.invoke(rt, closed, undefined_value, &.{});
        try u.sput(rt, state, client, "client.kClosedResolve", null_value);
    }
    _ = try u.invoke(rt, try u.get(rt, context, "resolve"), undefined_value, &.{null_value});
    return undefined_value;
}

//
// failQueuedRequest(client, request, reason) and abortPendingRequest(client, request,
// reason).
//
fn fail_queued_request(rt: *Runtime, state: Value, client: Value, request: Value, reason: Value) Thrown!void {
    fail_queued_try(rt, state, request, reason) catch {
        const failure = u.take_exception(rt);
        _ = try u.call(rt, client, "emit", &.{ u.text(rt, "error"), failure });
    };
}

fn fail_queued_try(rt: *Runtime, state: Value, request: Value, reason: Value) Thrown!void {
    _ = try u.call(rt, request, "onQueuedAbort", &.{reason});
    _ = try u.invoke(rt, try u.held(rt, state, "assert"), undefined_value, &.{try u.get(rt, request, "aborted")});
}

fn abort_pending_request(rt: *Runtime, state: Value, client: Value, request: Value, reason: Value) Thrown!void {
    if (u.truthy(try u.get(rt, request, "aborted")) or try u.get(rt, request, "abort") != null_value) return;
    const queue = try u.sget(rt, state, client, "kQueue");
    const pending_index = try u.sget(rt, state, client, "kPendingIdx");
    const idx = u.num(try u.call(rt, queue, "indexOf", &.{ request, pending_index }));
    if (idx == -1) return;
    if (idx == u.num(pending_index) and try num_of(rt, state, client, "kResuming") == 2) return;
    _ = try u.call(rt, queue, "splice", &.{ u.number(idx), u.number(1) });
    try fail_queued_request(rt, state, client, request, reason);
    try call_resume(rt, state, client, true);
    if (try u.sget(rt, state, client, "client.kCancelConnect") != null_value and try size_of(rt, state, client) == 0) {
        try u.queue_microtask(rt, u.closure(rt, cancel_unused_connect_closure, "", 0, state, client));
    }
}

fn cancel_unused_connect_closure(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const client = u.context_of(call_info);
    const cancel = try u.sget(rt, state, client, "client.kCancelConnect");
    if (cancel != null_value and try size_of(rt, state, client) == 0) {
        _ = try u.invoke(rt, cancel, undefined_value, &.{try errors.make(rt, state, "InformationalError", &.{u.text(rt, "no request waits for this connection")})});
    }
    return undefined_value;
}

//
// onError(client, err).
//
fn on_error(rt: *Runtime, state: Value, client: Value, failure: Value) Thrown!void {
    const code = try u.get(rt, failure, "code");
    if (try running_of(rt, state, client) == 0 and !u.is_text(rt, code, "UND_ERR_INFO") and !u.is_text(rt, code, "UND_ERR_SOCKET")) {
        try assert_true(rt, state, try num_of(rt, state, client, "kPendingIdx") == try num_of(rt, state, client, "kRunningIdx"));
        const requests = try u.call(rt, try u.sget(rt, state, client, "kQueue"), "splice", &.{try u.sget(rt, state, client, "kRunningIdx")});
        const count = try u.length_of(rt, requests);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const request = try u.at(rt, requests, index);
            if (!u.nullish(request)) try util.error_request(rt, state, client, request, failure);
        }
        try assert_true(rt, state, try size_of(rt, state, client) == 0);
    }
}

fn connect_params(rt: *Runtime, state: Value, client: Value, attempt: Value) Thrown!Value {
    const params = u.plain(rt);
    for ([_][]const u8{ "host", "hostname", "protocol", "port" }) |name| try u.put(rt, params, name, try u.get(rt, attempt, name));
    try u.put(rt, params, "version", try u.optional(rt, try u.sget(rt, state, client, "kHTTPContext"), "version"));
    try u.put(rt, params, "servername", try u.get(rt, attempt, "servername"));
    try u.put(rt, params, "localAddress", try u.sget(rt, state, client, "kLocalAddress"));
    return params;
}

fn publish_connect(rt: *Runtime, state: Value, channel: []const u8, client: Value, attempt: Value, extra_name: ?[]const u8, extra: Value) Thrown!void {
    if (!try request_module.subscribed(rt, state, channel)) return;
    const message = u.plain(rt);
    try u.put(rt, message, "connectParams", try connect_params(rt, state, client, attempt));
    try u.put(rt, message, "connector", try u.sget(rt, state, client, "kConnector"));
    if (extra_name) |name| try u.put(rt, message, name, extra);
    try request_module.publish(rt, state, channel, message);
}

//
// connect(client): asks the connector for a socket, then attaches the HTTP/1.1 context.
// The attempt's fields (host, hostname, protocol, port, servername, calledBack and
// cancelled) live in an object the callbacks share.
//
fn connect_client(rt: *Runtime, state: Value, client: Value) Thrown!void {
    try assert_true(rt, state, !u.truthy(try u.sget(rt, state, client, "kConnecting")));
    try assert_true(rt, state, !u.truthy(try u.sget(rt, state, client, "kHTTPContext")));
    const url = try u.sget(rt, state, client, "kUrl");
    const attempt = u.plain(rt);
    try u.put(rt, attempt, "client", client);
    try u.put(rt, attempt, "host", try u.get(rt, url, "host"));
    var hostname = try u.get(rt, url, "hostname");
    try u.put(rt, attempt, "protocol", try u.get(rt, url, "protocol"));
    try u.put(rt, attempt, "port", try u.get(rt, url, "port"));
    if (u.is_text(rt, try u.at_string(rt, hostname, 0), "[")) {
        const idx = u.num(try u.call(rt, hostname, "indexOf", &.{u.text(rt, "]")}));
        try assert_true(rt, state, idx != -1);
        const ip = try u.call(rt, hostname, "substring", &.{ u.number(1), u.number(idx) });
        try assert_true(rt, state, u.truthy(try u.call(rt, try u.held(rt, state, "net"), "isIPv6", &.{ip})));
        hostname = ip;
    }
    try u.put(rt, attempt, "hostname", hostname);
    try u.sput(rt, state, client, "kConnecting", true_value);
    try u.put(rt, attempt, "servername", try u.sget(rt, state, client, "kServerName"));
    try u.put(rt, attempt, "calledBack", false_value);
    try u.put(rt, attempt, "cancelled", false_value);

    try publish_connect(rt, state, "beforeConnect", client, attempt, null, undefined_value);

    connect_try(rt, state, client, attempt) catch {
        const failure = u.take_exception(rt);
        try handle_connect_error(rt, state, client, failure, attempt);
        try call_resume(rt, state, client, null);
    };
}

fn connect_try(rt: *Runtime, state: Value, client: Value, attempt: Value) Thrown!void {
    const params = u.plain(rt);
    for ([_][]const u8{ "host", "hostname", "protocol", "port", "servername" }) |name| try u.put(rt, params, name, try u.get(rt, attempt, name));
    try u.put(rt, params, "localAddress", try u.sget(rt, state, client, "kLocalAddress"));
    const connecting = try u.invoke(rt, try u.sget(rt, state, client, "kConnector"), undefined_value, &.{ params, u.closure(rt, on_connected, "", 2, state, attempt) });
    if (!u.truthy(try u.get(rt, attempt, "calledBack")) and try util.is_stream(rt, connecting)) {
        try u.put(rt, attempt, "connecting", connecting);
        try u.sput(rt, state, client, "client.kCancelConnect", u.closure(rt, cancel_connect, "", 1, state, attempt));
    }
}

fn cancel_connect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const attempt = u.context_of(call_info);
    try u.put(rt, attempt, "cancelled", true_value);
    try u.sput(rt, state, try u.get(rt, attempt, "client"), "client.kCancelConnect", null_value);
    try abandon(rt, state, attempt, try u.get(rt, attempt, "connecting"), argument(call_info, 0));
    return undefined_value;
}

//
// abandon(socket, err): ends the attempt without a 'connectionError'.
//
fn abandon(rt: *Runtime, state: Value, attempt: Value, socket: Value, failure: Value) Thrown!void {
    const client = try u.get(rt, attempt, "client");
    try u.sput(rt, state, client, "kConnecting", false_value);
    try publish_connect(rt, state, "connectError", client, attempt, "error", failure);
    try util.destroy(rt, state, try u.call(rt, socket, "on", &.{ u.text(rt, "error"), noop_function(rt, state) }), failure);
}

fn on_connected(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const attempt = u.context_of(call_info);
    const client = try u.get(rt, attempt, "client");
    const failure = argument(call_info, 0);
    const socket = argument(call_info, 1);
    try u.put(rt, attempt, "calledBack", true_value);
    if (u.truthy(try u.get(rt, attempt, "cancelled"))) {
        if (u.truthy(socket)) try util.destroy(rt, state, try u.call(rt, socket, "on", &.{ u.text(rt, "error"), noop_function(rt, state) }), undefined_value);
        return undefined_value;
    }
    try u.sput(rt, state, client, "client.kCancelConnect", null_value);
    if (u.truthy(failure)) {
        try handle_connect_error(rt, state, client, failure, attempt);
        try call_resume(rt, state, client, null);
        return undefined_value;
    }
    if (u.truthy(try u.get(rt, client, "destroyed"))) {
        try util.destroy(rt, state, try u.call(rt, socket, "on", &.{ u.text(rt, "error"), noop_function(rt, state) }), try errors.make(rt, state, "ClientDestroyedError", &.{}));
        try call_resume(rt, state, client, null);
        return undefined_value;
    }
    try assert_true(rt, state, u.truthy(socket));
    if (!operators.strictly_equal(rt, try u.sget(rt, state, client, "kServerName"), try u.get(rt, attempt, "servername"))) {
        try abandon(rt, state, attempt, socket, try errors.make(rt, state, "InformationalError", &.{u.text(rt, "servername changed")}));
        try call_resume(rt, state, client, null);
        return undefined_value;
    }
    attach_context(rt, state, client, socket) catch {
        const thrown = u.take_exception(rt);
        _ = try u.call(rt, try u.call(rt, socket, "destroy", &.{}), "on", &.{ u.text(rt, "error"), noop_function(rt, state) });
        try handle_connect_error(rt, state, client, thrown, attempt);
        try call_resume(rt, state, client, null);
        return undefined_value;
    };
    try u.sput(rt, state, client, "kConnecting", false_value);
    try u.sput(rt, state, socket, "kCounter", u.number(0));
    try u.sput(rt, state, socket, "kMaxRequests", try u.sget(rt, state, client, "kMaxRequests"));
    try u.sput(rt, state, socket, "kClient", client);
    try u.sput(rt, state, socket, "kError", null_value);
    try publish_connect(rt, state, "connected", client, attempt, "socket", socket);
    const targets = u.array(rt);
    try u.push(rt, targets, client);
    _ = try u.call(rt, client, "emit", &.{ u.text(rt, "connect"), try u.sget(rt, state, client, "kUrl"), targets });
    try call_resume(rt, state, client, null);
    return undefined_value;
}

fn attach_context(rt: *Runtime, state: Value, client: Value, socket: Value) Thrown!void {
    if (u.is_text(rt, try u.get(rt, socket, "alpnProtocol"), "h2")) {
        // Departure: client-h2.js is not translated yet.
        return errors.throw(rt, state, "NotSupportedError", "HTTP/2 connections are not supported yet");
    }
    try u.sput(rt, state, client, "kHTTPContext", try client_h1.connect_h1(rt, state, client, socket));
}

//
// handleConnectError(client, err, { host, hostname, protocol, port, servername }).
//
fn handle_connect_error(rt: *Runtime, state: Value, client: Value, failure: Value, attempt: Value) Thrown!void {
    if (u.truthy(try u.get(rt, client, "destroyed"))) return;
    try u.sput(rt, state, client, "kConnecting", false_value);
    try publish_connect(rt, state, "connectError", client, attempt, "error", failure);
    if (u.is_text(rt, try u.get(rt, failure, "code"), "ERR_TLS_CERT_ALTNAME_INVALID")) {
        const queue = try u.sget(rt, state, client, "kQueue");
        const running = try u.call(rt, queue, "splice", &.{ try u.sget(rt, state, client, "kRunningIdx"), u.number(try running_of(rt, state, client)) });
        try u.sput(rt, state, client, "kPendingIdx", try u.sget(rt, state, client, "kRunningIdx"));
        const count = try u.length_of(rt, running);
        var index: u64 = 0;
        while (index < count) : (index += 1) try util.error_request(rt, state, client, try u.at(rt, running, index), failure);
        const servername = try u.get(rt, attempt, "servername");
        while (try pending_of(rt, state, client) > 0) {
            const next = try u.at(rt, queue, @intFromFloat(try num_of(rt, state, client, "kPendingIdx")));
            if (!operators.strictly_equal(rt, try u.get(rt, next, "servername"), servername)) break;
            const removed = try u.at(rt, try u.call(rt, queue, "splice", &.{ try u.sget(rt, state, client, "kPendingIdx"), u.number(1) }), 0);
            try util.error_request(rt, state, client, removed, failure);
        }
    } else {
        try on_error(rt, state, client, failure);
    }
    const targets = u.array(rt);
    try u.push(rt, targets, client);
    _ = try u.call(rt, client, "emit", &.{ u.text(rt, "connectionError"), try u.sget(rt, state, client, "kUrl"), targets, failure });
}

fn emit_drain(rt: *Runtime, state: Value, client: Value) Thrown!void {
    try u.sput(rt, state, client, "kNeedDrain", u.number(0));
    const targets = u.array(rt);
    try u.push(rt, targets, client);
    _ = try u.call(rt, client, "emit", &.{ u.text(rt, "drain"), try u.sget(rt, state, client, "kUrl"), targets });
}

fn emit_drain_later(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try emit_drain(rt, node_shared.state_of(call_info), u.context_of(call_info));
    return undefined_value;
}

//
// resume(client, sync).
//
pub fn resume_client(rt: *Runtime, state: Value, client: Value, sync: bool) Thrown!void {
    if (try num_of(rt, state, client, "kResuming") == 2) return;
    try u.sput(rt, state, client, "kResuming", u.number(2));
    try resume_inner(rt, state, client, sync);
    try u.sput(rt, state, client, "kResuming", u.number(0));
    const running_index = try num_of(rt, state, client, "kRunningIdx");
    if (running_index > 256) {
        _ = try u.call(rt, try u.sget(rt, state, client, "kQueue"), "splice", &.{ u.number(0), u.number(running_index) });
        try u.sput(rt, state, client, "kPendingIdx", u.number(try num_of(rt, state, client, "kPendingIdx") - running_index));
        try u.sput(rt, state, client, "kRunningIdx", u.number(0));
    }
}

fn resume_after_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const client = u.context_of(call_info);
    try u.sput(rt, state, client, "kHTTPContext", null_value);
    try resume_client(rt, state, client, false);
    return undefined_value;
}

fn resume_inner(rt: *Runtime, state: Value, client: Value, sync: bool) Thrown!void {
    while (true) {
        if (u.truthy(try u.get(rt, client, "destroyed"))) {
            try assert_true(rt, state, try pending_of(rt, state, client) == 0);
            return;
        }
        const closed = try u.sget(rt, state, client, "client.kClosedResolve");
        if (u.truthy(closed) and try size_of(rt, state, client) == 0) {
            _ = try u.invoke(rt, closed, undefined_value, &.{});
            try u.sput(rt, state, client, "client.kClosedResolve", null_value);
            return;
        }
        var context = try u.sget(rt, state, client, "kHTTPContext");
        if (u.truthy(context)) _ = try u.call(rt, context, "resume", &.{});
        if (try is_busy(rt, state, client)) {
            try u.sput(rt, state, client, "kNeedDrain", u.number(2));
        } else if (try num_of(rt, state, client, "kNeedDrain") == 2) {
            if (sync) {
                try u.sput(rt, state, client, "kNeedDrain", u.number(1));
                try u.queue_microtask(rt, u.closure(rt, emit_drain_later, "", 0, state, client));
            } else {
                try emit_drain(rt, state, client);
            }
            continue;
        }
        if (try pending_of(rt, state, client) == 0) return;
        if (try running_of(rt, state, client) >= or_one(try get_max_concurrent(rt, state, client))) return;
        const queue = try u.sget(rt, state, client, "kQueue");
        const pending_index = try u.sget(rt, state, client, "kPendingIdx");
        const request = try u.at(rt, queue, @intFromFloat(u.num(pending_index)));
        if (request == null_value) return;
        if (u.truthy(try u.get(rt, request, "aborted"))) {
            _ = try u.call(rt, queue, "splice", &.{ pending_index, u.number(1) });
            continue;
        }
        const url = try u.sget(rt, state, client, "kUrl");
        const request_servername = try u.get(rt, request, "servername");
        if (u.is_text(rt, try u.get(rt, url, "protocol"), "https:") and !operators.strictly_equal(rt, try u.sget(rt, state, client, "kServerName"), request_servername)) {
            if (try running_of(rt, state, client) > 0) return;
            try u.sput(rt, state, client, "kServerName", request_servername);
            if (!u.nullish(context)) {
                _ = try u.call(rt, context, "destroy", &.{ try errors.make(rt, state, "InformationalError", &.{u.text(rt, "servername changed")}), u.closure(rt, resume_after_destroy, "", 0, state, client) });
            }
            const cancel = try u.sget(rt, state, client, "client.kCancelConnect");
            if (!u.nullish(cancel)) _ = try u.invoke(rt, cancel, undefined_value, &.{try errors.make(rt, state, "InformationalError", &.{u.text(rt, "servername changed")})});
        }
        if (u.truthy(try u.sget(rt, state, client, "kConnecting"))) return;
        context = try u.sget(rt, state, client, "kHTTPContext");
        if (!u.truthy(context)) {
            try u.sput(rt, state, client, "kServerName", request_servername);
            try connect_client(rt, state, client);
            return;
        }
        if (u.truthy(try u.get(rt, context, "destroyed"))) return;
        if (u.truthy(try u.call(rt, context, "busy", &.{request}))) return;
        if (!u.truthy(try u.get(rt, request, "aborted")) and u.truthy(try u.call(rt, context, "write", &.{request}))) {
            try u.sput(rt, state, client, "kPendingIdx", u.number(try num_of(rt, state, client, "kPendingIdx") + 1));
        } else {
            _ = try u.call(rt, queue, "splice", &.{ try u.sget(rt, state, client, "kPendingIdx"), u.number(1) });
        }
    }
}

test {
    _ = object;
}
