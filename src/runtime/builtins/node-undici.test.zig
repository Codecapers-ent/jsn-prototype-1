//
// Tests of the dispatcher stack fetch sends its requests through, node-undici.zig and the
// node-undici-*.zig files beside it: the option checks of Agent, Pool and Client, the
// core Request and its header checks, the error classes, util.js's helpers, connect.js's
// session cache and the fast timers. Each class comes from the fetch module's state,
// which node keeps inside its bundled undici as this module does. The expected messages
// and values are undici 8.14.1's, as node v26.15.0 bundles it.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");
const connect_module = @import("node-undici-connect.zig");
const request_module = @import("node-undici-request.zig");
const timers = @import("node-undici-timers.zig");
const util = @import("node-undici-util.zig");
const u = @import("node-undici-shared.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

const Harness = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    rt: *Runtime,
    state: Value,

    fn init(self: *Harness) !void {
        self.host.init();
        self.rt = self.host.rt;
        try self.modules.init(self.rt);
        const fetch = try node_shared.read_global(self.rt, "fetch");
        self.state = define.slots_of(fetch)[0];
    }

    fn deinit(self: *Harness) void {
        self.modules.deinit(self.rt);
        self.host.deinit();
    }

    fn class(self: *Harness, name: []const u8) !Value {
        return u.held(self.rt, self.state, name);
    }

    fn object(self: *Harness, pairs: []const struct { []const u8, Value }) !Value {
        const made = u.plain(self.rt);
        for (pairs) |pair| try u.put(self.rt, made, pair[0], pair[1]);
        return made;
    }

    fn text(self: *Harness, bytes: []const u8) Value {
        return u.text(self.rt, bytes);
    }
};

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    if (!value_module.is_string(value) or !string.equals_latin1(rt, value, expected)) {
        const shown = try u.call(rt, try u.global(rt, "String"), "call", &.{ undefined_value, value });
        const units = string.units_of(rt, shown);
        var buffer: [8192]u8 = undefined;
        const length = @min(string.units_length(units), buffer.len);
        for (buffer[0..length], 0..) |*byte, position| byte.* = @intCast(string.unit_at(units, position) & 0xff);
        std.debug.print("expected \"{s}\", found \"{s}\"\n", .{ expected, buffer[0..length] });
        return error.TestUnexpectedResult;
    }
}

//
// Expects the last call to have thrown an error whose message is `message`, and whose code
// is `code` when it is given.
//
fn expect_thrown(rt: *Runtime, outcome: anytype, message: []const u8, code: ?[]const u8) !void {
    if (outcome) |_| {
        return error.TestExpectedError;
    } else |failure| {
        try testing.expectEqual(error.Thrown, failure);
    }
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try u.get(rt, thrown, "message"), message);
    if (code) |expected| try expect_text(rt, try u.get(rt, thrown, "code"), expected);
}

test "Client refuses options undici refuses, with undici's messages" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const client = try h.class("Client");
    const origin = h.text("http://localhost");
    const cases = [_]struct { []const u8, Value, []const u8 }{
        .{ "keepAlive", true_value, "unsupported keepAlive, use pipelining=0 instead" },
        .{ "socketTimeout", u.number(1), "unsupported socketTimeout, use headersTimeout & bodyTimeout instead" },
        .{ "requestTimeout", u.number(1), "unsupported requestTimeout, use headersTimeout & bodyTimeout instead" },
        .{ "idleTimeout", u.number(1), "unsupported idleTimeout, use keepAliveTimeout instead" },
        .{ "maxKeepAliveTimeout", u.number(1), "unsupported maxKeepAliveTimeout, use keepAliveMaxTimeout instead" },
        .{ "maxHeaderSize", u.number(0), "invalid maxHeaderSize" },
        .{ "socketPath", u.number(1), "invalid socketPath" },
        .{ "connectTimeout", u.number(-1), "invalid connectTimeout" },
        .{ "keepAliveTimeout", u.number(0), "invalid keepAliveTimeout" },
        .{ "keepAliveMaxTimeout", u.number(0), "invalid keepAliveMaxTimeout" },
        .{ "keepAliveTimeoutThreshold", h.text("x"), "invalid keepAliveTimeoutThreshold" },
        .{ "headersTimeout", u.number(1.5), "headersTimeout must be a positive integer or zero" },
        .{ "bodyTimeout", u.number(-1), "bodyTimeout must be a positive integer or zero" },
        .{ "connect", u.number(1), "connect must be a function or an object" },
        .{ "maxRequestsPerClient", u.number(-1), "maxRequestsPerClient must be a positive number" },
        .{ "localAddress", h.text("nope"), "localAddress must be valid string IP address" },
        .{ "maxResponseSize", u.number(-2), "maxResponseSize must be a positive number" },
        .{ "autoSelectFamilyAttemptTimeout", u.number(-2), "autoSelectFamilyAttemptTimeout must be a positive number" },
        .{ "allowH2", h.text("yes"), "allowH2 must be a valid boolean value" },
        .{ "useH2c", h.text("yes"), "useH2c must be a valid boolean value" },
        .{ "maxConcurrentStreams", u.number(0), "maxConcurrentStreams must be a positive integer, greater than 0" },
        .{ "initialWindowSize", u.number(0), "initialWindowSize must be a positive integer, greater than 0" },
        .{ "connectionWindowSize", u.number(0), "connectionWindowSize must be a positive integer, greater than 0" },
        .{ "pingInterval", u.number(-1), "pingInterval must be a positive integer, greater or equal to 0" },
    };
    // The h2 options outside h2Options warn once, through process.emitWarning, which the
    // test catches.
    const process = try u.global(rt, "process");
    const emit_warning = try u.get(rt, process, "emitWarning");
    const warnings = u.array(rt);
    try u.put(rt, process, "emitWarning", u.closure(rt, record_warning, "emitWarning", 2, h.state, warnings));
    for (cases) |case| {
        const options = try h.object(&.{.{ case[0], case[1] }});
        try expect_thrown(rt, u.construct(rt, client, &.{ origin, options }), case[2], "UND_ERR_INVALID_ARG");
    }
    try u.put(rt, process, "emitWarning", emit_warning);
    try testing.expectEqual(@as(u64, 1), try u.length_of(rt, warnings));
    try expect_text(rt, try u.at(rt, warnings, 0), "Use h2Options.useH2c instead. useH2c for H2 will be deprecated in future major.");
    const h2_cases = [_]struct { []const u8, Value, []const u8 }{
        .{ "useH2c", h.text("yes"), "h2Options.useH2c must be a valid boolean value" },
        .{ "maxConcurrentStreams", u.number(0), "h2Options.maxConcurrentStreams must be a positive integer, greater than 0" },
        .{ "connectionWindowSize", u.number(0), "h2Options.connectionWindowSize must be a positive integer, greater than 0" },
        .{ "pingInterval", h.text("1"), "h2Options.pingInterval must be a positive integer, greater or equal to 0" },
    };
    for (h2_cases) |case| {
        const options = try h.object(&.{.{ "h2Options", try h.object(&.{.{ case[0], case[1] }}) }});
        try expect_thrown(rt, u.construct(rt, client, &.{ origin, options }), case[2], null);
    }
    const settings = try h.object(&.{.{ "initialWindowSize", u.number(0) }});
    try expect_thrown(rt, u.construct(rt, client, &.{ origin, try h.object(&.{.{ "h2Options", try h.object(&.{.{ "settings", settings }}) }}) }), "h2Options.settings.initialWindowSize must be a positive integer, greater than 0", null);
    // The URL checks of parseOrigin.
    try expect_thrown(rt, u.construct(rt, client, &.{h.text("ftp://localhost")}), "Invalid URL protocol: the URL must start with `http:` or `https:`.", null);
    try expect_thrown(rt, u.construct(rt, client, &.{h.text("http://localhost/path")}), "invalid url", null);
    try expect_thrown(rt, function.call(rt, client, undefined_value, &.{origin}), "Class constructor Client cannot be invoked without 'new'", null);
    // A Client with every option undici takes, and its getters.
    const made = try u.construct(rt, client, &.{ origin, try h.object(&.{
        .{ "maxHeaderSize", u.number(100) },          .{ "headersTimeout", u.number(5) },
        .{ "bodyTimeout", u.number(6) },              .{ "keepAliveTimeout", u.number(7) },
        .{ "keepAliveMaxTimeout", u.number(8) },      .{ "keepAliveTimeoutThreshold", u.number(1) },
        .{ "pipelining", u.number(2) },               .{ "strictContentLength", false_value },
        .{ "maxRequestsPerClient", u.number(3) },     .{ "localAddress", h.text("127.0.0.1") },
        .{ "maxResponseSize", u.number(10) },         .{ "autoSelectFamily", true_value },
        .{ "autoSelectFamilyAttemptTimeout", u.number(5) }, .{ "allowH2", false_value },
    }) });
    try testing.expectEqual(u.number(2), try u.get(rt, made, "pipelining"));
    try u.put(rt, made, "pipelining", u.number(1));
    try testing.expectEqual(u.number(1), try u.get(rt, made, "pipelining"));
    const stats = try u.get(rt, made, "stats");
    try testing.expectEqual(false_value, try u.get(rt, stats, "connected"));
    try testing.expectEqual(u.number(0), try u.get(rt, stats, "pending"));
    try testing.expectEqual(u.number(0), try u.get(rt, stats, "size"));
    try testing.expectEqual(false_value, try u.sget(rt, h.state, made, "kBusy"));
    _ = try u.call(rt, made, "destroy", &.{});
    // h2Options with valid values, and a connect function of the program's own.
    const custom = node_shared.make_plain_function(rt, never_connect, "connect", 2, h.state);
    const h2 = try u.construct(rt, client, &.{ origin, try h.object(&.{
        .{ "h2Options", try h.object(&.{ .{ "useH2c", false_value }, .{ "maxConcurrentStreams", u.number(5) }, .{ "pingInterval", u.number(0) } }) },
        .{ "connect", custom },
        .{ "socketPath", h.text("/tmp/none.sock") },
    }) });
    try testing.expectEqual(u.number(5), try u.get(rt, try u.sget(rt, h.state, h2, "kHTTP2Options"), "maxConcurrentStreams"));
    _ = try u.call(rt, h2, "destroy", &.{});
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
}

