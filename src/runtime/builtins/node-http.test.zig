//
// Tests for node-http.zig's own tables and pure helpers: the export names
// in node's order, the request path check and the boolean helper.
// Behaviour is covered by the examples and smoke tests against node, and
// the parser and serializer by node-http-core.test.zig.
//

const std = @import("std");
const node_http = @import("node-http.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

test "http export names hold node order" {
    try testing.expectEqual(@as(usize, 25), node_http.export_names.len);
    try testing.expectEqualStrings("_connectionListener", node_http.export_names[0]);
    try testing.expectEqualStrings("METHODS", node_http.export_names[1]);
    try testing.expectEqualStrings("STATUS_CODES", node_http.export_names[2]);
    try testing.expectEqualStrings("Agent", node_http.export_names[3]);
    try testing.expectEqualStrings("createServer", node_http.export_names[9]);
    try testing.expectEqualStrings("request", node_http.export_names[15]);
    try testing.expectEqualStrings("maxHeaderSize", node_http.export_names[20]);
    try testing.expectEqualStrings("globalAgent", node_http.export_names[21]);
    try testing.expectEqualStrings("MessageEvent", node_http.export_names[24]);
}

test "https export names hold node order" {
    try testing.expectEqual(@as(usize, 6), node_http.https_export_names.len);
    try testing.expectEqualStrings("Agent", node_http.https_export_names[0]);
    try testing.expectEqualStrings("globalAgent", node_http.https_export_names[1]);
    try testing.expectEqualStrings("Server", node_http.https_export_names[2]);
    try testing.expectEqualStrings("createServer", node_http.https_export_names[3]);
    try testing.expectEqualStrings("get", node_http.https_export_names[4]);
    try testing.expectEqualStrings("request", node_http.https_export_names[5]);
}

test "request path check rejects space and controls" {
    try testing.expect(!node_http.invalid_path("/hello?name=jsn"));
    try testing.expect(!node_http.invalid_path("/"));
    try testing.expect(!node_http.invalid_path(""));
    try testing.expect(node_http.invalid_path("/has space"));
    try testing.expect(node_http.invalid_path("/tab\there"));
    try testing.expect(node_http.invalid_path("/new\nline"));
    try testing.expect(node_http.invalid_path("\x00"));
    try testing.expect(!node_http.invalid_path("/caf\xc3\xa9"));
}

test "bool value gives the boolean values" {
    try testing.expectEqual(value_module.true_value, node_http.bool_value(true));
    try testing.expectEqual(value_module.false_value, node_http.bool_value(false));
}

const array = @import("../array.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The harness every export test uses: a full runtime with every native
// module evaluated, the node:http and node:https default exports, and a
// log array recording callbacks record into.
//
const Harness = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    rt: *Runtime,
    http: Value,
    https: Value,
    net: Value,
    log: Value,
    state: Value,

    //
    // Starts the runtime and evaluates the modules. The harness must not
    // move between init and deinit.
    //
    fn init(self: *Harness) !void {
        self.host.init();
        self.rt = self.host.rt;
        try self.modules.init(self.rt);
        self.http = self.modules.export_of("node:http", "default");
        self.https = self.modules.export_of("node:https", "default");
        self.net = self.modules.export_of("node:net", "default");
        self.state = node_shared.make_state(self.rt);
        self.log = node_shared.make_array(self.rt);
        node_shared.state_set(self.rt, self.state, "log", self.log);
    }

    //
    // Frees the module records and the runtime.
    //
    fn deinit(self: *Harness) void {
        self.modules.deinit(self.rt);
        self.host.deinit();
    }

    //
    // Returns export `name` of node:http.
    //
    fn export_named(self: *Harness, name: []const u8) Value {
        return prop(self.rt, self.http, name) catch unreachable;
    }

    //
    // Returns export `name` of node:https.
    //
    fn https_named(self: *Harness, name: []const u8) Value {
        return prop(self.rt, self.https, name) catch unreachable;
    }

    //
    // Calls export `name` of node:http with `arguments`.
    //
    fn call(self: *Harness, name: []const u8, arguments: []const Value) test_runtime.Outcome {
        const callee = self.export_named(name);
        return test_runtime.outcome_of(
            self.rt,
            function.call(self.rt, callee, undefined_value, arguments),
        );
    }

    //
    // Calls method `name` of `target` with `arguments`.
    //
    fn call_method(
        self: *Harness,
        target: Value,
        name: []const u8,
        arguments: []const Value,
    ) test_runtime.Outcome {
        return test_runtime.outcome_of(
            self.rt,
            node_shared.call_method(self.rt, target, name, arguments),
        );
    }

    //
    // Constructs export `name` of node:http with `arguments`.
    //
    fn construct(self: *Harness, name: []const u8, arguments: []const Value) !Value {
        const constructor = self.export_named(name);
        return function.construct(self.rt, constructor, arguments, constructor);
    }

    //
    // Makes a recorder function pushing its arguments onto the log.
    //
    fn recorder(self: *Harness) Value {
        return node_shared.make_plain_function(self.rt, record, "", 3, self.state);
    }

    //
    // Runs the event loop to completion.
    //
    fn run_loop(self: *Harness) !void {
        try testing.expectEqual(
            event_loop.Outcome.completed,
            event_loop.run_event_loop(self.rt),
        );
    }

    //
    // Returns the log entries joined with commas, numbers as integers.
    //
    fn log_text(self: *Harness) ![]u8 {
        var joined: std.ArrayList(u8) = .empty;
        errdefer joined.deinit(testing.allocator);
        const count = array.length_of(self.log);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            if (index > 0) {
                try joined.append(testing.allocator, ',');
            }
            const held = try object.get_property(
                self.rt,
                self.log,
                object.index_key(@intCast(index)),
            );
            if (value_module.is_string(held)) {
                const units = string.units_of(self.rt, held);
                if (units.latin1) |bytes| {
                    try joined.appendSlice(testing.allocator, bytes);
                }
            } else if (value_module.is_number(held)) {
                var buffer: [32]u8 = undefined;
                const written = try std.fmt.bufPrint(
                    &buffer,
                    "{d}",
                    .{value_module.to_number_unchecked(held)},
                );
                try joined.appendSlice(testing.allocator, written);
            } else if (held == true_value) {
                try joined.appendSlice(testing.allocator, "true");
            } else if (held == false_value) {
                try joined.appendSlice(testing.allocator, "false");
            } else if (held == null_value) {
                try joined.appendSlice(testing.allocator, "null");
            } else if (held == undefined_value) {
                try joined.appendSlice(testing.allocator, "undefined");
            } else {
                try joined.appendSlice(testing.allocator, "object");
            }
        }
        return joined.toOwnedSlice(testing.allocator);
    }
};

