//
// Tests node-http2-compat.zig. The core of node:http2 (sessions and streams) is not
// there to test against, so each test builds the state record setup_compat reads by
// hand: the coded errors, validators, Stream and Readable from a runtime with every
// native module evaluated, stand-ins for what setup_util gives (the symbols, a
// constants object, getAuthority, assertValidPseudoHeader, checkIsHttpToken and
// validateLinkHeaderValue), and a process whose emitWarning is recorded. The request
// and response are driven over a fake server stream: an EventEmitter whose respond,
// additionalHeaders, write, end, pushStream and other methods push what they were
// given onto a log. The expected values are node v26.15.0's, read with
// `node --expose-internals` from internal/http2/compat over the same fake stream.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_compat = @import("node-http2-compat.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The coded errors compat.js throws, read from node:internal/errors' codes.
//
const error_names = [_][]const u8{
    "ERR_HTTP2_HEADERS_SENT",           "ERR_HTTP2_INFO_STATUS_NOT_ALLOWED",
    "ERR_HTTP2_INVALID_HEADER_VALUE",   "ERR_HTTP2_INVALID_STREAM",
    "ERR_HTTP2_NO_SOCKET_MANIPULATION", "ERR_HTTP2_PSEUDOHEADER_NOT_ALLOWED",
    "ERR_HTTP2_STATUS_INVALID",         "ERR_INVALID_ARG_VALUE",
    "ERR_INVALID_HTTP_TOKEN",           "ERR_STREAM_WRITE_AFTER_END",
    "ERR_INVALID_ARG_TYPE",
};

//
// A runtime with every native module evaluated, the state setup_compat ran on, and the
// log the fakes push onto.
//
const Harness = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    rt: *Runtime,
    state: Value,
    log: Value,

    fn init(self: *Harness) !void {
        self.host.init();
        self.rt = self.host.rt;
        try self.modules.init(self.rt);
        const rt = self.rt;
        const state = node_shared.make_state(rt);
        self.state = state;
        self.log = node_shared.make_array(rt);
        node_shared.state_set(rt, state, "log", self.log);
        const codes = self.modules.export_of("node:internal/errors", "codes");
        for (error_names) |name| {
            node_shared.state_set(rt, state, name, try prop(rt, codes, name));
        }
        for ([_][]const u8{ "validateString", "validateFunction", "validateObject" }) |name| {
            node_shared.state_set(rt, state, name, self.modules.export_of("node:internal/errors", name));
        }
        node_shared.state_set(rt, state, "Stream", self.modules.export_of("node:stream", "default"));
        node_shared.state_set(rt, state, "Readable", self.modules.export_of("node:stream", "Readable"));
        node_shared.state_set(rt, state, "EventEmitter", self.modules.export_of("node:events", "EventEmitter"));
        const real_process = self.modules.export_of("node:internal/globals/process", "default");
        const process = object.create_plain_object(rt);
        try node_shared.set_property(rt, process, "nextTick", try prop(rt, real_process, "nextTick"));
        try node_shared.set_property(rt, process, "emitWarning", recorder(rt, state, "emitWarning"));
        node_shared.state_set(rt, state, "process", process);
        const constants = object.create_plain_object(rt);
        const texts = [_][2][]const u8{
            .{ "HTTP2_HEADER_AUTHORITY", ":authority" }, .{ "HTTP2_HEADER_CONNECTION", "connection" },
            .{ "HTTP2_HEADER_METHOD", ":method" },       .{ "HTTP2_HEADER_PATH", ":path" },
            .{ "HTTP2_HEADER_SCHEME", ":scheme" },       .{ "HTTP2_HEADER_STATUS", ":status" },
        };
        for (texts) |pair| {
            try node_shared.set_property(rt, constants, pair[0], text(rt, pair[1]));
        }
        const numbers = [_]struct { name: []const u8, value: f64 }{
            .{ .name = "HTTP_STATUS_CONTINUE", .value = 100 },
            .{ .name = "HTTP_STATUS_EARLY_HINTS", .value = 103 },
            .{ .name = "HTTP_STATUS_EXPECTATION_FAILED", .value = 417 },
            .{ .name = "HTTP_STATUS_METHOD_NOT_ALLOWED", .value = 405 },
            .{ .name = "HTTP_STATUS_OK", .value = 200 },
        };
        for (numbers) |entry| {
            try node_shared.set_property(rt, constants, entry.name, number(entry.value));
        }
        const binding = object.create_plain_object(rt);
        try node_shared.set_property(rt, binding, "constants", constants);
        node_shared.state_set(rt, state, "binding", binding);
        for ([_][]const u8{ "kSocket", "kRequest", "kProxySocket", "kConsumeInbound" }) |name| {
            node_shared.state_set(rt, state, name, symbol.create_symbol(rt, text(rt, name)));
        }
        node_shared.state_set(rt, state, "getAuthority", make(rt, state, get_authority_body, 1));
        node_shared.state_set(rt, state, "assertValidPseudoHeader", recorder(rt, state, "assertValidPseudoHeader"));
        node_shared.state_set(rt, state, "checkIsHttpToken", make(rt, state, check_is_http_token_body, 1));
        node_shared.state_set(rt, state, "validateLinkHeaderValue", make(rt, state, validate_link_body, 1));
        try node_compat.setup_compat(rt, state);
    }

    fn deinit(self: *Harness) void {
        self.modules.deinit(self.rt);
        self.host.deinit();
    }

    fn get(self: *Harness, name: []const u8) Value {
        return node_shared.state_get(self.rt, self.state, name) catch unreachable;
    }

    //
    // Makes a fake server stream: an EventEmitter with recording methods.
    //
    fn stream(self: *Harness) !Value {
        const rt = self.rt;
        const emitter = self.get("EventEmitter");
        const made = try function.construct(rt, emitter, &.{}, emitter);
        try node_shared.set_property(rt, made, "headersSent", false_value);
        try node_shared.set_property(rt, made, "destroyed", false_value);
        try node_shared.set_property(rt, made, "closed", false_value);
        try node_shared.set_property(rt, made, "headRequest", false_value);
        try node_shared.set_property(rt, made, "writable", true_value);
        const names = [_][]const u8{
            "respond", "additionalHeaders", "sendTrailers", "write", "end",    "setTimeout",
            "destroy", "cork",              "uncork",       "pause", "resume", "pushStream",
        };
        for (names) |name| {
            try node_shared.set_property(rt, made, name, recorder(rt, self.state, name));
        }
        try object.set_property(rt, made, self.get("kConsumeInbound"), recorder(rt, self.state, "consume"));
        return made;
    }

    fn call(self: *Harness, target: Value, name: []const u8, arguments: []const Value) test_runtime.Outcome {
        return test_runtime.outcome_of(self.rt, node_shared.call_method(self.rt, target, name, arguments));
    }

    fn construct(self: *Harness, name: []const u8, arguments: []const Value) !Value {
        const constructor = self.get(name);
        return function.construct(self.rt, constructor, arguments, constructor);
    }

    //
    // Returns the name of log entry `index`, and the entry's argument `position`.
    //
    fn entry_name(self: *Harness, index: u64) Value {
        const entry = node_shared.array_at(self.rt, self.log, index) catch unreachable;
        return node_shared.array_at(self.rt, entry, 0) catch unreachable;
    }

    fn entry_argument(self: *Harness, index: u64, position: u64) Value {
        const entry = node_shared.array_at(self.rt, self.log, index) catch unreachable;
        return node_shared.array_at(self.rt, entry, position + 1) catch unreachable;
    }

    fn log_length(self: *Harness) u64 {
        return node_shared.array_length(self.rt, self.log) catch unreachable;
    }

    fn last_name(self: *Harness) Value {
        return self.entry_name(self.log_length() - 1);
    }

    fn run_loop(self: *Harness) !void {
        try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(self.rt));
    }
};

fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Assigns target.name = value and returns the outcome.
//
fn set_outcome(rt: *Runtime, target: Value, name: []const u8, value: Value) test_runtime.Outcome {
    node_shared.set_property(rt, target, name, value) catch {
        return test_runtime.outcome_of(rt, error.Thrown);
    };
    return .{ .value = undefined_value };
}

//
// Reads target.name and returns the outcome.
//
fn get_outcome(rt: *Runtime, target: Value, name: []const u8) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, node_shared.property(rt, target, name));
}

fn number(held: f64) Value {
    return value_module.from_number(held);
}

fn make(rt: *Runtime, state: Value, comptime body: define.NativeBody, length: u32) Value {
    const made = define.create_function(rt, body, text(rt, "fake"), length);
    define.slots_of(made)[0] = state;
    return made;
}

//
// Makes a recorder: a function pushing [name, ...arguments] onto the log. A respond
// recorder also marks its stream's headers sent, a write recorder returns true, and a
// pushStream recorder calls its callback with a new fake stream.
//
fn recorder(rt: *Runtime, state: Value, name: []const u8) Value {
    const made = make(rt, state, record_body, 0);
    define.slots_of(made)[1] = text(rt, name);
    return made;
}

fn record_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = define.slots_of(call.callee)[1];
    const log = try node_shared.state_get(rt, state, "log");
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, name);
    for (call.arguments) |held| {
        _ = try node_shared.array_push(rt, entry, held);
    }
    _ = try node_shared.array_push(rt, log, entry);
    if (string.equals_latin1(rt, name, "respond")) {
        try node_shared.set_property(rt, call.this, "headersSent", true_value);
    }
    if (string.equals_latin1(rt, name, "write")) {
        return true_value;
    }
    if (string.equals_latin1(rt, name, "pushStream")) {
        const pushed = object.create_plain_object(rt);
        try node_shared.set_property(rt, pushed, "pushed", true_value);
        const emitter_class = try node_shared.state_get(rt, state, "EventEmitter");
        const emitter = try function.construct(rt, emitter_class, &.{}, emitter_class);
        try node_shared.set_property(rt, emitter, "pushed", true_value);
        _ = try function.call(rt, define.argument(call, 2), undefined_value, &.{ null_value, emitter });
    }
    return undefined_value;
}

