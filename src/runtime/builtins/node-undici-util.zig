//
// The parts of undici's lib/core/util.js the dispatchers and lib/core/request.js use, as
// node v26.15.0 bundles them (undici 8.14.1): URL parsing for a dispatcher's origin, the
// stream, body and header helpers, and errorRequest. Where undici looks a header name up
// in its tree of well-known names, the lookup gives the lowercased name, so this lowercases
// it. docs/fetch.md explains the design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");
const errors = @import("node-undici-errors.zig");
const u = @import("node-undici-shared.zig");

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = u.undefined_value;
const null_value = u.null_value;
const true_value = u.true_value;
const false_value = u.false_value;

fn unit_at(rt: *Runtime, text: Value, index: usize) ?u16 {
    const units = string.units_of(rt, text);
    if (index >= string.units_length(units)) return null;
    return string.unit_at(units, index);
}

//
// isHttpOrHttpsPrefixed(value): `http:` or `https:` at the start.
//
pub fn is_http_or_https_prefixed(rt: *Runtime, value: Value) bool {
    if (u.nullish(value) or !value_module.is_string(value)) return false;
    if (unit_at(rt, value, 0) != 'h' or unit_at(rt, value, 1) != 't' or unit_at(rt, value, 2) != 't' or unit_at(rt, value, 3) != 'p') return false;
    if (unit_at(rt, value, 4) == ':') return true;
    return unit_at(rt, value, 4) == 's' and unit_at(rt, value, 5) == ':';
}

//
// isValidPort(port): parseInt(port, 10) === Number(port), from 0 to 65535.
//
fn is_valid_port(rt: *Runtime, port: Value) Thrown!bool {
    const parsed = try u.invoke(rt, try u.global(rt, "parseInt"), undefined_value, &.{ port, u.number(10) });
    const as_number = try conversions.to_number(rt, port);
    const value = u.num(parsed);
    return value == as_number and value >= 0 and value <= 65535;
}

fn invalid(rt: *Runtime, state: Value, message: []const u8) Thrown {
    return errors.throw(rt, state, "InvalidArgumentError", message);
}