//
// Returns property `name` of `target`.
//
fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns a string value for Latin-1 text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns a number value.
//
fn number(held: f64) Value {
    return value_module.from_number(held);
}

//
// Makes a plain object holding the named fields, in pairs.
//
fn options_of(rt: *Runtime, pairs: []const struct { name: []const u8, value: Value }) !Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        try node_shared.set_property(rt, made, pair.name, pair.value);
    }
    return made;
}

//
// Checks `value` is the string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks `value` is the number `expected`.
//
fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Records a callback call: pushes each argument onto the log in order.
//
fn record(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    for (call.arguments) |held| {
        _ = try node_shared.array_push(rt, log, held);
    }
    return undefined_value;
}

//
// Checks an outcome threw an error holding `code`.
//
fn expect_thrown_code(rt: *Runtime, outcome: test_runtime.Outcome, code: []const u8) !void {
    try testing.expect(outcome == .thrown);
    try expect_text(rt, try prop(rt, outcome.thrown, "code"), code);
}

//
// Checks the own keys of `target` are `expected`, comma joined.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const u8) !void {
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{target});
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(testing.allocator);
    const count = array.length_of(keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        if (index > 0) {
            try joined.append(testing.allocator, ',');
        }
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        const units = string.units_of(rt, key);
        if (units.latin1) |bytes| {
            try joined.appendSlice(testing.allocator, bytes);
        }
    }
    try testing.expectEqualStrings(expected, joined.items);
}

//
// Checks `target` is an instance of `constructor`.
//
fn expect_instance(rt: *Runtime, target: Value, constructor: Value, expected: bool) !void {
    const wanted = try prop(rt, constructor, "prototype");
    var held = try object.get_prototype_of(rt, target);
    var found = false;
    while (value_module.is_object(held)) {
        if (held == wanted) {
            found = true;
            break;
        }
        held = try object.get_prototype_of(rt, held);
    }
    try testing.expectEqual(expected, found);
}

test "http exports hold node's names, lengths and order" {
    //
    // The default export's keys are node's names in order, each function
    // has node's name and length, and the named exports are the same
    // values.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try expect_keys(
        rt,
        harness.http,
        "_connectionListener,METHODS,STATUS_CODES,Agent,ClientRequest," ++
            "IncomingMessage,OutgoingMessage,Server,ServerResponse," ++
            "createServer,isValidHeaderName,isValidHeaderValue," ++
            "validateHeaderName,validateHeaderValue,get,request," ++
            "setMaxIdleHTTPParsers,setGlobalProxyFromEnv,websocketMask," ++
            "websocketUnmask,maxHeaderSize,globalAgent,WebSocket," ++
            "CloseEvent,MessageEvent",
    );
    const functions = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "Agent", .length = 1 },
        .{ .name = "ClientRequest", .length = 3 },
        .{ .name = "IncomingMessage", .length = 1 },
        .{ .name = "OutgoingMessage", .length = 1 },
        .{ .name = "Server", .length = 2 },
        .{ .name = "ServerResponse", .length = 2 },
        .{ .name = "createServer", .length = 2 },
        .{ .name = "isValidHeaderName", .length = 1 },
        .{ .name = "isValidHeaderValue", .length = 2 },
        .{ .name = "validateHeaderName", .length = 0 },
        .{ .name = "validateHeaderValue", .length = 0 },
        .{ .name = "get", .length = 3 },
        .{ .name = "request", .length = 3 },
        .{ .name = "setMaxIdleHTTPParsers", .length = 1 },
        .{ .name = "setGlobalProxyFromEnv", .length = 0 },
        .{ .name = "websocketMask", .length = 5 },
        .{ .name = "websocketUnmask", .length = 2 },
        .{ .name = "WebSocket", .length = 1 },
        .{ .name = "CloseEvent", .length = 1 },
        .{ .name = "MessageEvent", .length = 1 },
    };
    for (functions) |entry| {
        const held = harness.export_named(entry.name);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try prop(rt, held, "name"), entry.name);
        try expect_number(try prop(rt, held, "length"), entry.length);
        try testing.expectEqual(held, harness.modules.export_of("node:http", entry.name));
    }
    const listener = harness.export_named("_connectionListener");
    try expect_text(rt, try prop(rt, listener, "name"), "connectionListener");
    try expect_number(try prop(rt, listener, "length"), 1);
    try testing.expectEqual(
        harness.export_named("METHODS"),
        harness.modules.export_of("node:http", "METHODS"),
    );
    try expect_number(try prop(rt, harness.http, "maxHeaderSize"), 16384);
}