fn get_authority_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, define.argument(call, 0), ":authority");
}

//
// A stand-in for checkIsHttpToken: whether every character is a token character.
//
fn check_is_http_token_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const given = define.argument(call, 0);
    if (!value_module.is_string(given)) {
        return false_value;
    }
    const bytes = string.units_of(rt, given).latin1 orelse return false_value;
    for (bytes) |byte| {
        const token = std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) != null;
        if (!token) {
            return false_value;
        }
    }
    return value_module.from_boolean(bytes.len > 0);
}

//
// A stand-in for validateLinkHeaderValue: the string given, or ''.
//
fn validate_link_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const given = define.argument(call, 0);
    if (value_module.is_string(given)) {
        return given;
    }
    return text(rt, "");
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    if (!string.equals_latin1(rt, value, expected)) {
        const units = string.units_of(rt, value);
        if (units.latin1) |bytes| {
            std.debug.print("expected '{s}', got '{s}'\n", .{ expected, bytes });
        }
        return error.TestExpectedEqual;
    }
}

//
// Checks an outcome threw an error with `code` and `message`.
//
fn expect_thrown(rt: *Runtime, outcome: test_runtime.Outcome, code: []const u8, message: []const u8) !void {
    if (outcome != .thrown) {
        std.debug.print("expected {s} to be thrown\n", .{code});
        return error.TestExpectedEqual;
    }
    try expect_text(rt, try prop(rt, outcome.thrown, "code"), code);
    try expect_text(rt, try prop(rt, outcome.thrown, "message"), message);
}

fn headers_of(rt: *Runtime, pairs: []const [2][]const u8) !Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        try node_shared.set_property(rt, made, pair[0], text(rt, pair[1]));
    }
    return made;
}

test "the classes and onServerStream hold node's form" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const request_class = harness.get("Http2ServerRequest");
    const response_class = harness.get("Http2ServerResponse");
    const on_server_stream = harness.get("onServerStream");
    try expect_text(rt, try prop(rt, request_class, "name"), "Http2ServerRequest");
    try testing.expectEqual(number(4), try prop(rt, request_class, "length"));
    try testing.expectEqual(number(2), try prop(rt, response_class, "length"));
    try testing.expectEqual(number(6), try prop(rt, on_server_stream, "length"));
    try expect_text(rt, try prop(rt, on_server_stream, "name"), "onServerStream");
    try testing.expectEqual(harness.get("Readable"), try object.get_prototype_of(rt, request_class));
    try testing.expectEqual(harness.get("Stream"), try object.get_prototype_of(rt, response_class));
    // The response prototype's keys, in node's order.
    const expected = [_][]const u8{
        "constructor",        "_header",          "writableEnded",      "finished",
        "socket",             "connection",       "stream",             "headersSent",
        "sendDate",           "statusCode",       "writableCorked",     "writableHighWaterMark",
        "writableObjectMode", "writableFinished", "writableLength",     "writableNeedDrain",
        "setTrailer",         "addTrailers",      "getHeader",          "getHeaderNames",
        "getHeaders",         "hasHeader",        "removeHeader",       "setHeader",
        "appendHeader",       "statusMessage",    "flushHeaders",       "writeHead",
        "cork",               "uncork",           "write",              "end",
        "destroy",            "setTimeout",       "createPushResponse", "writeInformation",
        "writeContinue",      "writeEarlyHints",
    };
    const prototype = try prop(rt, response_class, "prototype");
    const keys = try object.own_property_keys(rt, prototype);
    const listed = object.keys_of(keys);
    try testing.expectEqual(expected.len + 3, listed.len);
    for (expected, 0..) |name, index| {
        try expect_text(rt, object.key_to_value(rt, listed[index]), name);
    }
    const symbol_names = [_][]const u8{ "[setHeader]", "[appendHeader]", "[begin-send]" };
    const symbol_lengths = [_]f64{ 2, 2, 0 };
    for (symbol_names, 0..) |name, index| {
        const method = try object.get_property(rt, prototype, listed[expected.len + index]);
        try expect_text(rt, try prop(rt, method, "name"), name);
        try testing.expectEqual(number(symbol_lengths[index]), try prop(rt, method, "length"));
    }
    const set_header = try prop(rt, prototype, "setHeader");
    try testing.expectEqual(number(2), try prop(rt, set_header, "length"));
    // Calling a class without new throws.
    const outcome = test_runtime.outcome_of(rt, function.call(rt, request_class, undefined_value, &.{}));
    try testing.expect(outcome == .thrown);
}

