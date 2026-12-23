//
// undici's lib/web/websocket/connection.js, as node v26.15.0 bundles it (deps/undici 8.14.1):
// the opening handshake over fetch, the closing handshake and failing a connection. Each
// function keeps undici's steps, checks and messages in undici's order. The handler is the
// plain object node-websocket.zig makes for each WebSocket, as undici's #handler is.
//
const std = @import("std");
const define = @import("define.zig");
const fb = @import("node-fetch-body.zig");
const node_fetch_data_url = @import("node-fetch-data-url.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_fetch_index = @import("node-fetch-index.zig");
const node_fetch_request = @import("node-fetch-request.zig");
const node_shared = @import("node-shared.zig");
const websocket = @import("node-websocket.zig");
const receiver = @import("node-websocket-receiver.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const states = websocket.states;
const sent_close_frame_state = websocket.sent_close_frame_state;

//
// establishWebSocketConnection(url, protocols, client, handler, options): makes the upgrade
// request with a fresh key, the version, the protocols and permessage-deflate, and fetches it,
// checking the response in processResponse. Returns fetch's controller.
//
pub fn establish_websocket_connection(rt: *Runtime, state: Value, url: Value, protocols: Value, client: Value, handler: Value, options: Value) Thrown!Value {
    // 1. requestURL is url with its scheme made http: or https:.
    const request_url = url;
    try u.put(rt, request_url, "protocol", u.text(rt, if (u.is_text(rt, try u.get(rt, url, "protocol"), "ws:")) "http:" else "https:"));
    // 2. The request.
    const init = u.plain(rt);
    const url_list = u.array(rt);
    try u.push(rt, url_list, request_url);
    try u.put(rt, init, "urlList", url_list);
    try u.put(rt, init, "client", client);
    try u.put(rt, init, "serviceWorkers", u.text(rt, "none"));
    try u.put(rt, init, "referrer", u.text(rt, "no-referrer"));
    try u.put(rt, init, "mode", u.text(rt, "websocket"));
    try u.put(rt, init, "credentials", u.text(rt, "include"));
    try u.put(rt, init, "cache", u.text(rt, "no-store"));
    try u.put(rt, init, "redirect", u.text(rt, "error"));
    try u.put(rt, init, "useURLCredentials", true_value);
    const request = try node_fetch_request.make_request(rt, init);
    // undici's extension: custom headers.
    const given_headers = try u.get(rt, options, "headers");
    if (u.truthy(given_headers)) {
        const headers_class = try fb.held(rt, state, "Headers");
        const headers = try u.construct(rt, headers_class, &.{given_headers});
        try u.put(rt, request, "headersList", try node_fetch_headers.get_list(rt, state, headers));
    }
    // 5. The key: 16 random bytes in base64.
    const crypto = try fb.held(rt, state, "crypto");
    const key_value = try u.call(rt, try u.call(rt, crypto, "randomBytes", &.{u.number(16)}), "toString", &.{u.text(rt, "base64")});
    const headers_list = try u.get(rt, request, "headersList");
    try node_fetch_headers.list_append(rt, headers_list, u.text(rt, "sec-websocket-key"), key_value, true);
    try node_fetch_headers.list_append(rt, headers_list, u.text(rt, "sec-websocket-version"), u.text(rt, "13"), true);
    const count = try u.length_of(rt, protocols);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        try node_fetch_headers.list_append(rt, headers_list, u.text(rt, "sec-websocket-protocol"), try u.at(rt, protocols, index), true);
    }
    try node_fetch_headers.list_append(rt, headers_list, u.text(rt, "sec-websocket-extensions"), u.text(rt, "permessage-deflate; client_max_window_bits"), true);
    // 11. Fetch it.
    const context = u.plain(rt);
    try u.put(rt, context, "handler", handler);
    try u.put(rt, context, "protocols", protocols);
    try u.put(rt, context, "request", request);
    try u.put(rt, context, "keyValue", key_value);
    const fetch_options = u.plain(rt);
    try u.put(rt, fetch_options, "request", request);
    try u.put(rt, fetch_options, "useParallelQueue", true_value);
    try u.put(rt, fetch_options, "dispatcher", try u.get(rt, options, "dispatcher"));
    try u.put(rt, fetch_options, "processResponse", fb.closure(rt, process_response, "processResponse", 1, state, context));
    return node_fetch_index.fetching(rt, state, fetch_options);
}

//
// response.socket?.session, or undefined when the response has no socket.
//
fn socket_session(rt: *Runtime, response: Value) Thrown!Value {
    const socket = try u.get(rt, response, "socket");
    if (u.nullish(socket)) return undefined_value;
    return u.get(rt, socket, "session");
}

//
// headersList.get(name)?.toLowerCase(), or undefined.
//
fn lowered_header(rt: *Runtime, headers_list: Value, name: []const u8) Thrown!Value {
    const value = try node_fetch_headers.list_get(rt, headers_list, u.text(rt, name), false);
    if (u.nullish(value)) return undefined_value;
    return u.call(rt, value, "toLowerCase", &.{});
}

//
// processResponse(response): the status, the protocol, Upgrade, Connection,
// Sec-WebSocket-Accept, the extensions and the protocol chosen, as undici checks them; then the
// socket's listeners and onConnectionEstablished.
//
fn process_response(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = fb.context_of(call_info);
    const handler = try u.get(rt, context, "handler");
    const protocols = try u.get(rt, context, "protocols");
    const request = try u.get(rt, context, "request");
    const response = argument(call_info, 0);
    const status = u.num(try u.get(rt, response, "status"));
    if (u.is_text(rt, try u.get(rt, response, "type"), "error") or status != 101) {
        if (u.nullish(try socket_session(rt, response))) {
            try fail_handshake(rt, state, handler, response, 1002, "Received network error or non-101 status code.", try u.get(rt, response, "error"));
            return undefined_value;
        }
        if (status != 200) {
            try fail_handshake(rt, state, handler, response, 1002, "Received network error or non-200 status code.", try u.get(rt, response, "error"));
            return undefined_value;
        }
    }
    if (!u.truthy(try node_shared.state_get(rt, state, "websocketWarningEmitted")) and !u.nullish(try socket_session(rt, response))) {
        const process = try u.global(rt, "process");
        _ = try u.call(rt, process, "emitWarning", &.{ u.text(rt, "WebSocket over HTTP2 is experimental, and subject to change."), u.text(rt, "ExperimentalWarning") });
        node_shared.state_set(rt, state, "websocketWarningEmitted", true_value);
    }
    const headers_list = try u.get(rt, response, "headersList");
    if (try u.length_of(rt, protocols) != 0 and !u.truthy(try node_fetch_headers.list_get(rt, headers_list, u.text(rt, "Sec-WebSocket-Protocol"), false))) {
        try fail_handshake(rt, state, handler, response, 1002, "Server did not respond with sent protocols.", undefined_value);
        return undefined_value;
    }
    const socket = try u.get(rt, response, "socket");
    const session = try u.get(rt, socket, "session");
    if (u.nullish(session) and !u.is_text(rt, try lowered_header(rt, headers_list, "Upgrade"), "websocket")) {
        try fail_handshake(rt, state, handler, response, 1002, "Server did not set Upgrade header to \"websocket\".", undefined_value);
        return undefined_value;
    }
    if (u.nullish(session) and !u.is_text(rt, try lowered_header(rt, headers_list, "Connection"), "upgrade")) {
        try fail_handshake(rt, state, handler, response, 1002, "Server did not set Connection header to \"upgrade\".", undefined_value);
        return undefined_value;
    }
    if (u.nullish(session)) {
        const accept = try node_fetch_headers.list_get(rt, headers_list, u.text(rt, "Sec-WebSocket-Accept"), false);
        const crypto = try fb.held(rt, state, "crypto");
        const joined = try u.concat(rt, &.{ try u.get(rt, context, "keyValue"), u.text(rt, websocket.uid) });
        const digest = try u.call(rt, crypto, "hash", &.{ u.text(rt, "sha1"), joined, u.text(rt, "base64") });
        if (!value_module.is_string(accept) or !string.equals(rt, accept, digest)) {
            try fail_handshake(rt, state, handler, response, 1002, "Incorrect hash received in Sec-WebSocket-Accept header.", undefined_value);
            return undefined_value;
        }
    }
    const sec_extension = try node_fetch_headers.list_get(rt, headers_list, u.text(rt, "Sec-WebSocket-Extensions"), false);
    var extensions = undefined_value;
    if (sec_extension != null_value) {
        extensions = try websocket.parse_extensions(rt, sec_extension);
        if (!u.truthy(try u.call(rt, extensions, "has", &.{u.text(rt, "permessage-deflate")}))) {
            try fail_handshake(rt, state, handler, response, 1002, "Sec-WebSocket-Extensions header does not match.", undefined_value);
            return undefined_value;
        }
    }
    const sec_protocol = try node_fetch_headers.list_get(rt, headers_list, u.text(rt, "Sec-WebSocket-Protocol"), false);
    if (sec_protocol != null_value) {
        const request_protocols = try get_decode_split(rt, try u.get(rt, request, "headersList"), "sec-websocket-protocol");
        if (request_protocols == null_value or !u.truthy(try u.call(rt, request_protocols, "includes", &.{sec_protocol}))) {
            try fail_handshake(rt, state, handler, response, 1002, "Protocol was not set in the opening handshake.", undefined_value);
            return undefined_value;
        }
    }
    if (!u.nullish(session)) {
        try u.put(rt, socket, "allowHalfOpen", value_module.false_value);
    }
    _ = try u.call(rt, socket, "on", &.{ u.text(rt, "data"), try u.get(rt, handler, "onSocketData") });
    _ = try u.call(rt, socket, "on", &.{ u.text(rt, "close"), try u.get(rt, handler, "onSocketClose") });
    _ = try u.call(rt, socket, "on", &.{ u.text(rt, "error"), try u.get(rt, handler, "onSocketError") });
    try u.put(rt, handler, "wasEverConnected", true_value);
    _ = try u.call(rt, handler, "onConnectionEstablished", &.{ response, extensions });
    return undefined_value;
}

//
// fetch/util.js's getDecodeSplit(name, list): the header's value decoded and split, or null.
//
fn get_decode_split(rt: *Runtime, list: Value, name: []const u8) Thrown!Value {
    const value = try node_fetch_headers.list_get(rt, list, u.text(rt, name), true);
    if (value == null_value) return null_value;
    return node_fetch_data_url.getting_decoding_splitting(rt, value);
}

//
// closeWebSocketConnection(object, code, reason, validate): the closing handshake's first
// matching step for the ready state, sending a close frame with the code and reason when
// the handshake has not started.
//
pub fn close_websocket_connection(rt: *Runtime, state: Value, handler: Value, given_code: Value, given_reason: Value, validate: bool) Thrown!void {
    var code = if (u.nullish(given_code)) null_value else given_code;
    const reason = if (u.nullish(given_reason)) u.text(rt, "") else given_reason;
    if (validate) try websocket.validate_close_code_and_reason(rt, state, code, reason);
    const ready_state = u.num(try u.get(rt, handler, "readyState"));
    const close_state = try u.get(rt, handler, "closeState");
    if (ready_state == states.closed or ready_state == states.closing) {
        // Do nothing.
    } else if (ready_state != states.open) {
        try fail_websocket_connection(rt, state, handler, undefined_value, undefined_value, undefined_value);
        try u.put(rt, handler, "readyState", u.number(states.closing));
    } else if (!u.truthy(try u.call(rt, close_state, "has", &.{u.number(sent_close_frame_state.sent)})) and
        !u.truthy(try u.call(rt, close_state, "has", &.{u.number(sent_close_frame_state.received)})))
    {
        const reason_length = string.length_of(reason);
        if (reason_length != 0 and code == null_value) {
            code = u.number(1000);
        }
        // assert(code === null || Number.isInteger(code))
        if (code != null_value) {
            const number = u.num(code);
            std.debug.assert(@floor(number) == number);
        }
        const buffer = try fb.held(rt, state, "Buffer");
        var frame_data: Value = undefined;
        if (code == null_value and reason_length == 0) {
            frame_data = try receiver.empty_buffer(rt, state);
        } else if (code != null_value) {
            // reason is never null here, so undici's code-without-reason branch never runs.
            const byte_length = u.num(try u.call(rt, buffer, "byteLength", &.{reason}));
            frame_data = try u.call(rt, buffer, "allocUnsafe", &.{u.number(2 + byte_length)});
            _ = try u.call(rt, frame_data, "writeUInt16BE", &.{ code, u.number(0) });
            _ = try u.call(rt, frame_data, "write", &.{ reason, u.number(2), u.text(rt, "utf-8") });
        } else {
            frame_data = try receiver.empty_buffer(rt, state);
        }
        const frame = try receiver.create_frame(rt, state, frame_data, websocket.opcodes.close);
        _ = try u.call(rt, try u.get(rt, handler, "socket"), "write", &.{frame});
        _ = try u.call(rt, close_state, "add", &.{u.number(sent_close_frame_state.sent)});
        try u.put(rt, handler, "readyState", u.number(states.closing));
    } else {
        try u.put(rt, handler, "readyState", u.number(states.closing));
    }
}

//
// failHandshake(handler, response, code, reason, cause): destroys an HTTP/2 stream the
// upgrade handed over, then fails the connection.
//
fn fail_handshake(rt: *Runtime, state: Value, handler: Value, response: Value, code: f64, reason: []const u8, cause: Value) Thrown!void {
    const socket = try u.get(rt, response, "socket");
    if (!u.nullish(try socket_session(rt, response)) and !u.truthy(try u.get(rt, socket, "destroyed"))) {
        _ = try u.call(rt, socket, "destroy", &.{});
    }
    try fail_websocket_connection(rt, state, handler, u.number(code), u.text(rt, reason), cause);
}

//
// failWebsocketConnection(handler, code, reason, cause): a close frame when the connection is
// open, fetch's controller aborted, then the error and close events for a connection that
// never opened, or the socket destroyed.
//
pub fn fail_websocket_connection(rt: *Runtime, state: Value, handler: Value, code: Value, reason: Value, cause: Value) Thrown!void {
    _ = cause;
    if (u.num(try u.get(rt, handler, "readyState")) == states.open) {
        try close_websocket_connection(rt, state, handler, code, reason, false);
    }
    _ = try u.call(rt, try u.get(rt, handler, "controller"), "abort", &.{});
    if (u.num(try u.get(rt, handler, "readyState")) == states.connecting) {
        _ = try u.call(rt, handler, "onSocketClose", &.{});
    } else {
        const socket = try u.get(rt, handler, "socket");
        if (!u.nullish(socket) and try u.get(rt, socket, "destroyed") == value_module.false_value) {
            _ = try u.call(rt, socket, "destroy", &.{});
        }
    }
}

test {
    _ = @import("node-websocket-connection.test.zig");
}