test "METHODS and STATUS_CODES hold node's tables" {
    //
    // Thirty-five methods in node's order and sixty-three status codes
    // with node's texts.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const methods = harness.export_named("METHODS");
    try testing.expectEqual(@as(u64, 35), array.length_of(methods));
    try expect_text(
        rt,
        try object.get_property(rt, methods, object.index_key(0)),
        "ACL",
    );
    try expect_text(
        rt,
        try object.get_property(rt, methods, object.index_key(6)),
        "GET",
    );
    try expect_text(
        rt,
        try object.get_property(rt, methods, object.index_key(34)),
        "UNSUBSCRIBE",
    );
    const codes = harness.export_named("STATUS_CODES");
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{codes});
    try testing.expectEqual(@as(u64, 63), array.length_of(keys));
    try expect_text(rt, try prop(rt, codes, "100"), "Continue");
    try expect_text(rt, try prop(rt, codes, "200"), "OK");
    try expect_text(rt, try prop(rt, codes, "404"), "Not Found");
    try expect_text(rt, try prop(rt, codes, "418"), "I'm a Teapot");
    try expect_text(rt, try prop(rt, codes, "500"), "Internal Server Error");
    try testing.expectEqual(undefined_value, try prop(rt, codes, "599"));
}

test "https exports hold node's names, lengths and order" {
    //
    // Six keys in node's order, node's names and lengths, and a global
    // agent data property holding an https agent.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try expect_keys(rt, harness.https, "Agent,globalAgent,Server,createServer,get,request");
    const functions = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "Agent", .length = 1 },
        .{ .name = "Server", .length = 2 },
        .{ .name = "createServer", .length = 2 },
        .{ .name = "get", .length = 3 },
        .{ .name = "request", .length = 0 },
    };
    for (functions) |entry| {
        const held = harness.https_named(entry.name);
        try expect_text(rt, try prop(rt, held, "name"), entry.name);
        try expect_number(try prop(rt, held, "length"), entry.length);
        try testing.expectEqual(held, harness.modules.export_of("node:https", entry.name));
    }
    const agent = harness.https_named("globalAgent");
    try expect_instance(rt, agent, harness.https_named("Agent"), true);
    try expect_instance(rt, agent, harness.export_named("Agent"), true);
    try expect_text(rt, try prop(rt, agent, "protocol"), "https:");
    try expect_number(try prop(rt, agent, "defaultPort"), 443);
    try expect_number(try prop(rt, agent, "maxCachedSessions"), 100);
    const cache = try prop(rt, agent, "_sessionCache");
    try expect_keys(rt, cache, "map,list");
}

test "class prototype chains follow node's" {
    //
    // Server extends net.Server, the messages extend the stream classes,
    // Agent extends EventEmitter, and the https classes extend the http
    // ones.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const net_server = try prop(rt, harness.net, "Server");
    const server = try harness.construct("Server", &.{});
    try expect_instance(rt, server, harness.export_named("Server"), true);
    try expect_instance(rt, server, net_server, true);
    const agent = try harness.construct("Agent", &.{});
    try expect_instance(rt, agent, harness.export_named("Agent"), true);
    const incoming = try harness.construct("IncomingMessage", &.{null_value});
    try expect_instance(rt, incoming, harness.export_named("IncomingMessage"), true);
    const response = try harness.construct("ServerResponse", &.{incoming});
    try expect_instance(rt, response, harness.export_named("OutgoingMessage"), true);
    const https_agent = harness.https_named("Agent");
    const made_agent = try function.construct(rt, https_agent, &.{}, https_agent);
    try expect_instance(rt, made_agent, harness.export_named("Agent"), true);
    const https_server = harness.https_named("Server");
    const made_server = try function.construct(rt, https_server, &.{}, https_server);
    try expect_instance(rt, made_server, net_server, true);
    const server_prototype = try prop(rt, harness.export_named("Server"), "prototype");
    const net_prototype = try prop(rt, net_server, "prototype");
    try testing.expectEqual(
        net_prototype,
        try object.get_prototype_of(rt, server_prototype),
    );
}

test "prototype own keys hold node's methods" {
    //
    // Each prototype's own property names are node's, in node's order.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const cases = [_]struct { name: []const u8, keys: []const u8 }{
        .{
            .name = "Server",
            .keys = "close,closeAllConnections,closeIdleConnections,setTimeout",
        },
        .{
            .name = "Agent",
            .keys = "createConnection,getName,addRequest,createSocket," ++
                "removeSocket,keepSocketAlive,reuseSocket,destroy",
        },
        .{
            .name = "IncomingMessage",
            .keys = "connection,headers,headersDistinct,trailers," ++
                "trailersDistinct,signal,setTimeout,_read,_destroy," ++
                "_addHeaderLines,_addHeaderLine,_addHeaderLineDistinct," ++
                "_dumpAndCloseReadable,_dump",
        },
        .{
            .name = "ClientRequest",
            .keys = "path,_finish,_implicitHeader,abort,destroy,onSocket," ++
                "_deferToConnect,setTimeout,setNoDelay,setSocketKeepAlive," ++
                "clearTimeout",
        },
        .{
            .name = "ServerResponse",
            .keys = "_finish,statusCode,statusMessage,assignSocket," ++
                "detachSocket,writeInformation,writeContinue," ++
                "writeProcessing,writeEarlyHints,_implicitHeader,writeHead",
        },
    };
    for (cases) |case| {
        const prototype = try prop(rt, harness.export_named(case.name), "prototype");
        const object_global = try node_shared.read_global(rt, "Object");
        const names = try node_shared.call_method(
            rt,
            object_global,
            "getOwnPropertyNames",
            &.{prototype},
        );
        try testing.expect(array.length_of(names) > 1);
        try expect_text(
            rt,
            try object.get_property(rt, names, object.index_key(0)),
            "constructor",
        );
        var joined: std.ArrayList(u8) = .empty;
        defer joined.deinit(testing.allocator);
        var index: u64 = 1;
        while (index < array.length_of(names)) : (index += 1) {
            if (index > 1) {
                try joined.append(testing.allocator, ',');
            }
            const key = try object.get_property(rt, names, object.index_key(@intCast(index)));
            const units = string.units_of(rt, key);
            if (units.latin1) |bytes| {
                try joined.appendSlice(testing.allocator, bytes);
            }
        }
        try testing.expectEqualStrings(case.keys, joined.items);
    }
}