//
// parseURL(url): a URL of a string, a URL as it is, or a URL built from an object's
// fields, each an http: or https: URL.
//
pub fn parse_url(rt: *Runtime, state: Value, given: Value) Thrown!Value {
    const url_class = try u.held(rt, state, "URL");
    if (value_module.is_string(given)) {
        const url = try u.construct(rt, url_class, &.{given});
        var origin = try u.get(rt, url, "origin");
        if (!u.truthy(origin)) origin = try u.get(rt, url, "protocol");
        if (!is_http_or_https_prefixed(rt, origin)) return invalid(rt, state, "Invalid URL protocol: the URL must start with `http:` or `https:`.");
        return url;
    }
    if (!u.truthy(given) or !value_module.is_object(given)) return invalid(rt, state, "Invalid URL: The URL argument must be a non-null object.");
    var origin_or_protocol = try u.get(rt, given, "origin");
    if (!u.truthy(origin_or_protocol)) origin_or_protocol = try u.get(rt, given, "protocol");
    if (!try operators.instance_of(rt, given, url_class)) {
        const port = try u.get(rt, given, "port");
        if (!u.nullish(port) and !u.is_text(rt, port, "") and !try is_valid_port(rt, port)) {
            return invalid(rt, state, "Invalid URL: port must be a valid integer or a string representation of an integer.");
        }
        const checks = [_][2][]const u8{
            .{ "path", "Invalid URL path: the path must be a string or null/undefined." },
            .{ "pathname", "Invalid URL pathname: the pathname must be a string or null/undefined." },
            .{ "hostname", "Invalid URL hostname: the hostname must be a string or null/undefined." },
            .{ "origin", "Invalid URL origin: the origin must be a string or null/undefined." },
        };
        for (checks) |check| {
            const field = try u.get(rt, given, check[0]);
            if (!u.nullish(field) and !value_module.is_string(field)) return invalid(rt, state, check[1]);
        }
        var prefix = try u.get(rt, given, "origin");
        if (!u.truthy(prefix)) prefix = try u.get(rt, given, "protocol");
        if (!is_http_or_https_prefixed(rt, prefix)) return invalid(rt, state, "Invalid URL protocol: the URL must start with `http:` or `https:`.");
        const protocol = try u.get(rt, given, "protocol");
        const chosen_port = if (!u.nullish(port)) port else if (u.is_text(rt, protocol, "https:")) u.number(443) else u.number(80);
        var origin = try u.get(rt, given, "origin");
        if (u.nullish(origin)) {
            const hostname = try u.get(rt, given, "hostname");
            origin = try u.concat(rt, &.{ if (u.truthy(protocol)) protocol else u.text(rt, ""), u.text(rt, "//"), if (u.truthy(hostname)) hostname else u.text(rt, ""), u.text(rt, ":"), chosen_port });
        }
        var path = try u.get(rt, given, "path");
        if (u.nullish(path)) {
            const pathname = try u.get(rt, given, "pathname");
            const search = try u.get(rt, given, "search");
            path = try u.concat(rt, &.{ if (u.truthy(pathname)) pathname else u.text(rt, ""), if (u.truthy(search)) search else u.text(rt, "") });
        }
        origin = try conversions.to_string(rt, origin);
        const length = string.units_length(string.units_of(rt, origin));
        if (length > 0 and unit_at(rt, origin, length - 1) == '/') origin = try u.call(rt, origin, "slice", &.{ u.number(0), u.number(@floatFromInt(length - 1)) });
        path = try conversions.to_string(rt, path);
        if (u.truthy(path) and unit_at(rt, path, 0) != '/') path = try u.concat(rt, &.{ u.text(rt, "/"), path });
        return u.construct(rt, url_class, &.{try u.concat(rt, &.{ origin, path })});
    }
    if (!is_http_or_https_prefixed(rt, origin_or_protocol)) return invalid(rt, state, "Invalid URL protocol: the URL must start with `http:` or `https:`.");
    return given;
}

//
// parseOrigin(url): parseURL, refusing a path other than /, a query or a fragment.
//
pub fn parse_origin(rt: *Runtime, state: Value, given: Value) Thrown!Value {
    const url = try parse_url(rt, state, given);
    if (!u.is_text(rt, try u.get(rt, url, "pathname"), "/") or u.truthy(try u.get(rt, url, "search")) or u.truthy(try u.get(rt, url, "hash"))) {
        return invalid(rt, state, "invalid url");
    }
    return url;
}

//
// getHostname(host) and getServerName(host): the host without its port or brackets, and
// '' for an IP address.
//
pub fn get_hostname(rt: *Runtime, state: Value, host: Value) Thrown!Value {
    if (unit_at(rt, host, 0) == '[') {
        const idx = u.num(try u.call(rt, host, "indexOf", &.{u.text(rt, "]")}));
        _ = try u.invoke(rt, try u.held(rt, state, "assert"), undefined_value, &.{u.boolean(idx != -1)});
        return u.call(rt, host, "substring", &.{ u.number(1), u.number(idx) });
    }
    const idx = u.num(try u.call(rt, host, "indexOf", &.{u.text(rt, ":")}));
    if (idx == -1) return host;
    return u.call(rt, host, "substring", &.{ u.number(0), u.number(idx) });
}

pub fn get_server_name(rt: *Runtime, state: Value, host: Value) Thrown!Value {
    if (!u.truthy(host)) return null_value;
    _ = try u.invoke(rt, try u.held(rt, state, "assert"), undefined_value, &.{u.boolean(value_module.is_string(host))});
    const servername = try get_hostname(rt, state, host);
    if (u.truthy(try u.call(rt, try u.held(rt, state, "net"), "isIP", &.{servername}))) return u.text(rt, "");
    return servername;
}