test "a request reads its headers and follows the stream's events" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const stream = try harness.stream();
    const headers = try headers_of(rt, &.{
        .{ ":method", "GET" }, .{ ":path", "/x" }, .{ ":authority", "a.b" }, .{ ":scheme", "http" },
    });
    const raw = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, raw, text(rt, "a"));
    const request = try harness.construct("Http2ServerRequest", &.{ stream, headers, undefined_value, raw });
    try testing.expectEqual(request, try object.get_property(rt, stream, harness.get("kRequest")));
    try testing.expectEqual(null_value, try object.get_property(rt, stream, harness.get("kProxySocket")));
    try expect_text(rt, try prop(rt, request, "method"), "GET");
    try expect_text(rt, try prop(rt, request, "url"), "/x");
    try expect_text(rt, try prop(rt, request, "authority"), "a.b");
    try expect_text(rt, try prop(rt, request, "scheme"), "http");
    try expect_text(rt, try prop(rt, request, "httpVersion"), "2.0");
    try testing.expectEqual(number(2), try prop(rt, request, "httpVersionMajor"));
    try testing.expectEqual(number(0), try prop(rt, request, "httpVersionMinor"));
    try testing.expectEqual(headers, try prop(rt, request, "headers"));
    try testing.expectEqual(raw, try prop(rt, request, "rawHeaders"));
    try testing.expectEqual(stream, try prop(rt, request, "stream"));
    try testing.expectEqual(false_value, try prop(rt, request, "aborted"));
    try testing.expectEqual(false_value, try prop(rt, request, "complete"));
    // The method setter's checks.
    const blank = set_outcome(rt, request, "method", text(rt, " "));
    try expect_thrown(rt, blank, "ERR_INVALID_ARG_VALUE", "The argument 'method' is invalid. Received ' '");
    const typed = set_outcome(rt, request, "method", number(5));
    try expect_thrown(
        rt,
        typed,
        "ERR_INVALID_ARG_TYPE",
        "The \"method\" argument must be of type string. Received type number (5)",
    );
    try node_shared.set_property(rt, request, "method", text(rt, "POST"));
    try expect_text(rt, try prop(rt, headers, ":method"), "POST");
    try node_shared.set_property(rt, request, "url", text(rt, "/y"));
    try expect_text(rt, try prop(rt, headers, ":path"), "/y");
    // Trailers from the stream.
    const trailers = try headers_of(rt, &.{.{ "x-t", "1" }});
    const raw_trailers = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, raw_trailers, text(rt, "x-t"));
    _ = try node_shared.array_push(rt, raw_trailers, text(rt, "1"));
    _ = harness.call(stream, "emit", &.{ text(rt, "trailers"), trailers, number(0), raw_trailers });
    try expect_text(rt, try prop(rt, try prop(rt, request, "trailers"), "x-t"), "1");
    try testing.expectEqual(number(2), try prop(rt, try prop(rt, request, "rawTrailers"), "length"));
    // 'aborted' on the stream marks the request aborted and is emitted on it.
    _ = harness.call(request, "on", &.{ text(rt, "aborted"), recorder(rt, harness.state, "request aborted") });
    _ = harness.call(request, "on", &.{ text(rt, "close"), recorder(rt, harness.state, "request close") });
    _ = harness.call(stream, "emit", &.{text(rt, "aborted")});
    try testing.expectEqual(true_value, try prop(rt, request, "aborted"));
    try testing.expectEqual(true_value, try prop(rt, request, "complete"));
    try expect_text(rt, harness.last_name(), "request aborted");
    // setTimeout passes through while open and returns the request.
    const timeout_outcome = harness.call(request, "setTimeout", &.{number(5)});
    try testing.expectEqual(request, timeout_outcome.value);
    try expect_text(rt, harness.last_name(), "setTimeout");
    // 'close' on the stream closes the request, drops the stream's references and emits
    // the request's 'close', whose listener lets the stream take more inbound data.
    _ = harness.call(stream, "emit", &.{text(rt, "close")});
    try testing.expectEqual(undefined_value, try object.get_property(rt, stream, harness.get("kRequest")));
    var saw_close = false;
    var saw_consume = false;
    var index: u64 = 0;
    while (index < harness.log_length()) : (index += 1) {
        const name = harness.entry_name(index);
        if (string.equals_latin1(rt, name, "request close")) saw_close = true;
        if (string.equals_latin1(rt, name, "consume")) saw_consume = true;
    }
    try testing.expect(saw_close);
    try testing.expect(saw_consume);
    // A closed request no longer passes setTimeout on.
    const before = harness.log_length();
    _ = harness.call(request, "setTimeout", &.{number(5)});
    var after_index = before;
    while (after_index < harness.log_length()) : (after_index += 1) {
        try testing.expect(!string.equals_latin1(rt, harness.entry_name(after_index), "setTimeout"));
    }
    try harness.run_loop();
}