fn record_warning(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try u.push(rt, u.context_of(call_info), u.argument(call_info, 0));
    return undefined_value;
}

fn never_connect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

test "Agent and Pool refuse options undici refuses" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const agent = try h.class("Agent");
    try expect_thrown(rt, u.construct(rt, agent, &.{try h.object(&.{.{ "factory", u.number(1) }})}), "factory must be a function.", null);
    try expect_thrown(rt, u.construct(rt, agent, &.{try h.object(&.{.{ "connect", u.number(1) }})}), "connect must be a function or an object", null);
    try expect_thrown(rt, u.construct(rt, agent, &.{try h.object(&.{.{ "maxOrigins", u.number(0) }})}), "maxOrigins must be a number greater than 0", null);
    const pool = try h.class("Pool");
    const origin = h.text("http://localhost");
    try expect_thrown(rt, u.construct(rt, pool, &.{ origin, try h.object(&.{.{ "connections", u.number(-1) }}) }), "invalid connections", null);
    try expect_thrown(rt, u.construct(rt, pool, &.{ origin, try h.object(&.{.{ "factory", u.number(1) }}) }), "factory must be a function.", null);
    try expect_thrown(rt, u.construct(rt, pool, &.{ origin, try h.object(&.{.{ "connect", u.number(1) }}) }), "connect must be a function or an object", null);
    const made = try u.construct(rt, pool, &.{ origin, try h.object(&.{ .{ "connections", u.number(2) }, .{ "autoSelectFamily", true_value }, .{ "clientTtl", u.number(5) } }) });
    const stats = try u.get(rt, made, "stats");
    try testing.expectEqual(u.number(0), try u.get(rt, stats, "size"));
    try testing.expectEqual(u.number(0), try u.get(rt, stats, "queued"));
    // dispatch's own checks.
    try expect_thrown(rt, u.call(rt, made, "dispatch", &.{ u.plain(rt), u.number(1) }), "handler must be an object", null);
    try expect_thrown(rt, u.call(rt, made, "dispatch", &.{ u.number(1), u.plain(rt) }), "opts must be an object.", null);
    try expect_thrown(rt, u.call(rt, made, "dispatch", &.{ try h.object(&.{.{ "dispatcher", made }}), u.plain(rt) }), "opts.dispatcher is not supported by instance methods. Pass opts.dispatcher to the top-level undici functions or call the dispatcher instance method directly.", null);
    try expect_thrown(rt, u.call(rt, made, "close", &.{u.number(1)}), "invalid callback", null);
    try expect_thrown(rt, u.call(rt, made, "destroy", &.{ null_value, u.number(1) }), "invalid callback", null);
    _ = try u.call(rt, made, "close", &.{});
    try expect_thrown(rt, u.call(rt, made, "dispatch", &.{ u.plain(rt), u.plain(rt) }), "The client is closed", "UND_ERR_CLOSED");
    const made_agent = try u.construct(rt, agent, &.{});
    _ = try u.call(rt, made_agent, "destroy", &.{});
    try expect_thrown(rt, u.call(rt, made_agent, "dispatch", &.{ u.plain(rt), u.plain(rt) }), "The client is destroyed", "UND_ERR_DESTROYED");
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
}

fn noop(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

fn handler(h: *Harness) !Value {
    const rt = h.rt;
    const made = u.plain(rt);
    for ([_][]const u8{ "onRequestStart", "onResponseError", "onResponseStart", "onResponseData", "onResponseEnd", "onRequestUpgrade" }) |name| {
        try u.put(rt, made, name, node_shared.make_plain_function(rt, noop, name, 0, h.state));
    }
    return made;
}

fn new_request(h: *Harness, options: Value) Thrown!Value {
    return u.construct(h.rt, try u.held(h.rt, h.state, "CoreRequest"), &.{ h.text("http://localhost"), options, try handler(h) });
}

test "the core Request checks its options and headers as undici's does" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const get = h.text("GET");
    const path = h.text("/");
    const cases = [_]struct { []const struct { []const u8, Value }, []const u8 }{
        .{ &.{.{ "path", u.number(1) }}, "path must be a string" },
        .{ &.{ .{ "path", h.text("x") }, .{ "method", get } }, "path must be an absolute URL or start with a slash" },
        .{ &.{ .{ "path", h.text("/a b") }, .{ "method", get } }, "invalid request path" },
        .{ &.{ .{ "path", path }, .{ "method", u.number(1) } }, "method must be a string" },
        .{ &.{ .{ "path", path }, .{ "method", h.text("G T") } }, "invalid request method" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "upgrade", u.number(1) } }, "upgrade must be a string" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "upgrade", h.text("a\x00") } }, "invalid upgrade header" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "headersTimeout", u.number(-1) } }, "invalid headersTimeout" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "bodyTimeout", u.number(-1) } }, "invalid bodyTimeout" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "reset", u.number(1) } }, "invalid reset" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "expectContinue", u.number(1) } }, "invalid expectContinue" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "throwOnError", true_value } }, "invalid throwOnError" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "maxRedirections", u.number(1) } }, "maxRedirections is not supported, use the redirect interceptor" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "typeOfService", u.number(256) } }, "typeOfService must be an integer between 0 and 255" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "body", u.number(1) } }, "body must be a string, a Buffer, a Readable stream, an iterable, or an async iterable" },
        .{ &.{ .{ "path", path }, .{ "method", get }, .{ "headers", u.number(1) } }, "headers must be an object or an array" },
    };
    for (cases) |case| {
        try expect_thrown(rt, new_request(&h, try h.object(case[0])), case[1], "UND_ERR_INVALID_ARG");
    }
    const odd = u.array(rt);
    try u.push(rt, odd, h.text("a"));
    try expect_thrown(rt, new_request(&h, try h.object(&.{ .{ "path", path }, .{ "method", get }, .{ "headers", odd } })), "headers array must be even", null);
    const header_cases = [_]struct { []const u8, Value, []const u8 }{
        .{ "x-a", u.plain(rt), "invalid x-a header" },
        .{ "a b", h.text("1"), "invalid header key" },
        .{ "x-a", h.text("\x00"), "invalid x-a header" },
        .{ "content-length", h.text("1x"), "invalid content-length header" },
        .{ "transfer-encoding", h.text("chunked"), "invalid transfer-encoding header" },
        .{ "Keep-Alive", h.text("1"), "invalid keep-alive header" },
        .{ "upgrade", h.text("x"), "invalid upgrade header" },
        .{ "connection", h.text("a b"), "invalid connection header" },
        .{ "expect", h.text("100-continue"), "expect header not supported" },
    };
    for (header_cases) |case| {
        const headers = try h.object(&.{.{ case[0], case[1] }});
        try expect_thrown(rt, new_request(&h, try h.object(&.{ .{ "path", path }, .{ "method", get }, .{ "headers", headers } })), case[2], null);
    }
    // Duplicates, arrays and values that are coerced.
    const twice = u.array(rt);
    for ([_][]const u8{ "host", "a", "Host", "b" }) |item| try u.push(rt, twice, h.text(item));
    try expect_thrown(rt, new_request(&h, try h.object(&.{ .{ "path", path }, .{ "method", get }, .{ "headers", twice } })), "duplicate host header", null);
    const lengths = u.array(rt);
    for ([_][]const u8{ "content-length", "1", "Content-Length", "1" }) |item| try u.push(rt, lengths, h.text(item));
    try expect_thrown(rt, new_request(&h, try h.object(&.{ .{ "path", path }, .{ "method", get }, .{ "headers", lengths } })), "duplicate content-length header", null);
    const values = u.array(rt);
    try u.push(rt, values, h.text("a"));
    try u.push(rt, values, null_value);
    try u.push(rt, values, u.number(3));
    const map = try u.construct_global(rt, "Map", &.{});
    _ = try u.call(rt, map, "set", &.{ h.text("x-list"), values });
    _ = try u.call(rt, map, "set", &.{ h.text("x-null"), null_value });
    _ = try u.call(rt, map, "set", &.{ h.text("x-number"), u.number(7) });
    _ = try u.call(rt, map, "set", &.{ h.text("Content-Type"), h.text("text/plain") });
    _ = try u.call(rt, map, "set", &.{ h.text("connection"), h.text("keep-alive, close") });
    _ = try u.call(rt, map, "set", &.{ h.text("x-skip"), undefined_value });
    _ = try u.call(rt, map, "set", &.{ h.text("content-length"), h.text("3") });
    const made = try new_request(&h, try h.object(&.{ .{ "path", path }, .{ "method", h.text("POST") }, .{ "headers", map }, .{ "body", h.text("abc") }, .{ "query", try h.object(&.{.{ "q", h.text("1") }}) } }));
    const joined = try u.call(rt, try u.get(rt, made, "headers"), "join", &.{h.text("|")});
    try expect_text(rt, joined, "x-list|a,,3|x-null||x-number|7|Content-Type|text/plain");
    try testing.expectEqual(true_value, try u.get(rt, made, "reset"));
    try testing.expectEqual(u.number(3), try u.get(rt, made, "contentLength"));
    try expect_text(rt, try u.get(rt, made, "path"), "/?q=1");
    try testing.expectEqual(false_value, try u.get(rt, made, "idempotent"));
    _ = try u.call(rt, made, "addHeader", &.{ h.text("x-late"), h.text("1") });
    try expect_thrown(rt, new_request(&h, try h.object(&.{ .{ "path", h.text("/?a") }, .{ "method", get }, .{ "query", try h.object(&.{.{ "q", h.text("1") }}) } })), "Query params cannot be passed when url already contains \"?\" or \"#\".", null);
    const bad_pair = u.array(rt);
    try u.push(rt, bad_pair, h.text("only"));
    const pairs = try u.construct_global(rt, "Set", &.{});
    _ = try u.call(rt, pairs, "add", &.{bad_pair});
    try expect_thrown(rt, new_request(&h, try h.object(&.{ .{ "path", path }, .{ "method", get }, .{ "headers", pairs } })), "headers must be in key-value pair format", null);
    // The kinds of body.
    const buffer = try node_shared.read_global(rt, "Buffer");
    const bodies = [_]Value{
        try u.call(rt, buffer, "from", &.{h.text("x")}),
        try u.call(rt, buffer, "alloc", &.{u.number(0)}),
        try u.construct_global(rt, "DataView", &.{try u.construct_global(rt, "ArrayBuffer", &.{u.number(2)})}),
        try u.construct_global(rt, "ArrayBuffer", &.{u.number(2)}),
        try u.construct_global(rt, "ArrayBuffer", &.{u.number(0)}),
        h.text(""),
        u.array(rt),
    };
    for (bodies) |body| _ = try new_request(&h, try h.object(&.{ .{ "path", path }, .{ "method", h.text("PUT") }, .{ "body", body } }));
    const form = try u.construct_global(rt, "FormData", &.{});
    _ = try new_request(&h, try h.object(&.{ .{ "path", path }, .{ "method", h.text("PUT") }, .{ "body", form } }));
    // A handler that misses a method undici needs.
    const incomplete = u.plain(rt);
    try expect_thrown(rt, u.construct(rt, try h.class("CoreRequest"), &.{ h.text("http://a"), try h.object(&.{ .{ "path", path }, .{ "method", get } }), incomplete }), "invalid onRequestStart method", null);
    try expect_thrown(rt, u.construct(rt, try h.class("CoreRequest"), &.{ h.text("http://a"), try h.object(&.{ .{ "path", path }, .{ "method", get } }), u.number(1) }), "handler must be an object", null);
}

