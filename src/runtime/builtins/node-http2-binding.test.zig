//
// Tests node-http2-binding.zig against a full runtime with every native module evaluated:
// setup_util and setup_binding run on a state record holding the dependencies
// node-http2.zig gives them, and the Http2Session and Http2Stream handles are driven as
// core.js drives them: their form, a client stream's writes and shutdown with the
// streamBaseState results node's StreamBase gives, the session and settings buffers, and
// a server and a client session talking over a real loopback TCP connection made with
// node:net, with the callbacks setCallbackFunctions stores receiving node's arguments
// (as node's own binding passes them when logged with `node --expose-internals` and
// require('internal/test/binding').internalBinding('http2')).
//

const std = @import("std");
const builtin = @import("builtin");
const array = @import("../array.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const http2_binding = @import("node-http2-binding.zig");
const http2_util = @import("node-http2-util.zig");
const node_buffer = @import("node-buffer.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const Outcome = test_runtime.Outcome;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The coded errors util.js throws, read into the state as node-http2.zig reads them.
//
const error_names = [_][]const u8{
    "ERR_HTTP2_CONNECT_AUTHORITY",          "ERR_HTTP2_CONNECT_PATH",
    "ERR_HTTP2_CONNECT_SCHEME",             "ERR_HTTP2_HEADER_SINGLE_VALUE",
    "ERR_HTTP2_INVALID_CONNECTION_HEADERS", "ERR_HTTP2_INVALID_PSEUDOHEADER",
    "ERR_HTTP2_INVALID_SETTING_VALUE",      "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS",
    "ERR_INVALID_ARG_TYPE",                 "ERR_INVALID_ARG_VALUE",
    "ERR_INVALID_HTTP_TOKEN",               "ERR_OUT_OF_RANGE",
};

//
// The 11 session callbacks in setCallbackFunctions' order, as core.js names them.
//
const callback_names = [_][]const u8{
    "onSessionInternalError", "onPriority",    "onSettings", "onPing",
    "onSessionHeaders",       "onFrameError",  "onGoawayData", "onAltSvc",
    "onOrigin",               "onStreamTrailers", "onStreamClose",
};

//
// A full runtime with every native module evaluated, an http2 state set up by setup_util
// and setup_binding, and a test state holding the log the recorders push onto.
//
const Harness = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    rt: *Runtime,
    h2: Value,
    state: Value,
    log: Value,

    fn init(self: *Harness) !void {
        self.host.init();
        self.rt = self.host.rt;
        try self.modules.init(self.rt);
        const rt = self.rt;
        self.h2 = node_shared.make_state(rt);
        const codes = self.modules.export_of("node:internal/errors", "codes");
        for (error_names) |name| {
            node_shared.state_set(rt, self.h2, name, try prop(rt, codes, name));
        }
        node_shared.state_set(rt, self.h2, "process", self.modules.export_of("node:internal/globals/process", "default"));
        node_shared.state_set(rt, self.h2, "FastBuffer", self.modules.export_of("node:internal/buffer", "FastBuffer"));
        const net = self.modules.export_of("node:net", "default");
        node_shared.state_set(rt, self.h2, "net", net);
        node_shared.state_set(rt, self.h2, "netState", try prop(rt, net, "_jsnState"));
        try http2_util.setup_util(rt, self.h2);
        try http2_binding.setup_binding(rt, self.h2);
        self.state = node_shared.make_state(rt);
        self.log = node_shared.make_array(rt);
        node_shared.state_set(rt, self.state, "log", self.log);
        node_shared.state_set(rt, self.state, "h2", self.h2);
        node_shared.state_set(rt, self.state, "net", net);
    }

    fn deinit(self: *Harness) void {
        self.modules.deinit(self.rt);
        self.host.deinit();
    }

    fn get(self: *Harness, name: []const u8) Value {
        return node_shared.state_get(self.rt, self.h2, name) catch unreachable;
    }

    fn binding(self: *Harness) Value {
        return self.get("binding");
    }

    fn call(self: *Harness, target: Value, name: []const u8, arguments: []const Value) Outcome {
        return test_runtime.outcome_of(self.rt, node_shared.call_method(self.rt, target, name, arguments));
    }

    fn construct(self: *Harness, name: []const u8, arguments: []const Value) Outcome {
        const constructor = prop(self.rt, self.binding(), name) catch unreachable;
        return test_runtime.outcome_of(self.rt, function.construct(self.rt, constructor, arguments, constructor));
    }

    fn run_loop(self: *Harness) !void {
        try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(self.rt));
    }

    //
    // The log as text: entries joined with commas, strings as they are, numbers as
    // integers, arrays in brackets.
    //
    fn log_text(self: *Harness) ![]u8 {
        var joined: std.ArrayList(u8) = .empty;
        errdefer joined.deinit(testing.allocator);
        try append_value(self.rt, &joined, self.log);
        return joined.toOwnedSlice(testing.allocator);
    }
};

fn append_value(rt: *Runtime, out: *std.ArrayList(u8), held: Value) !void {
    if (value_module.is_string(held)) {
        const units = string.units_of(rt, held);
        if (units.latin1) |bytes| {
            for (bytes) |byte| {
                if (byte == 0) {
                    try out.appendSlice(testing.allocator, "\\0");
                } else {
                    try out.append(testing.allocator, byte);
                }
            }
        } else {
            try out.appendSlice(testing.allocator, "<wide>");
        }
    } else if (value_module.is_number(held)) {
        var buffer: [32]u8 = undefined;
        try out.appendSlice(testing.allocator, try std.fmt.bufPrint(&buffer, "{d}", .{value_module.to_number_unchecked(held)}));
    } else if (held == true_value) {
        try out.appendSlice(testing.allocator, "true");
    } else if (held == false_value) {
        try out.appendSlice(testing.allocator, "false");
    } else if (held == null_value) {
        try out.appendSlice(testing.allocator, "null");
    } else if (held == undefined_value) {
        try out.appendSlice(testing.allocator, "undefined");
    } else if (value_module.is_object(held) and object.is_array(held)) {
        try out.append(testing.allocator, '[');
        const count = array.length_of(held);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            if (index > 0) {
                try out.append(testing.allocator, ',');
            }
            try append_value(rt, out, try object.get_property(rt, held, object.index_key(@intCast(index))));
        }
        try out.append(testing.allocator, ']');
    } else {
        try out.appendSlice(testing.allocator, "object");
    }
}

fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

fn number(held: f64) Value {
    return value_module.from_number(held);
}

fn list(rt: *Runtime, values: []const Value) Value {
    return array.create_array_from(rt, values);
}

fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

fn expect_contains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("missing '{s}' in log:\n{s}\n", .{ needle, haystack });
        return error.TestExpectedEqual;
    }
}

//
// Element `index` of the Int32Array streamBaseState.
//
fn stream_base_slot(rt: *Runtime, h2: Value, index: u32) f64 {
    const typed = node_shared.state_get(rt, h2, "streamBaseState") catch unreachable;
    const held = object.get_property(rt, typed, object.index_key(index)) catch unreachable;
    return value_module.to_number_unchecked(held);
}

//
// The [headerString, count] pair buildNgHeaderString makes for `fields`.
//
fn header_pair(rt: *Runtime, fields: []const [2][]const u8) Value {
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(testing.allocator);
    for (fields) |field| {
        joined.appendSlice(testing.allocator, field[0]) catch unreachable;
        joined.append(testing.allocator, 0) catch unreachable;
        joined.appendSlice(testing.allocator, field[1]) catch unreachable;
        joined.append(testing.allocator, 0) catch unreachable;
        joined.append(testing.allocator, 0) catch unreachable;
    }
    return list(rt, &.{ string.string_from_latin1(rt, joined.items), number(@floatFromInt(fields.len)) });
}

test "the binding holds node's handle classes and stream_wrap pieces" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const binding = harness.binding();
    try testing.expect(object.is_callable(try prop(rt, binding, "Http2Session")));
    try testing.expect(object.is_callable(try prop(rt, binding, "Http2Stream")));
    try testing.expect(object.is_callable(try prop(rt, binding, "setCallbackFunctions")));
    const session_prototype = try prop(rt, try prop(rt, binding, "Http2Session"), "prototype");
    for ([_][]const u8{
        "origin",          "altsvc",            "ping",             "consume",
        "receive",         "destroy",           "goaway",           "hasPendingData",
        "settings",        "request",           "setNextStreamID",  "setLocalWindowSize",
        "updateChunksSent", "refreshState",     "localSettings",    "remoteSettings",
        "setGracefulClose", "getAsyncId",       "asyncReset",       "getProviderType",
    }) |name| {
        try testing.expect(object.is_callable(try prop(rt, session_prototype, name)));
    }
    const stream_prototype = try prop(rt, try prop(rt, binding, "Http2Stream"), "prototype");
    for ([_][]const u8{
        "id",            "destroy",          "priority",        "pushPromise",
        "info",          "trailers",         "respond",         "rstStream",
        "refreshState",  "consumeInbound",   "readStart",       "readStop",
        "shutdown",      "useUserBuffer",    "writev",          "writeBuffer",
        "writeAsciiString", "writeUtf8String", "writeUcs2String", "writeLatin1String",
        "getAsyncId",
    }) |name| {
        try testing.expect(object.is_callable(try prop(rt, stream_prototype, name)));
    }
    try testing.expectEqual(true_value, try prop(rt, stream_prototype, "isStreamBase"));
    try expect_number(harness.get("kReadBytesOrError"), 0);
    try expect_number(harness.get("kArrayBufferOffset"), 1);
    try expect_number(harness.get("kBytesWritten"), 2);
    try expect_number(harness.get("kLastWriteWasAsync"), 3);
    try expect_number(harness.get("kLastWriteErr"), 4);
    try expect_number(harness.get("UV_EOF"), -4095);
    try expect_number(try prop(rt, harness.get("streamBaseState"), "length"), 5);
    // A WriteWrap holds the fields its template makes; a ShutdownWrap its three.
    const write_wrap = harness.get("WriteWrap");
    const req = try function.construct(rt, write_wrap, &.{}, write_wrap);
    try testing.expectEqual(null_value, try prop(rt, req, "oncomplete"));
    try testing.expectEqual(false_value, try prop(rt, req, "async"));
    try expect_number(try prop(rt, req, "bytes"), 0);
    try testing.expectEqual(null_value, try prop(rt, req, "writeStatus"));
    const shutdown_wrap = harness.get("ShutdownWrap");
    const shutdown = try function.construct(rt, shutdown_wrap, &.{}, shutdown_wrap);
    try testing.expectEqual(null_value, try prop(rt, shutdown, "handle"));
    try expect_number(harness.call(shutdown, "getAsyncId", &.{}).value, -1);
    // A session's fields hold SessionJSFields' defaults: maxSessionInvalidFrames 1000
    // and maxSessionRejectedStreams 100.
    const session = harness.construct("Http2Session", &.{number(1)}).value;
    const fields = try prop(rt, session, "fields");
    try expect_number(try prop(rt, fields, "length"), 12);
    const bytes = try node_buffer.bytes_argument(rt, fields);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0xe8, 0x03, 0, 0, 100, 0, 0, 0 }, bytes);
    try testing.expect(value_module.to_number_unchecked(harness.call(session, "getAsyncId", &.{}).value) > 0);
    try expect_number(harness.call(session, "getProviderType", &.{}).value, 13);
    // A client wants to send its preface.
    try testing.expectEqual(true_value, harness.call(session, "hasPendingData", &.{}).value);
    try testing.expectEqual(true_value, harness.call(session, "setNextStreamID", &.{number(101)}).value);
    _ = harness.call(session, "refreshState", &.{});
    const session_state = http2_util.session_state(rt, harness.h2);
    try testing.expectEqual(@as(f64, 101), session_state[http2_util.idx_session_state_next_stream_id]);
    try testing.expectEqual(@as(f64, 65535), session_state[http2_util.idx_session_state_local_window_size]);
    _ = harness.call(session, "localSettings", &.{});
    const settings = http2_util.settings_buffer(rt, harness.h2);
    try testing.expectEqual(@as(u32, 4096), settings[http2_util.idx_settings_header_table_size]);
    try testing.expectEqual(@as(u32, 1), settings[http2_util.idx_settings_enable_push]);
    try testing.expectEqual(@as(u32, 65535), settings[http2_util.idx_settings_initial_window_size]);
    try testing.expectEqual(@as(u32, 16384), settings[http2_util.idx_settings_max_frame_size]);
    try expect_number(harness.call(session, "updateChunksSent", &.{}).value, 0);
    try expect_number(try prop(rt, session, "chunksSentSinceLastWrite"), 0);
    // A handle method called on another object returns undefined, as
    // ASSIGN_OR_RETURN_UNWRAP does.
    const method = try prop(rt, session_prototype, "hasPendingData");
    try testing.expectEqual(undefined_value, try function.call(rt, method, object.create_plain_object(rt), &.{}));
}