//
// isStream(obj): an object with pipe and on functions.
//
pub fn is_stream(rt: *Runtime, value: Value) Thrown!bool {
    if (!u.truthy(value) or !value_module.is_object(value) or u.is_function(rt, value)) return false;
    return u.is_function(rt, try u.get(rt, value, "pipe")) and u.is_function(rt, try u.get(rt, value, "on"));
}

pub fn is_blob_like(rt: *Runtime, value: Value) Thrown!bool {
    return operators.instance_of(rt, value, try u.global(rt, "Blob"));
}

pub fn is_buffer(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    if (try operators.instance_of(rt, value, try u.global(rt, "Uint8Array"))) return true;
    return u.truthy(try u.call(rt, try u.held(rt, state, "Buffer"), "isBuffer", &.{value}));
}

pub fn is_iterable(rt: *Runtime, value: Value) Thrown!bool {
    if (u.nullish(value)) return false;
    const target = try conversions.to_object(rt, value);
    if (u.is_function(rt, try object.get_property(rt, target, runtime_state.well_known_symbol(rt, .iterator)))) return true;
    return u.is_function(rt, try object.get_property(rt, target, runtime_state.well_known_symbol(rt, .async_iterator)));
}

pub fn is_async_iterable(rt: *Runtime, value: Value) Thrown!bool {
    if (u.nullish(value)) return false;
    return u.is_function(rt, try object.get_property(rt, try conversions.to_object(rt, value), runtime_state.well_known_symbol(rt, .async_iterator)));
}

//
// hasSafeIterator(obj): an own Symbol.iterator, or one inherited from a prototype other
// than Object.prototype.
//
pub fn has_safe_iterator(rt: *Runtime, value: Value) Thrown!bool {
    const object_class = try u.global(rt, "Object");
    const prototype = try u.call(rt, object_class, "getPrototypeOf", &.{value});
    const key = runtime_state.well_known_symbol(rt, .iterator);
    if (u.truthy(try u.call(rt, object_class, "hasOwn", &.{ value, key }))) return true;
    return !u.nullish(prototype) and !operators.strictly_equal(rt, prototype, try u.get(rt, object_class, "prototype")) and u.is_function(rt, try object.get_property(rt, value, key));
}

//
// bodyLength(body): 0 for none, the length of an ended byte stream, a Blob's size, a
// buffer's byte length, or null.
//
pub fn body_length(rt: *Runtime, state: Value, body: Value) Thrown!Value {
    if (u.nullish(body)) return u.number(0);
    if (try is_stream(rt, body)) {
        const readable_state = try u.get(rt, body, "_readableState");
        if (u.truthy(readable_state) and try u.get(rt, readable_state, "objectMode") == false_value and try u.get(rt, readable_state, "ended") == true_value) {
            const length = try u.get(rt, readable_state, "length");
            if (value_module.is_number(length) and std.math.isFinite(u.num(length))) return length;
        }
        return null_value;
    } else if (try is_blob_like(rt, body)) {
        const size = try u.get(rt, body, "size");
        return if (u.nullish(size)) null_value else size;
    } else if (try is_buffer(rt, state, body)) {
        return u.get(rt, body, "byteLength");
    }
    return null_value;
}

//
// isDestroyed(body) and destroy(stream, err).
//
pub fn is_destroyed(rt: *Runtime, state: Value, body: Value) Thrown!bool {
    if (!u.truthy(body)) return false;
    if (u.truthy(try u.get(rt, body, "destroyed"))) return true;
    if (u.truthy(try u.sget(rt, state, body, "kDestroyed"))) return true;
    const stream_module = try u.held(rt, state, "streamModule");
    const check = try u.get(rt, stream_module, "isDestroyed");
    if (u.nullish(check)) return false;
    return u.truthy(try u.invoke(rt, check, stream_module, &.{body}));
}