test "the RequestController pauses, resumes and aborts once" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const controller = try request_module.create_aborted_controller(rt, h.state, h.text("why"));
    try testing.expectEqual(true_value, try u.get(rt, controller, "aborted"));
    try expect_text(rt, try u.get(rt, controller, "reason"), "why");
    _ = try u.call(rt, controller, "abort", &.{h.text("again")});
    try expect_text(rt, try u.get(rt, controller, "reason"), "why");
    _ = try u.call(rt, controller, "pause", &.{});
    try testing.expectEqual(true_value, try u.get(rt, controller, "paused"));
    _ = try u.call(rt, controller, "resume", &.{});
    try testing.expectEqual(false_value, try u.get(rt, controller, "paused"));
    const prototype_getter = try u.call(rt, try u.global(rt, "Object"), "getOwnPropertyDescriptor", &.{ try u.get(rt, try h.class("RequestController"), "prototype"), h.text("paused") });
    try expect_thrown(rt, function.call(rt, try u.get(rt, prototype_getter, "get"), u.plain(rt), &.{}), "Cannot read private member from an object whose class did not declare it", null);
}

test "util.js's helpers" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const state = h.state;
    // parseURL with an object.
    const parsed = try util.parse_url(rt, state, try h.object(&.{ .{ "protocol", h.text("http:") }, .{ "hostname", h.text("a") }, .{ "pathname", h.text("p") }, .{ "search", h.text("?q") } }));
    try expect_text(rt, try u.get(rt, parsed, "href"), "http://a/p?q");
    const with_origin = try util.parse_url(rt, state, try h.object(&.{ .{ "origin", h.text("https://b/") }, .{ "path", h.text("/x") }, .{ "port", h.text("8") } }));
    try expect_text(rt, try u.get(rt, with_origin, "href"), "https://b/x");
    const url = try u.construct_global(rt, "URL", &.{h.text("http://c")});
    try testing.expectEqual(url, try util.parse_url(rt, state, url));
    try expect_thrown(rt, util.parse_url(rt, state, try u.construct_global(rt, "URL", &.{h.text("ftp://c")})), "Invalid URL protocol: the URL must start with `http:` or `https:`.", null);
    try expect_thrown(rt, util.parse_url(rt, state, null_value), "Invalid URL: The URL argument must be a non-null object.", null);
    try expect_thrown(rt, util.parse_url(rt, state, try h.object(&.{.{ "port", h.text("x") }})), "Invalid URL: port must be a valid integer or a string representation of an integer.", null);
    for ([_]struct { []const u8, []const u8 }{
        .{ "path", "Invalid URL path: the path must be a string or null/undefined." },
        .{ "pathname", "Invalid URL pathname: the pathname must be a string or null/undefined." },
        .{ "hostname", "Invalid URL hostname: the hostname must be a string or null/undefined." },
        .{ "origin", "Invalid URL origin: the origin must be a string or null/undefined." },
    }) |case| {
        try expect_thrown(rt, util.parse_url(rt, state, try h.object(&.{.{ case[0], u.number(1) }})), case[1], null);
    }
    try expect_thrown(rt, util.parse_url(rt, state, try h.object(&.{.{ "protocol", h.text("ftp:") }})), "Invalid URL protocol: the URL must start with `http:` or `https:`.", null);
    // parseKeepAliveTimeout.
    try testing.expectEqual(u.number(5000), try util.parse_keep_alive_timeout(rt, h.text("timeout=5")));
    try testing.expectEqual(u.number(7000), try util.parse_keep_alive_timeout(rt, h.text("max=1, \tTimeout=7")));
    try testing.expectEqual(null_value, try util.parse_keep_alive_timeout(rt, h.text("max=1, timeout=x")));
    try testing.expectEqual(null_value, try util.parse_keep_alive_timeout(rt, h.text("xtimeout=1")));
    // parseHeaders keeps repeated names in an array and __proto__ as a field of its own.
    const raw = u.array(rt);
    const buffer = try node_shared.read_global(rt, "Buffer");
    for ([_][]const u8{ "A", "1", "a", "2", "a", "3", "__proto__", "p", "b", "4" }) |item| try u.push(rt, raw, try u.call(rt, buffer, "from", &.{h.text(item)}));
    const values = u.array(rt);
    try u.push(rt, values, try u.call(rt, buffer, "from", &.{h.text("5")}));
    try u.push(rt, raw, h.text("c"));
    try u.push(rt, raw, values);
    const headers = try util.parse_headers(rt, raw, undefined_value);
    try expect_text(rt, try u.call(rt, try u.get(rt, headers, "a"), "join", &.{h.text("|")}), "1|2|3");
    try expect_text(rt, try u.call(rt, try u.global(rt, "JSON"), "stringify", &.{headers}), "{\"a\":[\"1\",\"2\",\"3\"],\"__proto__\":\"p\",\"b\":\"4\",\"c\":[\"5\"]}");
    // getServerName and the protocol of a URL string.
    try expect_text(rt, try util.get_server_name(rt, state, h.text("example.com:80")), "example.com");
    try expect_text(rt, try util.get_server_name(rt, state, h.text("[::1]:80")), "");
    try expect_text(rt, try util.get_server_name(rt, state, h.text("127.0.0.1")), "");
    try testing.expectEqual(null_value, try util.get_server_name(rt, state, null_value));
    try expect_text(rt, try util.get_protocol_from_url_string(rt, h.text("ws://x")), "ws:");
    try expect_text(rt, try util.get_protocol_from_url_string(rt, h.text("https://x")), "https:");
    // bodyLength of each kind.
    try testing.expectEqual(u.number(0), try util.body_length(rt, state, null_value));
    try testing.expectEqual(null_value, try util.body_length(rt, state, u.array(rt)));
    const blob = try u.construct_global(rt, "Blob", &.{u.array(rt)});
    try testing.expectEqual(u.number(0), try util.body_length(rt, state, blob));
    // Listeners kept under kListeners.
    const emitter = try u.construct(rt, try u.held(rt, state, "EventEmitter"), &.{});
    _ = try util.add_listener(rt, state, emitter, "x", node_shared.make_plain_function(rt, noop, "", 0, state));
    try testing.expectEqual(u.number(1), try u.call(rt, emitter, "listenerCount", &.{h.text("x")}));
    _ = try util.remove_all_listeners(rt, state, emitter);
    try testing.expectEqual(u.number(0), try u.call(rt, emitter, "listenerCount", &.{h.text("x")}));
    try testing.expect(!try util.is_form_data_like(rt, u.plain(rt)));
    try testing.expect(try util.is_form_data_like(rt, try u.construct_global(rt, "FormData", &.{})));
    try testing.expect(!util.is_valid_header_value(rt, h.text("a\nb")));
    try testing.expect(!try util.is_disturbed(rt, state, null_value));
    try testing.expect(!try util.is_destroyed(rt, state, null_value));
}

test "connect.js's session cache and its option check" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    try expect_thrown(rt, connect_module.build_connector(rt, h.state, try h.object(&.{.{ "maxCachedSessions", u.number(-1) }})), "maxCachedSessions must be a positive integer or zero", null);
    const cache = try u.construct(rt, try h.class("WeakSessionCache"), &.{u.number(1)});
    try testing.expectEqual(null_value, try u.call(rt, cache, "get", &.{h.text("a")}));
    const first = u.plain(rt);
    const second = u.plain(rt);
    _ = try u.call(rt, cache, "set", &.{ h.text("a"), first });
    try testing.expectEqual(first, try u.call(rt, cache, "get", &.{h.text("a")}));
    _ = try u.call(rt, cache, "set", &.{ h.text("a"), first });
    _ = try u.call(rt, cache, "set", &.{ h.text("b"), second });
    try testing.expectEqual(null_value, try u.call(rt, cache, "get", &.{h.text("a")}));
    try testing.expectEqual(second, try u.call(rt, cache, "get", &.{h.text("b")}));
    const none = try u.construct(rt, try h.class("WeakSessionCache"), &.{u.number(0)});
    _ = try u.call(rt, none, "set", &.{ h.text("a"), first });
    try testing.expectEqual(null_value, try u.call(rt, none, "get", &.{h.text("a")}));
}

fn timer_fired(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = u.context_of(call_info);
    try u.put(rt, record, "fired", u.argument(call_info, 0));
    // The fast timer fired: the timer that kept the loop running for it can go.
    _ = try u.invoke(rt, try u.global(rt, "clearTimeout"), undefined_value, &.{try u.get(rt, record, "keep")});
    return undefined_value;
}