test "header validation follows node's checks and errors" {
    //
    // isValidHeaderName and isValidHeaderValue give node's booleans, and
    // the validate pair throw node's codes and messages.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try testing.expectEqual(
        true_value,
        harness.call("isValidHeaderName", &.{text(rt, "x-a")}).value,
    );
    try testing.expectEqual(
        false_value,
        harness.call("isValidHeaderName", &.{text(rt, "")}).value,
    );
    try testing.expectEqual(
        false_value,
        harness.call("isValidHeaderName", &.{text(rt, "a b")}).value,
    );
    try testing.expectEqual(
        true_value,
        harness.call("isValidHeaderValue", &.{text(rt, "ok")}).value,
    );
    try testing.expectEqual(
        false_value,
        harness.call("isValidHeaderValue", &.{text(rt, "a\nb")}).value,
    );
    try testing.expectEqual(
        true_value,
        harness.call("isValidHeaderValue", &.{number(123)}).value,
    );
    try testing.expectEqual(
        undefined_value,
        harness.call("validateHeaderName", &.{text(rt, "x-a")}).value,
    );
    const bad_name = harness.call("validateHeaderName", &.{text(rt, "a b")});
    try expect_thrown_code(rt, bad_name, "ERR_INVALID_HTTP_TOKEN");
    try expect_text(
        rt,
        try prop(rt, bad_name.thrown, "message"),
        "Header name must be a valid HTTP token [\"a b\"]",
    );
    try expect_thrown_code(
        rt,
        harness.call("validateHeaderName", &.{number(1)}),
        "ERR_INVALID_HTTP_TOKEN",
    );
    const bad_value = harness.call(
        "validateHeaderValue",
        &.{ text(rt, "x"), text(rt, "a\rb") },
    );
    try expect_thrown_code(rt, bad_value, "ERR_INVALID_CHAR");
    try expect_text(
        rt,
        try prop(rt, bad_value.thrown, "message"),
        "Invalid character in header content [\"x\"]",
    );
    try testing.expectEqual(
        undefined_value,
        harness.call("validateHeaderValue", &.{ text(rt, "x"), number(1) }).value,
    );
}

test "websocket mask helpers and module setters" {
    //
    // Masking and unmasking round trip in place, the setters give
    // undefined, and the WebSocket constructor refuses.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const buffer_module = harness.modules.export_of("node:buffer", "default");
    const buffer_class = try prop(rt, buffer_module, "Buffer");
    const from = try prop(rt, buffer_class, "from");
    const source = try function.call(
        rt,
        from,
        buffer_class,
        &.{text(rt, "hello")},
    );
    const mask = try function.call(
        rt,
        from,
        buffer_class,
        &.{text(rt, "mask")},
    );
    const output = try function.call(
        rt,
        from,
        buffer_class,
        &.{text(rt, "12345")},
    );
    const masked = harness.call(
        "websocketMask",
        &.{ source, mask, output, number(0), number(5) },
    );
    try testing.expect(masked == .value);
    _ = harness.call("websocketUnmask", &.{ output, mask });
    try expect_text(
        rt,
        try node_shared.call_method(rt, output, "toString", &.{}),
        "hello",
    );
    try testing.expectEqual(
        undefined_value,
        harness.call("setMaxIdleHTTPParsers", &.{number(10)}).value,
    );
    const restore = harness.call("setGlobalProxyFromEnv", &.{}).value;
    try testing.expect(object.is_callable(restore));
    try expect_text(rt, try prop(rt, restore, "name"), "restore");
    const websocket = harness.export_named("WebSocket");
    try expect_number(try prop(rt, websocket, "CONNECTING"), 0);
    try expect_number(try prop(rt, websocket, "CLOSED"), 3);
    const made = test_runtime.outcome_of(
        rt,
        function.construct(rt, websocket, &.{text(rt, "ws://127.0.0.1/")}, websocket),
    );
    try expect_thrown_code(rt, made, "ERR_NOT_IMPLEMENTED");
}

test "Agent defaults, options and getName follow node's" {
    //
    // A new agent holds node's fields and defaults, options change them,
    // getName builds node's pool names, and bad options throw.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const agent = try harness.construct("Agent", &.{});
    try expect_keys(
        rt,
        agent,
        "_events,_eventsCount,_maxListeners,options,defaultPort,protocol," ++
            "requests,sockets,freeSockets,keepAliveMsecs,keepAlive," ++
            "maxSockets,maxFreeSockets,scheduling,maxTotalSockets," ++
            "totalSocketCount,agentKeepAliveTimeoutBuffer",
    );
    try expect_text(rt, try prop(rt, agent, "protocol"), "http:");
    try expect_number(try prop(rt, agent, "defaultPort"), 80);
    try testing.expectEqual(false_value, try prop(rt, agent, "keepAlive"));
    try expect_number(try prop(rt, agent, "keepAliveMsecs"), 1000);
    try expect_number(try prop(rt, agent, "maxFreeSockets"), 256);
    try expect_text(rt, try prop(rt, agent, "scheduling"), "lifo");
    try expect_number(try prop(rt, agent, "totalSocketCount"), 0);
    const named = harness.call_method(agent, "getName", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "example.com") },
            .{ .name = "port", .value = number(8080) },
        }),
    });
    try expect_text(rt, named.value, "example.com:8080:");
    const bare = harness.call_method(agent, "getName", &.{
        object.create_plain_object(rt),
    });
    try expect_text(rt, bare.value, "localhost::");
    const full = harness.call_method(agent, "getName", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "h") },
            .{ .name = "port", .value = number(80) },
            .{ .name = "localAddress", .value = text(rt, "1.2.3.4") },
            .{ .name = "family", .value = number(4) },
            .{ .name = "socketPath", .value = text(rt, "/tmp/x") },
        }),
    });
    try expect_text(rt, full.value, "h:80:1.2.3.4:4:/tmp/x");
    const kept = try harness.construct("Agent", &.{
        try options_of(rt, &.{
            .{ .name = "keepAlive", .value = true_value },
            .{ .name = "maxSockets", .value = number(4) },
            .{ .name = "scheduling", .value = text(rt, "fifo") },
        }),
    });
    try testing.expectEqual(true_value, try prop(rt, kept, "keepAlive"));
    try expect_number(try prop(rt, kept, "maxSockets"), 4);
    try expect_text(rt, try prop(rt, kept, "scheduling"), "fifo");
    const constructor = harness.export_named("Agent");
    const bad_scheduling = test_runtime.outcome_of(rt, function.construct(
        rt,
        constructor,
        &.{try options_of(rt, &.{
            .{ .name = "scheduling", .value = text(rt, "bad") },
        })},
        constructor,
    ));
    try expect_thrown_code(rt, bad_scheduling, "ERR_INVALID_ARG_VALUE");
    const bad_total = test_runtime.outcome_of(rt, function.construct(
        rt,
        constructor,
        &.{try options_of(rt, &.{
            .{ .name = "maxTotalSockets", .value = number(0) },
        })},
        constructor,
    ));
    try expect_thrown_code(rt, bad_total, "ERR_OUT_OF_RANGE");
    _ = harness.call_method(agent, "destroy", &.{});
    _ = harness.call_method(kept, "destroy", &.{});
}

