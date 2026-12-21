//
// undici's lib/core/connect.js and util.js's setupConnectTimeout, as node v26.15.0 bundles
// them (undici 8.14.1): buildConnector, which makes the function a Client calls to open a
// socket to its origin, and the timer that destroys a socket whose connection takes too
// long. docs/fetch.md explains the design.
//
// Departure: an https: connection needs node:tls, which jsn does not have yet, so the
// connector reports a NotSupportedError to its callback where undici calls tls.connect.
// The session cache it would use is still made, as undici makes it.
//

const std = @import("std");
const define = @import("define.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");
const errors = @import("node-undici-errors.zig");
const timers = @import("node-undici-timers.zig");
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

pub fn setup(rt: *Runtime, state: Value) Thrown!void {
    const cache = try u.make_class(rt, state, construct_session_cache, "WeakSessionCache", 1, try u.global(rt, "Object"));
    try u.method(rt, state, cache, "get", cache_get, 1);
    try u.method(rt, state, cache, "set", cache_set, 2);
    node_shared.state_set(rt, state, "WeakSessionCache", cache);
}

// ---------------------------------------------------------------------------------------
// WeakSessionCache

fn construct_session_cache(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "WeakSessionCache");
    const prototype = try node_shared.prototype_from_new_target(rt, call_info, try u.get(rt, try u.held(rt, state, "WeakSessionCache"), "prototype"));
    const self = object.create_object(rt, prototype);
    try u.put(rt, self, "_maxCachedSessions", argument(call_info, 0));
    try u.put(rt, self, "_sessionCache", try u.construct_global(rt, "Map", &.{}));
    const cleanup = u.closure(rt, cache_cleanup, "", 1, state, self);
    try u.put(rt, self, "_sessionRegistry", try u.construct_global(rt, "FinalizationRegistry", &.{cleanup}));
    return self;
}

fn cache_cleanup(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const self = u.context_of(call_info);
    const key = argument(call_info, 0);
    const cache = try u.get(rt, self, "_sessionCache");
    if (u.num(try u.get(rt, cache, "size")) < u.num(try u.get(rt, self, "_maxCachedSessions"))) return undefined_value;
    const ref = try u.call(rt, cache, "get", &.{key});
    if (ref != undefined_value and try u.call(rt, ref, "deref", &.{}) == undefined_value) {
        _ = try u.call(rt, cache, "delete", &.{key});
    }
    return undefined_value;
}

fn cache_get(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const ref = try u.call(rt, try u.get(rt, call_info.this, "_sessionCache"), "get", &.{argument(call_info, 0)});
    return if (u.truthy(ref)) u.call(rt, ref, "deref", &.{}) else null_value;
}

fn cache_set(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const self = call_info.this;
    const key = argument(call_info, 0);
    const session = argument(call_info, 1);
    const max = try u.get(rt, self, "_maxCachedSessions");
    if (value_module.is_number(max) and u.num(max) == 0) return undefined_value;
    const cache = try u.get(rt, self, "_sessionCache");
    if (u.truthy(try u.call(rt, cache, "has", &.{key}))) {
        _ = try u.call(rt, cache, "delete", &.{key});
    } else if (u.num(try u.get(rt, cache, "size")) >= u.num(max)) {
        var evicted = false;
        const entries = try u.call(rt, try u.global(rt, "Array"), "from", &.{cache});
        const count = try u.length_of(rt, entries);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const entry = try u.at(rt, entries, index);
            if (try u.call(rt, try u.at(rt, entry, 1), "deref", &.{}) == undefined_value) {
                _ = try u.call(rt, cache, "delete", &.{try u.at(rt, entry, 0)});
                evicted = true;
                break;
            }
        }
        if (!evicted) {
            const oldest = try u.call(rt, try u.call(rt, cache, "keys", &.{}), "next", &.{});
            if (!u.truthy(try u.get(rt, oldest, "done"))) _ = try u.call(rt, cache, "delete", &.{try u.get(rt, oldest, "value")});
        }
    }
    _ = try u.call(rt, cache, "set", &.{ key, try u.construct_global(rt, "WeakRef", &.{session}) });
    _ = try u.call(rt, try u.get(rt, self, "_sessionRegistry"), "register", &.{ session, key });
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// buildConnector