test "the fast timers fire on the shared tick and can be cleared" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const record = u.plain(rt);
    const callback = u.closure(rt, timer_fired, "", 1, h.state, record);
    const fast = try timers.set_timeout(rt, h.state, callback, 1001, h.text("fast"));
    try testing.expectEqual(true_value, try u.sget(rt, h.state, fast, "timers.kFastTimer"));
    const cleared = try timers.set_fast_timeout(rt, h.state, callback, 1, h.text("cleared"));
    try timers.clear_timeout(rt, h.state, cleared);
    const native = try timers.set_timeout(rt, h.state, u.closure(rt, noop, "", 0, h.state, record), 10, undefined_value);
    try timers.clear_timeout(rt, h.state, native);
    // The shared timer is unref'd, so a ref'd timer keeps the loop running until the fast
    // timer fires on the third tick (fastNow 1497), however late the system wakes the loop
    // for each tick; the callback clears it, and ten seconds is only a limit.
    const keep = try u.invoke(rt, try u.global(rt, "setTimeout"), undefined_value, &.{ u.closure(rt, noop, "", 0, h.state, record), u.number(10000) });
    try u.put(rt, record, "keep", keep);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    try expect_text(rt, try u.get(rt, record, "fired"), "fast");
    try testing.expect(try timers.now(rt, h.state) >= 998);
}

test "every error class has undici's name, code and message" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "ConnectTimeoutError", "UND_ERR_CONNECT_TIMEOUT", "Connect Timeout Error" },
        .{ "HeadersTimeoutError", "UND_ERR_HEADERS_TIMEOUT", "Headers Timeout Error" },
        .{ "HeadersOverflowError", "UND_ERR_HEADERS_OVERFLOW", "Headers Overflow Error" },
        .{ "BodyTimeoutError", "UND_ERR_BODY_TIMEOUT", "Body Timeout Error" },
        .{ "InvalidArgumentError", "UND_ERR_INVALID_ARG", "Invalid Argument Error" },
        .{ "InvalidReturnValueError", "UND_ERR_INVALID_RETURN_VALUE", "Invalid Return Value Error" },
        .{ "RequestAbortedError", "UND_ERR_ABORTED", "Request aborted" },
        .{ "InformationalError", "UND_ERR_INFO", "Request information" },
        .{ "RequestContentLengthMismatchError", "UND_ERR_REQ_CONTENT_LENGTH_MISMATCH", "Request body length does not match content-length header" },
        .{ "ResponseContentLengthMismatchError", "UND_ERR_RES_CONTENT_LENGTH_MISMATCH", "Response body length does not match content-length header" },
        .{ "ClientDestroyedError", "UND_ERR_DESTROYED", "The client is destroyed" },
        .{ "ClientClosedError", "UND_ERR_CLOSED", "The client is closed" },
        .{ "SocketError", "UND_ERR_SOCKET", "Socket error" },
        .{ "NotSupportedError", "UND_ERR_NOT_SUPPORTED", "Not supported error" },
        .{ "ResponseExceededMaxSizeError", "UND_ERR_RES_EXCEEDED_MAX_SIZE", "Response content exceeded max size" },
    };
    for (cases) |case| {
        const made = try u.construct(rt, try h.class(case[0]), &.{});
        try expect_text(rt, try u.get(rt, made, "code"), case[1]);
        try expect_text(rt, try u.get(rt, made, "message"), case[2]);
        try testing.expect(try @import("../operators.zig").instance_of(rt, made, try u.global(rt, "Error")));
    }
    const parser_error = try u.construct(rt, try h.class("HTTPParserError"), &.{ h.text("m"), h.text("X"), h.text("data") });
    try expect_text(rt, try u.get(rt, parser_error, "code"), "HPE_X");
    try expect_text(rt, try u.get(rt, parser_error, "data"), "data");
}

fn show_error(rt: *Runtime, made: Value) Thrown!Value {
    const json = try u.global(rt, "JSON");
    const parts = u.array(rt);
    for ([_][]const u8{ "name", "code", "message", "statusCode" }) |name| try u.push(rt, parts, try u.get(rt, made, name));
    for ([_][]const u8{ "headers", "data", "body" }) |name| try u.push(rt, parts, try u.call(rt, json, "stringify", &.{try u.get(rt, made, name)}));
    try u.push(rt, parts, try u.get(rt, made, "bodyTruncated"));
    const cause = try u.get(rt, made, "cause");
    try u.push(rt, parts, if (u.truthy(cause)) try u.get(rt, cause, "message") else cause);
    try u.push(rt, parts, u.boolean(try @import("../operators.zig").instance_of(rt, made, try u.global(rt, "Error"))));
    return u.call(rt, parts, "join", &.{u.text(rt, "|")});
}

test "the error classes with extra fields, and their instanceof checks, follow undici's" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const details = try h.object(&.{ .{ "headers", try h.object(&.{.{ "a", h.text("1") }}) }, .{ "data", try h.object(&.{.{ "count", u.number(2) }}) } });
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("RequestRetryError"), &.{ h.text("retry"), u.number(500), details })), "RequestRetryError|UND_ERR_REQ_RETRY|retry|500|{\"a\":\"1\"}|{\"count\":2}||||true");
    const response = try h.object(&.{ .{ "headers", try h.object(&.{.{ "b", h.text("2") }}) }, .{ "body", h.text("nf") } });
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("ResponseError"), &.{ h.text("resp"), u.number(404), response })), "ResponseError|UND_ERR_RESPONSE|resp|404|{\"b\":\"2\"}||\"nf\"|false||true");
    const truncated = try h.object(&.{ .{ "headers", u.plain(rt) }, .{ "body", h.text("x") }, .{ "bodyTruncated", true_value } });
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("ResponseError"), &.{ undefined_value, u.number(502), truncated })), "ResponseError|UND_ERR_RESPONSE|Response error|502|{}||\"x\"|true||true");
    const inner = try u.construct_global(rt, "Error", &.{h.text("inner")});
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("SecureProxyConnectionError"), &.{ inner, h.text("tls"), u.plain(rt) })), "SecureProxyConnectionError|UND_ERR_PRX_TLS|tls||||||inner|true");
    const inner2 = try u.construct_global(rt, "Error", &.{h.text("inner2")});
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("ProxyConnectionError"), &.{inner2})), "ProxyConnectionError|UND_ERR_PRX_CONN|Proxy Connection failed||||||inner2|true");
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("Socks5ProxyError"), &.{ h.text("s5"), h.text("UND_ERR_X") })), "Socks5ProxyError|UND_ERR_X|s5|||||||true");
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("Socks5ProxyError"), &.{})), "Socks5ProxyError|UND_ERR_SOCKS5|SOCKS5 proxy error|||||||true");
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("WebAssemblyNotSupportedError"), &.{})), "Error|ERR_WEBASSEMBLY_NOT_SUPPORTED|WebAssembly is not supported in this environment, but is required for HTTP/1 parsing|||||||true");
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("BalancedPoolMissingUpstreamError"), &.{})), "MissingUpstreamError|UND_ERR_BPL_MISSING_UPSTREAM|No upstream has been added to the BalancedPool|||||||true");
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("MaxRedirectsError"), &.{})), "MaxRedirectsError|UND_ERR_REDIRECT_MAX|max redirects|||||||true");
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("MessageSizeExceededError"), &.{})), "MessageSizeExceededError|UND_ERR_WS_MESSAGE_SIZE_EXCEEDED|Max decompressed message size exceeded|||||||true");
    try expect_text(rt, try show_error(rt, try u.construct(rt, try h.class("MaxOriginsReachedError"), &.{})), "MaxOriginsReachedError|UND_ERR_MAX_ORIGINS_REACHED|Maximum allowed origins reached|||||||true");
    const has_instance = runtime_state.well_known_symbol(rt, .has_instance);
    const undici_error = try h.class("UndiciError");
    const socket_error = try h.class("SocketError");
    const check = struct {
        fn run(runtime: *Runtime, class: Value, key: Value, candidate: Value) Thrown!Value {
            const method = try @import("../object.zig").get_property(runtime, class, key);
            return @import("../function.zig").call(runtime, method, class, &.{candidate});
        }
    }.run;
    try testing.expectEqual(null_value, try check(rt, undici_error, has_instance, null_value));
    try testing.expectEqual(false_value, try check(rt, undici_error, has_instance, u.plain(rt)));
    try testing.expectEqual(true_value, try check(rt, socket_error, has_instance, try u.construct(rt, socket_error, &.{})));
    try testing.expectEqual(false_value, try check(rt, socket_error, has_instance, try u.construct(rt, undici_error, &.{})));
    try testing.expect(try @import("../operators.zig").instance_of(rt, try u.construct(rt, try h.class("RequestAbortedError"), &.{}), try h.class("AbortError")));
}

// ---------------------------------------------------------------------------------------
// Requests dispatched straight to a Client and a Pool, with a handler that logs each
// callback, as undici's own tests drive them. The expected log is what the same program
// logs with undici 8.14.1 on node v26.15.0.

const RawBody = enum { none, readable, async_iterable, array, blob, text, long_async, throwing };

const RawScenario = struct {
    tag: []const u8,
    client: []const u8,
    path: []const u8,
    method: []const u8 = "GET",
    body: RawBody = .none,
    content_length: ?[]const u8 = null,
    reset: bool = false,
    pause: bool = false,
    upgrade: bool = false,
    group: u32 = 1,
};

const raw_scenarios = [_]RawScenario{
    .{ .tag = "stream", .client = "client", .path = "/echo", .method = "POST", .body = .readable },
    .{ .tag = "async", .client = "client", .path = "/echo", .method = "POST", .body = .async_iterable },
    .{ .tag = "sync", .client = "client", .path = "/echo", .method = "POST", .body = .array },
    .{ .tag = "blob", .client = "client", .path = "/echo", .method = "POST", .body = .blob },
    .{ .tag = "strict", .client = "client", .path = "/echo", .method = "POST", .body = .text, .content_length = "5" },
    .{ .tag = "strict-iter", .client = "client", .path = "/echo", .method = "POST", .body = .long_async, .content_length = "3" },
    .{ .tag = "throwing", .client = "client", .path = "/echo", .method = "POST", .body = .throwing },
    .{ .tag = "paused", .client = "client", .path = "/echo", .reset = true, .pause = true },
    .{ .tag = "head", .client = "client", .path = "/head", .method = "HEAD" },
    .{ .tag = "upgrade", .client = "client", .path = "/", .upgrade = true },
    .{ .tag = "max", .client = "small", .path = "/big" },
    .{ .tag = "close", .client = "raw", .path = "/until-close" },
    .{ .tag = "short", .client = "raw", .path = "/short" },
    .{ .tag = "timeout", .client = "raw", .path = "/silent" },
    .{ .tag = "lax", .client = "lax", .path = "/echo", .method = "POST", .body = .long_async, .content_length = "3" },
    .{ .tag = "p", .client = "piped", .path = "/echo", .group = 2 },
    .{ .tag = "pool", .client = "pool", .path = "/echo", .group = 3 },
};