test "a client stream's writes give StreamBase's results and stop after shutdown" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const session = harness.construct("Http2Session", &.{number(1)}).value;
    const headers = header_pair(rt, &.{
        .{ ":method", "POST" }, .{ ":path", "/" }, .{ ":scheme", "http" }, .{ ":authority", "localhost" },
    });
    const stream = harness.call(session, "request", &.{ headers, number(0), number(0), number(16), false_value }).value;
    try testing.expect(value_module.is_object(stream));
    try expect_number(harness.call(stream, "id", &.{}).value, 1);
    try testing.expect(value_module.to_number_unchecked(harness.call(stream, "getAsyncId", &.{}).value) > 0);
    try expect_number(harness.call(stream, "getProviderType", &.{}).value, 14);
    // A write with no request returns the WriteWrap, queued (asynchronous), with its
    // byte count in streamBaseState.
    const req = harness.call(stream, "writeUtf8String", &.{ null_value, text(rt, "h\xe9llo") }).value;
    try testing.expect(value_module.is_object(req));
    try testing.expectEqual(@as(f64, 6), stream_base_slot(rt, harness.h2, 2));
    try testing.expectEqual(@as(f64, 1), stream_base_slot(rt, harness.h2, 3));
    try testing.expectEqual(@as(f64, 0), stream_base_slot(rt, harness.h2, 4));
    try expect_number(try prop(rt, stream, "bytesWritten"), 6);
    try expect_number(try prop(rt, stream, "fd"), -1);
    // A write with a request returns the error, zero.
    const write_wrap = harness.get("WriteWrap");
    const given = try function.construct(rt, write_wrap, &.{}, write_wrap);
    try expect_number(harness.call(stream, "writeLatin1String", &.{ given, text(rt, "abc") }).value, 0);
    try expect_number(harness.call(stream, "writev", &.{ given, list(rt, &.{ text(rt, "ab"), text(rt, "hex"), text(rt, "c"), text(rt, "utf8") }), false_value }).value, 0);
    try testing.expectEqual(@as(f64, 2), stream_base_slot(rt, harness.h2, 2));
    // shutdown finishes synchronously; a later write fails with UV_EOF, synchronously.
    const shutdown_wrap = harness.get("ShutdownWrap");
    const shutdown = try function.construct(rt, shutdown_wrap, &.{}, shutdown_wrap);
    try expect_number(harness.call(stream, "shutdown", &.{shutdown}).value, 1);
    const late = harness.call(stream, "writeUtf8String", &.{ null_value, text(rt, "x") }).value;
    try testing.expect(value_module.is_object(late));
    try testing.expectEqual(@as(f64, 0), stream_base_slot(rt, harness.h2, 3));
    try testing.expectEqual(@as(f64, -4095), stream_base_slot(rt, harness.h2, 4));
    // nghttp2 makes the stream when it sends the HEADERS, so until then its state is
    // idle and zeros, as node's refreshState gives.
    _ = harness.call(stream, "refreshState", &.{});
    const stream_state = http2_util.stream_state(rt, harness.h2);
    try testing.expectEqual(@as(f64, 1), stream_state[http2_util.idx_stream_state]);
    try testing.expectEqual(@as(f64, 0), stream_state[http2_util.idx_stream_state_weight]);
    try testing.expectEqual(@as(f64, 0), stream_state[http2_util.idx_stream_state_local_window_size]);
    // A bad header pair throws instead of stopping the process.
    try testing.expect(harness.call(session, "request", &.{ number(1), number(0), number(0), number(16), false_value }) == .thrown);
}