test "globalAgent holds node's defaults and can be replaced" {
    //
    // The http global agent keeps connections alive with node's timeout,
    // and assigning a new agent replaces it.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const agent = harness.export_named("globalAgent");
    try expect_instance(rt, agent, harness.export_named("Agent"), true);
    try expect_text(rt, try prop(rt, agent, "protocol"), "http:");
    try expect_number(try prop(rt, agent, "defaultPort"), 80);
    try testing.expectEqual(true_value, try prop(rt, agent, "keepAlive"));
    const options = try prop(rt, agent, "options");
    try expect_number(try prop(rt, options, "timeout"), 5000);
    const replacement = try harness.construct("Agent", &.{});
    try node_shared.set_property(rt, harness.http, "globalAgent", replacement);
    try testing.expectEqual(replacement, harness.export_named("globalAgent"));
    try node_shared.set_property(rt, harness.http, "globalAgent", agent);
    try testing.expectEqual(agent, harness.export_named("globalAgent"));
}

test "Server defaults and options follow node's" {
    //
    // A new server holds node's fields in node's order with node's
    // defaults, options change them, and it is not listening.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const server = try harness.construct("Server", &.{});
    try expect_keys(
        rt,
        server,
        "maxHeaderSize,insecureHTTPParser,httpValidation,requestTimeout," ++
            "headersTimeout,keepAliveTimeout,keepAliveTimeoutBuffer," ++
            "connectionsCheckingInterval,requireHostHeader," ++
            "joinDuplicateHeaders,rejectNonStandardBodyWrites," ++
            "shouldUpgradeCallback,_events,_eventsCount,_maxListeners," ++
            "_connections,_handle,_usingWorkers,_workers,_unref," ++
            "_listeningId,allowHalfOpen,pauseOnConnect,noDelay,keepAlive," ++
            "keepAliveInitialDelay,highWaterMark,httpAllowHalfOpen,timeout," ++
            "maxHeadersCount,maxRequestsPerSocket",
    );
    try expect_number(try prop(rt, server, "requestTimeout"), 300000);
    try expect_number(try prop(rt, server, "headersTimeout"), 60000);
    try expect_number(try prop(rt, server, "keepAliveTimeout"), 5000);
    try expect_number(try prop(rt, server, "keepAliveTimeoutBuffer"), 1000);
    try expect_number(try prop(rt, server, "connectionsCheckingInterval"), 30000);
    try testing.expectEqual(true_value, try prop(rt, server, "requireHostHeader"));
    try testing.expectEqual(undefined_value, try prop(rt, server, "joinDuplicateHeaders"));
    try testing.expectEqual(false_value, try prop(rt, server, "listening"));
    try testing.expectEqual(null_value, harness.call_method(server, "address", &.{}).value);
    try expect_number(try prop(rt, server, "highWaterMark"), 65536);
    const tuned = try harness.construct("Server", &.{
        try options_of(rt, &.{
            .{ .name = "noDelay", .value = false_value },
            .{ .name = "keepAlive", .value = true_value },
            .{ .name = "highWaterMark", .value = number(999) },
            .{ .name = "maxHeadersCount", .value = number(10) },
            .{ .name = "requestTimeout", .value = number(1000) },
        }),
    });
    try testing.expectEqual(false_value, try prop(rt, tuned, "noDelay"));
    try testing.expectEqual(true_value, try prop(rt, tuned, "keepAlive"));
    try expect_number(try prop(rt, tuned, "highWaterMark"), 999);
    try expect_number(try prop(rt, tuned, "maxHeadersCount"), 10);
    try expect_number(try prop(rt, tuned, "requestTimeout"), 1000);
    const timed = harness.call_method(server, "setTimeout", &.{
        number(1234),
        harness.recorder(),
    });
    try testing.expectEqual(server, timed.value);
    try expect_number(try prop(rt, server, "timeout"), 1234);
}