const raw_expected =
    \\stream start
    \\stream status 200 OK
    \\stream data POST - chunked abcd
    \\stream end {}
    \\async start
    \\async status 200 OK
    \\async data POST - chunked iter
    \\async end {}
    \\sync start
    \\sync status 200 OK
    \\sync data POST - chunked sync
    \\sync end {}
    \\blob start
    \\blob status 200 OK
    \\blob data POST 4 - blob
    \\blob end {}
    \\strict error RequestContentLengthMismatchError UND_ERR_REQ_CONTENT_LENGTH_MISMATCH Request body length does not match content-length header
    \\strict-iter start
    \\strict-iter error RequestContentLengthMismatchError UND_ERR_REQ_CONTENT_LENGTH_MISMATCH Request body length does not match content-length header
    \\throwing start
    \\throwing error Error undefined boom
    \\paused start
    \\paused status 200 OK
    \\paused resume
    \\paused data GET - - 
    \\paused end {}
    \\head start
    \\head status 200 OK
    \\head end {}
    \\upgrade start
    \\upgrade upgrade 101 test
    \\upgrade tunnel tunnel-data
    \\max start
    \\max status 200 OK
    \\max error ResponseExceededMaxSizeError UND_ERR_RES_EXCEEDED_MAX_SIZE Response content exceeded max size
    \\close start
    \\close status 200 OK
    \\close data until close
    \\close end {}
    \\short start
    \\short status 200 OK
    \\short data abc
    \\short error SocketError UND_ERR_SOCKET other side closed
    \\timeout start
    \\timeout error HeadersTimeoutError UND_ERR_HEADERS_TIMEOUT Headers Timeout Error
    \\lax start
    \\warning RequestContentLengthMismatchError UND_ERR_REQ_CONTENT_LENGTH_MISMATCH
    \\lax status 200 OK
    \\lax data POST 3 - abc
    \\lax end {}
    \\p1 start
    \\p1 status 200 OK
    \\p2 start
    \\p1 data GET - - 
    \\p1 end {}
    \\p2 status 200 OK
    \\p2 data GET - - 
    \\p2 end {}
    \\pool1 start
    \\pool1 status 200 OK
    \\pool1 data GET - - 
    \\pool1 end {}
    \\pool2 start
    \\pool2 status 200 OK
    \\pool2 data GET - - 
    \\pool2 end {}
    \\pool3 start
    \\pool3 status 200 OK
    \\pool3 data GET - - 
    \\pool3 end {}
;

fn raw_log(rt: *Runtime, state: Value, parts: []const Value) Thrown!void {
    const line = try u.concat(rt, parts);
    try u.push(rt, try u.held(rt, state, "log"), line);
}

fn tag_of(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.get(rt, u.context_of(call_info), "tag");
}

fn raw_on_request_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try raw_log(rt, node_shared.state_of(call_info), &.{ try tag_of(rt, call_info), u.text(rt, " start") });
    return undefined_value;
}

fn raw_on_response_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.context_of(call_info);
    try raw_log(rt, state, &.{ try tag_of(rt, call_info), u.text(rt, " status "), u.argument(call_info, 1), u.text(rt, " "), u.argument(call_info, 3) });
    if (u.truthy(try u.get(rt, record, "pause"))) {
        const controller = u.argument(call_info, 0);
        try u.put(rt, record, "controller", controller);
        _ = try u.call(rt, controller, "pause", &.{});
        _ = try u.invoke(rt, try u.global(rt, "setTimeout"), undefined_value, &.{ u.closure(rt, raw_resume, "", 0, state, record), u.number(20) });
    }
    return undefined_value;
}

fn raw_resume(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = u.context_of(call_info);
    try raw_log(rt, node_shared.state_of(call_info), &.{ try u.get(rt, record, "tag"), u.text(rt, " resume") });
    _ = try u.call(rt, try u.get(rt, record, "controller"), "resume", &.{});
    return undefined_value;
}

fn raw_on_response_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try raw_log(rt, node_shared.state_of(call_info), &.{ try tag_of(rt, call_info), u.text(rt, " data "), try u.call(rt, u.argument(call_info, 1), "toString", &.{}) });
    return undefined_value;
}

fn raw_on_response_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try raw_log(rt, state, &.{ try tag_of(rt, call_info), u.text(rt, " end "), try u.call(rt, try u.global(rt, "JSON"), "stringify", &.{u.argument(call_info, 1)}) });
    try raw_done(rt, state);
    return undefined_value;
}

fn raw_on_response_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const failure = u.argument(call_info, 1);
    try raw_log(rt, state, &.{ try tag_of(rt, call_info), u.text(rt, " error "), try u.get(rt, failure, "name"), u.text(rt, " "), try u.get(rt, failure, "code"), u.text(rt, " "), try u.get(rt, failure, "message") });
    try raw_done(rt, state);
    return undefined_value;
}

fn raw_on_request_upgrade(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.context_of(call_info);
    const socket = u.argument(call_info, 3);
    try raw_log(rt, state, &.{ try tag_of(rt, call_info), u.text(rt, " upgrade "), u.argument(call_info, 1), u.text(rt, " "), try u.get(rt, u.argument(call_info, 2), "upgrade") });
    try u.put(rt, record, "socket", socket);
    _ = try u.call(rt, socket, "on", &.{ u.text(rt, "data"), u.closure(rt, raw_tunnel_data, "", 1, state, record) });
    return undefined_value;
}

fn raw_tunnel_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.context_of(call_info);
    try raw_log(rt, state, &.{ try u.get(rt, record, "tag"), u.text(rt, " tunnel "), try u.call(rt, u.argument(call_info, 0), "toString", &.{}) });
    _ = try u.call(rt, try u.get(rt, record, "socket"), "end", &.{});
    try raw_done(rt, state);
    return undefined_value;
}

fn raw_handler(rt: *Runtime, state: Value, tag: Value, pause: bool) Thrown!Value {
    const record = u.plain(rt);
    try u.put(rt, record, "tag", tag);
    try u.put(rt, record, "pause", u.boolean(pause));
    const made = u.plain(rt);
    try u.put(rt, made, "onRequestStart", u.closure(rt, raw_on_request_start, "onRequestStart", 2, state, record));
    try u.put(rt, made, "onResponseStart", u.closure(rt, raw_on_response_start, "onResponseStart", 4, state, record));
    try u.put(rt, made, "onResponseData", u.closure(rt, raw_on_response_data, "onResponseData", 2, state, record));
    try u.put(rt, made, "onResponseEnd", u.closure(rt, raw_on_response_end, "onResponseEnd", 2, state, record));
    try u.put(rt, made, "onResponseError", u.closure(rt, raw_on_response_error, "onResponseError", 2, state, record));
    try u.put(rt, made, "onRequestUpgrade", u.closure(rt, raw_on_request_upgrade, "onRequestUpgrade", 4, state, record));
    return made;
}

//
// An async iterable over `chunks`, whose next() rejects with Error('boom') after them when
// `throws` is set.
//
fn async_iterable(rt: *Runtime, state: Value, chunks: []const []const u8, throws: bool) Thrown!Value {
    const record = u.plain(rt);
    const list = u.array(rt);
    for (chunks) |chunk| try u.push(rt, list, u.text(rt, chunk));
    try u.put(rt, record, "chunks", list);
    try u.put(rt, record, "index", u.number(0));
    try u.put(rt, record, "throws", u.boolean(throws));
    const iterable = u.plain(rt);
    const key = runtime_state.well_known_symbol(rt, .async_iterator);
    try @import("../object.zig").set_property(rt, iterable, key, u.closure(rt, async_iterator_method, "", 0, state, record));
    return iterable;
}

fn async_iterator_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.context_of(call_info);
    const iterator = u.plain(rt);
    try u.put(rt, iterator, "next", u.closure(rt, async_iterator_next, "next", 0, state, record));
    return iterator;
}

fn async_iterator_next(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = u.context_of(call_info);
    const chunks = try u.get(rt, record, "chunks");
    const position: u64 = @intFromFloat(u.num(try u.get(rt, record, "index")));
    try u.put(rt, record, "index", u.number(@floatFromInt(position + 1)));
    const promise_class = try u.global(rt, "Promise");
    if (position < try u.length_of(rt, chunks)) {
        const result = u.plain(rt);
        try u.put(rt, result, "value", try u.at(rt, chunks, position));
        try u.put(rt, result, "done", false_value);
        return u.call(rt, promise_class, "resolve", &.{result});
    }
    if (u.truthy(try u.get(rt, record, "throws"))) {
        return u.call(rt, promise_class, "reject", &.{try u.construct_global(rt, "Error", &.{u.text(rt, "boom")})});
    }
    const result = u.plain(rt);
    try u.put(rt, result, "value", undefined_value);
    try u.put(rt, result, "done", true_value);
    return u.call(rt, promise_class, "resolve", &.{result});
}

fn raw_body(rt: *Runtime, state: Value, kind: RawBody) Thrown!Value {
    return switch (kind) {
        .none => undefined_value,
        .readable => blk: {
            const list = u.array(rt);
            try u.push(rt, list, u.text(rt, "ab"));
            try u.push(rt, list, u.text(rt, "cd"));
            break :blk u.call(rt, try u.held(rt, state, "Readable"), "from", &.{list});
        },
        .async_iterable => async_iterable(rt, state, &.{ "it", "er" }, false),
        .array => blk: {
            const list = u.array(rt);
            try u.push(rt, list, u.text(rt, "sy"));
            try u.push(rt, list, u.text(rt, "nc"));
            break :blk list;
        },
        .blob => blk: {
            const parts = u.array(rt);
            try u.push(rt, parts, u.text(rt, "blob"));
            const blob = try u.construct_global(rt, "Blob", &.{parts});
            try u.put(rt, blob, "stream", undefined_value);
            break :blk blob;
        },
        .text => u.text(rt, "abc"),
        .long_async => async_iterable(rt, state, &.{"abcdef"}, false),
        .throwing => async_iterable(rt, state, &.{"a"}, true),
    };
}

