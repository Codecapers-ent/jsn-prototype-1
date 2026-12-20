//
// Tests node-http2-server.zig. Each test builds the state record as evaluate_http2 does,
// from a runtime with every native module evaluated: the coded errors, validators and
// modules, core.js's symbols, then setup_util, setup_binding, setup_compat,
// setup_stream_base, setup_streams and setup_core (setup_sessions, then setup_servers).
// The expected values are node v26.15.0's, read by running the same calls on node's own
// node:http2: errors by name, code and message, results as JSON, and, for the servers and
// clients talking over loopback through the event loop, the order of their events as the
// same program logs them under node.
//

const std = @import("std");
const builtin = @import("builtin");
const array = @import("../array.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const http2 = @import("node-http2.zig");
const http2_binding = @import("node-http2-binding.zig");
const http2_compat = @import("node-http2-compat.zig");
const http2_stream = @import("node-http2-stream.zig");
const http2_util = @import("node-http2-util.zig");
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
// The coded errors node-http2.zig reads into the state.
//
const error_names = [_][]const u8{
    "ERR_HTTP2_ALTSVC_INVALID_ORIGIN",          "ERR_HTTP2_ALTSVC_LENGTH",
    "ERR_HTTP2_CONNECT_AUTHORITY",              "ERR_HTTP2_CONNECT_PATH",
    "ERR_HTTP2_CONNECT_SCHEME",                 "ERR_HTTP2_GOAWAY_SESSION",
    "ERR_HTTP2_HEADERS_AFTER_RESPOND",          "ERR_HTTP2_HEADERS_SENT",
    "ERR_HTTP2_HEADER_SINGLE_VALUE",            "ERR_HTTP2_INFO_STATUS_NOT_ALLOWED",
    "ERR_HTTP2_INVALID_CONNECTION_HEADERS",     "ERR_HTTP2_INVALID_HEADER_VALUE",
    "ERR_HTTP2_INVALID_INFO_STATUS",            "ERR_HTTP2_INVALID_ORIGIN",
    "ERR_HTTP2_INVALID_PACKED_SETTINGS_LENGTH", "ERR_HTTP2_INVALID_PSEUDOHEADER",
    "ERR_HTTP2_INVALID_SESSION",                "ERR_HTTP2_INVALID_SETTING_VALUE",
    "ERR_HTTP2_INVALID_STREAM",                 "ERR_HTTP2_MAX_PENDING_SETTINGS_ACK",
    "ERR_HTTP2_NESTED_PUSH",                    "ERR_HTTP2_NO_MEM",
    "ERR_HTTP2_NO_SOCKET_MANIPULATION",         "ERR_HTTP2_ORIGIN_LENGTH",
    "ERR_HTTP2_OUT_OF_STREAMS",                 "ERR_HTTP2_PAYLOAD_FORBIDDEN",
    "ERR_HTTP2_PING_CANCEL",                    "ERR_HTTP2_PING_LENGTH",
    "ERR_HTTP2_PSEUDOHEADER_NOT_ALLOWED",       "ERR_HTTP2_PUSH_DISABLED",
    "ERR_HTTP2_SEND_FILE",                      "ERR_HTTP2_SEND_FILE_NOSEEK",
    "ERR_HTTP2_SESSION_ERROR",                  "ERR_HTTP2_SETTINGS_CANCEL",
    "ERR_HTTP2_SOCKET_BOUND",                   "ERR_HTTP2_SOCKET_UNBOUND",
    "ERR_HTTP2_STATUS_101",                     "ERR_HTTP2_STATUS_INVALID",
    "ERR_HTTP2_STREAM_CANCEL",                  "ERR_HTTP2_STREAM_ERROR",
    "ERR_HTTP2_STREAM_SELF_DEPENDENCY",         "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS",
    "ERR_HTTP2_TOO_MANY_INVALID_FRAMES",        "ERR_HTTP2_TOO_MANY_ORIGINS",
    "ERR_HTTP2_TRAILERS_ALREADY_SENT",          "ERR_HTTP2_TRAILERS_NOT_READY",
    "ERR_HTTP2_UNSUPPORTED_PROTOCOL",           "ERR_INVALID_CHAR",
    "ERR_INVALID_HTTP_TOKEN",                   "ERR_SOCKET_CLOSED",
    "ERR_STREAM_WRITE_AFTER_END",               "ERR_INVALID_ARG_TYPE",
    "ERR_INVALID_ARG_VALUE",                    "ERR_OUT_OF_RANGE",
};

//
// The validators and AbortError node-http2.zig reads from node:internal/errors.
//
const validator_names = [_][]const u8{
    "validateString",  "validateFunction", "validateObject", "validateNumber",
    "validateInteger", "validateBoolean",  "validateBuffer", "validateAbortSignal",
    "AbortError",
};

//
// A runtime with every native module evaluated and the http2 state set up as
// evaluate_http2 sets it up.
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
        const codes = self.modules.export_of("node:internal/errors", "codes");
        for (error_names) |name| {
            node_shared.state_set(rt, state, name, try node_shared.property(rt, codes, name));
        }
        for (validator_names) |name| {
            node_shared.state_set(rt, state, name, self.modules.export_of("node:internal/errors", name));
        }
        const m = &self.modules;
        node_shared.state_set(rt, state, "EventEmitter", m.export_of("node:events", "EventEmitter"));
        node_shared.state_set(rt, state, "addAbortListener", m.export_of("node:events", "addAbortListener"));
        node_shared.state_set(rt, state, "Stream", m.export_of("node:stream", "default"));
        node_shared.state_set(rt, state, "Readable", m.export_of("node:stream", "Readable"));
        node_shared.state_set(rt, state, "Duplex", m.export_of("node:stream", "Duplex"));
        const net = m.export_of("node:net", "default");
        node_shared.state_set(rt, state, "net", net);
        node_shared.state_set(rt, state, "netState", try node_shared.property(rt, net, "_jsnState"));
        node_shared.state_set(rt, state, "Buffer", m.export_of("node:buffer", "Buffer"));
        node_shared.state_set(rt, state, "FastBuffer", m.export_of("node:internal/buffer", "FastBuffer"));
        node_shared.state_set(rt, state, "readUInt16BE", m.export_of("node:internal/buffer", "readUInt16BE"));
        node_shared.state_set(rt, state, "readUInt32BE", m.export_of("node:internal/buffer", "readUInt32BE"));
        node_shared.state_set(rt, state, "process", m.export_of("node:internal/globals/process", "default"));
        node_shared.state_set(rt, state, "URL", m.export_of("node:url", "URL"));
        node_shared.state_set(rt, state, "http", m.export_of("node:http", "default"));
        node_shared.state_set(rt, state, "dc", m.export_of("node:diagnostics_channel", "default"));
        node_shared.state_set(rt, state, "fs", m.export_of("node:fs", "default"));
        node_shared.state_set(rt, state, "util", m.export_of("node:util", "default"));
        node_shared.state_set(rt, state, "promisify", m.export_of("node:util", "promisify"));
        node_shared.state_set(rt, state, "format", m.export_of("node:util", "format"));
        node_shared.state_set(rt, state, "isArrayBufferView", m.export_of("node:internal/util/types", "isArrayBufferView"));
        node_shared.state_set(rt, state, "setImmediate", m.export_of("node:timers", "setImmediate"));
        node_shared.state_set(rt, state, "setTimeout", m.export_of("node:timers", "setTimeout"));
        node_shared.state_set(rt, state, "clearTimeout", m.export_of("node:timers", "clearTimeout"));
        node_shared.state_set(rt, state, "AsyncResource", m.export_of("node:async_hooks", "AsyncResource"));
        node_shared.state_set(rt, state, "fsPromises", m.export_of("node:fs/promises", "default"));
        node_shared.state_set(rt, state, "assert", m.export_of("node:assert", "default"));
        const empty = object.create_object(rt, null_value);
        _ = try object.set_integrity_level(rt, empty, true);
        node_shared.state_set(rt, state, "kEmptyObject", empty);
        http2.setup_core_symbols(rt, state);
        try http2_util.setup_util(rt, state);
        try http2_binding.setup_binding(rt, state);
        try http2_compat.setup_compat(rt, state);
        try http2_stream.setup_stream_base(rt, state);
        try http2_stream.setup_streams(rt, state);
        try http2.setup_core(rt, state);
    }

    fn deinit(self: *Harness) void {
        self.modules.deinit(self.rt);
        self.host.deinit();
    }

    fn get(self: *Harness, name: []const u8) Value {
        return node_shared.state_get(self.rt, self.state, name) catch unreachable;
    }

    //
    // Calls the state's function `name` with `arguments`.
    //
    fn call(self: *Harness, name: []const u8, arguments: []const Value) Outcome {
        return test_runtime.outcome_of(self.rt, function.call(self.rt, self.get(name), undefined_value, arguments));
    }

    //
    // Calls target.name(...arguments).
    //
    fn method(self: *Harness, target: Value, name: []const u8, arguments: []const Value) Outcome {
        return test_runtime.outcome_of(self.rt, node_shared.call_method(self.rt, target, name, arguments));
    }

    fn run_loop(self: *Harness) !void {
        switch (event_loop.run_event_loop(self.rt)) {
            .uncaught => |thrown| {
                const shown = node_shared.call_method(self.rt, self.get("util"), "inspect", &.{thrown}) catch undefined_value;
                if (value_module.is_string(shown)) {
                    const bytes = try text_of(self.rt, shown);
                    defer testing.allocator.free(bytes);
                    std.debug.print("uncaught: {s}\n", .{bytes});
                }
                const log = node_shared.state_get(self.rt, self.state, "test.log") catch undefined_value;
                if (value_module.is_object(log)) {
                    const joined = try node_shared.call_method(self.rt, log, "join", &.{text(self.rt, "|")});
                    const bytes = try text_of(self.rt, joined);
                    defer testing.allocator.free(bytes);
                    std.debug.print("log: {s}\n", .{bytes});
                }
                return error.TestUnexpectedThrow;
            },
            .unhandled_rejection => return error.TestUnhandledRejection,
            .completed => {},
        }
    }

    //
    // Makes a Buffer of `bytes`.
    //
    fn buffer(self: *Harness, bytes: []const u8) !Value {
        var values: [64]Value = undefined;
        for (bytes, 0..) |byte, index| {
            values[index] = number(@floatFromInt(byte));
        }
        const list = array.create_array_from(self.rt, values[0..bytes.len]);
        return node_shared.call_method(self.rt, self.get("Buffer"), "from", &.{list});
    }
};

fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

fn number(held: f64) Value {
    return value_module.from_number(held);
}

//
// Makes a plain object from name and value pairs, in order.
//
fn make_object(rt: *Runtime, fields: []const struct { []const u8, Value }) !Value {
    const made = object.create_plain_object(rt);
    for (fields) |entry| {
        try node_shared.set_property(rt, made, entry[0], entry[1]);
    }
    return made;
}

//
// Returns the text of a string value, for comparing.
//
fn text_of(rt: *Runtime, held: Value) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(testing.allocator);
    try string.append_utf8(rt, &out, testing.allocator, held, false);
    return out.toOwnedSlice(testing.allocator);
}

//
// Returns the value a call returned, failing the test when it threw.
//
fn value_of(outcome: Outcome) !Value {
    return switch (outcome) {
        .value => |value| value,
        .thrown => error.TestUnexpectedThrow,
    };
}

//
// Checks that JSON.stringify(value) is `expected`.
//
fn expect_json(rt: *Runtime, value: Value, expected: []const u8) !void {
    const made = try test_runtime.call_value(rt, "JSON.stringify", undefined_value, &.{value});
    const actual = try text_of(rt, made);
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

//
// Checks that a call returned a value whose JSON is `expected`.
//
fn expect_json_outcome(rt: *Runtime, outcome: Outcome, expected: []const u8) !void {
    switch (outcome) {
        .value => |value| try expect_json(rt, value, expected),
        .thrown => |thrown| {
            const message = node_shared.property(rt, thrown, "message") catch undefined_value;
            if (value_module.is_string(message)) {
                const shown = try text_of(rt, message);
                defer testing.allocator.free(shown);
                std.debug.print("unexpected throw: {s}\n", .{shown});
            }
            return error.TestUnexpectedThrow;
        },
    }
}

//
// Checks that a call threw an error with node's name, code and message.
//
fn expect_error(rt: *Runtime, outcome: Outcome, name: []const u8, code: []const u8, message: []const u8) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const fields = [_]struct { []const u8, []const u8 }{
                .{ "name", name }, .{ "code", code }, .{ "message", message },
            };
            for (fields) |entry| {
                const held = try node_shared.property(rt, thrown, entry[0]);
                try testing.expect(value_module.is_string(held));
                const actual = try text_of(rt, held);
                defer testing.allocator.free(actual);
                try testing.expectEqualStrings(entry[1], actual);
            }
        },
    }
}

