//
// Tests of node-fetch-index.zig, undici's lib/web/fetch/index.js, and the dispatcher stack
// under it (node-undici*.zig). The fetch global is evaluated with its real dependencies
// through the NativeModules harness of node-modules.test.zig, and the tests fetch from a
// node:http server on the loopback address: methods and bodies of every kind, chunked,
// compressed and empty responses, redirects, trailers, aborts, a server that does not
// speak HTTP and a refused connection. Each expected log is what node v26.15.0 prints for
// the same program. A second test fetches data:, blob:, about:, file: and unknown URLs,
// blob ranges, integrity metadata, every referrer policy, stacked and unknown codings,
// Set-Cookie, a body that fails to decode, redirect limits and an abort mid-body.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");
const index = @import("node-fetch-index.zig");
const u = @import("node-undici-shared.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

fn log(rt: *Runtime, state: Value, line: Value) Thrown!void {
    try u.push(rt, try u.held(rt, state, "log"), line);
}

fn log_text(rt: *Runtime, state: Value) ![]u8 {
    const joined = try u.call(rt, try u.held(rt, state, "log"), "join", &.{u.text(rt, "\n")});
    const units = string.units_of(rt, joined);
    const length = string.units_length(units);
    const bytes = try testing.allocator.alloc(u8, length);
    for (bytes, 0..) |*byte, position| byte.* = @intCast(string.unit_at(units, position) & 0xff);
    return bytes;
}

// ---------------------------------------------------------------------------------------
// The server

fn server_request(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.plain(rt);
    try u.put(rt, record, "req", u.argument(call_info, 0));
    try u.put(rt, record, "res", u.argument(call_info, 1));
    try u.put(rt, record, "chunks", u.array(rt));
    const req = u.argument(call_info, 0);
    _ = try u.call(rt, req, "on", &.{ u.text(rt, "data"), u.closure(rt, server_data, "", 1, state, record) });
    _ = try u.call(rt, req, "on", &.{ u.text(rt, "end"), u.closure(rt, server_end, "", 0, state, record) });
    return undefined_value;
}

fn server_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try u.push(rt, try u.get(rt, u.context_of(call_info), "chunks"), u.argument(call_info, 0));
    return undefined_value;
}

fn header_or_empty(rt: *Runtime, headers: Value, name: []const u8) Thrown!Value {
    const found = try u.get(rt, headers, name);
    return if (found == undefined_value) u.text(rt, "") else found;
}

fn server_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.context_of(call_info);
    const req = try u.get(rt, record, "req");
    const res = try u.get(rt, record, "res");
    const buffer = try node_shared.read_global(rt, "Buffer");
    const body = try u.call(rt, try u.call(rt, buffer, "concat", &.{try u.get(rt, record, "chunks")}), "toString", &.{});
    const url = try u.get(rt, req, "url");
    const zlib = try u.held(rt, state, "zlib");
    if (u.is_text(rt, url, "/plain")) {
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "content-type"), u.text(rt, "text/plain") });
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "x-test"), u.text(rt, "yes") });
        _ = try u.call(rt, res, "end", &.{u.text(rt, "hello")});
    } else if (u.is_text(rt, url, "/echo")) {
        const headers = try u.get(rt, req, "headers");
        const line = try u.concat(rt, &.{
            try u.get(rt, req, "method"),                               u.text(rt, " "),
            try header_or_empty(rt, headers, "content-type"),           u.text(rt, " "),
            try header_or_empty(rt, headers, "content-length"),         u.text(rt, " "),
            try header_or_empty(rt, headers, "transfer-encoding"),      u.text(rt, " "),
            body,
        });
        _ = try u.call(rt, res, "end", &.{line});
    } else if (u.is_text(rt, url, "/form")) {
        _ = try u.call(rt, res, "end", &.{try u.call(rt, u.boolean(u.truthy(try u.call(rt, body, "includes", &.{u.text(rt, "name=\"k\"")}))), "toString", &.{})});
    } else if (u.is_text(rt, url, "/chunked")) {
        _ = try u.call(rt, res, "write", &.{u.text(rt, "a")});
        _ = try u.call(rt, res, "write", &.{u.text(rt, "b")});
        _ = try u.call(rt, res, "end", &.{u.text(rt, "c")});
    } else if (u.is_text(rt, url, "/gzip") or u.is_text(rt, url, "/deflate") or u.is_text(rt, url, "/br")) {
        const encoding = try u.call(rt, url, "slice", &.{u.number(1)});
        const method = if (u.is_text(rt, url, "/gzip")) "gzipSync" else if (u.is_text(rt, url, "/br")) "brotliCompressSync" else "deflateSync";
        const content = if (u.is_text(rt, url, "/gzip")) "zipped" else if (u.is_text(rt, url, "/br")) "brotli" else "deflated";
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "content-encoding"), encoding });
        _ = try u.call(rt, res, "end", &.{try u.call(rt, zlib, method, &.{u.text(rt, content)})});
    } else if (u.is_text(rt, url, "/redirect")) {
        try u.put(rt, res, "statusCode", u.number(302));
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "location"), u.text(rt, "/plain") });
        _ = try u.call(rt, res, "end", &.{});
    } else if (u.is_text(rt, url, "/see-other")) {
        try u.put(rt, res, "statusCode", u.number(303));
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "location"), u.text(rt, "/echo") });
        _ = try u.call(rt, res, "end", &.{});
    } else if (u.is_text(rt, url, "/nocontent")) {
        try u.put(rt, res, "statusCode", u.number(204));
        _ = try u.call(rt, res, "end", &.{});
    } else if (u.is_text(rt, url, "/trailers")) {
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "trailer"), u.text(rt, "x-t") });
        _ = try u.call(rt, res, "write", &.{u.text(rt, "t")});
        const trailers = u.plain(rt);
        try u.put(rt, trailers, "x-t", u.text(rt, "1"));
        _ = try u.call(rt, res, "addTrailers", &.{trailers});
        _ = try u.call(rt, res, "end", &.{});
    } else if (u.is_text(rt, url, "/keep")) {
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "keep-alive"), u.text(rt, "timeout=5") });
        _ = try u.call(rt, res, "end", &.{u.text(rt, "kept")});
    } else if (u.is_text(rt, url, "/close")) {
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "connection"), u.text(rt, "close") });
        _ = try u.call(rt, res, "end", &.{u.text(rt, "closed")});
    } else if (u.is_text(rt, url, "/status")) {
        try u.put(rt, res, "statusCode", u.number(418));
        try u.put(rt, res, "statusMessage", u.text(rt, "Teapot"));
        _ = try u.call(rt, res, "end", &.{u.text(rt, "tea")});
    } else if (u.is_text(rt, url, "/slow")) {
        const set_timeout = try node_shared.read_global(rt, "setTimeout");
        _ = try u.invoke(rt, set_timeout, undefined_value, &.{ u.closure(rt, slow_end, "", 0, state, res), u.number(200) });
    } else {
        try u.put(rt, res, "statusCode", u.number(404));
        _ = try u.call(rt, res, "end", &.{u.text(rt, "missing")});
    }
    return undefined_value;
}