fn raw_done(rt: *Runtime, state: Value) Thrown!void {
    const waiting = u.num(try u.held(rt, state, "waiting")) - 1;
    node_shared.state_set(rt, state, "waiting", u.number(waiting));
    if (waiting > 0) return;
    node_shared.state_set(rt, state, "scenario", u.number(u.num(try u.held(rt, state, "scenario")) + 1));
    try raw_next(rt, state);
}

fn raw_next(rt: *Runtime, state: Value) Thrown!void {
    const position: usize = @intFromFloat(u.num(try u.held(rt, state, "scenario")));
    if (position >= raw_scenarios.len) {
        const clients = try u.held(rt, state, "clients");
        for ([_][]const u8{ "client", "small", "raw", "lax", "piped", "pool" }) |name| {
            _ = try u.call(rt, try u.get(rt, clients, name), "destroy", &.{});
        }
        _ = try u.call(rt, try u.held(rt, state, "server"), "close", &.{});
        _ = try u.call(rt, try u.held(rt, state, "server"), "closeAllConnections", &.{});
        _ = try u.call(rt, try u.held(rt, state, "rawServer"), "close", &.{});
        return;
    }
    const scenario = raw_scenarios[position];
    node_shared.state_set(rt, state, "waiting", u.number(@floatFromInt(scenario.group)));
    const client = try u.get(rt, try u.held(rt, state, "clients"), scenario.client);
    var member: u32 = 1;
    while (member <= scenario.group) : (member += 1) {
        const opts = u.plain(rt);
        try u.put(rt, opts, "path", u.text(rt, scenario.path));
        try u.put(rt, opts, "method", u.text(rt, scenario.method));
        if (scenario.body != .none) try u.put(rt, opts, "body", try raw_body(rt, state, scenario.body));
        if (scenario.content_length) |length| {
            const headers = u.plain(rt);
            try u.put(rt, headers, "content-length", u.text(rt, length));
            try u.put(rt, opts, "headers", headers);
        }
        if (scenario.reset) try u.put(rt, opts, "reset", true_value);
        if (scenario.upgrade) try u.put(rt, opts, "upgrade", u.text(rt, "test"));
        const tag = if (scenario.group == 1) u.text(rt, scenario.tag) else try u.concat(rt, &.{ u.text(rt, scenario.tag), u.number(@floatFromInt(member)) });
        _ = try u.call(rt, client, "dispatch", &.{ opts, try raw_handler(rt, state, tag, scenario.pause) });
    }
}

fn raw_server_request(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.plain(rt);
    try u.put(rt, record, "req", u.argument(call_info, 0));
    try u.put(rt, record, "res", u.argument(call_info, 1));
    try u.put(rt, record, "chunks", u.array(rt));
    const req = u.argument(call_info, 0);
    _ = try u.call(rt, req, "on", &.{ u.text(rt, "data"), u.closure(rt, raw_server_data, "", 1, state, record) });
    _ = try u.call(rt, req, "on", &.{ u.text(rt, "end"), u.closure(rt, raw_server_end, "", 0, state, record) });
    return undefined_value;
}

fn raw_server_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try u.push(rt, try u.get(rt, u.context_of(call_info), "chunks"), u.argument(call_info, 0));
    return undefined_value;
}

fn or_dash(rt: *Runtime, headers: Value, name: []const u8) Thrown!Value {
    const found = try u.get(rt, headers, name);
    return if (found == undefined_value) u.text(rt, "-") else found;
}

fn raw_server_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = u.context_of(call_info);
    const req = try u.get(rt, record, "req");
    const res = try u.get(rt, record, "res");
    const url = try u.get(rt, req, "url");
    if (u.is_text(rt, url, "/big")) {
        _ = try u.call(rt, res, "end", &.{u.text(rt, "xxxxxxxxxx")});
        return undefined_value;
    }
    if (u.is_text(rt, url, "/head")) {
        _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "connection"), u.text(rt, "keep-alive") });
        _ = try u.call(rt, res, "end", &.{});
        return undefined_value;
    }
    const body = try u.call(rt, try u.call(rt, try u.global(rt, "Buffer"), "concat", &.{try u.get(rt, record, "chunks")}), "toString", &.{});
    const headers = try u.get(rt, req, "headers");
    _ = try u.call(rt, res, "end", &.{try u.concat(rt, &.{ try u.get(rt, req, "method"), u.text(rt, " "), try or_dash(rt, headers, "content-length"), u.text(rt, " "), try or_dash(rt, headers, "transfer-encoding"), u.text(rt, " "), body })});
    return undefined_value;
}

fn raw_server_upgrade(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try u.call(rt, u.argument(call_info, 1), "write", &.{u.text(rt, "HTTP/1.1 101 Switching Protocols\r\nupgrade: test\r\nconnection: upgrade\r\n\r\ntunnel-data")});
    return undefined_value;
}

fn raw_connection(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const socket = u.argument(call_info, 0);
    _ = try u.call(rt, socket, "once", &.{ u.text(rt, "data"), u.closure(rt, raw_connection_data, "", 1, node_shared.state_of(call_info), socket) });
    return undefined_value;
}

fn raw_connection_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const socket = u.context_of(call_info);
    const line = try u.call(rt, u.argument(call_info, 0), "toString", &.{});
    const path = try u.at(rt, try u.call(rt, line, "split", &.{u.text(rt, " ")}), 1);
    if (u.is_text(rt, path, "/until-close")) {
        _ = try u.call(rt, socket, "end", &.{u.text(rt, "HTTP/1.1 200 OK\r\n\r\nuntil close")});
    } else if (u.is_text(rt, path, "/short")) {
        _ = try u.call(rt, socket, "end", &.{u.text(rt, "HTTP/1.1 200 OK\r\ncontent-length: 10\r\n\r\nabc")});
    }
    return undefined_value;
}

fn raw_warning(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const warning = u.argument(call_info, 0);
    try raw_log(rt, node_shared.state_of(call_info), &.{ u.text(rt, "warning "), try u.get(rt, warning, "name"), u.text(rt, " "), try u.get(rt, warning, "code") });
    return undefined_value;
}

fn raw_listening(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const count = u.num(try u.held(rt, state, "listening")) + 1;
    node_shared.state_set(rt, state, "listening", u.number(count));
    if (count < 2) return undefined_value;
    const origin = try u.concat(rt, &.{ u.text(rt, "http://127.0.0.1:"), try u.get(rt, try u.call(rt, try u.held(rt, state, "server"), "address", &.{}), "port") });
    const raw_origin = try u.concat(rt, &.{ u.text(rt, "http://127.0.0.1:"), try u.get(rt, try u.call(rt, try u.held(rt, state, "rawServer"), "address", &.{}), "port") });
    const client_class = try u.held(rt, state, "Client");
    const clients = u.plain(rt);
    const option = struct {
        fn make(runtime: *Runtime, name: []const u8, value: Value) Thrown!Value {
            const made = u.plain(runtime);
            try u.put(runtime, made, name, value);
            return made;
        }
    }.make;
    try u.put(rt, clients, "client", try u.construct(rt, client_class, &.{origin}));
    try u.put(rt, clients, "small", try u.construct(rt, client_class, &.{ origin, try option(rt, "maxResponseSize", u.number(5)) }));
    try u.put(rt, clients, "raw", try u.construct(rt, client_class, &.{ raw_origin, try option(rt, "headersTimeout", u.number(1000)) }));
    try u.put(rt, clients, "lax", try u.construct(rt, client_class, &.{ origin, try option(rt, "strictContentLength", false_value) }));
    try u.put(rt, clients, "piped", try u.construct(rt, client_class, &.{ origin, try option(rt, "pipelining", u.number(2)) }));
    try u.put(rt, clients, "pool", try u.construct(rt, try u.held(rt, state, "Pool"), &.{ origin, try option(rt, "connections", u.number(1)) }));
    node_shared.state_set(rt, state, "clients", clients);
    try raw_next(rt, state);
    return undefined_value;
}

test "requests dispatched to a Client and a Pool call their handler as undici's do" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const state = h.state;
    node_shared.state_set(rt, state, "log", u.array(rt));
    node_shared.state_set(rt, state, "scenario", u.number(0));
    node_shared.state_set(rt, state, "listening", u.number(0));
    const process = try u.global(rt, "process");
    const emit_warning = try u.get(rt, process, "emitWarning");
    try u.put(rt, process, "emitWarning", node_shared.make_plain_function(rt, raw_warning, "emitWarning", 1, state));
    const http = h.modules.export_of("node:http", "default");
    const net = h.modules.export_of("node:net", "default");
    const server = try u.call(rt, http, "createServer", &.{node_shared.make_plain_function(rt, raw_server_request, "", 2, state)});
    _ = try u.call(rt, server, "on", &.{ h.text("upgrade"), node_shared.make_plain_function(rt, raw_server_upgrade, "", 3, state) });
    const raw_server = try u.call(rt, net, "createServer", &.{node_shared.make_plain_function(rt, raw_connection, "", 1, state)});
    node_shared.state_set(rt, state, "server", server);
    node_shared.state_set(rt, state, "rawServer", raw_server);
    const listening = node_shared.make_plain_function(rt, raw_listening, "", 0, state);
    _ = try u.call(rt, server, "listen", &.{ u.number(0), h.text("127.0.0.1"), listening });
    _ = try u.call(rt, raw_server, "listen", &.{ u.number(0), h.text("127.0.0.1"), listening });
    const outcome = event_loop.run_event_loop(rt);
    try u.put(rt, process, "emitWarning", emit_warning);
    const joined = try u.call(rt, try u.held(rt, state, "log"), "join", &.{h.text("\n")});
    try testing.expectEqual(event_loop.Outcome.completed, outcome);
    try expect_text(rt, joined, raw_expected);
}

// ---------------------------------------------------------------------------------------
// An Agent, compose, the legacy handler wrapper and requests cancelled while queued