test "getUnpackedSettings reads every setting in node's order and keys" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const payload = try harness.buffer(&.{
        0, 1, 0, 0, 0x10, 0,    0, 2, 0, 0, 0,    0, 0, 3, 0, 0, 0,    100,
        0, 4, 0, 0, 0xff, 0xff, 0, 5, 0, 0, 0x40, 0, 0, 6, 0, 0, 0x10, 0,
        0, 8, 0, 0, 0,    1,    0, 9, 0, 0, 0,    7, 0, 1, 0, 0, 0,    5,
    });
    try expect_json_outcome(rt, harness.call("getUnpackedSettings", &.{payload}),
        \\{"headerTableSize":5,"enablePush":false,"maxConcurrentStreams":100,"initialWindowSize":65535,"maxFrameSize":16384,"maxHeaderSize":4096,"maxHeaderListSize":4096,"enableConnectProtocol":true,"customSettings":{"9":7}}
    );
    // options null skips the validation.
    const large = try harness.buffer(&.{ 0, 4, 0x80, 0, 0, 0 });
    try expect_json_outcome(rt, harness.call("getUnpackedSettings", &.{ large, null_value }),
        \\{"initialWindowSize":2147483648}
    );
}

test "getUnpackedSettings checks its buffer as node does" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try expect_error(rt, harness.call("getUnpackedSettings", &.{try harness.buffer(&.{ 0, 1, 0 })}), "RangeError", "ERR_HTTP2_INVALID_PACKED_SETTINGS_LENGTH", "Packed settings length must be a multiple of six");
    try expect_error(rt, harness.call("getUnpackedSettings", &.{text(rt, "abc")}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"buf\" argument must be an instance of Buffer or TypedArray. Received type string ('abc')");
    const buffer_class = test_runtime.lookup(rt, "ArrayBuffer");
    const data_view_class = test_runtime.lookup(rt, "DataView");
    const backing = try function.construct(rt, buffer_class, &.{number(6)}, buffer_class);
    const data_view = try function.construct(rt, data_view_class, &.{backing}, data_view_class);
    try expect_error(rt, harness.call("getUnpackedSettings", &.{data_view}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"buf\" argument must be an instance of Buffer or TypedArray. Received an instance of DataView");
}

test "the option checks of createServer and connect match node's" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try expect_error(rt, harness.call("createServer", &.{try make_object(rt, &.{.{ "settings", number(5) }})}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.settings\" property must be of type object. Received type number (5)");
    try expect_error(rt, harness.call("createServer", &.{number(5)}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object. Received type number (5)");
    try expect_error(rt, harness.call("createServer", &.{try make_object(rt, &.{.{ "remoteCustomSettings", number(5) }})}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.remoteCustomSettings\" property must be an instance of Array. Received type number (5)");
    var many: [11]Value = undefined;
    @memset(&many, number(1));
    try expect_error(rt, harness.call("createServer", &.{try make_object(rt, &.{.{ "remoteCustomSettings", array.create_array_from(rt, &many) }})}), "Error", "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS", "Number of custom settings exceeds MAX_ADDITIONAL_SETTINGS");
    try expect_error(rt, harness.call("createServer", &.{try make_object(rt, &.{.{ "strictSingleValueFields", number(1) }})}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.strictSingleValueFields\" property must be of type boolean. Received type number (1)");
    try expect_error(rt, harness.call("createServer", &.{try make_object(rt, &.{.{ "connectionWindowSize", number(0) }})}), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.connectionWindowSize\" is out of range. It must be >= 1 && <= 2147483647. Received 0");
    try expect_error(rt, harness.call("createServer", &.{try make_object(rt, &.{.{ "maxSessionInvalidFrames", number(-1) }})}), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.maxSessionInvalidFrames\" is out of range. It must be >= 0 && <= 4294967295. Received -1");
    try expect_error(rt, harness.call("createServer", &.{try make_object(rt, &.{.{ "maxSessionRejectedStreams", text(rt, "x") }})}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.maxSessionRejectedStreams\" property must be of type number. Received type string ('x')");
    try expect_error(rt, harness.call("createServer", &.{try make_object(rt, &.{.{ "unknownProtocolTimeout", number(1.5) }})}), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.unknownProtocolTimeout\" is out of range. It must be an integer. Received 1.5");
    try expect_error(rt, harness.call("connect", &.{text(rt, "ftp://x")}), "Error", "ERR_HTTP2_UNSUPPORTED_PROTOCOL", "protocol \"ftp:\" is unsupported.");
    // Departure: jsn has no node:tls, so https: is unsupported too.
    try expect_error(rt, harness.call("connect", &.{text(rt, "https://x")}), "Error", "ERR_HTTP2_UNSUPPORTED_PROTOCOL", "protocol \"https:\" is unsupported.");
    try expect_error(rt, harness.call("connect", &.{ text(rt, "http://x"), number(5) }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object. Received type number (5)");
    try expect_error(rt, harness.call("connect", &.{ text(rt, "http://x"), try make_object(rt, &.{.{ "maxOriginSetSize", number(-1) }}) }), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.maxOriginSetSize\" is out of range. It must be >= 0. Received -1");
    try expect_error(rt, harness.call("connect", &.{number(5)}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"authority\" argument must be of type string or an instance of URL or Object. Received type number (5)");
    try expect_error(rt, harness.call("connect", &.{try make_object(rt, &.{.{ "protocol", text(rt, "gopher:") }})}), "Error", "ERR_HTTP2_UNSUPPORTED_PROTOCOL", "protocol \"gopher:\" is unsupported.");
}

test "Http2Server's form and options match node's" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const custom = array.create_array_from(rt, &.{ number(1), number(2) });
    const given = try make_object(rt, &.{.{ "remoteCustomSettings", custom }});
    const server = try value_of(harness.call("createServer", &.{given}));
    const server_class = harness.get("Http2Server");
    const net_server = try node_shared.property(rt, harness.get("net"), "Server");
    try testing.expect(try @import("../operators.zig").instance_of(rt, server, server_class));
    try testing.expect(try @import("../operators.zig").instance_of(rt, server, net_server));
    const options = try object.get_property(rt, server, harness.get("kOptions"));
    const keys = try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{options});
    try expect_json(rt, keys,
        \\["remoteCustomSettings","settings","strictSingleValueFields","unknownProtocolTimeout","http1Options","Http2ServerRequest","Http2ServerResponse"]
    );
    try testing.expect(try node_shared.property(rt, options, "remoteCustomSettings") != custom);
    try testing.expectEqual(number(10000), try node_shared.property(rt, options, "unknownProtocolTimeout"));
    try testing.expectEqual(harness.get("Http2ServerRequest"), try node_shared.property(rt, options, "Http2ServerRequest"));
    const own = try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{server});
    try expect_json(rt, own,
        \\["_events","_eventsCount","_maxListeners","_connections","_handle","_usingWorkers","_workers","_unref","_listeningId","allowHalfOpen","pauseOnConnect","noDelay","keepAlive","keepAliveInitialDelay","highWaterMark","timeout"]
    );
    const prototype = try node_shared.property(rt, server_class, "prototype");
    const names = try test_runtime.call_value(rt, "Object.getOwnPropertyNames", undefined_value, &.{prototype});
    try expect_json(rt, names,
        \\["constructor","setTimeout","updateSettings","close"]
    );
    try expect_error(rt, harness.method(server, "setTimeout", &.{ number(5), text(rt, "x") }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function. Received type string ('x')");
    try test_runtime.expect_value(harness.method(server, "setTimeout", &.{number(7)}), server);
    try testing.expectEqual(number(7), try node_shared.property(rt, server, "timeout"));
    try expect_error(rt, harness.method(server, "updateSettings", &.{null_value}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"settings\" argument must be of type object. Received null");
    try test_runtime.expect_value(harness.method(server, "updateSettings", &.{try make_object(rt, &.{.{ "enablePush", false_value }})}), undefined_value);
    try expect_json(rt, try node_shared.property(rt, options, "settings"),
        \\{"enablePush":false}
    );
    const listeners = try node_shared.call_method(rt, server, "listeners", &.{text(rt, "connection")});
    try testing.expectEqual(harness.get("connectionListener"), try node_shared.array_at(rt, listeners, 0));
}

test "getPackedSettings packs as node does" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const packed_settings = try value_of(harness.call("getPackedSettings", &.{try make_object(rt, &.{ .{ "headerTableSize", number(4096) }, .{ "enablePush", false_value } })}));
    try test_runtime.expect_text(rt, harness.method(packed_settings, "toString", &.{text(rt, "hex")}), "000100001000000200000000");
    try expect_error(rt, harness.call("getPackedSettings", &.{null_value}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"settings\" argument must be of type object. Received null");
    try expect_error(rt, harness.call("getPackedSettings", &.{try make_object(rt, &.{.{ "maxFrameSize", number(1) }})}), "RangeError", "ERR_HTTP2_INVALID_SETTING_VALUE", "Invalid value for setting \"maxFrameSize\": 1");
    const large = try harness.buffer(&.{ 0, 4, 0x80, 0, 0, 0 });
    try expect_error(rt, harness.call("getUnpackedSettings", &.{ large, try make_object(rt, &.{.{ "validate", true_value }}) }), "RangeError", "ERR_HTTP2_INVALID_SETTING_VALUE", "Invalid value for setting \"initialWindowSize\": 2147483648");
}

// ---------------------------------------------------------------------------------------
// End to end: a server and a client over loopback, through the event loop.
// ---------------------------------------------------------------------------------------

const define = @import("define.zig");
const conversions = @import("../conversions.zig");
const NativeCall = define.NativeCall;

//
// Pushes the pieces, each converted to a string and joined, onto the state's test log.
//
fn log_push(rt: *Runtime, state: Value, pieces: []const Value) Thrown!void {
    var joined = text(rt, "");
    for (pieces) |piece| {
        joined = try string.concat(rt, joined, try conversions.to_string(rt, piece));
    }
    _ = try node_shared.array_push(rt, try node_shared.state_get(rt, state, "test.log"), joined);
}

//
// Makes a listener function over the state.
//
fn listener(rt: *Runtime, state: Value, comptime body: define.NativeBody, length: u32) Value {
    return node_shared.make_plain_function(rt, body, "", length, state);
}

fn on(rt: *Runtime, target: Value, name: []const u8, callee: Value) Thrown!void {
    _ = try node_shared.call_method(rt, target, "on", &.{ text(rt, name), callee });
}

fn e2e_on_session(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try log_push(rt, state, &.{text(rt, "server session")});
    try on(rt, define.argument(call, 0), "close", listener(rt, state, e2e_on_server_session_close, 0));
    return undefined_value;
}

fn e2e_on_server_session_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{text(rt, "server session close")});
    return undefined_value;
}

fn e2e_on_stream(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = define.argument(call, 0);
    const headers = define.argument(call, 1);
    try log_push(rt, state, &.{
        text(rt, "server stream "),
        try node_shared.property(rt, headers, ":method"),
        text(rt, " "),
        try node_shared.property(rt, headers, ":path"),
    });
    try on(rt, stream, "close", listener(rt, state, e2e_on_server_stream_close, 0));
    const response = try make_object(rt, &.{ .{ ":status", number(200) }, .{ "content-type", text(rt, "text/plain") } });
    _ = try node_shared.call_method(rt, stream, "respond", &.{response});
    _ = try node_shared.call_method(rt, stream, "end", &.{text(rt, "hello")});
    return undefined_value;
}

fn e2e_on_server_stream_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{text(rt, "server stream close")});
    return undefined_value;
}

fn e2e_on_server_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{text(rt, "server close")});
    return undefined_value;
}

fn e2e_on_listening(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try log_push(rt, state, &.{text(rt, "listening")});
    const server = try node_shared.state_get(rt, state, "test.server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const port = try node_shared.property(rt, address, "port");
    const authority = try string.concat(rt, text(rt, "http://127.0.0.1:"), try conversions.to_string(rt, port));
    const connect = try node_shared.state_get(rt, state, "connect");
    const client = try function.call(rt, connect, undefined_value, &.{authority});
    node_shared.state_set(rt, state, "test.client", client);
    try on(rt, client, "connect", listener(rt, state, e2e_on_client_connect, 0));
    try on(rt, client, "close", listener(rt, state, e2e_on_client_close, 0));
    const request = try node_shared.call_method(rt, client, "request", &.{try make_object(rt, &.{.{ ":path", text(rt, "/x") }})});
    try on(rt, request, "response", listener(rt, state, e2e_on_response, 1));
    _ = try node_shared.call_method(rt, request, "setEncoding", &.{text(rt, "utf8")});
    node_shared.state_set(rt, state, "test.body", text(rt, ""));
    try on(rt, request, "data", listener(rt, state, e2e_on_data, 1));
    try on(rt, request, "end", listener(rt, state, e2e_on_end, 0));
    try on(rt, request, "close", listener(rt, state, e2e_on_request_close, 0));
    _ = try node_shared.call_method(rt, request, "end", &.{});
    return undefined_value;
}

fn e2e_on_client_connect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{text(rt, "client connect")});
    return undefined_value;
}

fn e2e_on_client_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try log_push(rt, state, &.{text(rt, "client close")});
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "test.server"), "close", &.{});
    return undefined_value;
}