fn slow_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const res = u.context_of(call_info);
    if (!u.truthy(try u.get(rt, res, "destroyed"))) _ = try u.call(rt, res, "end", &.{u.text(rt, "late")});
    return undefined_value;
}

fn garbage_connection(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const socket = u.argument(call_info, 0);
    _ = try u.call(rt, socket, "on", &.{ u.text(rt, "data"), u.closure(rt, garbage_reply, "", 1, node_shared.state_of(call_info), socket) });
    return undefined_value;
}

fn garbage_reply(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try u.call(rt, u.context_of(call_info), "end", &.{u.text(rt, "NOT HTTP\r\n\r\n")});
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// The client

const Step = struct {
    path: []const u8,
    method: ?[]const u8 = null,
    body: enum { none, text, bytes, blob, stream, params, form } = .none,
    redirect: ?[]const u8 = null,
    signal: enum { none, timeout, aborted } = .none,
    base: enum { server, garbage, refused, https } = .server,
};

const steps = [_]Step{
    .{ .path = "/plain" },
    .{ .path = "/echo", .method = "POST", .body = .text },
    .{ .path = "/echo", .method = "PUT", .body = .bytes },
    .{ .path = "/echo", .method = "POST", .body = .blob },
    .{ .path = "/echo", .method = "POST", .body = .stream },
    .{ .path = "/echo", .method = "POST", .body = .params },
    .{ .path = "/form", .method = "POST", .body = .form },
    .{ .path = "/echo", .method = "DELETE" },
    .{ .path = "/chunked" },
    .{ .path = "/gzip" },
    .{ .path = "/deflate" },
    .{ .path = "/br" },
    .{ .path = "/redirect" },
    .{ .path = "/redirect", .redirect = "manual" },
    .{ .path = "/redirect", .redirect = "error" },
    .{ .path = "/see-other", .method = "POST", .body = .text },
    .{ .path = "/nocontent" },
    .{ .path = "/plain", .method = "HEAD" },
    .{ .path = "/trailers" },
    .{ .path = "/keep" },
    .{ .path = "/close" },
    .{ .path = "/status" },
    .{ .path = "/missing" },
    .{ .path = "/slow", .signal = .timeout },
    .{ .path = "/plain", .signal = .aborted },
    .{ .path = "/", .base = .garbage },
    .{ .path = "/", .base = .refused },
    .{ .path = "/", .base = .https },
};

const expected_log =
    \\GET /plain 200 OK false |hello|
    \\POST /echo 200 OK false |POST text/plain;charset=UTF-8 3  abc|
    \\PUT /echo 200 OK false |PUT  2  hi|
    \\POST /echo 200 OK false |POST text/x-blob 4  blob|
    \\POST /echo 200 OK false |POST   chunked stream|
    \\POST /echo 200 OK false |POST application/x-www-form-urlencoded;charset=UTF-8 3  a=1|
    \\POST /form 200 OK false |true|
    \\DELETE /echo 200 OK false |DELETE    |
    \\GET /chunked 200 OK false |abc|
    \\GET /gzip 200 OK false |zipped|
    \\GET /deflate 200 OK false |deflated|
    \\GET /br 200 OK false |brotli|
    \\GET /redirect 200 OK true |hello|
    \\GET /redirect 302 Found false ||
    \\/redirect error TypeError: fetch failed / Error: unexpected redirect
    \\POST /see-other 200 OK true |GET    |
    \\GET /nocontent 204 No Content false ||
    \\HEAD /plain 200 OK false ||
    \\GET /trailers 200 OK false |t|
    \\GET /keep 200 OK false |kept|
    \\GET /close 200 OK false |closed|
    \\GET /status 418 Teapot false |tea|
    \\GET /missing 404 Not Found false |missing|
    \\/slow error TimeoutError: The operation was aborted due to timeout / undefined: undefined
    \\/plain error Error: early / undefined: undefined
    \\/ error TypeError: fetch failed / HTTPParserError: Response does not match the HTTP/1.1 protocol (Expected HTTP/, RTSP/ or ICE/)
    \\/ error TypeError: fetch failed / Error: ECONNREFUSED
    \\/ error TypeError: fetch failed
;

fn encode(rt: *Runtime, content: []const u8) Thrown!Value {
    const encoder = try u.construct_global(rt, "TextEncoder", &.{});
    return u.call(rt, encoder, "encode", &.{u.text(rt, content)});
}

fn stream_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const controller = u.argument(call_info, 0);
    _ = try u.call(rt, controller, "enqueue", &.{try encode(rt, "st")});
    _ = try u.call(rt, controller, "enqueue", &.{try encode(rt, "ream")});
    _ = try u.call(rt, controller, "close", &.{});
    return undefined_value;
}