test "https Server holds TLS fields and refuses to listen" {
    //
    // The https server carries node's TLS option defaults, has no
    // maxRequestsPerSocket, and listen throws ERR_NOT_IMPLEMENTED.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const constructor = harness.https_named("Server");
    const server = try function.construct(rt, constructor, &.{}, constructor);
    try testing.expectEqual(false_value, try prop(rt, server, "requestCert"));
    try testing.expectEqual(true_value, try prop(rt, server, "rejectUnauthorized"));
    try testing.expectEqual(true_value, try prop(rt, server, "honorCipherOrder"));
    const alpn = try prop(rt, server, "ALPNProtocols");
    try expect_number(try prop(rt, alpn, "length"), 9);
    const context = try prop(rt, server, "sessionIdContext");
    try testing.expectEqual(@as(usize, 32), string.length_of(context));
    try testing.expectEqual(undefined_value, try prop(rt, server, "maxRequestsPerSocket"));
    const listened = harness.call_method(server, "listen", &.{
        number(0),
        text(rt, "127.0.0.1"),
    });
    try expect_thrown_code(rt, listened, "ERR_NOT_IMPLEMENTED");
    const agent_constructor = harness.https_named("Agent");
    const agent = try function.construct(rt, agent_constructor, &.{}, agent_constructor);
    const connected = harness.call_method(agent, "createConnection", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "port", .value = number(1) },
        }),
    });
    try expect_thrown_code(rt, connected, "ERR_NOT_IMPLEMENTED");
}

test "IncomingMessage defaults and header lines" {
    //
    // A new message holds node's fields, and _addHeaderLine joins and
    // keeps distinct values as node's does.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const message = try harness.construct("IncomingMessage", &.{null_value});
    try expect_keys(
        rt,
        message,
        "_events,_readableState,_maxListeners,socket,httpVersionMajor," ++
            "httpVersionMinor,httpVersion,complete,rawHeaders,rawTrailers," ++
            "joinDuplicateHeaders,aborted,upgrade,url,method,statusCode," ++
            "statusMessage,client,_consuming,_dumped",
    );
    try testing.expectEqual(null_value, try prop(rt, message, "httpVersion"));
    try testing.expectEqual(null_value, try prop(rt, message, "method"));
    try expect_text(rt, try prop(rt, message, "url"), "");
    try testing.expectEqual(null_value, try prop(rt, message, "statusCode"));
    try testing.expectEqual(false_value, try prop(rt, message, "complete"));
    try testing.expectEqual(false_value, try prop(rt, message, "aborted"));
    try testing.expectEqual(null_value, try prop(rt, message, "socket"));
    try testing.expectEqual(null_value, try prop(rt, message, "connection"));
    const headers = try prop(rt, message, "headers");
    try expect_keys(rt, headers, "");
    _ = harness.call_method(message, "_addHeaderLine", &.{
        text(rt, "x-one"),
        text(rt, "1"),
        headers,
    });
    _ = harness.call_method(message, "_addHeaderLine", &.{
        text(rt, "x-one"),
        text(rt, "2"),
        headers,
    });
    try expect_text(rt, try prop(rt, try prop(rt, message, "headers"), "x-one"), "1, 2");
    const distinct = try prop(rt, message, "headersDistinct");
    _ = harness.call_method(message, "_addHeaderLineDistinct", &.{
        text(rt, "x-one"),
        text(rt, "1"),
        distinct,
    });
    _ = harness.call_method(message, "_addHeaderLineDistinct", &.{
        text(rt, "x-one"),
        text(rt, "2"),
        distinct,
    });
    const values = try prop(rt, distinct, "x-one");
    try testing.expectEqual(@as(u64, 2), array.length_of(values));
    const timed = harness.call_method(message, "setTimeout", &.{
        number(100),
        harness.recorder(),
    });
    try testing.expectEqual(message, timed.value);
    _ = harness.call_method(message, "destroy", &.{});
}

test "OutgoingMessage header methods follow node's" {
    //
    // Set, append, read, list and remove headers through a response,
    // with node's errors for bad names, values and late changes.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const incoming = try harness.construct("IncomingMessage", &.{null_value});
    const response = try harness.construct("ServerResponse", &.{incoming});
    try expect_number(try prop(rt, response, "statusCode"), 200);
    try testing.expectEqual(undefined_value, try prop(rt, response, "statusMessage"));
    try testing.expectEqual(false_value, try prop(rt, response, "headersSent"));
    _ = harness.call_method(response, "setHeader", &.{
        text(rt, "X-One"),
        text(rt, "1"),
    });
    _ = harness.call_method(response, "appendHeader", &.{
        text(rt, "x-one"),
        text(rt, "2"),
    });
    const held = harness.call_method(response, "getHeader", &.{text(rt, "x-one")});
    try testing.expectEqual(@as(u64, 2), array.length_of(held.value));
    const map_global = try node_shared.read_global(rt, "Map");
    const map = try function.construct(rt, map_global, &.{}, map_global);
    _ = try node_shared.call_method(rt, map, "set", &.{ text(rt, "x-two"), text(rt, "2") });
    _ = harness.call_method(response, "setHeaders", &.{map});
    try testing.expectEqual(
        true_value,
        harness.call_method(response, "hasHeader", &.{text(rt, "x-two")}).value,
    );
    const names = harness.call_method(response, "getHeaderNames", &.{}).value;
    try testing.expectEqual(@as(u64, 2), array.length_of(names));
    try expect_text(
        rt,
        try object.get_property(rt, names, object.index_key(0)),
        "x-one",
    );
    const raw_names = harness.call_method(response, "getRawHeaderNames", &.{}).value;
    try expect_text(
        rt,
        try object.get_property(rt, raw_names, object.index_key(0)),
        "X-One",
    );
    const all = harness.call_method(response, "getHeaders", &.{}).value;
    try expect_text(rt, try prop(rt, all, "x-two"), "2");
    _ = harness.call_method(response, "removeHeader", &.{text(rt, "x-two")});
    try testing.expectEqual(
        false_value,
        harness.call_method(response, "hasHeader", &.{text(rt, "x-two")}).value,
    );
    try expect_thrown_code(rt, harness.call_method(response, "setHeader", &.{
        text(rt, "bad name"),
        text(rt, "1"),
    }), "ERR_INVALID_HTTP_TOKEN");
    try expect_thrown_code(rt, harness.call_method(response, "setHeader", &.{
        text(rt, "x-bad"),
        text(rt, "a\nb"),
    }), "ERR_INVALID_CHAR");
    const headed = harness.call_method(response, "writeHead", &.{
        number(201),
        text(rt, "Made"),
        try options_of(rt, &.{.{ .name = "x-three", .value = text(rt, "3") }}),
    });
    try testing.expectEqual(response, headed.value);
    try expect_number(try prop(rt, response, "statusCode"), 201);
    try expect_text(rt, try prop(rt, response, "statusMessage"), "Made");
    try testing.expectEqual(true_value, try prop(rt, response, "headersSent"));
    try expect_thrown_code(rt, harness.call_method(response, "setHeader", &.{
        text(rt, "x-late"),
        text(rt, "1"),
    }), "ERR_HTTP_HEADERS_SENT");
    _ = harness.call_method(response, "end", &.{text(rt, "body")});
    try testing.expectEqual(true_value, try prop(rt, response, "writableEnded"));
    try testing.expectEqual(true_value, try prop(rt, response, "finished"));
}