test "a response checks and keeps its headers" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const stream = try harness.stream();
    const response = try harness.construct("Http2ServerResponse", &.{stream});
    try testing.expectEqual(response, try object.get_property(rt, stream, harness.get("compat.kResponse")));
    try testing.expectEqual(true_value, try prop(rt, response, "writable"));
    try testing.expectEqual(undefined_value, try prop(rt, response, "req"));
    try testing.expectEqual(number(200), try prop(rt, response, "statusCode"));
    try testing.expectEqual(true_value, try prop(rt, response, "sendDate"));
    try testing.expectEqual(false_value, try prop(rt, response, "headersSent"));
    try expect_thrown(rt, harness.call(response, "setHeader", &.{ text(rt, ":status"), number(1) }), "ERR_HTTP2_PSEUDOHEADER_NOT_ALLOWED", "Cannot set HTTP/2 pseudo-headers");
    try expect_thrown(rt, harness.call(response, "setHeader", &.{ text(rt, "x"), undefined_value }), "ERR_HTTP2_INVALID_HEADER_VALUE", "Invalid value \"undefined\" for header \"x\"");
    try expect_thrown(rt, harness.call(response, "setHeader", &.{ text(rt, "a b"), number(1) }), "ERR_INVALID_HTTP_TOKEN", "Header name must be a valid HTTP token [\"a b\"]");
    try expect_thrown(rt, harness.call(response, "setHeader", &.{ number(5), number(1) }), "ERR_INVALID_ARG_TYPE", "The \"name\" argument must be of type string. Received type number (5)");
    const informational = set_outcome(rt, response, "statusCode", number(150));
    try expect_thrown(rt, informational, "ERR_HTTP2_INFO_STATUS_NOT_ALLOWED", "Informational status codes cannot be used");
    const too_big = set_outcome(rt, response, "statusCode", number(700));
    try expect_thrown(rt, too_big, "ERR_HTTP2_STATUS_INVALID", "Invalid status code: 700");
    try expect_thrown(rt, harness.call(response, "writeInformation", &.{number(101)}), "ERR_HTTP2_STATUS_INVALID", "Invalid status code: 101");
    try expect_thrown(rt, harness.call(response, "writeInformation", &.{text(rt, "a")}), "ERR_HTTP2_STATUS_INVALID", "Invalid status code: a");
    const odd = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, odd, text(rt, "a"));
    try expect_thrown(rt, harness.call(response, "writeHead", &.{ number(200), odd }), "ERR_INVALID_ARG_VALUE", "The argument 'headers' is invalid. Received [ 'a' ]");
    // setHeader, appendHeader and the readers.
    _ = harness.call(response, "setHeader", &.{ text(rt, "X-A"), text(rt, "one") });
    const more = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, more, text(rt, "two"));
    _ = try node_shared.array_push(rt, more, text(rt, "three"));
    _ = harness.call(response, "appendHeader", &.{ text(rt, "x-a"), more });
    const values = harness.call(response, "getHeader", &.{text(rt, "X-A ")}).value;
    try testing.expectEqual(number(3), try prop(rt, values, "length"));
    try expect_text(rt, try node_shared.array_at(rt, values, 2), "three");
    try testing.expectEqual(true_value, harness.call(response, "hasHeader", &.{text(rt, "x-A")}).value);
    try testing.expectEqual(false_value, harness.call(response, "hasHeader", &.{text(rt, "x-b")}).value);
    const names = harness.call(response, "getHeaderNames", &.{}).value;
    try testing.expectEqual(number(1), try prop(rt, names, "length"));
    try expect_text(rt, try node_shared.array_at(rt, names, 0), "x-a");
    const copy = harness.call(response, "getHeaders", &.{}).value;
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, copy));
    try testing.expectEqual(values, try prop(rt, copy, "x-a"));
    // A name that is not a token destroys the response, and is still set.
    _ = harness.call(response, "setHeader", &.{ text(rt, "x@y"), text(rt, "1") });
    try expect_text(rt, harness.last_name(), "destroy");
    try expect_text(rt, try prop(rt, harness.entry_argument(harness.log_length() - 1, 0), "code"), "ERR_INVALID_HTTP_TOKEN");
    try testing.expectEqual(true_value, harness.call(response, "hasHeader", &.{text(rt, "x@y")}).value);
    _ = harness.call(response, "removeHeader", &.{text(rt, "x@y")});
    try testing.expectEqual(false_value, harness.call(response, "hasHeader", &.{text(rt, "x@y")}).value);
    _ = harness.call(response, "removeHeader", &.{text(rt, "Date")});
    try testing.expectEqual(false_value, try prop(rt, response, "sendDate"));
    try node_shared.set_property(rt, response, "sendDate", number(1));
    try testing.expectEqual(true_value, try prop(rt, response, "sendDate"));
    // Trailers.
    _ = harness.call(response, "setTrailer", &.{ text(rt, " X-T "), text(rt, "v") });
    const trailers = try object.get_property(rt, response, harness.get("compat.kTrailers"));
    try expect_text(rt, try prop(rt, trailers, "x-t"), "v");
    try testing.expect(harness.call(response, "addTrailers", &.{null_value}) == .thrown);
    // A connection header other than 'trailers' warns once and is dropped.
    _ = harness.call(response, "setHeader", &.{ text(rt, "Connection"), text(rt, "close") });
    _ = harness.call(response, "setHeader", &.{ text(rt, "connection"), text(rt, "close") });
    try testing.expectEqual(false_value, harness.call(response, "hasHeader", &.{text(rt, "connection")}).value);
    var warnings: u64 = 0;
    var index: u64 = 0;
    while (index < harness.log_length()) : (index += 1) {
        if (string.equals_latin1(rt, harness.entry_name(index), "emitWarning")) {
            warnings += 1;
            try expect_text(
                rt,
                harness.entry_argument(index, 0),
                "The provided connection header is not valid, the value will be dropped from the header and will never be in use.",
            );
            try expect_text(rt, harness.entry_argument(index, 1), "UnsupportedWarning");
        }
    }
    try testing.expectEqual(@as(u64, 1), warnings);
    // statusMessage warns once and reads ''.
    try expect_text(rt, try prop(rt, response, "statusMessage"), "");
    try expect_text(rt, try prop(rt, response, "statusMessage"), "");
    try node_shared.set_property(rt, response, "statusMessage", text(rt, "x"));
    try expect_text(rt, harness.last_name(), "emitWarning");
    try expect_text(rt, harness.entry_argument(harness.log_length() - 1, 0), "Status message is not supported by HTTP/2 (RFC7540 8.1.2.4)");
    warnings = 0;
    index = 0;
    while (index < harness.log_length()) : (index += 1) {
        if (string.equals_latin1(rt, harness.entry_name(index), "emitWarning")) {
            warnings += 1;
        }
    }
    try testing.expectEqual(@as(u64, 2), warnings);
}