fn make_init(rt: *Runtime, state: Value, step: Step) Thrown!Value {
    const init = u.plain(rt);
    if (step.method) |method| try u.put(rt, init, "method", u.text(rt, method));
    switch (step.body) {
        .none => {},
        .text => try u.put(rt, init, "body", u.text(rt, "abc")),
        .bytes => {
            const bytes = try u.construct_global(rt, "Uint8Array", &.{u.number(2)});
            try u.put(rt, bytes, "0", u.number(104));
            try u.put(rt, bytes, "1", u.number(105));
            try u.put(rt, init, "body", bytes);
        },
        .blob => {
            const parts = u.array(rt);
            try u.push(rt, parts, u.text(rt, "blob"));
            const options = u.plain(rt);
            try u.put(rt, options, "type", u.text(rt, "text/x-blob"));
            try u.put(rt, init, "body", try u.construct_global(rt, "Blob", &.{ parts, options }));
        },
        .stream => {
            const source = u.plain(rt);
            try u.put(rt, source, "start", node_shared.make_plain_function(rt, stream_start, "start", 1, state));
            try u.put(rt, init, "body", try u.construct_global(rt, "ReadableStream", &.{source}));
            try u.put(rt, init, "duplex", u.text(rt, "half"));
        },
        .params => {
            const fields = u.plain(rt);
            try u.put(rt, fields, "a", u.text(rt, "1"));
            try u.put(rt, init, "body", try u.construct_global(rt, "URLSearchParams", &.{fields}));
        },
        .form => {
            const form = try u.construct_global(rt, "FormData", &.{});
            _ = try u.call(rt, form, "append", &.{ u.text(rt, "k"), u.text(rt, "v") });
            try u.put(rt, init, "body", form);
        },
    }
    if (step.redirect) |redirect| try u.put(rt, init, "redirect", u.text(rt, redirect));
    const abort_signal = try node_shared.read_global(rt, "AbortSignal");
    switch (step.signal) {
        .none => {},
        .timeout => try u.put(rt, init, "signal", try u.call(rt, abort_signal, "timeout", &.{u.number(20)})),
        .aborted => try u.put(rt, init, "signal", try u.call(rt, abort_signal, "abort", &.{try u.construct_global(rt, "Error", &.{u.text(rt, "early")})})),
    }
    return init;
}

fn port_of(rt: *Runtime, server: Value) Thrown!Value {
    return u.get(rt, try u.call(rt, server, "address", &.{}), "port");
}

fn run_step(rt: *Runtime, state: Value) Thrown!void {
    const position: usize = @intFromFloat(u.num(try u.held(rt, state, "step")));
    if (position >= steps.len) {
        _ = try u.call(rt, try u.held(rt, state, "server"), "close", &.{});
        _ = try u.call(rt, try u.held(rt, state, "server"), "closeAllConnections", &.{});
        _ = try u.call(rt, try u.held(rt, state, "garbage"), "close", &.{});
        return;
    }
    const step = steps[position];
    const base = switch (step.base) {
        .server => try u.concat(rt, &.{ u.text(rt, "http://127.0.0.1:"), try port_of(rt, try u.held(rt, state, "server")) }),
        .garbage => try u.concat(rt, &.{ u.text(rt, "http://127.0.0.1:"), try port_of(rt, try u.held(rt, state, "garbage")) }),
        .refused => try u.concat(rt, &.{ u.text(rt, "http://127.0.0.1:"), try u.held(rt, state, "refusedPort") }),
        .https => u.text(rt, "https://127.0.0.1:1"),
    };
    const fetch = try node_shared.read_global(rt, "fetch");
    const pending = try u.invoke(rt, fetch, undefined_value, &.{ try u.concat(rt, &.{ base, u.text(rt, step.path) }), try make_init(rt, state, step) });
    _ = try u.call(rt, pending, "then", &.{ node_shared.make_plain_function(rt, on_response, "", 1, state), node_shared.make_plain_function(rt, on_failure, "", 1, state) });
}