fn e2e_on_response(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const headers = define.argument(call, 0);
    try log_push(rt, node_shared.state_of(call), &.{
        text(rt, "response "),
        try node_shared.property(rt, headers, ":status"),
        text(rt, " "),
        try node_shared.property(rt, headers, "content-type"),
    });
    return undefined_value;
}

fn e2e_on_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const body = try node_shared.state_get(rt, state, "test.body");
    node_shared.state_set(rt, state, "test.body", try string.concat(rt, body, try conversions.to_string(rt, define.argument(call, 0))));
    return undefined_value;
}

fn e2e_on_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try log_push(rt, state, &.{ text(rt, "end "), try node_shared.state_get(rt, state, "test.body") });
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "test.client"), "close", &.{});
    return undefined_value;
}

fn e2e_on_request_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{text(rt, "req close")});
    return undefined_value;
}

test "a server answers a client's request over loopback in node's event order" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = harness.state;
    node_shared.state_set(rt, state, "test.log", node_shared.make_array(rt));
    const server = try value_of(harness.call("createServer", &.{}));
    node_shared.state_set(rt, state, "test.server", server);
    try on(rt, server, "session", listener(rt, state, e2e_on_session, 1));
    try on(rt, server, "stream", listener(rt, state, e2e_on_stream, 2));
    try on(rt, server, "close", listener(rt, state, e2e_on_server_close, 0));
    _ = try value_of(harness.method(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), listener(rt, state, e2e_on_listening, 0) }));
    try harness.run_loop();
    const joined = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "test.log"), "join", &.{text(rt, "\n")});
    const actual = try text_of(rt, joined);
    defer testing.allocator.free(actual);
    // node on macOS: kqueue reports the client's socket, with the response, before the
    // server's socket, with the client's acknowledgement that closes the server stream, as
    // net.zig's kqueue order explains.
    if (builtin.os.tag == .macos) {
        return testing.expectEqualStrings(
            \\listening
            \\server session
            \\client connect
            \\server stream GET /x
            \\response 200 text/plain
            \\server stream close
            \\end hello
            \\req close
            \\server session close
            \\client close
            \\server close
        , actual);
    }
    try testing.expectEqualStrings(
        \\listening
        \\server session
        \\client connect
        \\server stream GET /x
        \\server stream close
        \\response 200 text/plain
        \\end hello
        \\req close
        \\server session close
        \\client close
        \\server close
    , actual);
}