const composed_expected =
    \\agent start
    \\agent status 200 OK /a
    \\agent data body /a
    \\agent end
    \\stats 1 true ["connected","free","pending","queued","running","size"] 1 0
    \\composed dispatch true other
    \\interceptor /x
    \\composed start
    \\composed status 200 OK /b
    \\composed data body /b
    \\composed end
    \\compose TypeError invalid interceptor, expected function received number
    \\compose TypeError invalid interceptor
    \\compose TypeError invalid interceptor
    \\legacy connect function
    \\legacy headers 200 OK 10 function
    \\legacy data body /c
    \\legacy complete []
    \\wrap handler must be an object
    \\wrapper Argument dispatcher must implement dispatch
    \\pool interceptor true
    \\pooled start
    \\pooled status 200 OK /p
    \\pooled data body /p
    \\pooled end
    \\q1 queued hook
    \\q2 queued hook
    \\pool stats 3 0 3 3
    \\q2 error Error undefined gone
    \\after cancel 2
    \\slow start
    \\slow status 200 OK undefined
    \\slow data slow
    \\slow end
    \\q1 queued hook
    \\q1 start
    \\q1 status 200 OK /q1
    \\q1 data body /q1
    \\q1 end
    \\c1 queued hook
    \\c2 queued hook
    \\client 3 0 3
    \\c2 error Error undefined client gone
    \\client after 2 2
    \\client slow start
    \\client slow status 200 OK undefined
    \\client slow data slow
    \\client slow end
    \\c1 start
    \\c1 status 200 OK /c1
    \\c1 data body /c1
    \\c1 end
    \\closed true true
;

fn c_log(rt: *Runtime, state: Value, parts: []const Value) Thrown!void {
    try u.push(rt, try u.held(rt, state, "c.log"), try u.concat(rt, parts));
}

fn c_server_request(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const req = u.argument(call_info, 0);
    const res = u.argument(call_info, 1);
    const url = try u.get(rt, req, "url");
    if (u.is_text(rt, url, "/slow")) {
        _ = try u.invoke(rt, try u.global(rt, "setTimeout"), undefined_value, &.{ u.closure(rt, c_slow_end, "", 0, state, res), u.number(100) });
        return undefined_value;
    }
    _ = try u.call(rt, res, "setHeader", &.{ u.text(rt, "x-path"), url });
    _ = try u.call(rt, res, "end", &.{try u.concat(rt, &.{ u.text(rt, "body "), url })});
    return undefined_value;
}

fn c_slow_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try u.call(rt, u.context_of(call_info), "end", &.{u.text(rt, "slow")});
    return undefined_value;
}

fn c_tag(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.get(rt, u.context_of(call_info), "tag");
}

fn c_on_request_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try c_log(rt, node_shared.state_of(call_info), &.{ try c_tag(rt, call_info), u.text(rt, " start") });
    return undefined_value;
}

fn c_on_response_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try c_log(rt, node_shared.state_of(call_info), &.{ try c_tag(rt, call_info), u.text(rt, " status "), u.argument(call_info, 1), u.text(rt, " "), u.argument(call_info, 3), u.text(rt, " "), try u.get(rt, u.argument(call_info, 2), "x-path") });
    return undefined_value;
}

fn c_on_response_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try c_log(rt, node_shared.state_of(call_info), &.{ try c_tag(rt, call_info), u.text(rt, " data "), u.argument(call_info, 1) });
    return undefined_value;
}

fn c_on_response_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try c_log(rt, state, &.{ try c_tag(rt, call_info), u.text(rt, " end") });
    try c_done(rt, state);
    return undefined_value;
}

fn c_on_response_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const failure = u.argument(call_info, 1);
    try c_log(rt, state, &.{ try c_tag(rt, call_info), u.text(rt, " error "), try u.get(rt, failure, "name"), u.text(rt, " "), try u.get(rt, failure, "code"), u.text(rt, " "), try u.get(rt, failure, "message") });
    try c_done(rt, state);
    return undefined_value;
}

fn c_handler(rt: *Runtime, state: Value, tag: []const u8) Thrown!Value {
    const record = u.plain(rt);
    try u.put(rt, record, "tag", u.text(rt, tag));
    const made = u.plain(rt);
    try u.put(rt, made, "onRequestStart", u.closure(rt, c_on_request_start, "onRequestStart", 2, state, record));
    try u.put(rt, made, "onResponseStart", u.closure(rt, c_on_response_start, "onResponseStart", 4, state, record));
    try u.put(rt, made, "onResponseData", u.closure(rt, c_on_response_data, "onResponseData", 2, state, record));
    try u.put(rt, made, "onResponseEnd", u.closure(rt, c_on_response_end, "onResponseEnd", 2, state, record));
    try u.put(rt, made, "onResponseError", u.closure(rt, c_on_response_error, "onResponseError", 2, state, record));
    return made;
}

fn legacy_connect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try c_log(rt, node_shared.state_of(call_info), &.{ u.text(rt, "legacy connect "), u.text(rt, if (u.is_function(rt, u.argument(call_info, 0))) "function" else "other") });
    return undefined_value;
}

fn legacy_headers(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try c_log(rt, node_shared.state_of(call_info), &.{
        u.text(rt, "legacy headers "),         u.argument(call_info, 0), u.text(rt, " "),
        u.argument(call_info, 3),              u.text(rt, " "),          try u.get(rt, u.argument(call_info, 1), "length"),
        u.text(rt, " "),                       u.text(rt, if (u.is_function(rt, u.argument(call_info, 2))) "function" else "other"),
    });
    return true_value;
}

fn legacy_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try c_log(rt, node_shared.state_of(call_info), &.{ u.text(rt, "legacy data "), u.argument(call_info, 0) });
    return true_value;
}

fn legacy_complete(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try c_log(rt, state, &.{ u.text(rt, "legacy complete "), try u.call(rt, try u.global(rt, "JSON"), "stringify", &.{u.argument(call_info, 0)}) });
    try c_done(rt, state);
    return undefined_value;
}

fn legacy_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try c_log(rt, state, &.{ u.text(rt, "legacy error "), try u.get(rt, u.argument(call_info, 0), "message") });
    try c_done(rt, state);
    return undefined_value;
}

fn legacy_handler(rt: *Runtime, state: Value) Thrown!Value {
    const made = u.plain(rt);
    try u.put(rt, made, "onConnect", node_shared.make_plain_function(rt, legacy_connect, "onConnect", 1, state));
    try u.put(rt, made, "onHeaders", node_shared.make_plain_function(rt, legacy_headers, "onHeaders", 4, state));
    try u.put(rt, made, "onData", node_shared.make_plain_function(rt, legacy_data, "onData", 1, state));
    try u.put(rt, made, "onComplete", node_shared.make_plain_function(rt, legacy_complete, "onComplete", 1, state));
    try u.put(rt, made, "onError", node_shared.make_plain_function(rt, legacy_error, "onError", 1, state));
    return made;
}

// (dispatch) => (opts, handler) => { log(...); return dispatch({ ...opts, path: '/b' }, handler) }
fn rewrite_interceptor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.closure(rt, rewrite_dispatch, "", 2, node_shared.state_of(call_info), u.argument(call_info, 0));
}

fn rewrite_dispatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const opts = u.argument(call_info, 0);
    try c_log(rt, state, &.{ u.text(rt, "interceptor "), try u.get(rt, opts, "path") });
    const changes = u.plain(rt);
    try u.put(rt, changes, "path", u.text(rt, "/b"));
    const copied = try u.call(rt, try u.global(rt, "Object"), "assign", &.{ u.plain(rt), opts, changes });
    return u.invoke(rt, u.context_of(call_info), undefined_value, &.{ copied, u.argument(call_info, 1) });
}

// (dispatch) => (opts, handler) => { log(origin); return dispatch(opts, handler) }
fn origin_interceptor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.closure(rt, origin_dispatch, "", 2, node_shared.state_of(call_info), u.argument(call_info, 0));
}

fn origin_dispatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const opts = u.argument(call_info, 0);
    const starts = try u.call(rt, try u.get(rt, opts, "origin"), "startsWith", &.{u.text(rt, "http://127.0.0.1")});
    try c_log(rt, state, &.{ u.text(rt, "pool interceptor "), starts });
    return u.invoke(rt, u.context_of(call_info), undefined_value, &.{ opts, u.argument(call_info, 1) });
}

fn null_interceptor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return null_value;
}

fn short_interceptor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.closure(rt, null_interceptor, "", 1, node_shared.state_of(call_info), u.argument(call_info, 0));
}

fn queued_hook(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const tag = u.context_of(call_info);
    try c_log(rt, state, &.{ tag, u.text(rt, " queued hook") });
    _ = try u.call(rt, try u.held(rt, state, "c.cancels"), "set", &.{ tag, u.argument(call_info, 0) });
    return undefined_value;
}

fn cancel(rt: *Runtime, state: Value, tag: []const u8, message: []const u8) Thrown!void {
    const callee = try u.call(rt, try u.held(rt, state, "c.cancels"), "get", &.{u.text(rt, tag)});
    _ = try u.invoke(rt, callee, undefined_value, &.{try u.construct_global(rt, "Error", &.{u.text(rt, message)})});
}

fn c_options(rt: *Runtime, state: Value, path: []const u8, hook: ?[]const u8) Thrown!Value {
    const opts = u.plain(rt);
    try u.put(rt, opts, "path", u.text(rt, path));
    try u.put(rt, opts, "method", u.text(rt, "GET"));
    if (hook) |tag| try u.sput(rt, state, opts, "kQueuedAbort", u.closure(rt, queued_hook, "", 1, state, u.text(rt, tag)));
    return opts;
}

fn c_origin_options(rt: *Runtime, state: Value, path: []const u8) Thrown!Value {
    const opts = try c_options(rt, state, path, null);
    try u.put(rt, opts, "origin", try u.held(rt, state, "c.origin"));
    return opts;
}

fn c_thrown_log(rt: *Runtime, state: Value, prefix: []const u8, with_name: bool) Thrown!void {
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    if (with_name) {
        try c_log(rt, state, &.{ u.text(rt, prefix), try u.get(rt, thrown, "name"), u.text(rt, " "), try u.get(rt, thrown, "message") });
    } else {
        try c_log(rt, state, &.{ u.text(rt, prefix), try u.get(rt, thrown, "message") });
    }
}