//
// buildConnector({ allowH2, preferH2, useH2c, maxCachedSessions, socketPath, timeout,
// session, ...opts }): the connect function.
//
pub fn build_connector(rt: *Runtime, state: Value, given: Value) Thrown!Value {
    if (u.nullish(given)) return @import("../errors.zig").throw_type_error(rt, "Cannot destructure the options of buildConnector as it is undefined or null.");
    const allow_h2 = try u.get(rt, given, "allowH2");
    const prefer_h2 = try u.get(rt, given, "preferH2");
    const use_h2c = try u.get(rt, given, "useH2c");
    const max_cached_sessions = try u.get(rt, given, "maxCachedSessions");
    const socket_path = try u.get(rt, given, "socketPath");
    const timeout = try u.get(rt, given, "timeout");
    const custom_session = try u.get(rt, given, "session");
    const opts = try rest_without(rt, given, &.{ "allowH2", "preferH2", "useH2c", "maxCachedSessions", "socketPath", "timeout", "session" });

    if (!u.nullish(max_cached_sessions)) {
        const is_integer = u.truthy(try u.call(rt, try u.global(rt, "Number"), "isInteger", &.{max_cached_sessions}));
        if (!is_integer or u.num(max_cached_sessions) < 0) return errors.throw(rt, state, "InvalidArgumentError", "maxCachedSessions must be a positive integer or zero");
    }
    const path_part = u.plain(rt);
    try u.put(rt, path_part, "path", socket_path);
    const options = try u.spread(rt, &.{ path_part, opts });
    const session_cache = try u.construct(rt, try u.held(rt, state, "WeakSessionCache"), &.{if (u.nullish(max_cached_sessions)) u.number(100) else max_cached_sessions});

    const context = u.plain(rt);
    try u.put(rt, context, "options", options);
    try u.put(rt, context, "sessionCache", session_cache);
    try u.put(rt, context, "customSession", custom_session);
    try u.put(rt, context, "timeout", if (u.nullish(timeout)) u.number(10e3) else timeout);
    try u.put(rt, context, "allowH2", if (!u.nullish(allow_h2)) allow_h2 else true_value);
    try u.put(rt, context, "preferH2", prefer_h2);
    try u.put(rt, context, "useH2c", use_h2c);
    return u.closure(rt, connect, "connect", 2, state, context);
}

//
// The rest of `{ a, b, ...rest }`: the own enumerable string and symbol keys of given but
// those named.
//
fn rest_without(rt: *Runtime, given: Value, names: []const []const u8) Thrown!Value {
    const made = u.plain(rt);
    const keys = try u.call(rt, try u.global(rt, "Reflect"), "ownKeys", &.{given});
    const count = try u.length_of(rt, keys);
    const object_class = try u.global(rt, "Object");
    var index: u64 = 0;
    outer: while (index < count) : (index += 1) {
        const key = try u.at(rt, keys, index);
        if (value_module.is_string(key)) {
            for (names) |name| if (u.is_text(rt, key, name)) continue :outer;
        }
        const descriptor = try u.call(rt, object_class, "getOwnPropertyDescriptor", &.{ given, key });
        if (descriptor == undefined_value or !u.truthy(try u.get(rt, descriptor, "enumerable"))) continue;
        try object.set_property(rt, made, key, try object.get_property(rt, given, key));
    }
    return made;
}