//
// A recorder for one of the session callbacks: logs its name, then its arguments
// (handles as "object"), and acts as core.js would for the exchange test.
//
fn session_callback(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = define.slots_of(call.callee)[1];
    const log = try node_shared.state_get(rt, state, "log");
    const server = try node_shared.state_get(rt, state, "serverHandle");
    const prefix: []const u8 = if (call.this == server) "server:" else "client:";
    var label: std.ArrayList(u8) = .empty;
    defer label.deinit(testing.allocator);
    label.appendSlice(testing.allocator, prefix) catch unreachable;
    label.appendSlice(testing.allocator, string.units_of(rt, name).latin1.?) catch unreachable;
    _ = try node_shared.array_push(rt, log, string.string_from_latin1(rt, label.items));
    for (call.arguments) |held| {
        _ = try node_shared.array_push(rt, log, held);
    }
    if (string.equals_latin1(rt, name, "onSessionHeaders")) {
        const stream = call.arguments[0];
        const reader = node_shared.make_plain_function(rt, stream_read, "onread", 1, state);
        try node_shared.set_property(rt, stream, "onread", reader);
        if (call.this == server) {
            const h2 = try node_shared.state_get(rt, state, "h2");
            const headers = header_pair(rt, &.{.{ ":status", "200" }});
            _ = try node_shared.call_method(rt, stream, "respond", &.{ headers, number(0) });
            const req = try node_shared.call_method(rt, stream, "writeUtf8String", &.{ null_value, text(rt, "hello h2") });
            const done = node_shared.make_plain_function(rt, write_done, "oncomplete", 3, state);
            try node_shared.set_property(rt, req, "oncomplete", done);
            const shutdown_wrap = try node_shared.state_get(rt, h2, "ShutdownWrap");
            const shutdown = try function.construct(rt, shutdown_wrap, &.{}, shutdown_wrap);
            _ = try node_shared.call_method(rt, stream, "shutdown", &.{shutdown});
        }
    }
    return undefined_value;
}

//
// A stream's onread: logs the bytes read as text, or "eof"; at the client's end of the
// response, destroys the client session, which calls its ondone.
//
fn stream_read(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const h2 = try node_shared.state_get(rt, state, "h2");
    const nread = stream_base_slot(rt, h2, 0);
    if (nread > 0) {
        const offset: usize = @intFromFloat(stream_base_slot(rt, h2, 1));
        const buffer = call.arguments[0];
        const bytes = try node_buffer.bytes_argument(rt, buffer);
        var label: std.ArrayList(u8) = .empty;
        defer label.deinit(testing.allocator);
        label.appendSlice(testing.allocator, "read:") catch unreachable;
        label.appendSlice(testing.allocator, bytes[offset..][0..@intFromFloat(nread)]) catch unreachable;
        _ = try node_shared.array_push(rt, log, string.string_from_latin1(rt, label.items));
        return undefined_value;
    }
    _ = try node_shared.array_push(rt, log, text(rt, "eof"));
    _ = try node_shared.array_push(rt, log, number(nread));
    const client = try node_shared.state_get(rt, state, "clientHandle");
    if (call.this != undefined_value and client != undefined_value) {
        const server = try node_shared.state_get(rt, state, "serverHandle");
        _ = server;
        const ondone = node_shared.make_plain_function(rt, client_done, "ondone", 0, state);
        try node_shared.set_property(rt, client, "ondone", ondone);
        _ = try node_shared.call_method(rt, client, "destroy", &.{ number(0), false_value });
        node_shared.state_set(rt, state, "clientHandle", undefined_value);
    }
    return undefined_value;
}

//
// The server write's oncomplete: logs its status and that the stream handle came with it.
//
fn write_done(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "writeDone"));
    _ = try node_shared.array_push(rt, log, call.arguments[0]);
    _ = try node_shared.array_push(rt, log, bool_value(value_module.is_object(call.arguments[1])));
    return undefined_value;
}

fn bool_value(held: bool) Value {
    return if (held) true_value else false_value;
}

//
// The client session's ondone: destroys the client socket and closes the server.
//
fn client_done(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "client:ondone"));
    const socket = try node_shared.state_get(rt, state, "clientSocket");
    _ = try node_shared.call_method(rt, socket, "destroy", &.{});
    const server = try node_shared.state_get(rt, state, "server");
    _ = try node_shared.call_method(rt, server, "close", &.{});
    return undefined_value;
}

//
// A SETTINGS callback: logs whether the SETTINGS was acknowledged.
//
fn settings_done(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "settingsAck"));
    _ = try node_shared.array_push(rt, log, call.arguments[0]);
    return undefined_value;
}

//
// Makes a session handle of `session_type` consuming `socket`, sending its SETTINGS, as
// core.js's setupHandle does.
//
fn setup_handle(rt: *Runtime, state: Value, socket: Value, session_type: f64) Thrown!Value {
    const h2 = try node_shared.state_get(rt, state, "h2");
    const binding = try node_shared.state_get(rt, h2, "binding");
    const constructor = try prop(rt, binding, "Http2Session");
    const handle = try function.construct(rt, constructor, &.{number(session_type)}, constructor);
    _ = try node_shared.call_method(rt, handle, "consume", &.{try prop(rt, socket, "_handle")});
    const settings = node_shared.make_plain_function(rt, settings_done, "", 2, state);
    _ = try node_shared.call_method(rt, handle, "settings", &.{settings});
    return handle;
}

//
// The server's connection listener: binds a server session to the socket.
//
fn on_connection(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = call.arguments[0];
    const handle = try setup_handle(rt, state, socket, 0);
    node_shared.state_set(rt, state, "serverHandle", handle);
    return undefined_value;
}

//
// The client's connect listener: binds a client session and sends a GET request with no
// body.
//
fn on_connect(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = try node_shared.state_get(rt, state, "clientSocket");
    const handle = try setup_handle(rt, state, socket, 1);
    node_shared.state_set(rt, state, "clientHandle", handle);
    const headers = header_pair(rt, &.{
        .{ ":method", "GET" }, .{ ":path", "/x" }, .{ ":scheme", "http" }, .{ ":authority", "localhost" },
    });
    const stream = try node_shared.call_method(rt, handle, "request", &.{ headers, number(1), number(0), number(16), false_value });
    const reader = node_shared.make_plain_function(rt, stream_read, "onread", 1, state);
    try node_shared.set_property(rt, stream, "onread", reader);
    return undefined_value;
}