test "a response sends through the stream" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const stream = try harness.stream();
    const response = try harness.construct("Http2ServerResponse", &.{stream});
    // writeContinue sends a 100 through additionalHeaders.
    try testing.expectEqual(true_value, harness.call(response, "writeContinue", &.{}).value);
    try expect_text(rt, harness.last_name(), "additionalHeaders");
    const informational = harness.entry_argument(harness.log_length() - 1, 0);
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, informational));
    try testing.expectEqual(number(100), try prop(rt, informational, ":status"));
    // writeEarlyHints sends a 103 with the Link header, and false without one.
    const hints = try headers_of(rt, &.{ .{ "link", "</a.css>; rel=preload" }, .{ "X-Hint", "h" } });
    try testing.expectEqual(true_value, harness.call(response, "writeEarlyHints", &.{hints}).value);
    const early = harness.entry_argument(harness.log_length() - 1, 0);
    try testing.expectEqual(number(103), try prop(rt, early, ":status"));
    try expect_text(rt, try prop(rt, early, "Link"), "</a.css>; rel=preload");
    try expect_text(rt, try prop(rt, early, "x-hint"), "h");
    const no_link = try headers_of(rt, &.{.{ "x-hint", "h" }});
    try testing.expectEqual(false_value, harness.call(response, "writeEarlyHints", &.{no_link}).value);
    // writeHead sends the headers set and the ones given, with the status.
    _ = harness.call(response, "setHeader", &.{ text(rt, "x-a"), text(rt, "one") });
    const given = object.create_plain_object(rt);
    try node_shared.set_property(rt, given, "x-b", number(2));
    try testing.expectEqual(response, harness.call(response, "writeHead", &.{ number(201), given }).value);
    try expect_text(rt, harness.last_name(), "respond");
    const sent = harness.entry_argument(harness.log_length() - 1, 0);
    try expect_text(rt, try prop(rt, sent, "x-a"), "one");
    try testing.expectEqual(number(2), try prop(rt, sent, "x-b"));
    try testing.expectEqual(number(201), try prop(rt, sent, ":status"));
    const options = harness.entry_argument(harness.log_length() - 1, 1);
    try testing.expectEqual(false_value, try prop(rt, options, "endStream"));
    try testing.expectEqual(true_value, try prop(rt, options, "waitForTrailers"));
    try testing.expectEqual(true_value, try prop(rt, options, "sendDate"));
    try testing.expectEqual(true_value, try prop(rt, response, "headersSent"));
    try testing.expectEqual(true_value, try prop(rt, response, "_header"));
    try expect_thrown(rt, harness.call(response, "writeHead", &.{number(200)}), "ERR_HTTP2_HEADERS_SENT", "Response has already been initiated.");
    try expect_thrown(rt, harness.call(response, "setHeader", &.{ text(rt, "x"), number(1) }), "ERR_HTTP2_HEADERS_SENT", "Response has already been initiated.");
    try testing.expectEqual(false_value, harness.call(response, "writeContinue", &.{}).value);
    // end writes the last chunk and ends the stream; a callback in the encoding's place
    // waits for the stream's 'finish'.
    const end_callback = recorder(rt, harness.state, "end callback");
    try testing.expectEqual(response, harness.call(response, "end", &.{ text(rt, "hi"), end_callback }).value);
    try testing.expectEqual(number(1), harness.call(stream, "listenerCount", &.{text(rt, "finish")}).value);
    try expect_text(rt, harness.entry_name(harness.log_length() - 2), "write");
    try expect_text(rt, harness.entry_argument(harness.log_length() - 2, 0), "hi");
    try expect_text(rt, harness.entry_argument(harness.log_length() - 2, 1), "utf8");
    try expect_text(rt, harness.last_name(), "end");
    try testing.expectEqual(true_value, try prop(rt, response, "writableEnded"));
    try testing.expectEqual(true_value, try prop(rt, response, "finished"));
    // A write after end gives the callback ERR_STREAM_WRITE_AFTER_END and destroys once.
    const callback = recorder(rt, harness.state, "write callback");
    try testing.expectEqual(false_value, harness.call(response, "write", &.{ text(rt, "x"), callback }).value);
    try expect_text(rt, harness.last_name(), "destroy");
    try expect_text(rt, try prop(rt, harness.entry_argument(harness.log_length() - 1, 0), "code"), "ERR_STREAM_WRITE_AFTER_END");
    try testing.expectEqual(false_value, harness.call(response, "write", &.{text(rt, "x")}).value);
    try harness.run_loop();
    try expect_text(rt, harness.last_name(), "write callback");
    // 'close' on the stream closes the response, which emits 'finish' and 'close'.
    _ = harness.call(response, "on", &.{ text(rt, "finish"), recorder(rt, harness.state, "finish") });
    _ = harness.call(response, "on", &.{ text(rt, "close"), recorder(rt, harness.state, "close") });
    _ = harness.call(stream, "emit", &.{text(rt, "close")});
    try expect_text(rt, harness.entry_name(harness.log_length() - 2), "finish");
    try expect_text(rt, harness.last_name(), "close");
    try testing.expectEqual(undefined_value, try prop(rt, response, "socket"));
    try testing.expectEqual(number(0), harness.call(stream, "listenerCount", &.{text(rt, "wantTrailers")}).value);
    // A closed response's createPushResponse passes ERR_HTTP2_INVALID_STREAM on.
    const push_callback = recorder(rt, harness.state, "push callback");
    _ = harness.call(response, "createPushResponse", &.{ object.create_plain_object(rt), push_callback });
    try harness.run_loop();
    try expect_text(rt, harness.last_name(), "push callback");
    try expect_text(rt, try prop(rt, harness.entry_argument(harness.log_length() - 1, 0), "code"), "ERR_HTTP2_INVALID_STREAM");
}