fn next_step(rt: *Runtime, state: Value) Thrown!void {
    node_shared.state_set(rt, state, "step", u.number(u.num(try u.held(rt, state, "step")) + 1));
    try run_step(rt, state);
}

fn on_response(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const response = u.argument(call_info, 0);
    node_shared.state_set(rt, state, "response", response);
    const reading = try u.call(rt, response, "text", &.{});
    _ = try u.call(rt, reading, "then", &.{ node_shared.make_plain_function(rt, on_text, "", 1, state), node_shared.make_plain_function(rt, on_failure, "", 1, state) });
    return undefined_value;
}

fn on_text(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const response = try u.held(rt, state, "response");
    const step = steps[@intFromFloat(u.num(try u.held(rt, state, "step")))];
    const line = try u.concat(rt, &.{
        u.text(rt, step.method orelse "GET"),                  u.text(rt, " "),
        u.text(rt, step.path),                                 u.text(rt, " "),
        try u.get(rt, response, "status"),                     u.text(rt, " "),
        try u.get(rt, response, "statusText"),                 u.text(rt, " "),
        try u.get(rt, response, "redirected"),                 u.text(rt, " |"),
        u.argument(call_info, 0),                              u.text(rt, "|"),
    });
    try log(rt, state, line);
    try next_step(rt, state);
    return undefined_value;
}

fn on_failure(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const failure = u.argument(call_info, 0);
    const step = steps[@intFromFloat(u.num(try u.held(rt, state, "step")))];
    var line = try u.concat(rt, &.{ u.text(rt, step.path), u.text(rt, " error "), try u.get(rt, failure, "name"), u.text(rt, ": "), try u.get(rt, failure, "message") });
    if (step.base != .https) {
        const cause = try u.get(rt, failure, "cause");
        const name = if (u.nullish(cause)) undefined_value else try u.get(rt, cause, "name");
        var detail = if (u.nullish(cause)) undefined_value else try u.get(rt, cause, "code");
        if (u.nullish(detail) and !u.nullish(cause)) detail = try u.get(rt, cause, "message");
        line = try u.concat(rt, &.{ line, u.text(rt, " / "), name, u.text(rt, ": "), detail });
    }
    try log(rt, state, line);
    try next_step(rt, state);
    return undefined_value;
}

fn servers_listening(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const count = u.num(try u.held(rt, state, "listening")) + 1;
    node_shared.state_set(rt, state, "listening", u.number(count));
    if (count == 3) {
        node_shared.state_set(rt, state, "refusedPort", try port_of(rt, try u.held(rt, state, "refused")));
        _ = try u.call(rt, try u.held(rt, state, "refused"), "close", &.{node_shared.make_plain_function(rt, start_steps, "", 0, state)});
    }
    return undefined_value;
}

fn start_steps(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try run_step(rt, node_shared.state_of(call_info));
    return undefined_value;
}

test "fetch over the loopback address gives what node's does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "log", u.array(rt));
    node_shared.state_set(rt, state, "step", u.number(0));
    node_shared.state_set(rt, state, "listening", u.number(0));
    node_shared.state_set(rt, state, "zlib", modules.export_of("node:zlib", "default"));
    const http = modules.export_of("node:http", "default");
    const net = modules.export_of("node:net", "default");
    const server = try u.call(rt, http, "createServer", &.{node_shared.make_plain_function(rt, server_request, "", 2, state)});
    const garbage = try u.call(rt, net, "createServer", &.{node_shared.make_plain_function(rt, garbage_connection, "", 1, state)});
    const refused = try u.call(rt, net, "createServer", &.{});
    node_shared.state_set(rt, state, "server", server);
    node_shared.state_set(rt, state, "garbage", garbage);
    node_shared.state_set(rt, state, "refused", refused);
    const listening = node_shared.make_plain_function(rt, servers_listening, "", 0, state);
    for ([_]Value{ server, garbage, refused }) |each| {
        _ = try u.call(rt, each, "listen", &.{ u.number(0), u.text(rt, "127.0.0.1"), listening });
    }
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    const logged = try log_text(rt, state);
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings(expected_log, logged);
}

// ---------------------------------------------------------------------------------------
// Schemes, ranges, integrity, referrers, codings and redirects