// ---------------------------------------------------------------------------------------
// connectionListener without h2, and the capture rejection handler, over fakes.
// ---------------------------------------------------------------------------------------

fn fake_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const given = define.argument(call, 0);
    const length = try node_shared.property(rt, given, "length");
    const head = try node_shared.call_method(rt, given, "slice", &.{ number(0), number(24) });
    try log_push(rt, node_shared.state_of(call), &.{ text(rt, "end "), length, text(rt, " "), head });
    return undefined_value;
}

fn fake_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{ text(rt, "destroy "), define.argument(call, 0) });
    return undefined_value;
}

fn fake_respond(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const json = try function.call(rt, test_runtime.lookup(rt, "JSON.stringify"), undefined_value, &.{define.argument(call, 0)});
    try log_push(rt, node_shared.state_of(call), &.{ text(rt, "respond "), json });
    return undefined_value;
}

fn fake_stream_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{text(rt, "stream end")});
    return undefined_value;
}

fn fake_header_names(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return array.create_array_from(rt, &.{ text(rt, "a"), text(rt, "b") });
}

fn fake_remove_header(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{ text(rt, "remove "), define.argument(call, 0) });
    return undefined_value;
}

fn fake_response_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const res = try node_shared.state_get(rt, node_shared.state_of(call), "test.res");
    try log_push(rt, node_shared.state_of(call), &.{ text(rt, "resend "), define.argument(call, 0), text(rt, " "), try node_shared.property(rt, res, "statusCode") });
    return undefined_value;
}