//
// The server's listening callback: connects the client.
//
fn on_listening(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const net = try node_shared.state_get(rt, state, "net");
    const connect = try prop(rt, net, "connect");
    const listener = node_shared.make_plain_function(rt, on_connect, "", 0, state);
    const socket = try function.call(rt, connect, undefined_value, &.{ try prop(rt, address, "port"), text(rt, "127.0.0.1"), listener });
    node_shared.state_set(rt, state, "clientSocket", socket);
    return undefined_value;
}

test "a server and a client session exchange a request and a response over TCP" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = harness.state;
    node_shared.state_set(rt, state, "serverHandle", undefined_value);
    node_shared.state_set(rt, state, "clientHandle", undefined_value);
    var callbacks: [callback_names.len]Value = undefined;
    for (callback_names, 0..) |name, index| {
        const made = node_shared.make_plain_function(rt, session_callback, name, 0, state);
        define.slots_of(made)[1] = text(rt, name);
        callbacks[index] = made;
    }
    _ = harness.call(harness.binding(), "setCallbackFunctions", &callbacks);
    const net = try node_shared.state_get(rt, state, "net");
    const listener = node_shared.make_plain_function(rt, on_connection, "", 1, state);
    const server = try function.call(rt, try prop(rt, net, "createServer"), undefined_value, &.{listener});
    node_shared.state_set(rt, state, "server", server);
    const listening = node_shared.make_plain_function(rt, on_listening, "", 0, state);
    _ = harness.call(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), listening });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    // The server sees the request's headers: the stream handle, id 1, HCAT_REQUEST,
    // END_STREAM | END_HEADERS, the flat name and value list and no sensitive names.
    try expect_contains(logged, "server:onSessionHeaders,object,1,0,5,[:method,GET,:path,/x,:scheme,http,:authority,localhost],[]");
    // The client sees the response's headers on stream 1 as HCAT_RESPONSE, with
    // END_HEADERS.
    try expect_contains(logged, "client:onSessionHeaders,object,1,1,4,[:status,200],[]");
    try expect_contains(logged, "read:hello h2");
    try expect_contains(logged, "eof,-4095");
    try expect_contains(logged, "writeDone,0,true");
    try expect_contains(logged, "settingsAck,true");
    // Both streams close with NO_ERROR, not reset by the peer; onStreamClose's `this` is
    // the stream handle, so both log as "client:". The server's stream closes when its
    // END_STREAM is serialized, before the write's oncomplete.
    try expect_contains(logged, "onStreamClose,0,false,writeDone,0,true");
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, logged, "onStreamClose,0,false"));
    try expect_contains(logged, "client:ondone");
    // The client's closing GOAWAY reaches the server: NO_ERROR, last stream 0 (no stream
    // came from the server), no opaque data.
    try expect_contains(logged, "server:onGoawayData,0,0,undefined");
}

//
// A Buffer of `bytes`, made with the state's FastBuffer.
//
fn make_buffer(rt: *Runtime, h2: Value, bytes: []const u8) Thrown!Value {
    const fast_buffer = try node_shared.state_get(rt, h2, "FastBuffer");
    const made = try function.construct(rt, fast_buffer, &.{number(@floatFromInt(bytes.len))}, fast_buffer);
    @memcpy(try node_buffer.bytes_argument(rt, made), bytes);
    return made;
}

//
// What node's check script logs for an argument: a Buffer as "buf:" and its hex.
//
fn shown(rt: *Runtime, held: Value) Thrown!Value {
    if (value_module.is_object(held) and !object.is_array(held) and !object.is_callable(held)) {
        const bytes = node_buffer.bytes_argument(rt, held) catch {
            _ = @import("../promise.zig").take_exception(rt);
            return text(rt, "object");
        };
        var label: std.ArrayList(u8) = .empty;
        defer label.deinit(testing.allocator);
        label.appendSlice(testing.allocator, "buf:") catch unreachable;
        for (bytes) |byte| {
            var pair: [2]u8 = undefined;
            _ = std.fmt.bufPrint(&pair, "{x:0>2}", .{byte}) catch unreachable;
            label.appendSlice(testing.allocator, &pair) catch unreachable;
        }
        return string.string_from_latin1(rt, label.items);
    }
    return held;
}

fn push_label(rt: *Runtime, log: Value, prefix: []const u8, name: []const u8) Thrown!void {
    var label: std.ArrayList(u8) = .empty;
    defer label.deinit(testing.allocator);
    label.appendSlice(testing.allocator, prefix) catch unreachable;
    label.appendSlice(testing.allocator, name) catch unreachable;
    _ = try node_shared.array_push(rt, log, string.string_from_latin1(rt, label.items));
}