fn connect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    const params = argument(call_info, 0);
    const callback = argument(call_info, 1);
    if (u.nullish(params)) return @import("../errors.zig").throw_type_error(rt, "Cannot destructure the connect options as they are undefined or null.");
    const hostname = try u.get(rt, params, "hostname");
    const host = try u.get(rt, params, "host");
    const protocol = try u.get(rt, params, "protocol");
    var port = try u.get(rt, params, "port");
    var servername = try u.get(rt, params, "servername");
    const local_address = try u.get(rt, params, "localAddress");
    const http_socket = try u.get(rt, params, "httpSocket");
    const options = try u.get(rt, context, "options");
    const timeout = try u.get(rt, context, "timeout");
    const assert_fn = try u.held(rt, state, "assert");

    const callback_holder = u.plain(rt);
    try u.put(rt, callback_holder, "callback", callback);
    try u.put(rt, callback_holder, "timeout", timeout);
    try u.put(rt, callback_holder, "hostname", hostname);

    var socket: Value = undefined;
    if (u.is_text(rt, protocol, "https:")) {
        if (!u.truthy(servername)) servername = try u.get(rt, options, "servername");
        if (!u.truthy(servername)) servername = try util.get_server_name(rt, state, host);
        if (!u.truthy(servername)) servername = null_value;
        const session_key = if (u.truthy(servername)) servername else hostname;
        _ = try u.invoke(rt, assert_fn, undefined_value, &.{session_key});
        // Departure: no node:tls in jsn, so the connection fails as unsupported.
        const failure = try errors.make(rt, state, "NotSupportedError", &.{u.text(rt, "https: needs node:tls, which jsn does not support yet")});
        if (u.truthy(callback)) {
            try u.put(rt, callback_holder, "callback", null_value);
            _ = try u.invoke(rt, callback, undefined_value, &.{failure});
        }
        return undefined_value;
    } else {
        _ = try u.invoke(rt, assert_fn, undefined_value, &.{ u.boolean(!u.truthy(http_socket)), u.text(rt, "httpSocket can only be sent on TLS update") });
        if (!u.truthy(port)) port = u.number(80);
        const first = u.plain(rt);
        try u.put(rt, first, "highWaterMark", u.number(64 * 1024));
        const last = u.plain(rt);
        try u.put(rt, last, "localAddress", local_address);
        try u.put(rt, last, "port", port);
        try u.put(rt, last, "host", hostname);
        const connect_options = try u.spread(rt, &.{ first, options, last });
        const net = try u.held(rt, state, "net");
        const family = try u.call(rt, net, "isIP", &.{hostname});
        if (u.num(family) != 0 and u.truthy(servername) and !operators.strictly_equal(rt, servername, hostname)) {
            try u.put(rt, connect_options, "host", servername);
            const lookup_context = u.plain(rt);
            try u.put(rt, lookup_context, "hostname", hostname);
            try u.put(rt, lookup_context, "family", family);
            try u.put(rt, connect_options, "lookup", u.closure(rt, fixed_lookup, "", 3, state, lookup_context));
        }
        socket = try u.call(rt, net, "connect", &.{connect_options});
        if (try u.get(rt, context, "useH2c") == true_value) try u.put(rt, socket, "alpnProtocol", u.text(rt, "h2"));
    }
    try u.put(rt, callback_holder, "port", port);

    const keep_alive = try u.get(rt, options, "keepAlive");
    if (u.nullish(keep_alive) or u.truthy(keep_alive)) {
        const initial_delay = try u.get(rt, options, "keepAliveInitialDelay");
        _ = try u.call(rt, socket, "setKeepAlive", &.{ true_value, if (initial_delay == undefined_value) u.number(60e3) else initial_delay });
    }

    const timeout_options = u.plain(rt);
    try u.put(rt, timeout_options, "timeout", timeout);
    try u.put(rt, timeout_options, "hostname", hostname);
    try u.put(rt, timeout_options, "port", port);
    const clear_timeout_fn = try setup_connect_timeout(rt, state, try u.construct_global(rt, "WeakRef", &.{socket}), timeout_options);
    try u.put(rt, callback_holder, "clearConnectTimeout", clear_timeout_fn);

    const chained = try u.call(rt, socket, "setNoDelay", &.{true_value});
    const once_event = if (u.is_text(rt, protocol, "https:")) "secureConnect" else "connect";
    const after_once = try u.call(rt, chained, "once", &.{ u.text(rt, once_event), u.closure(rt, on_socket_connect, "", 0, state, callback_holder) });
    _ = try u.call(rt, after_once, "on", &.{ u.text(rt, "error"), u.closure(rt, on_socket_error, "", 1, state, callback_holder) });
    return socket;
}

fn fixed_lookup(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    const lookup_options = argument(call_info, 1);
    const callback = argument(call_info, 2);
    const hostname = try u.get(rt, context, "hostname");
    const family = try u.get(rt, context, "family");
    if (u.truthy(try u.get(rt, lookup_options, "all"))) {
        const entry = u.plain(rt);
        try u.put(rt, entry, "address", hostname);
        try u.put(rt, entry, "family", family);
        const list = u.array(rt);
        try u.push(rt, list, entry);
        _ = try u.invoke(rt, callback, undefined_value, &.{ null_value, list });
    } else {
        _ = try u.invoke(rt, callback, undefined_value, &.{ null_value, hostname, family });
    }
    return undefined_value;
}

fn on_socket_connect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const holder = u.context_of(call_info);
    try u.queue_microtask(rt, try u.get(rt, holder, "clearConnectTimeout"));
    const callback = try u.get(rt, holder, "callback");
    if (u.truthy(callback)) {
        try u.put(rt, holder, "callback", null_value);
        _ = try u.invoke(rt, callback, undefined_value, &.{ null_value, call_info.this });
    }
    return undefined_value;
}