test "connectionListener answers a socket without h2 with 403 and destroys it later" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = harness.state;
    node_shared.state_set(rt, state, "test.log", node_shared.make_array(rt));
    // The listener is called on a stand-in server holding the options, as node's own
    // listener was called in the probe, with a fake socket that agreed on no protocol.
    const server = try function.construct(rt, harness.get("EventEmitter"), &.{}, harness.get("EventEmitter"));
    const options = try value_of(harness.call("initializeOptions", &.{try make_object(rt, &.{.{ "unknownProtocolTimeout", number(5) }})}));
    try object.set_property(rt, server, harness.get("kOptions"), options);
    const socket = try function.construct(rt, harness.get("EventEmitter"), &.{}, harness.get("EventEmitter"));
    try node_shared.set_property(rt, socket, "alpnProtocol", false_value);
    try node_shared.set_property(rt, socket, "destroyed", false_value);
    try node_shared.set_property(rt, socket, "end", listener(rt, state, fake_end, 1));
    try node_shared.set_property(rt, socket, "destroy", listener(rt, state, fake_destroy, 1));
    try test_runtime.expect_value(test_runtime.outcome_of(rt, function.call(rt, harness.get("connectionListener"), server, &.{socket})), undefined_value);
    try testing.expectEqual(number(1), try node_shared.call_method(rt, socket, "listenerCount", &.{text(rt, "close")}));
    try harness.run_loop();
    const joined = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "test.log"), "join", &.{text(rt, "|")});
    const actual = try text_of(rt, joined);
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings("end 239 HTTP/1.0 403 Forbidden\r\n|destroy undefined", actual);
}