test "ServerResponse informational and socket methods" {
    //
    // writeContinue, writeProcessing and writeEarlyHints queue their
    // heads, and assignSocket and detachSocket move a socket on and off.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const incoming = try harness.construct("IncomingMessage", &.{null_value});
    const response = try harness.construct("ServerResponse", &.{incoming});
    _ = harness.call_method(response, "writeContinue", &.{});
    _ = harness.call_method(response, "writeProcessing", &.{});
    _ = harness.call_method(response, "writeEarlyHints", &.{
        try options_of(rt, &.{.{ .name = "link", .value = text(rt, "</a>; rel=preload") }}),
    });
    try expect_thrown_code(rt, harness.call_method(response, "writeHead", &.{
        number(99),
    }), "ERR_HTTP_INVALID_STATUS_CODE");
    _ = harness.call_method(response, "cork", &.{});
    _ = harness.call_method(response, "uncork", &.{});
    _ = harness.call_method(response, "addTrailers", &.{
        try options_of(rt, &.{.{ .name = "x-end", .value = text(rt, "yes") }}),
    });
    _ = harness.call_method(response, "flushHeaders", &.{});
    try testing.expectEqual(true_value, try prop(rt, response, "headersSent"));
    _ = harness.call_method(response, "end", &.{});
    try testing.expectEqual(true_value, try prop(rt, response, "writableEnded"));
}

test "ClientRequest validation and defaults" {
    //
    // A request built directly holds node's fields, and bad protocol,
    // path, method and host throw node's errors.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const cases = [_]struct { options: Value, code: []const u8 }{
        .{
            .options = try options_of(rt, &.{
                .{ .name = "protocol", .value = text(rt, "https:") },
                .{ .name = "host", .value = text(rt, "127.0.0.1") },
            }),
            .code = "ERR_INVALID_PROTOCOL",
        },
        .{
            .options = try options_of(rt, &.{
                .{ .name = "host", .value = text(rt, "127.0.0.1") },
                .{ .name = "path", .value = text(rt, "/bad path") },
            }),
            .code = "ERR_UNESCAPED_CHARACTERS",
        },
        .{
            .options = try options_of(rt, &.{
                .{ .name = "host", .value = text(rt, "127.0.0.1") },
                .{ .name = "method", .value = text(rt, "BAD METHOD") },
            }),
            .code = "ERR_INVALID_HTTP_TOKEN",
        },
        .{
            .options = try options_of(rt, &.{
                .{ .name = "host", .value = number(123) },
            }),
            .code = "ERR_INVALID_ARG_TYPE",
        },
    };
    for (cases) |case| {
        try expect_thrown_code(rt, harness.call("request", &.{case.options}), case.code);
    }
    const https_request = try prop(rt, harness.https, "request");
    const wrong = test_runtime.outcome_of(rt, function.call(
        rt,
        https_request,
        undefined_value,
        &.{try options_of(rt, &.{
            .{ .name = "protocol", .value = text(rt, "http:") },
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
        })},
    ));
    try expect_thrown_code(rt, wrong, "ERR_INVALID_PROTOCOL");
    const refused = harness.call("get", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "port", .value = number(1) },
            .{ .name = "agent", .value = false_value },
        }),
    });
    try testing.expect(refused == .value);
    const request = refused.value;
    try expect_instance(rt, request, harness.export_named("ClientRequest"), true);
    try expect_text(rt, try prop(rt, request, "method"), "GET");
    try expect_text(rt, try prop(rt, request, "path"), "/");
    try expect_text(rt, try prop(rt, request, "protocol"), "http:");
    try testing.expectEqual(false_value, try prop(rt, request, "reusedSocket"));
    _ = harness.call_method(request, "on", &.{ text(rt, "error"), harness.recorder() });
    _ = harness.call_method(request, "on", &.{ text(rt, "close"), harness.recorder() });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(std.mem.indexOf(u8, logged, "object") != null);
}

//
// Logs a request's method and url and answers a small JSON body.
//
fn server_echo(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const req = call.arguments[0];
    const res = call.arguments[1];
    _ = try node_shared.array_push(rt, log, try prop(rt, req, "method"));
    _ = try node_shared.array_push(rt, log, try prop(rt, req, "url"));
    const headers = try prop(rt, req, "headers");
    _ = try node_shared.array_push(rt, log, try prop(rt, headers, "x-req"));
    _ = try node_shared.call_method(rt, res, "setHeader", &.{
        text(rt, "x-res"),
        text(rt, "yes"),
    });
    _ = try node_shared.call_method(rt, res, "end", &.{text(rt, "{\"ok\":true}")});
    return undefined_value;
}