fn scheme_server_request(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.plain(rt);
    try u.put(rt, record, "req", u.argument(call_info, 0));
    try u.put(rt, record, "res", u.argument(call_info, 1));
    try u.put(rt, record, "chunks", u.array(rt));
    const req = u.argument(call_info, 0);
    _ = try u.call(rt, req, "on", &.{ u.text(rt, "data"), u.closure(rt, server_data, "", 1, state, record) });
    _ = try u.call(rt, req, "on", &.{ u.text(rt, "end"), u.closure(rt, scheme_server_end, "", 0, state, record) });
    return undefined_value;
}

fn scheme_server_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.context_of(call_info);
    const req = try u.get(rt, record, "req");
    const res = try u.get(rt, record, "res");
    const url = try u.get(rt, req, "url");
    const zlib = try u.held(rt, state, "zlib");
    if (u.is_text(rt, url, "/ref")) {
        const referer = try u.call(rt, try u.global(rt, "String"), "call", &.{ undefined_value, try u.get(rt, try u.get(rt, req, "headers"), "referer") });
        _ = try u.call(rt, res, "end", &.{try u.call(rt, referer, "replaceAll", &.{ try u.held(rt, state, "port"), u.text(rt, "PORT") })});
    } else if (u.is_text(rt, url, "/multi")) {
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "content-encoding"), u.text(rt, "deflate, gzip") });
        _ = try u.call(rt, res, "end", &.{try u.call(rt, zlib, "gzipSync", &.{try u.call(rt, zlib, "deflateSync", &.{u.text(rt, "twice")})})});
    } else if (u.is_text(rt, url, "/unknown-coding")) {
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "content-encoding"), u.text(rt, "bogus") });
        _ = try u.call(rt, res, "end", &.{u.text(rt, "raw")});
    } else if (u.is_text(rt, url, "/cookies")) {
        const cookies = u.array(rt);
        try u.push(rt, cookies, u.text(rt, "a=1"));
        try u.push(rt, cookies, u.text(rt, "b=2"));
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "set-cookie"), cookies });
        _ = try u.call(rt, res, "end", &.{u.text(rt, "c")});
    } else if (u.is_text(rt, url, "/badgzip")) {
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "content-encoding"), u.text(rt, "gzip") });
        _ = try u.call(rt, res, "end", &.{u.text(rt, "not gzip at all")});
    } else if (u.is_text(rt, url, "/partial")) {
        _ = try u.call(rt, res, "write", &.{u.text(rt, "first")});
        const set_timeout = try node_shared.read_global(rt, "setTimeout");
        _ = try u.invoke(rt, set_timeout, undefined_value, &.{ u.closure(rt, slow_end, "", 0, state, res), u.number(1000) });
    } else if (u.is_text(rt, url, "/redirect-loop") or u.is_text(rt, url, "/redirect-data") or u.is_text(rt, url, "/redirect-post")) {
        const status: f64 = if (u.is_text(rt, url, "/redirect-loop")) 301 else if (u.is_text(rt, url, "/redirect-data")) 302 else 307;
        const location = if (u.is_text(rt, url, "/redirect-loop")) "/redirect-loop" else if (u.is_text(rt, url, "/redirect-data")) "data:,x" else "/echo";
        try u.put(rt, res, "statusCode", u.number(status));
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "location"), u.text(rt, location) });
        _ = try u.call(rt, res, "end", &.{});
    } else if (u.is_text(rt, url, "/echo")) {
        const buffer = try node_shared.read_global(rt, "Buffer");
        const body = try u.call(rt, try u.call(rt, buffer, "concat", &.{try u.get(rt, record, "chunks")}), "toString", &.{});
        _ = try u.call(rt, res, "end", &.{try u.concat(rt, &.{ try u.get(rt, req, "method"), u.text(rt, " "), body })});
    } else {
        try u.put(rt, res, "statusCode", u.number(404));
        _ = try u.call(rt, res, "end", &.{});
    }
    return undefined_value;
}

const SchemeStep = struct {
    name: []const u8,
    // A URL as given, a path on the server, or one of the blob URLs.
    url: []const u8 = "",
    path: ?[]const u8 = null,
    blob: enum { none, live, revoked } = .none,
    method: ?[]const u8 = null,
    body: ?[]const u8 = null,
    range: ?[]const u8 = null,
    integrity: ?[]const u8 = null,
    // A referrer that starts with "/" is a path on the server.
    referrer: ?[]const u8 = null,
    referrer_policy: ?[]const u8 = null,
    abort_mid: bool = false,
};

const hello_sha256 = "sha256-LPJNul+wow4m6DsqxbninhsWHlwfp0JecwQzYpOLmCQ=";
const hello_sha384_sha512 = "sha384-WeF0h3dEjGnea4ANejO7+5/xtGPkQ1TDVTvNucZm+pASWjx5+QOXvfX2oT3oKGhP sha512-m3HSJL1i83hdltRq0+o9czGb+8KJDKra4t/3JRlnPKcjI8PZm6XBHXx6zG4UuMXaDEZjR1wuXDre9G9zvN7AQw==";
const nope_sha256 = "sha256-yjcEqgsG9ZVMee6Df6oVLYTWstQoOPBjehXtqDN9vc4=";