test "createPushResponse and the trailers listener" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const stream = try harness.stream();
    const response = try harness.construct("Http2ServerResponse", &.{stream});
    try expect_thrown(
        rt,
        harness.call(response, "createPushResponse", &.{ object.create_plain_object(rt), number(1) }),
        "ERR_INVALID_ARG_TYPE",
        "The \"callback\" argument must be of type function. Received type number (1)",
    );
    const callback = recorder(rt, harness.state, "push callback");
    _ = harness.call(response, "createPushResponse", &.{ object.create_plain_object(rt), callback });
    try expect_text(rt, harness.last_name(), "push callback");
    try testing.expectEqual(null_value, harness.entry_argument(harness.log_length() - 1, 0));
    const pushed_response = harness.entry_argument(harness.log_length() - 1, 1);
    try testing.expectEqual(try prop(rt, response, "constructor"), try prop(rt, pushed_response, "constructor"));
    try testing.expectEqual(true_value, try prop(rt, try prop(rt, pushed_response, "stream"), "pushed"));
    // 'wantTrailers' sends the response's trailers.
    _ = harness.call(response, "setTrailer", &.{ text(rt, "x-t"), text(rt, "v") });
    _ = harness.call(stream, "emit", &.{text(rt, "wantTrailers")});
    try expect_text(rt, harness.last_name(), "sendTrailers");
    try expect_text(rt, try prop(rt, harness.entry_argument(harness.log_length() - 1, 0), "x-t"), "v");
    // 'drain' and 'timeout' on the stream are emitted on the response.
    _ = harness.call(response, "on", &.{ text(rt, "drain"), recorder(rt, harness.state, "drain") });
    _ = harness.call(stream, "emit", &.{text(rt, "drain")});
    try expect_text(rt, harness.last_name(), "drain");
}