pub fn destroy(rt: *Runtime, state: Value, stream: Value, failure: Value) Thrown!void {
    if (u.nullish(stream) or !try is_stream(rt, stream) or try is_destroyed(rt, state, stream)) return;
    if (u.is_function(rt, try u.get(rt, stream, "destroy"))) {
        const prototype = try u.call(rt, try u.global(rt, "Object"), "getPrototypeOf", &.{stream});
        const incoming = try u.get(rt, try u.held(rt, state, "http"), "IncomingMessage");
        if (operators.strictly_equal(rt, try u.get(rt, prototype, "constructor"), incoming)) {
            try u.put(rt, stream, "socket", null_value);
        }
        _ = u.call(rt, stream, "destroy", &.{failure}) catch {
            _ = u.take_exception(rt);
        };
    } else if (u.truthy(failure)) {
        const context = u.plain(rt);
        try u.put(rt, context, "stream", stream);
        try u.put(rt, context, "error", failure);
        try u.queue_microtask(rt, u.closure(rt, emit_error_later, "", 0, state, context));
    }
    if (try u.get(rt, stream, "destroyed") != true_value) {
        try u.sput(rt, state, stream, "kDestroyed", true_value);
    }
}

pub fn emit_error_later(rt: *Runtime, call_info: *const define.NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    return u.call(rt, try u.get(rt, context, "stream"), "emit", &.{ u.text(rt, "error"), try u.get(rt, context, "error") });
}

//
// parseKeepAliveTimeout(val): the timeout= of a Keep-Alive header, in milliseconds, or null.
//
pub fn parse_keep_alive_timeout(rt: *Runtime, value: Value) Thrown!Value {
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    var index: usize = 0;
    // /(?:^|,)[\t ]*timeout=(\d+)/i
    while (index <= length) : (index += 1) {
        if (index != 0 and string.unit_at(units, index - 1) != ',') continue;
        var at = index;
        while (at < length and (string.unit_at(units, at) == '\t' or string.unit_at(units, at) == ' ')) at += 1;
        const word = "timeout=";
        if (at + word.len > length) continue;
        var matched = true;
        for (word, 0..) |byte, offset| {
            var unit = string.unit_at(units, at + offset);
            if (unit >= 'A' and unit <= 'Z') unit += 32;
            if (unit != byte) matched = false;
        }
        if (!matched) continue;
        at += word.len;
        var digits: f64 = 0;
        var count: usize = 0;
        while (at < length) {
            const unit = string.unit_at(units, at);
            if (unit < '0' or unit > '9') break;
            digits = digits * 10 + @as(f64, @floatFromInt(unit - '0'));
            at += 1;
            count += 1;
        }
        if (count == 0) continue;
        return u.number(digits * 1000);
    }
    return null_value;
}

//
// headerNameToString(value): a string's well-known lowercase name, or the string or the
// latin1 text of a Buffer lowercased.
//
pub fn header_name_to_string(rt: *Runtime, value: Value) Thrown!Value {
    if (value_module.is_string(value)) return u.call(rt, value, "toLowerCase", &.{});
    return u.call(rt, try u.call(rt, value, "toString", &.{u.text(rt, "latin1")}), "toLowerCase", &.{});
}

fn latin1_of(rt: *Runtime, value: Value) Thrown!Value {
    if (value_module.is_string(value)) return value;
    if (u.truthy(try u.call(rt, try u.global(rt, "Array"), "isArray", &.{value}))) {
        const made = u.array(rt);
        const count = try u.length_of(rt, value);
        var index: u64 = 0;
        while (index < count) : (index += 1) try u.push(rt, made, try u.call(rt, try u.at(rt, value, index), "toString", &.{u.text(rt, "latin1")}));
        return made;
    }
    return u.call(rt, value, "toString", &.{u.text(rt, "latin1")});
}

fn define_value(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    const attribute = @import("../property-table.zig").attribute;
    const descriptor = object.data_descriptor(value, attribute.writable | attribute.enumerable | attribute.configurable);
    try object.define_property_or_throw(rt, target, try conversions.to_property_key(rt, key), &descriptor);
}