const scheme_steps = [_]SchemeStep{
    .{ .name = "data text", .url = "data:text/plain,hello" },
    .{ .name = "data base64", .url = "data:text/plain;base64,aGk=" },
    .{ .name = "data bad", .url = "data:" },
    .{ .name = "data post", .url = "data:,x", .method = "POST", .body = "b" },
    .{ .name = "about", .url = "about:blank" },
    .{ .name = "blob", .blob = .live },
    .{ .name = "blob range", .blob = .live, .range = "bytes=1-3" },
    .{ .name = "blob range open", .blob = .live, .range = "bytes=2-" },
    .{ .name = "blob range suffix", .blob = .live, .range = "bytes=-2" },
    .{ .name = "blob range bad", .blob = .live, .range = "bytes=x" },
    .{ .name = "blob range ws", .blob = .live, .range = "bytes = 1 - 2" },
    .{ .name = "blob post", .blob = .live, .method = "POST", .body = "x" },
    .{ .name = "blob revoked", .blob = .revoked },
    .{ .name = "file", .url = "file:///etc/hostname" },
    .{ .name = "scheme", .url = "foo:bar" },
    .{ .name = "integrity ok", .url = "data:,hello", .integrity = hello_sha256 },
    .{ .name = "integrity 384", .url = "data:,hello", .integrity = hello_sha384_sha512 },
    .{ .name = "integrity bad", .url = "data:,hello", .integrity = nope_sha256 },
    .{ .name = "integrity unknown", .url = "data:,hello", .integrity = "md5-abc" },
    .{ .name = "ref default", .path = "/ref", .referrer = "/page?q=1#h" },
    .{ .name = "ref no-referrer", .path = "/ref", .referrer = "/page", .referrer_policy = "no-referrer" },
    .{ .name = "ref origin", .path = "/ref", .referrer = "/page", .referrer_policy = "origin" },
    .{ .name = "ref unsafe-url", .path = "/ref", .referrer = "/page?q#f", .referrer_policy = "unsafe-url" },
    .{ .name = "ref same-origin", .path = "/ref", .referrer = "http://example.com/page", .referrer_policy = "same-origin" },
    .{ .name = "ref strict-origin", .path = "/ref", .referrer = "/page", .referrer_policy = "strict-origin" },
    .{ .name = "ref origin-when", .path = "/ref", .referrer = "http://example.com/p", .referrer_policy = "origin-when-cross-origin" },
    .{ .name = "ref strict-when", .path = "/ref", .referrer = "http://example.com/p", .referrer_policy = "strict-origin-when-cross-origin" },
    .{ .name = "ref downgrade", .path = "/ref", .referrer = "/page", .referrer_policy = "no-referrer-when-downgrade" },
    .{ .name = "ref client", .path = "/ref", .referrer = "" },
    .{ .name = "multi", .path = "/multi" },
    .{ .name = "unknown coding", .path = "/unknown-coding" },
    .{ .name = "cookies", .path = "/cookies" },
    .{ .name = "bad gzip", .path = "/badgzip" },
    .{ .name = "redirect loop", .path = "/redirect-loop" },
    .{ .name = "redirect data", .path = "/redirect-data" },
    .{ .name = "redirect post", .path = "/redirect-post", .method = "POST", .body = "kept" },
    .{ .name = "abort mid", .path = "/partial", .abort_mid = true },
};

// What node v26.15.0 prints for the same steps.
const scheme_expected_log =
    \\data text 200 OK basic text/plain   |hello|
    \\data base64 200 OK basic text/plain   |hi|
    \\data bad error TypeError: fetch failed / Error: failed to fetch the data URL
    \\data post 200 OK basic text/plain;charset=US-ASCII   |x|
    \\about error TypeError: fetch failed / Error: about scheme is not supported
    \\blob 200 OK basic text/x   |abcdef|
    \\blob range 206 Partial Content basic text/x bytes 1-3/6  |bcd|
    \\blob range open 206 Partial Content basic text/x bytes 2-5/6  |cdef|
    \\blob range suffix 206 Partial Content basic text/x bytes 4-5/6  |ef|
    \\blob range bad error TypeError: fetch failed / Error: failed to fetch the data URL
    \\blob range ws 206 Partial Content basic text/x bytes 1-2/6  |bc|
    \\blob post error TypeError: fetch failed / Error: invalid method
    \\blob revoked error TypeError: fetch failed / Error: invalid method
    \\file error TypeError: fetch failed / Error: not implemented... yet...
    \\scheme error TypeError: fetch failed / Error: unknown scheme
    \\integrity ok 200 OK basic text/plain;charset=US-ASCII   |hello|
    \\integrity 384 200 OK basic text/plain;charset=US-ASCII   |hello|
    \\integrity bad error TypeError: fetch failed / Error: integrity mismatch
    \\integrity unknown 200 OK basic text/plain;charset=US-ASCII   |hello|
    \\ref default 200 OK basic    |http://127.0.0.1:PORT/page?q=1|
    \\ref no-referrer 200 OK basic    |undefined|
    \\ref origin 200 OK basic    |http://127.0.0.1:PORT/|
    \\ref unsafe-url 200 OK basic    |http://127.0.0.1:PORT/page?q|
    \\ref same-origin 200 OK basic    |undefined|
    \\ref strict-origin 200 OK basic    |http://127.0.0.1:PORT/|
    \\ref origin-when 200 OK basic    |http://example.com/|
    \\ref strict-when 200 OK basic    |http://example.com/|
    \\ref downgrade 200 OK basic    |http://127.0.0.1:PORT/page|
    \\ref client 200 OK basic    |undefined|
    \\multi 200 OK basic    |twice|
    \\unknown coding 200 OK basic    |raw|
    \\cookies 200 OK basic   a=1,b=2 |c|
    \\bad gzip error TypeError: terminated / Error: incorrect header check
    \\redirect loop error TypeError: fetch failed / Error: redirect count exceeded
    \\redirect data error TypeError: fetch failed / Error: URL scheme must be a HTTP(S) scheme
    \\redirect post 200 OK basic    |POST kept|
    \\abort mid first AbortError: This operation was aborted