test "the socket proxy forwards to the stream and refuses manipulation" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const stream = try harness.stream();
    const headers = try headers_of(rt, &.{.{ ":method", "GET" }});
    const request = try harness.construct("Http2ServerRequest", &.{ stream, headers, undefined_value, node_shared.make_array(rt) });
    const response = try harness.construct("Http2ServerResponse", &.{stream});
    try testing.expectEqual(request, try prop(rt, response, "req"));
    const socket = try prop(rt, request, "socket");
    try testing.expectEqual(socket, try prop(rt, response, "socket"));
    try testing.expectEqual(socket, try prop(rt, request, "connection"));
    try testing.expectEqual(socket, try prop(rt, response, "connection"));
    const write = get_outcome(rt, socket, "write");
    try expect_thrown(rt, write, "ERR_HTTP2_NO_SOCKET_MANIPULATION", "HTTP/2 sockets should not be directly manipulated (e.g. read and written)");
    const set_pause = set_outcome(rt, socket, "pause", number(1));
    try expect_thrown(rt, set_pause, "ERR_HTTP2_NO_SOCKET_MANIPULATION", "HTTP/2 sockets should not be directly manipulated (e.g. read and written)");
    try testing.expect(object.is_callable(try prop(rt, socket, "on")));
    try testing.expectEqual(true_value, try prop(rt, socket, "writable"));
    try testing.expectEqual(true_value, try prop(rt, socket, "readable"));
    // With no session the proxy forwards to the stream itself.
    try node_shared.set_property(rt, socket, "custom", number(7));
    try testing.expectEqual(number(7), try prop(rt, stream, "custom"));
    try testing.expectEqual(number(7), try prop(rt, socket, "custom"));
    try testing.expect(try object.has_property(rt, socket, define.key_of(rt, "custom")));
    try testing.expectEqual(try object.get_prototype_of(rt, stream), try object.get_prototype_of(rt, socket));
    // With a session it forwards to the session's socket.
    const session = object.create_plain_object(rt);
    const session_socket = object.create_plain_object(rt);
    try node_shared.set_property(rt, session_socket, "remoteAddress", text(rt, "::1"));
    try object.set_property(rt, session, harness.get("kSocket"), session_socket);
    try node_shared.set_property(rt, stream, "session", session);
    try expect_text(rt, try prop(rt, socket, "remoteAddress"), "::1");
    try node_shared.set_property(rt, socket, "other", number(3));
    try testing.expectEqual(number(3), try prop(rt, session_socket, "other"));
    try testing.expectEqual(try object.get_prototype_of(rt, session_socket), try object.get_prototype_of(rt, socket));
    try node_shared.set_property(rt, stream, "destroyed", true_value);
    try testing.expectEqual(false_value, try prop(rt, socket, "readable"));
}

test "onServerStream emits request, connect and the expectations" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const emitter = harness.get("EventEmitter");
    const server = try function.construct(rt, emitter, &.{}, emitter);
    const on_server_stream = harness.get("onServerStream");
    const request_class = harness.get("Http2ServerRequest");
    const response_class = harness.get("Http2ServerResponse");
    _ = harness.call(server, "on", &.{ text(rt, "request"), recorder(rt, harness.state, "request") });
    // A plain request.
    var stream = try harness.stream();
    var headers = try headers_of(rt, &.{.{ ":method", "GET" }});
    _ = try function.call(rt, on_server_stream, server, &.{ request_class, response_class, stream, headers, number(0), node_shared.make_array(rt) });
    try expect_text(rt, harness.last_name(), "request");
    try testing.expectEqual(request_class, try prop(rt, harness.entry_argument(harness.log_length() - 1, 0), "constructor"));
    // CONNECT with no listener answers 405.
    stream = try harness.stream();
    headers = try headers_of(rt, &.{.{ ":method", "CONNECT" }});
    _ = try function.call(rt, on_server_stream, server, &.{ request_class, response_class, stream, headers, number(0), node_shared.make_array(rt) });
    try expect_text(rt, harness.entry_name(harness.log_length() - 2), "respond");
    try testing.expectEqual(number(405), try prop(rt, harness.entry_argument(harness.log_length() - 2, 0), ":status"));
    try testing.expectEqual(true_value, try prop(rt, harness.entry_argument(harness.log_length() - 2, 1), "endStream"));
    try expect_text(rt, harness.last_name(), "end");
    // expect: 100-continue with no checkContinue listener sends 100, then 'request'.
    stream = try harness.stream();
    headers = try headers_of(rt, &.{ .{ ":method", "POST" }, .{ "expect", "100-continue" } });
    _ = try function.call(rt, on_server_stream, server, &.{ request_class, response_class, stream, headers, number(0), node_shared.make_array(rt) });
    try expect_text(rt, harness.entry_name(harness.log_length() - 2), "additionalHeaders");
    try expect_text(rt, harness.last_name(), "request");
    // Another expectation with no checkExpectation listener answers 417.
    stream = try harness.stream();
    headers = try headers_of(rt, &.{ .{ ":method", "POST" }, .{ "expect", "other" } });
    _ = try function.call(rt, on_server_stream, server, &.{ request_class, response_class, stream, headers, number(0), node_shared.make_array(rt) });
    try testing.expectEqual(number(417), try prop(rt, harness.entry_argument(harness.log_length() - 2, 0), ":status"));
    // With a checkExpectation listener it is emitted instead.
    _ = harness.call(server, "on", &.{ text(rt, "checkExpectation"), recorder(rt, harness.state, "checkExpectation") });
    stream = try harness.stream();
    _ = try function.call(rt, on_server_stream, server, &.{ request_class, response_class, stream, headers, number(0), node_shared.make_array(rt) });
    try expect_text(rt, harness.last_name(), "checkExpectation");
    try harness.run_loop();
}