test "Http2Server's capture rejection handler answers streams and requests with 500" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = harness.state;
    node_shared.state_set(rt, state, "test.log", node_shared.make_array(rt));
    const prototype = try node_shared.property(rt, harness.get("Http2Server"), "prototype");
    const capture_symbol = try node_shared.property(rt, harness.get("EventEmitter"), "captureRejectionSymbol");
    const handler = try object.get_property(rt, prototype, capture_symbol);
    try testing.expectEqual(number(2), try node_shared.property(rt, handler, "length"));
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, node_shared.property(rt, handler, "name")), "");
    const stream = try make_object(rt, &.{
        .{ "sentHeaders", false_value },
        .{ "respond", listener(rt, state, fake_respond, 1) },
        .{ "end", listener(rt, state, fake_stream_end, 0) },
        .{ "destroy", listener(rt, state, fake_destroy, 1) },
    });
    const boom = text(rt, "boom");
    _ = try function.call(rt, handler, undefined_value, &.{ boom, text(rt, "stream"), stream });
    try node_shared.set_property(rt, stream, "sentHeaders", true_value);
    _ = try function.call(rt, handler, undefined_value, &.{ boom, text(rt, "stream"), stream });
    const res = try make_object(rt, &.{
        .{ "headersSent", false_value },
        .{ "finished", false_value },
        .{ "getHeaderNames", listener(rt, state, fake_header_names, 0) },
        .{ "removeHeader", listener(rt, state, fake_remove_header, 1) },
        .{ "end", listener(rt, state, fake_response_end, 1) },
        .{ "destroy", listener(rt, state, fake_destroy, 1) },
    });
    node_shared.state_set(rt, state, "test.res", res);
    const request = object.create_plain_object(rt);
    _ = try function.call(rt, handler, undefined_value, &.{ boom, text(rt, "request"), request, res });
    try node_shared.set_property(rt, res, "finished", true_value);
    _ = try function.call(rt, handler, undefined_value, &.{ boom, text(rt, "request"), request, res });
    const joined = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "test.log"), "join", &.{text(rt, "|")});
    const actual = try text_of(rt, joined);
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(
        \\respond {":status":500}|stream end|destroy boom|remove a|remove b|resend Internal Server Error 500|destroy undefined
    , actual);
}

test "connect throws for a URL with another protocol, and its promisify.custom is named connect" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    // A URL object with an unsupported protocol throws before any socket or session is
    // made.
    const url = try function.construct(rt, harness.get("URL"), &.{text(rt, "gopher://[::1]:99")}, harness.get("URL"));
    try expect_error(rt, harness.call("connect", &.{url}), "Error", "ERR_HTTP2_UNSUPPORTED_PROTOCOL", "protocol \"gopher:\" is unsupported.");
    const promisify_custom = try node_shared.property(rt, harness.get("promisify"), "custom");
    const custom = try object.get_property(rt, harness.get("connect"), promisify_custom);
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, node_shared.property(rt, custom, "name")), "connect");
    try testing.expectEqual(number(2), try node_shared.property(rt, custom, "length"));
}

// ---------------------------------------------------------------------------------------
// End to end: server.close closes the sessions, the promisified connect, and
// [Symbol.asyncDispose].
// ---------------------------------------------------------------------------------------

fn e2e2_dispose_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{ text(rt, "dispose "), define.argument(call, 0) });
    return undefined_value;
}

fn e2e2_dispose_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{ text(rt, "dispose rejected "), try node_shared.property(rt, define.argument(call, 0), "code") });
    return undefined_value;
}

fn e2e2_on_session(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "test.server");
    const sessions = try object.get_property(rt, server, try node_shared.state_get(rt, state, "kSessions"));
    try log_push(rt, state, &.{ text(rt, "server session "), try node_shared.property(rt, sessions, "size") });
    try on(rt, define.argument(call, 0), "close", listener(rt, state, e2e_on_server_session_close, 0));
    // setImmediate(() => server.close()): jsn's node:net does not yet take a close of the
    // server from inside its 'connection' event (its accept loop goes on with the closed
    // handle), so the close waits for the next turn, in node as here.
    _ = try function.call(rt, try node_shared.state_get(rt, state, "setImmediate"), undefined_value, &.{listener(rt, state, e2e2_close_server, 0)});
    return undefined_value;
}

fn e2e2_close_server(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "test.server"), "close", &.{});
    return undefined_value;
}