;

fn scheme_base(rt: *Runtime, state: Value) Thrown!Value {
    return u.concat(rt, &.{ u.text(rt, "http://127.0.0.1:"), try u.held(rt, state, "port") });
}

fn scheme_step_of(rt: *Runtime, state: Value) Thrown!SchemeStep {
    return scheme_steps[@intFromFloat(u.num(try u.held(rt, state, "step")))];
}

fn run_scheme_step(rt: *Runtime, state: Value) Thrown!void {
    const position: usize = @intFromFloat(u.num(try u.held(rt, state, "step")));
    if (position >= scheme_steps.len) {
        _ = try u.call(rt, try u.held(rt, state, "server"), "close", &.{});
        _ = try u.call(rt, try u.held(rt, state, "server"), "closeAllConnections", &.{});
        return;
    }
    const step = scheme_steps[position];
    const url = if (step.path) |path|
        try u.concat(rt, &.{ try scheme_base(rt, state), u.text(rt, path) })
    else switch (step.blob) {
        .none => u.text(rt, step.url),
        .live => try u.held(rt, state, "blobUrl"),
        .revoked => try u.held(rt, state, "revokedUrl"),
    };
    const init = u.plain(rt);
    if (step.method) |method| try u.put(rt, init, "method", u.text(rt, method));
    if (step.body) |body| try u.put(rt, init, "body", u.text(rt, body));
    if (step.range) |range| {
        const headers = u.plain(rt);
        try u.put(rt, headers, "range", u.text(rt, range));
        try u.put(rt, init, "headers", headers);
    }
    if (step.integrity) |integrity| try u.put(rt, init, "integrity", u.text(rt, integrity));
    if (step.referrer) |referrer| {
        const value = if (referrer.len > 0 and referrer[0] == '/') try u.concat(rt, &.{ try scheme_base(rt, state), u.text(rt, referrer) }) else u.text(rt, referrer);
        try u.put(rt, init, "referrer", value);
    }
    if (step.referrer_policy) |policy| try u.put(rt, init, "referrerPolicy", u.text(rt, policy));
    if (step.abort_mid) {
        const controller = try u.construct_global(rt, "AbortController", &.{});
        node_shared.state_set(rt, state, "controller", controller);
        try u.put(rt, init, "signal", try u.get(rt, controller, "signal"));
    }
    const fetch = try node_shared.read_global(rt, "fetch");
    const pending = try u.invoke(rt, fetch, undefined_value, &.{ url, init });
    _ = try u.call(rt, pending, "then", &.{ node_shared.make_plain_function(rt, scheme_on_response, "", 1, state), node_shared.make_plain_function(rt, scheme_on_failure, "", 1, state) });
}

fn next_scheme_step(rt: *Runtime, state: Value) Thrown!void {
    node_shared.state_set(rt, state, "step", u.number(u.num(try u.held(rt, state, "step")) + 1));
    try run_scheme_step(rt, state);
}

fn or_empty(rt: *Runtime, value: Value) Value {
    return if (u.nullish(value)) u.text(rt, "") else value;
}

fn scheme_on_response(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const response = u.argument(call_info, 0);
    node_shared.state_set(rt, state, "response", response);
    if ((try scheme_step_of(rt, state)).abort_mid) {
        const reader = try u.call(rt, try u.get(rt, response, "body"), "getReader", &.{});
        node_shared.state_set(rt, state, "reader", reader);
        const reading = try u.call(rt, reader, "read", &.{});
        _ = try u.call(rt, reading, "then", &.{ node_shared.make_plain_function(rt, scheme_first_chunk, "", 1, state), node_shared.make_plain_function(rt, scheme_on_failure, "", 1, state) });
        return undefined_value;
    }
    const reading = try u.call(rt, response, "text", &.{});
    _ = try u.call(rt, reading, "then", &.{ node_shared.make_plain_function(rt, scheme_on_text, "", 1, state), node_shared.make_plain_function(rt, scheme_on_failure, "", 1, state) });
    return undefined_value;
}