//
// parseHeaders(headers, obj): the raw name and value pairs as an object of lowercase names,
// a repeated name's values in an array.
//
pub fn parse_headers(rt: *Runtime, headers: Value, given: Value) Thrown!Value {
    const obj = if (given == undefined_value) u.plain(rt) else given;
    const object_class = try u.global(rt, "Object");
    const length = try u.length_of(rt, headers);
    var index: u64 = 0;
    while (index < length) : (index += 2) {
        const key = try header_name_to_string(rt, try u.at(rt, headers, index));
        const property_key = try conversions.to_property_key(rt, key);
        var val = try object.get_property(rt, obj, property_key);
        const raw_value = try u.at(rt, headers, index + 1);
        if (val != undefined_value) {
            if (!u.truthy(try u.call(rt, object_class, "hasOwn", &.{ obj, key }))) {
                const headers_value = try latin1_of(rt, raw_value);
                if (u.is_text(rt, key, "__proto__")) {
                    try define_value(rt, obj, key, headers_value);
                } else {
                    try object.set_property(rt, obj, property_key, headers_value);
                }
            } else {
                if (value_module.is_string(val)) {
                    const list = u.array(rt);
                    try u.push(rt, list, val);
                    val = list;
                    try object.set_property(rt, obj, property_key, val);
                }
                _ = try u.call(rt, val, "push", &.{try u.call(rt, raw_value, "toString", &.{u.text(rt, "latin1")})});
            }
        } else {
            try object.set_property(rt, obj, property_key, try latin1_of(rt, raw_value));
        }
    }
    return obj;
}

//
// assertRequestHandler(handler, method, upgrade).
//
pub fn assert_request_handler(rt: *Runtime, state: Value, handler: Value, method: Value, upgrade: Value) Thrown!void {
    if (!u.truthy(handler) or !value_module.is_object(handler) or u.is_function(rt, handler)) return invalid(rt, state, "handler must be an object");
    if (!u.is_function(rt, try u.get(rt, handler, "onRequestStart"))) return invalid(rt, state, "invalid onRequestStart method");
    if (!u.is_function(rt, try u.get(rt, handler, "onResponseError"))) return invalid(rt, state, "invalid onResponseError method");
    const body_sent = try u.get(rt, handler, "onBodySent");
    if (!u.is_function(rt, body_sent) and body_sent != undefined_value) return invalid(rt, state, "invalid onBodySent method");
    const request_sent = try u.get(rt, handler, "onRequestSent");
    if (!u.is_function(rt, request_sent) and request_sent != undefined_value) return invalid(rt, state, "invalid onRequestSent method");
    if (u.truthy(upgrade) or u.is_text(rt, method, "CONNECT")) {
        if (!u.is_function(rt, try u.get(rt, handler, "onRequestUpgrade"))) return invalid(rt, state, "invalid onRequestUpgrade method");
    } else {
        if (!u.is_function(rt, try u.get(rt, handler, "onResponseStart"))) return invalid(rt, state, "invalid onResponseStart method");
        if (!u.is_function(rt, try u.get(rt, handler, "onResponseData"))) return invalid(rt, state, "invalid onResponseData method");
        if (!u.is_function(rt, try u.get(rt, handler, "onResponseEnd"))) return invalid(rt, state, "invalid onResponseEnd method");
    }
}

//
// isFormDataLike(object).
//
pub fn is_form_data_like(rt: *Runtime, value: Value) Thrown!bool {
    if (!u.truthy(value) or !value_module.is_object(value) or u.is_function(rt, value)) return false;
    for ([_][]const u8{ "append", "delete", "get", "getAll", "has", "set" }) |name| {
        if (!u.is_function(rt, try u.get(rt, value, name))) return false;
    }
    return u.is_text(rt, try object.get_property(rt, value, runtime_state.well_known_symbol(rt, .to_string_tag)), "FormData");
}

//
// isValidHTTPToken(characters) and isValidHeaderValue(characters): /[^\t\x20-\x7e\x80-\xff]/
// matches nothing.
//
pub fn is_valid_http_token(rt: *Runtime, value: Value) bool {
    return node_fetch_headers.is_valid_header_name(rt, value);
}