fn noop(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// The recorder of the frames test: logs as node's check script does, resets the request
// on the server, pings from the client once the reset arrives, and destroys the client
// at the GOAWAY.
//
fn frames_callback(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = string.units_of(rt, define.slots_of(call.callee)[1]).latin1.?;
    const log = try node_shared.state_get(rt, state, "log");
    const server = try node_shared.state_get(rt, state, "serverHandle");
    const client = try node_shared.state_get(rt, state, "clientHandle");
    const prefix: []const u8 = if (call.this == server) "server:" else if (call.this == client) "client:" else "stream:";
    try push_label(rt, log, prefix, name);
    for (call.arguments) |held| {
        _ = try node_shared.array_push(rt, log, try shown(rt, held));
    }
    if (std.mem.eql(u8, name, "onSessionHeaders") and call.this == server) {
        const stream = call.arguments[0];
        try node_shared.set_property(rt, stream, "onread", node_shared.make_plain_function(rt, noop, "", 0, state));
        _ = try node_shared.call_method(rt, stream, "rstStream", &.{number(8)});
    }
    if (std.mem.eql(u8, name, "onStreamClose") and call.this != server and call.this != client and call.arguments[1] == true_value) {
        const h2 = try node_shared.state_get(rt, state, "h2");
        const callback = node_shared.make_plain_function(rt, frames_ping_ack, "", 3, state);
        _ = try node_shared.call_method(rt, client, "ping", &.{ try make_buffer(rt, h2, "12345678"), callback });
    }
    if (std.mem.eql(u8, name, "onGoawayData")) {
        try node_shared.set_property(rt, client, "ondone", node_shared.make_plain_function(rt, frames_done, "", 0, state));
        _ = try node_shared.call_method(rt, client, "destroy", &.{ number(0), false_value });
    }
    return undefined_value;
}

//
// The client's ping callback: logs the ACK, then has the server send ALTSVC, ORIGIN and a
// GOAWAY with opaque data.
//
fn frames_ping_ack(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "pingAck"));
    _ = try node_shared.array_push(rt, log, call.arguments[0]);
    const kind: []const u8 = if (value_module.is_number(call.arguments[1])) "number" else "other";
    _ = try node_shared.array_push(rt, log, text(rt, kind));
    _ = try node_shared.array_push(rt, log, try shown(rt, call.arguments[2]));
    const server = try node_shared.state_get(rt, state, "serverHandle");
    const h2 = try node_shared.state_get(rt, state, "h2");
    _ = try node_shared.call_method(rt, server, "altsvc", &.{ number(0), text(rt, "https://example.com"), text(rt, "h2=\":8000\"") });
    _ = try node_shared.call_method(rt, server, "origin", &.{ string.string_from_latin1(rt, "https://a.example\x00https://b.example\x00"), number(2) });
    _ = try node_shared.call_method(rt, server, "goaway", &.{ number(0), number(0), try make_buffer(rt, h2, "bye") });
    return undefined_value;
}

//
// The client's ondone in the frames test: closes both sockets and the server.
//
fn frames_done(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "client:ondone"));
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "clientSocket"), "destroy", &.{});
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "serverSocket"), "destroy", &.{});
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "server"), "close", &.{});
    return undefined_value;
}

//
// Sets bits of a session's fields bitfield, as core.js does when listeners are added.
//
fn set_bits(rt: *Runtime, handle: Value, bits: u8) Thrown!void {
    const fields = try prop(rt, handle, "fields");
    const bytes = try node_buffer.bytes_argument(rt, fields);
    bytes[0] |= bits;
}

fn frames_connection(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = call.arguments[0];
    node_shared.state_set(rt, state, "serverSocket", socket);
    const handle = try setup_handle(rt, state, socket, 0);
    node_shared.state_set(rt, state, "serverHandle", handle);
    // A 'ping' listener.
    try set_bits(rt, handle, 1 << 2);
    return undefined_value;
}

fn frames_connect(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = try node_shared.state_get(rt, state, "clientSocket");
    const handle = try setup_handle(rt, state, socket, 1);
    node_shared.state_set(rt, state, "clientHandle", handle);
    // 'altsvc' and 'remoteSettings' listeners.
    try set_bits(rt, handle, (1 << 3) | (1 << 0));
    const headers = header_pair(rt, &.{
        .{ ":method", "GET" }, .{ ":path", "/x" }, .{ ":scheme", "http" }, .{ ":authority", "localhost" },
    });
    const stream = try node_shared.call_method(rt, handle, "request", &.{ headers, number(1), number(0), number(16), false_value });
    try node_shared.set_property(rt, stream, "onread", node_shared.make_plain_function(rt, noop, "", 0, state));
    return undefined_value;
}

fn frames_listening(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const net = try node_shared.state_get(rt, state, "net");
    const listener = node_shared.make_plain_function(rt, frames_connect, "", 0, state);
    const socket = try function.call(rt, try prop(rt, net, "connect"), undefined_value, &.{ try prop(rt, address, "port"), text(rt, "127.0.0.1"), listener });
    node_shared.state_set(rt, state, "clientSocket", socket);
    return undefined_value;
}

test "pings, RST_STREAM, ALTSVC, ORIGIN and GOAWAY data reach JavaScript as node passes them" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = harness.state;
    node_shared.state_set(rt, state, "serverHandle", undefined_value);
    node_shared.state_set(rt, state, "clientHandle", undefined_value);
    var callbacks: [callback_names.len]Value = undefined;
    for (callback_names, 0..) |name, index| {
        const made = node_shared.make_plain_function(rt, frames_callback, name, 0, state);
        define.slots_of(made)[1] = text(rt, name);
        callbacks[index] = made;
    }
    _ = harness.call(harness.binding(), "setCallbackFunctions", &callbacks);
    const net = try node_shared.state_get(rt, state, "net");
    const listener = node_shared.make_plain_function(rt, frames_connection, "", 1, state);
    const server = try function.call(rt, try prop(rt, net, "createServer"), undefined_value, &.{listener});
    node_shared.state_set(rt, state, "server", server);
    const listening = node_shared.make_plain_function(rt, frames_listening, "", 0, state);
    _ = harness.call(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), listening });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    // What node v26.15.0 logs for the same exchange (with arrays in its JSON form).
    const expected = "[client:onSettings,server:onSessionHeaders,object,1,0,5,[:method,GET,:path,/x,:scheme,http,:authority,localhost],[]," ++
        "settingsAck,true,stream:onStreamClose,8,false,settingsAck,true,stream:onStreamClose,8,true," ++
        "server:onPing,buf:3132333435363738,pingAck,true,number,buf:3132333435363738," ++
        "client:onAltSvc,0,https://example.com,h2=\":8000\"," ++
        "client:onOrigin,[https://a.example,https://b.example]," ++
        "client:onGoawayData,0,1,buf:627965,client:ondone]";
    // node on macOS: kqueue reports the server's socket, with the client's request, before
    // the client's socket, with the server's SETTINGS, as net.zig's kqueue order explains.
    const expected_macos = "[server:onSessionHeaders,object,1,0,5,[:method,GET,:path,/x,:scheme,http,:authority,localhost],[],client:onSettings," ++
        "settingsAck,true,stream:onStreamClose,8,false,settingsAck,true,stream:onStreamClose,8,true," ++
        "server:onPing,buf:3132333435363738,pingAck,true,number,buf:3132333435363738," ++
        "client:onAltSvc,0,https://example.com,h2=\":8000\"," ++
        "client:onOrigin,[https://a.example,https://b.example]," ++
        "client:onGoawayData,0,1,buf:627965,client:ondone]";
    if (builtin.os.tag == .macos) {
        if (!std.mem.eql(u8, expected_macos, logged)) {
            std.debug.print("expected:\n{s}\ngot:\n{s}\n", .{ expected_macos, logged });
            return error.TestExpectedEqual;
        }
        return;
    }
    if (!std.mem.eql(u8, expected, logged)) {
        std.debug.print("expected:\n{s}\ngot:\n{s}\n", .{ expected, logged });
        return error.TestExpectedEqual;
    }
}