fn scheme_first_chunk(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const decoder = try u.construct_global(rt, "TextDecoder", &.{});
    node_shared.state_set(rt, state, "first", try u.call(rt, decoder, "decode", &.{try u.get(rt, u.argument(call_info, 0), "value")}));
    _ = try u.call(rt, try u.held(rt, state, "controller"), "abort", &.{});
    const reading = try u.call(rt, try u.held(rt, state, "reader"), "read", &.{});
    _ = try u.call(rt, reading, "then", &.{ node_shared.make_plain_function(rt, scheme_second_chunk, "", 1, state), node_shared.make_plain_function(rt, scheme_abort_failure, "", 1, state) });
    return undefined_value;
}

fn scheme_second_chunk(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, (try scheme_step_of(rt, state)).name), u.text(rt, " read") }));
    try next_scheme_step(rt, state);
    return undefined_value;
}

fn scheme_abort_failure(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const failure = u.argument(call_info, 0);
    try log(rt, state, try u.concat(rt, &.{
        u.text(rt, (try scheme_step_of(rt, state)).name), u.text(rt, " "),
        try u.held(rt, state, "first"),                   u.text(rt, " "),
        try u.get(rt, failure, "name"),                   u.text(rt, ": "),
        try u.get(rt, failure, "message"),
    }));
    try next_scheme_step(rt, state);
    return undefined_value;
}

fn scheme_on_text(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const response = try u.held(rt, state, "response");
    const headers = try u.get(rt, response, "headers");
    const cookies = try u.call(rt, try u.call(rt, headers, "getSetCookie", &.{}), "join", &.{u.text(rt, ",")});
    try log(rt, state, try u.concat(rt, &.{
        u.text(rt, (try scheme_step_of(rt, state)).name),                                   u.text(rt, " "),
        try u.get(rt, response, "status"),                                                  u.text(rt, " "),
        try u.get(rt, response, "statusText"),                                              u.text(rt, " "),
        try u.get(rt, response, "type"),                                                    u.text(rt, " "),
        or_empty(rt, try u.call(rt, headers, "get", &.{u.text(rt, "content-type")})),     u.text(rt, " "),
        or_empty(rt, try u.call(rt, headers, "get", &.{u.text(rt, "content-range")})),    u.text(rt, " "),
        cookies,                                                                            u.text(rt, " |"),
        u.argument(call_info, 0),                                                           u.text(rt, "|"),
    }));
    try next_scheme_step(rt, state);
    return undefined_value;
}

fn scheme_on_failure(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const failure = u.argument(call_info, 0);
    const cause = try u.get(rt, failure, "cause");
    const detail = if (u.truthy(cause)) try u.concat(rt, &.{ try u.get(rt, cause, "name"), u.text(rt, ": "), try u.get(rt, cause, "message") }) else cause;
    try log(rt, state, try u.concat(rt, &.{
        u.text(rt, (try scheme_step_of(rt, state)).name), u.text(rt, " error "),
        try u.get(rt, failure, "name"),                   u.text(rt, ": "),
        try u.get(rt, failure, "message"),                u.text(rt, " / "),
        detail,
    }));
    try next_scheme_step(rt, state);
    return undefined_value;
}

fn scheme_listening(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const port = try port_of(rt, try u.held(rt, state, "server"));
    node_shared.state_set(rt, state, "port", try u.call(rt, try u.global(rt, "String"), "call", &.{ undefined_value, port }));
    try run_scheme_step(rt, state);
    return undefined_value;
}

fn object_url(rt: *Runtime, content: []const u8, kind: ?[]const u8) Thrown!Value {
    const parts = u.array(rt);
    try u.push(rt, parts, u.text(rt, content));
    const options = u.plain(rt);
    if (kind) |given| try u.put(rt, options, "type", u.text(rt, given));
    const blob = try u.construct_global(rt, "Blob", &.{ parts, options });
    return u.call(rt, try u.global(rt, "URL"), "createObjectURL", &.{blob});
}

test "fetch of data:, blob:, about:, file: and other URLs, integrity, referrers and codings gives what node's does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "log", u.array(rt));
    node_shared.state_set(rt, state, "step", u.number(0));
    node_shared.state_set(rt, state, "zlib", modules.export_of("node:zlib", "default"));
    node_shared.state_set(rt, state, "blobUrl", try object_url(rt, "abcdef", "text/x"));
    const revoked = try object_url(rt, "z", null);
    _ = try u.call(rt, try u.global(rt, "URL"), "revokeObjectURL", &.{revoked});
    node_shared.state_set(rt, state, "revokedUrl", revoked);
    const http = modules.export_of("node:http", "default");
    const server = try u.call(rt, http, "createServer", &.{node_shared.make_plain_function(rt, scheme_server_request, "", 2, state)});
    node_shared.state_set(rt, state, "server", server);
    _ = try u.call(rt, server, "listen", &.{ u.number(0), u.text(rt, "127.0.0.1"), node_shared.make_plain_function(rt, scheme_listening, "", 0, state) });
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    const logged = try log_text(rt, state);
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings(scheme_expected_log, logged);
}

test "the fetch translation compiles" {
    _ = index;
}