fn c_done(rt: *Runtime, state: Value) Thrown!void {
    const waiting = u.num(try u.held(rt, state, "c.waiting")) - 1;
    node_shared.state_set(rt, state, "c.waiting", u.number(waiting));
    if (waiting > 0) return;
    node_shared.state_set(rt, state, "c.stage", u.number(u.num(try u.held(rt, state, "c.stage")) + 1));
    // The next stage runs as the reference program's `await` resumes: in a microtask,
    // once the dispatcher has finished with the request that just ended.
    _ = try u.invoke(rt, try u.global(rt, "queueMicrotask"), undefined_value, &.{node_shared.make_plain_function(rt, c_next_stage, "", 0, state)});
}

fn c_next_stage(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try c_stage(rt, node_shared.state_of(call_info));
    return undefined_value;
}

fn c_wait(rt: *Runtime, state: Value, count: f64) void {
    node_shared.state_set(rt, state, "c.waiting", u.number(count));
}

fn c_stage(rt: *Runtime, state: Value) Thrown!void {
    const stage: u32 = @intFromFloat(u.num(try u.held(rt, state, "c.stage")));
    const agent = try u.held(rt, state, "c.agent");
    switch (stage) {
        0 => {
            c_wait(rt, state, 1);
            _ = try u.call(rt, agent, "dispatch", &.{ try c_origin_options(rt, state, "/a"), try c_handler(rt, state, "agent") });
        },
        1 => {
            const origin = try u.held(rt, state, "c.origin");
            const stats = try u.get(rt, agent, "stats");
            const keys = try u.call(rt, try u.global(rt, "Object"), "keys", &.{stats});
            const key = try u.at(rt, keys, 0);
            const entry = try u.call(rt, try u.global(rt, "Reflect"), "get", &.{ stats, key });
            const entry_keys = try u.call(rt, try u.global(rt, "Object"), "keys", &.{entry});
            try c_log(rt, state, &.{
                u.text(rt, "stats "),                                                  try u.get(rt, keys, "length"),
                u.text(rt, " "),                                                       u.boolean(try value_equals(rt, key, origin)),
                u.text(rt, " "),                                                       try u.call(rt, try u.global(rt, "JSON"), "stringify", &.{entry_keys}),
                u.text(rt, " "),                                                       try u.get(rt, entry, "connected"),
                u.text(rt, " "),                                                       try u.get(rt, entry, "running"),
            });
            const composed = try u.call(rt, agent, "compose", &.{ node_shared.make_plain_function(rt, rewrite_interceptor, "", 1, state), null_value });
            const same_stats = (try u.get(rt, composed, "stats")) == (try u.get(rt, agent, "stats"));
            try c_log(rt, state, &.{ u.text(rt, "composed dispatch "), u.boolean((try u.get(rt, composed, "dispatch")) != (try u.get(rt, agent, "dispatch"))), u.text(rt, if (same_stats) " same" else " other") });
            c_wait(rt, state, 1);
            _ = try u.call(rt, composed, "dispatch", &.{ try c_origin_options(rt, state, "/x"), try c_handler(rt, state, "composed") });
        },
        2 => {
            const bad = [_]Value{
                u.number(1),
                node_shared.make_plain_function(rt, null_interceptor, "", 0, state),
                node_shared.make_plain_function(rt, short_interceptor, "", 1, state),
            };
            for (bad) |interceptor| {
                if (u.call(rt, agent, "compose", &.{interceptor})) |_| {
                    try c_log(rt, state, &.{u.text(rt, "compose ok")});
                } else |_| {
                    try c_thrown_log(rt, state, "compose ", true);
                }
            }
            const wrapper = try u.construct(rt, try u.held(rt, state, "Dispatcher1Wrapper"), &.{agent});
            c_wait(rt, state, 1);
            _ = try u.call(rt, wrapper, "dispatch", &.{ try c_origin_options(rt, state, "/c"), try legacy_handler(rt, state) });
        },
        3 => {
            const wrapper_class = try u.held(rt, state, "Dispatcher1Wrapper");
            if (u.call(rt, wrapper_class, "wrapHandler", &.{null_value})) |_| {} else |_| try c_thrown_log(rt, state, "wrap ", false);
            if (u.construct(rt, wrapper_class, &.{u.plain(rt)})) |_| {} else |_| try c_thrown_log(rt, state, "wrapper ", false);
            const options = u.plain(rt);
            try u.put(rt, options, "connections", u.number(1));
            const pool = try u.construct(rt, try u.held(rt, state, "Pool"), &.{ try u.held(rt, state, "c.origin"), options });
            node_shared.state_set(rt, state, "c.pool", pool);
            const composed = try u.call(rt, pool, "compose", &.{node_shared.make_plain_function(rt, origin_interceptor, "", 1, state)});
            c_wait(rt, state, 1);
            _ = try u.call(rt, composed, "dispatch", &.{ try c_options(rt, state, "/p", null), try c_handler(rt, state, "pooled") });
        },
        4 => {
            const pool = try u.held(rt, state, "c.pool");
            c_wait(rt, state, 3);
            _ = try u.call(rt, pool, "dispatch", &.{ try c_options(rt, state, "/slow", null), try c_handler(rt, state, "slow") });
            _ = try u.call(rt, pool, "dispatch", &.{ try c_options(rt, state, "/q1", "q1"), try c_handler(rt, state, "q1") });
            _ = try u.call(rt, pool, "dispatch", &.{ try c_options(rt, state, "/q2", "q2"), try c_handler(rt, state, "q2") });
            const stats = try u.get(rt, pool, "stats");
            try c_log(rt, state, &.{
                u.text(rt, "pool stats "), try u.get(rt, stats, "queued"),  u.text(rt, " "), try u.get(rt, stats, "running"),
                u.text(rt, " "),           try u.get(rt, stats, "size"),    u.text(rt, " "), try u.get(rt, stats, "pending"),
            });
            try cancel(rt, state, "q2", "gone");
            try c_log(rt, state, &.{ u.text(rt, "after cancel "), try u.get(rt, try u.get(rt, pool, "stats"), "queued") });
            try cancel(rt, state, "q2", "again");
        },
        5 => {
            const client = try u.construct(rt, try u.held(rt, state, "Client"), &.{try u.held(rt, state, "c.origin")});
            node_shared.state_set(rt, state, "c.client", client);
            c_wait(rt, state, 3);
            _ = try u.call(rt, client, "dispatch", &.{ try c_options(rt, state, "/slow", null), try c_handler(rt, state, "client slow") });
            _ = try u.call(rt, client, "dispatch", &.{ try c_options(rt, state, "/c1", "c1"), try c_handler(rt, state, "c1") });
            _ = try u.call(rt, client, "dispatch", &.{ try c_options(rt, state, "/c2", "c2"), try c_handler(rt, state, "c2") });
            const stats = try u.get(rt, client, "stats");
            try c_log(rt, state, &.{ u.text(rt, "client "), try u.get(rt, stats, "pending"), u.text(rt, " "), try u.get(rt, stats, "running"), u.text(rt, " "), try u.get(rt, stats, "size") });
            try cancel(rt, state, "c2", "client gone");
            const after = try u.get(rt, client, "stats");
            try c_log(rt, state, &.{ u.text(rt, "client after "), try u.get(rt, after, "pending"), u.text(rt, " "), try u.get(rt, after, "size") });
        },
        6 => {
            const closing = try u.call(rt, try u.held(rt, state, "c.pool"), "close", &.{});
            _ = try u.call(rt, closing, "then", &.{node_shared.make_plain_function(rt, c_pool_closed, "", 0, state)});
        },
        else => {},
    }
}

fn c_pool_closed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const closing = try u.call(rt, try u.held(rt, state, "c.client"), "close", &.{});
    _ = try u.call(rt, closing, "then", &.{node_shared.make_plain_function(rt, c_client_closed, "", 0, state)});
    return undefined_value;
}

fn c_client_closed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const closing = try u.call(rt, try u.held(rt, state, "c.agent"), "close", &.{});
    _ = try u.call(rt, closing, "then", &.{node_shared.make_plain_function(rt, c_agent_closed, "", 0, state)});
    return undefined_value;
}

fn c_agent_closed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try c_log(rt, state, &.{ u.text(rt, "closed "), try u.get(rt, try u.held(rt, state, "c.pool"), "closed"), u.text(rt, " "), try u.get(rt, try u.held(rt, state, "c.agent"), "closed") });
    _ = try u.call(rt, try u.held(rt, state, "c.server"), "close", &.{});
    return undefined_value;
}

fn value_equals(rt: *Runtime, left: Value, right: Value) Thrown!bool {
    return u.truthy(try u.call(rt, try u.global(rt, "Object"), "is", &.{ left, right }));
}

fn c_listening(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const origin = try u.concat(rt, &.{ u.text(rt, "http://127.0.0.1:"), try u.get(rt, try u.call(rt, try u.held(rt, state, "c.server"), "address", &.{}), "port") });
    node_shared.state_set(rt, state, "c.origin", origin);
    node_shared.state_set(rt, state, "c.agent", try u.construct(rt, try u.held(rt, state, "Agent"), &.{}));
    try c_stage(rt, state);
    return undefined_value;
}

test "an Agent, compose, the legacy handler wrapper and queued cancels act as undici's do" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const rt = h.rt;
    const state = h.state;
    node_shared.state_set(rt, state, "c.log", u.array(rt));
    node_shared.state_set(rt, state, "c.stage", u.number(0));
    node_shared.state_set(rt, state, "c.cancels", try u.construct_global(rt, "Map", &.{}));
    const http = h.modules.export_of("node:http", "default");
    const server = try u.call(rt, http, "createServer", &.{node_shared.make_plain_function(rt, c_server_request, "", 2, state)});
    node_shared.state_set(rt, state, "c.server", server);
    _ = try u.call(rt, server, "listen", &.{ u.number(0), h.text("127.0.0.1"), node_shared.make_plain_function(rt, c_listening, "", 0, state) });
    const outcome = event_loop.run_event_loop(rt);
    const joined = try u.call(rt, try u.held(rt, state, "c.log"), "join", &.{h.text("\n")});
    try testing.expectEqual(event_loop.Outcome.completed, outcome);
    try expect_text(rt, joined, composed_expected);
}