fn on_socket_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const holder = u.context_of(call_info);
    try u.queue_microtask(rt, try u.get(rt, holder, "clearConnectTimeout"));
    const callback = try u.get(rt, holder, "callback");
    if (u.truthy(callback)) {
        try u.put(rt, holder, "callback", null_value);
        _ = try u.invoke(rt, callback, undefined_value, &.{try maybe_normalize_connect_error(rt, state, argument(call_info, 0), call_info.this, holder)});
    }
    return undefined_value;
}

fn attempted_message(rt: *Runtime, socket: Value, opts: Value) Thrown!Value {
    var message = u.text(rt, "Connect Timeout Error");
    const attempted = try u.get(rt, socket, "autoSelectFamilyAttemptedAddresses");
    if (u.truthy(try u.call(rt, try u.global(rt, "Array"), "isArray", &.{attempted}))) {
        message = try u.concat(rt, &.{ message, u.text(rt, " (attempted addresses: "), try u.call(rt, attempted, "join", &.{u.text(rt, ", ")}), u.text(rt, ",") });
    } else {
        message = try u.concat(rt, &.{ message, u.text(rt, " (attempted address: "), try u.get(rt, opts, "hostname"), u.text(rt, ":"), try u.get(rt, opts, "port"), u.text(rt, ",") });
    }
    return u.concat(rt, &.{ message, u.text(rt, " timeout: "), try u.get(rt, opts, "timeout"), u.text(rt, "ms)") });
}

//
// maybeNormalizeConnectError(err, socket, opts): an AggregateError with a timeout among its
// errors becomes a ConnectTimeoutError whose cause is the AggregateError.
//
fn maybe_normalize_connect_error(rt: *Runtime, state: Value, failure: Value, socket: Value, opts: Value) Thrown!Value {
    if (!try operators.instance_of(rt, failure, try u.global(rt, "AggregateError"))) return failure;
    var timed_out = u.is_text(rt, try u.get(rt, failure, "code"), "ETIMEDOUT");
    if (!timed_out) {
        const list = try u.get(rt, failure, "errors");
        const count = try u.length_of(rt, list);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const item = try u.at(rt, list, index);
            if (!u.nullish(item) and u.is_text(rt, try u.get(rt, item, "code"), "ETIMEDOUT")) {
                timed_out = true;
                break;
            }
        }
    }
    if (!timed_out) return failure;
    const wrapped = try errors.make(rt, state, "ConnectTimeoutError", &.{try attempted_message(rt, socket, opts)});
    try u.put(rt, wrapped, "cause", failure);
    return wrapped;
}

fn noop(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

//
// setupConnectTimeout(socketWeakRef, opts), the version for platforms other than Windows,
// which waits one setImmediate after the timer so a socket's error comes first.
//
pub fn setup_connect_timeout(rt: *Runtime, state: Value, socket_ref: Value, opts: Value) Thrown!Value {
    if (!u.truthy(try u.get(rt, opts, "timeout"))) return node_shared.make_plain_function(rt, noop, "noop", 0, state);
    const context = u.plain(rt);
    try u.put(rt, context, "socketRef", socket_ref);
    try u.put(rt, context, "opts", opts);
    try u.put(rt, context, "s1", null_value);
    const fast_timer = try timers.set_fast_timeout(rt, state, u.closure(rt, connect_timeout_fired, "", 0, state, context), u.num(try u.get(rt, opts, "timeout")), undefined_value);
    try u.put(rt, context, "fastTimer", fast_timer);
    return u.closure(rt, clear_connect_timeout, "", 0, state, context);
}

fn connect_timeout_fired(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    const immediate = try u.invoke(rt, try u.global(rt, "setImmediate"), undefined_value, &.{u.closure(rt, connect_timeout_immediate, "", 0, node_shared.state_of(call_info), context)});
    try u.put(rt, context, "s1", immediate);
    return undefined_value;
}

fn connect_timeout_immediate(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    const socket = try u.call(rt, try u.get(rt, context, "socketRef"), "deref", &.{});
    try on_connect_timeout(rt, state, socket, try u.get(rt, context, "opts"));
    return undefined_value;
}

fn clear_connect_timeout(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    try timers.clear_fast_timeout(rt, try u.get(rt, context, "fastTimer"));
    _ = try u.invoke(rt, try u.global(rt, "clearImmediate"), undefined_value, &.{try u.get(rt, context, "s1")});
    return undefined_value;
}

fn on_connect_timeout(rt: *Runtime, state: Value, socket: Value, opts: Value) Thrown!void {
    if (u.nullish(socket)) return;
    const failure = try errors.make(rt, state, "ConnectTimeoutError", &.{try attempted_message(rt, socket, opts)});
    try util.destroy(rt, state, socket, failure);
}

test {
    _ = std;
    _ = false_value;
}