//
// The recorder of the push test: on the server's request, sends informational headers,
// a push promise with its response, and a response asking for trailers; sends the
// trailers when asked.
//
fn push_callback(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = string.units_of(rt, define.slots_of(call.callee)[1]).latin1.?;
    const log = try node_shared.state_get(rt, state, "log");
    const server = try node_shared.state_get(rt, state, "serverHandle");
    const client = try node_shared.state_get(rt, state, "clientHandle");
    const h2 = try node_shared.state_get(rt, state, "h2");
    const prefix: []const u8 = if (call.this == server) "server:" else if (call.this == client) "client:" else "stream:";
    try push_label(rt, log, prefix, name);
    for (call.arguments) |held| {
        _ = try node_shared.array_push(rt, log, try shown(rt, held));
    }
    if (std.mem.eql(u8, name, "onSessionHeaders")) {
        const stream = call.arguments[0];
        try node_shared.set_property(rt, stream, "onread", node_shared.make_plain_function(rt, push_read, "", 1, state));
        if (call.this == server) {
            const shutdown_wrap = try node_shared.state_get(rt, h2, "ShutdownWrap");
            _ = try node_shared.array_push(rt, log, text(rt, "info"));
            _ = try node_shared.array_push(rt, log, try node_shared.call_method(rt, stream, "info", &.{header_pair(rt, &.{ .{ ":status", "103" }, .{ "link", "</a>" } })}));
            const pushed = try node_shared.call_method(rt, stream, "pushPromise", &.{ header_pair(rt, &.{
                .{ ":method", "GET" }, .{ ":path", "/p" }, .{ ":scheme", "http" }, .{ ":authority", "localhost" },
            }), number(0) });
            _ = try node_shared.array_push(rt, log, text(rt, "pushed"));
            _ = try node_shared.array_push(rt, log, text(rt, if (value_module.is_object(pushed)) "object" else "other"));
            _ = try node_shared.array_push(rt, log, try node_shared.call_method(rt, pushed, "id", &.{}));
            _ = try node_shared.array_push(rt, log, text(rt, "pushRespond"));
            _ = try node_shared.array_push(rt, log, try node_shared.call_method(rt, pushed, "respond", &.{ header_pair(rt, &.{.{ ":status", "200" }}), number(0) }));
            _ = try node_shared.call_method(rt, pushed, "writeLatin1String", &.{ null_value, text(rt, "pp") });
            _ = try node_shared.call_method(rt, pushed, "shutdown", &.{try function.construct(rt, shutdown_wrap, &.{}, shutdown_wrap)});
            _ = try node_shared.array_push(rt, log, text(rt, "respond"));
            _ = try node_shared.array_push(rt, log, try node_shared.call_method(rt, stream, "respond", &.{ header_pair(rt, &.{.{ ":status", "200" }}), number(2) }));
            _ = try node_shared.call_method(rt, stream, "writeLatin1String", &.{ null_value, text(rt, "body") });
            _ = try node_shared.call_method(rt, stream, "shutdown", &.{try function.construct(rt, shutdown_wrap, &.{}, shutdown_wrap)});
        }
    }
    if (std.mem.eql(u8, name, "onStreamTrailers")) {
        _ = try node_shared.array_push(rt, log, text(rt, "trailers"));
        _ = try node_shared.array_push(rt, log, try node_shared.call_method(rt, call.this, "trailers", &.{header_pair(rt, &.{.{ "x-t", "1" }})}));
    }
    return undefined_value;
}

//
// A stream's onread in the push test: logs the bytes or the end, and at the first end
// destroys the client.
//
fn push_read(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const h2 = try node_shared.state_get(rt, state, "h2");
    const nread = stream_base_slot(rt, h2, 0);
    if (nread > 0) {
        const offset: usize = @intFromFloat(stream_base_slot(rt, h2, 1));
        const bytes = try node_buffer.bytes_argument(rt, call.arguments[0]);
        var label: std.ArrayList(u8) = .empty;
        defer label.deinit(testing.allocator);
        label.appendSlice(testing.allocator, "read:") catch unreachable;
        label.appendSlice(testing.allocator, bytes[offset..][0..@intFromFloat(nread)]) catch unreachable;
        _ = try node_shared.array_push(rt, log, string.string_from_latin1(rt, label.items));
        return undefined_value;
    }
    _ = try node_shared.array_push(rt, log, text(rt, "eof"));
    _ = try node_shared.array_push(rt, log, number(nread));
    const client = try node_shared.state_get(rt, state, "clientHandle");
    if (try node_shared.state_get(rt, state, "ended") != true_value) {
        node_shared.state_set(rt, state, "ended", true_value);
        try node_shared.set_property(rt, client, "ondone", node_shared.make_plain_function(rt, frames_done, "", 0, state));
        _ = try node_shared.call_method(rt, client, "destroy", &.{ number(0), false_value });
    }
    return undefined_value;
}