//
// Logs a response's status and header, and gathers its body in the log
// when it ends, then closes the server in the state.
//
fn client_response(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const res = call.arguments[0];
    _ = try node_shared.array_push(rt, log, try prop(rt, res, "statusCode"));
    const headers = try prop(rt, res, "headers");
    _ = try node_shared.array_push(rt, log, try prop(rt, headers, "x-res"));
    const chunks = node_shared.make_array(rt);
    node_shared.state_set(rt, state, "chunks", chunks);
    const on_data = node_shared.make_plain_function(rt, client_data, "", 1, state);
    _ = try node_shared.call_method(rt, res, "on", &.{ text(rt, "data"), on_data });
    const on_end = node_shared.make_plain_function(rt, client_end, "", 0, state);
    _ = try node_shared.call_method(rt, res, "on", &.{ text(rt, "end"), on_end });
    return undefined_value;
}

//
// Gathers a response chunk in the state.
//
fn client_data(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const chunks = try node_shared.state_get(rt, state, "chunks");
    _ = try node_shared.array_push(rt, chunks, call.arguments[0]);
    return undefined_value;
}

//
// Logs the gathered body and closes the server in the state.
//
fn client_end(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const chunks = try node_shared.state_get(rt, state, "chunks");
    const buffer_module = try node_shared.state_get(rt, state, "buffer");
    const buffer_class = try prop(rt, buffer_module, "Buffer");
    const concat = try prop(rt, buffer_class, "concat");
    const body = try function.call(rt, concat, buffer_class, &.{chunks});
    const held = try node_shared.call_method(rt, body, "toString", &.{});
    _ = try node_shared.array_push(rt, log, held);
    const server = try node_shared.state_get(rt, state, "server");
    _ = try node_shared.call_method(rt, server, "close", &.{});
    const agent = try node_shared.state_get(rt, state, "agent");
    if (value_module.is_object(agent)) {
        _ = try node_shared.call_method(rt, agent, "destroy", &.{});
    }
    return undefined_value;
}

//
// On listening, sends one GET to the server in the state.
//
fn client_start(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const http = try node_shared.state_get(rt, state, "http");
    const get = try prop(rt, http, "get");
    const agent = try node_shared.state_get(rt, state, "agent");
    const options = try options_of(rt, &.{
        .{ .name = "host", .value = text(rt, "127.0.0.1") },
        .{ .name = "port", .value = try prop(rt, address, "port") },
        .{ .name = "path", .value = text(rt, "/a?b=1") },
        .{ .name = "agent", .value = agent },
        .{ .name = "headers", .value = try options_of(rt, &.{
            .{ .name = "x-req", .value = text(rt, "one") },
        }) },
    });
    const on_response = node_shared.make_plain_function(rt, client_response, "", 1, state);
    _ = try function.call(rt, get, undefined_value, &.{ options, on_response });
    return undefined_value;
}

test "loopback GET through a keep-alive agent" {
    //
    // A server and client on an ephemeral loopback port exchange one
    // request and response with headers and a body, and both close.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    node_shared.state_set(rt, harness.state, "http", harness.http);
    node_shared.state_set(
        rt,
        harness.state,
        "buffer",
        harness.modules.export_of("node:buffer", "default"),
    );
    const agent = try harness.construct("Agent", &.{
        try options_of(rt, &.{.{ .name = "keepAlive", .value = true_value }}),
    });
    node_shared.state_set(rt, harness.state, "agent", agent);
    const handler = node_shared.make_plain_function(rt, server_echo, "", 2, harness.state);
    const server = harness.call("createServer", &.{handler}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const listening = node_shared.make_plain_function(rt, client_start, "", 0, harness.state);
    _ = harness.call_method(server, "listen", &.{
        number(0),
        text(rt, "127.0.0.1"),
        listening,
    });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings("GET,/a?b=1,one,200,yes,{\"ok\":true}", logged);
    try testing.expectEqual(false_value, try prop(rt, server, "listening"));
}

test "server close, connections and idle close" {
    //
    // A listening server reports its address and connection count, and
    // closeIdleConnections and close run their callbacks.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const handler = node_shared.make_plain_function(rt, server_echo, "", 2, harness.state);
    const server = harness.call("createServer", &.{handler}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const listening = node_shared.make_plain_function(rt, server_check, "", 0, harness.state);
    _ = harness.call_method(server, "listen", &.{
        number(0),
        text(rt, "127.0.0.1"),
        listening,
    });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings("127.0.0.1,IPv4,0,closed", logged);
}

//
// On listening, logs the address, counts connections and closes.
//
fn server_check(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    _ = try node_shared.array_push(rt, log, try prop(rt, address, "address"));
    _ = try node_shared.array_push(rt, log, try prop(rt, address, "family"));
    const counted = node_shared.make_plain_function(rt, server_counted, "", 2, state);
    _ = try node_shared.call_method(rt, server, "getConnections", &.{counted});
    return undefined_value;
}

//
// Logs the connection count and closes the server.
//
fn server_counted(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, call.arguments[1]);
    const server = try node_shared.state_get(rt, state, "server");
    _ = try node_shared.call_method(rt, server, "closeIdleConnections", &.{});
    _ = try node_shared.call_method(rt, server, "closeAllConnections", &.{});
    const closed = node_shared.make_plain_function(rt, server_closed, "", 0, state);
    _ = try node_shared.call_method(rt, server, "close", &.{closed});
    return undefined_value;
}

//
// Logs that the server closed.
//
fn server_closed(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "closed"));
    return undefined_value;
}

test "https request without a transport throws" {
    //
    // An https request with no custom connection throws
    // ERR_NOT_IMPLEMENTED rather than speaking plaintext.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const request = try prop(rt, harness.https, "request");
    const made = test_runtime.outcome_of(rt, function.call(
        rt,
        request,
        undefined_value,
        &.{try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "port", .value = number(443) },
        })},
    ));
    try expect_thrown_code(rt, made, "ERR_NOT_IMPLEMENTED");
    const get = try prop(rt, harness.https, "get");
    const got = test_runtime.outcome_of(rt, function.call(
        rt,
        get,
        undefined_value,
        &.{text(rt, "https://127.0.0.1/")},
    ));
    try expect_thrown_code(rt, got, "ERR_NOT_IMPLEMENTED");
}