fn e2e2_on_listening(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try log_push(rt, state, &.{text(rt, "listening")});
    const server = try node_shared.state_get(rt, state, "test.server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const port = try node_shared.property(rt, address, "port");
    const authority = try string.concat(rt, text(rt, "http://127.0.0.1:"), try conversions.to_string(rt, port));
    const promisify = try node_shared.state_get(rt, state, "promisify");
    const promised = try function.call(rt, promisify, undefined_value, &.{try node_shared.state_get(rt, state, "connect")});
    const pending = try function.call(rt, promised, undefined_value, &.{authority});
    _ = try node_shared.call_method(rt, pending, "then", &.{listener(rt, state, e2e2_on_client, 1)});
    return undefined_value;
}

fn e2e2_on_client(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const client = define.argument(call, 0);
    node_shared.state_set(rt, state, "test.client", client);
    const constructor = try node_shared.property(rt, client, "constructor");
    try log_push(rt, state, &.{ text(rt, "promised client "), try node_shared.property(rt, constructor, "name") });
    try on(rt, client, "goaway", listener(rt, state, e2e2_on_goaway, 1));
    try on(rt, client, "close", listener(rt, state, e2e2_on_client_close, 0));
    return undefined_value;
}

fn e2e2_on_goaway(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try log_push(rt, state, &.{ text(rt, "client goaway "), define.argument(call, 0) });
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "test.client"), "close", &.{});
    return undefined_value;
}

fn e2e2_on_client_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try log_push(rt, node_shared.state_of(call), &.{text(rt, "client close")});
    return undefined_value;
}

test "server.close closes its sessions, and the promisified connect and asyncDispose work as node's" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = harness.state;
    node_shared.state_set(rt, state, "test.log", node_shared.make_array(rt));
    // A server that is not listening rejects its asyncDispose with ERR_SERVER_NOT_RUNNING.
    const idle = try value_of(harness.call("createServer", &.{}));
    const disposing = try object.get_property(rt, idle, runtime_state.well_known_symbol(rt, .async_dispose));
    const disposed = try function.call(rt, disposing, idle, &.{});
    _ = try node_shared.call_method(rt, disposed, "then", &.{ listener(rt, state, e2e2_dispose_fulfilled, 1), listener(rt, state, e2e2_dispose_rejected, 1) });
    const server = try value_of(harness.call("createServer", &.{}));
    node_shared.state_set(rt, state, "test.server", server);
    try on(rt, server, "session", listener(rt, state, e2e2_on_session, 1));
    try on(rt, server, "close", listener(rt, state, e2e_on_server_close, 0));
    _ = try value_of(harness.method(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), listener(rt, state, e2e2_on_listening, 0) }));
    try harness.run_loop();
    const joined = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "test.log"), "join", &.{text(rt, "\n")});
    const actual = try text_of(rt, joined);
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(
        \\listening
        \\dispose rejected ERR_SERVER_NOT_RUNNING
        \\server session 1
        \\promised client ClientHttp2Session
        \\client goaway 0
        \\client goaway 0
        \\client close
        \\server close
        \\server session close
    , actual);
}

test "performServerHandshake checks its options as node does" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try expect_error(rt, harness.call("performServerHandshake", &.{ undefined_value, number(5) }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object. Received type number (5)");
}

// ---------------------------------------------------------------------------------------
// End to end: the compat API through createServer's request listener.
// ---------------------------------------------------------------------------------------

fn e2e3_on_request(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const req = define.argument(call, 0);
    const res = define.argument(call, 1);
    try log_push(rt, state, &.{ text(rt, "request "), try node_shared.property(rt, req, "method"), text(rt, " "), try node_shared.property(rt, req, "url") });
    _ = try node_shared.call_method(rt, res, "setHeader", &.{ text(rt, "content-type"), text(rt, "text/plain") });
    _ = try node_shared.call_method(rt, res, "end", &.{text(rt, "hi")});
    return undefined_value;
}

fn e2e3_on_listening(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try log_push(rt, state, &.{text(rt, "listening")});
    const server = try node_shared.state_get(rt, state, "test.server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const port = try node_shared.property(rt, address, "port");
    const authority = try string.concat(rt, text(rt, "http://127.0.0.1:"), try conversions.to_string(rt, port));
    const client = try function.call(rt, try node_shared.state_get(rt, state, "connect"), undefined_value, &.{authority});
    node_shared.state_set(rt, state, "test.client", client);
    try on(rt, client, "close", listener(rt, state, e2e_on_client_close, 0));
    const request = try node_shared.call_method(rt, client, "request", &.{try make_object(rt, &.{.{ ":path", text(rt, "/y") }})});
    try on(rt, request, "response", listener(rt, state, e2e_on_response, 1));
    _ = try node_shared.call_method(rt, request, "setEncoding", &.{text(rt, "utf8")});
    node_shared.state_set(rt, state, "test.body", text(rt, ""));
    try on(rt, request, "data", listener(rt, state, e2e_on_data, 1));
    try on(rt, request, "end", listener(rt, state, e2e_on_end, 0));
    _ = try node_shared.call_method(rt, request, "end", &.{});
    return undefined_value;
}

test "createServer's request listener answers through the compat API as node's does" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = harness.state;
    node_shared.state_set(rt, state, "test.log", node_shared.make_array(rt));
    const server = try value_of(harness.call("createServer", &.{listener(rt, state, e2e3_on_request, 2)}));
    node_shared.state_set(rt, state, "test.server", server);
    try on(rt, server, "close", listener(rt, state, e2e_on_server_close, 0));
    _ = try value_of(harness.method(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), listener(rt, state, e2e3_on_listening, 0) }));
    try harness.run_loop();
    const joined = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "test.log"), "join", &.{text(rt, "\n")});
    const actual = try text_of(rt, joined);
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(
        \\listening
        \\request GET /y
        \\response 200 text/plain
        \\end hi
        \\client close
        \\server close
    , actual);
}