fn push_connect(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = try node_shared.state_get(rt, state, "clientSocket");
    const handle = try setup_handle(rt, state, socket, 1);
    node_shared.state_set(rt, state, "clientHandle", handle);
    const headers = header_pair(rt, &.{
        .{ ":method", "GET" }, .{ ":path", "/x" }, .{ ":scheme", "http" }, .{ ":authority", "localhost" },
    });
    const stream = try node_shared.call_method(rt, handle, "request", &.{ headers, number(1), number(0), number(16), false_value });
    try node_shared.set_property(rt, stream, "onread", node_shared.make_plain_function(rt, push_read, "", 1, state));
    return undefined_value;
}

fn push_connection(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = call.arguments[0];
    node_shared.state_set(rt, state, "serverSocket", socket);
    node_shared.state_set(rt, state, "serverHandle", try setup_handle(rt, state, socket, 0));
    return undefined_value;
}

fn push_listening(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const net = try node_shared.state_get(rt, state, "net");
    const listener = node_shared.make_plain_function(rt, push_connect, "", 0, state);
    const socket = try function.call(rt, try prop(rt, net, "connect"), undefined_value, &.{ try prop(rt, address, "port"), text(rt, "127.0.0.1"), listener });
    node_shared.state_set(rt, state, "clientSocket", socket);
    return undefined_value;
}

test "informational headers, a push promise and trailers reach the client as node gives them" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = harness.state;
    node_shared.state_set(rt, state, "serverHandle", undefined_value);
    node_shared.state_set(rt, state, "clientHandle", undefined_value);
    node_shared.state_set(rt, state, "ended", false_value);
    var callbacks: [callback_names.len]Value = undefined;
    for (callback_names, 0..) |name, index| {
        const made = node_shared.make_plain_function(rt, push_callback, name, 0, state);
        define.slots_of(made)[1] = text(rt, name);
        callbacks[index] = made;
    }
    _ = harness.call(harness.binding(), "setCallbackFunctions", &callbacks);
    const net = try node_shared.state_get(rt, state, "net");
    const listener = node_shared.make_plain_function(rt, push_connection, "", 1, state);
    const server = try function.call(rt, try prop(rt, net, "createServer"), undefined_value, &.{listener});
    node_shared.state_set(rt, state, "server", server);
    const listening = node_shared.make_plain_function(rt, push_listening, "", 0, state);
    _ = harness.call(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), listening });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    // What node v26.15.0 logs for the same exchange (with arrays in its JSON form).
    const expected = "[server:onSessionHeaders,object,1,0,5,[:method,GET,:path,/x,:scheme,http,:authority,localhost],[]," ++
        "info,0,pushed,object,2,pushRespond,0,respond,0,settingsAck,true," ++
        "stream:onStreamTrailers,trailers,0,stream:onStreamClose,0,false,stream:onStreamClose,0,false,settingsAck,true," ++
        "client:onSessionHeaders,object,1,1,4,[:status,103,link,</a>],[]," ++
        "client:onSessionHeaders,object,2,0,4,[:method,GET,:path,/p,:scheme,http,:authority,localhost],[]," ++
        "client:onSessionHeaders,object,1,3,4,[:status,200],[]," ++
        "client:onSessionHeaders,object,2,2,4,[:status,200],[],read:body," ++
        "client:onSessionHeaders,object,1,3,5,[x-t,1],[],stream:onStreamClose,0,false," ++
        "read:pp,eof,-4095,stream:onStreamClose,0,false,client:ondone]";
    // node on macOS: kqueue reports the client's socket, with the server's frames, before
    // the server's socket, so the client's second SETTINGS acknowledgement is still unread
    // when the session ends, as net.zig's kqueue order explains.
    const expected_macos = "[server:onSessionHeaders,object,1,0,5,[:method,GET,:path,/x,:scheme,http,:authority,localhost],[]," ++
        "info,0,pushed,object,2,pushRespond,0,respond,0," ++
        "stream:onStreamTrailers,trailers,0,stream:onStreamClose,0,false,stream:onStreamClose,0,false,settingsAck,true," ++
        "client:onSessionHeaders,object,1,1,4,[:status,103,link,</a>],[]," ++
        "client:onSessionHeaders,object,2,0,4,[:method,GET,:path,/p,:scheme,http,:authority,localhost],[]," ++
        "client:onSessionHeaders,object,1,3,4,[:status,200],[]," ++
        "client:onSessionHeaders,object,2,2,4,[:status,200],[],read:body," ++
        "client:onSessionHeaders,object,1,3,5,[x-t,1],[],stream:onStreamClose,0,false," ++
        "read:pp,eof,-4095,stream:onStreamClose,0,false,client:ondone]";
    if (builtin.os.tag == .macos) {
        if (!std.mem.eql(u8, expected_macos, logged)) {
            std.debug.print("expected:\n{s}\ngot:\n{s}\n", .{ expected_macos, logged });
            return error.TestExpectedEqual;
        }
        return;
    }
    if (!std.mem.eql(u8, expected, logged)) {
        std.debug.print("expected:\n{s}\ngot:\n{s}\n", .{ expected, logged });
        return error.TestExpectedEqual;
    }
}