pub fn is_valid_header_value(rt: *Runtime, value: Value) bool {
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        if (!(unit == '\t' or (unit >= 0x20 and unit <= 0x7e) or (unit >= 0x80 and unit <= 0xff))) return false;
    }
    return true;
}

//
// addListener(obj, name, listener) and removeAllListeners(obj), which keep the listeners
// under kListeners.
//
pub fn add_listener(rt: *Runtime, state: Value, target: Value, name: []const u8, listener: Value) Thrown!Value {
    var listeners = try u.sget(rt, state, target, "kListeners");
    if (u.nullish(listeners)) {
        listeners = u.array(rt);
        try u.sput(rt, state, target, "kListeners", listeners);
    }
    const pair = u.array(rt);
    try u.push(rt, pair, u.text(rt, name));
    try u.push(rt, pair, listener);
    try u.push(rt, listeners, pair);
    _ = try u.call(rt, target, "on", &.{ u.text(rt, name), listener });
    return target;
}

pub fn remove_all_listeners(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const listeners = try u.sget(rt, state, target, "kListeners");
    if (!u.nullish(listeners)) {
        const count = try u.length_of(rt, listeners);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const pair = try u.at(rt, listeners, index);
            _ = try u.call(rt, target, "removeListener", &.{ try u.at(rt, pair, 0), try u.at(rt, pair, 1) });
        }
        try u.sput(rt, state, target, "kListeners", null_value);
    }
    return target;
}

//
// errorRequest(client, request, err): the request's onResponseError, the client emitting
// 'error' for what that throws.
//
pub fn error_request(rt: *Runtime, state: Value, client: Value, request: Value, failure: Value) Thrown!void {
    error_request_try(rt, state, request, failure) catch {
        const thrown = u.take_exception(rt);
        _ = try u.call(rt, client, "emit", &.{ u.text(rt, "error"), thrown });
    };
}

fn error_request_try(rt: *Runtime, state: Value, request: Value, failure: Value) Thrown!void {
    _ = try u.call(rt, request, "onResponseError", &.{failure});
    _ = try u.invoke(rt, try u.held(rt, state, "assert"), undefined_value, &.{try u.get(rt, request, "aborted")});
}

//
// getProtocolFromUrlString(urlString): http: or https: from the start, or whatever comes
// before the first colon.
//
pub fn get_protocol_from_url_string(rt: *Runtime, value: Value) Thrown!Value {
    if (unit_at(rt, value, 0) == 'h' and unit_at(rt, value, 1) == 't' and unit_at(rt, value, 2) == 't' and unit_at(rt, value, 3) == 'p') {
        if (unit_at(rt, value, 4) == ':') return u.text(rt, "http:");
        if (unit_at(rt, value, 4) == 's' and unit_at(rt, value, 5) == ':') return u.text(rt, "https:");
    }
    const colon = u.num(try u.call(rt, value, "indexOf", &.{u.text(rt, ":")}));
    return u.call(rt, value, "slice", &.{ u.number(0), u.number(colon + 1) });
}

//
// isDisturbed(body): node:stream's isDisturbed, or the body's kBodyUsed.
//
pub fn is_disturbed(rt: *Runtime, state: Value, body: Value) Thrown!bool {
    if (!u.truthy(body)) return false;
    if (u.truthy(try u.invoke(rt, try u.held(rt, state, "isDisturbed"), undefined_value, &.{body}))) return true;
    return u.truthy(try u.sget(rt, state, body, "kBodyUsed"));
}

//
// getSocketInfo(socket).
//
pub fn get_socket_info(rt: *Runtime, socket: Value) Thrown!Value {
    const made = u.plain(rt);
    for ([_][]const u8{ "localAddress", "localPort", "remoteAddress", "remotePort", "remoteFamily", "timeout", "bytesWritten", "bytesRead" }) |name| {
        try u.put(rt, made, name, try u.get(rt, socket, name));
    }
    return made;
}

test {
    _ = define;
    _ = node_shared;
}
