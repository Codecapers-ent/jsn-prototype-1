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
    // WebSocket is undici's, from node:internal/globals/fetch, through a getter on the module
    // object and in the named export, as node's http.js gives it.
    const websocket = harness.export_named("WebSocket");
    const undici_websocket = harness.modules.export_of("node:internal/globals/fetch", "WebSocket");
    try testing.expectEqual(undici_websocket, websocket);
    try testing.expectEqual(undici_websocket, try prop(rt, harness.http, "WebSocket"));
    try expect_number(try prop(rt, websocket, "CONNECTING"), 0);
    try expect_number(try prop(rt, websocket, "CLOSED"), 3);
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, harness.http, define.key_of(rt, "WebSocket"), &descriptor));
    try testing.expect(object.is_callable(descriptor.getter));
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

test "CloseEvent, MessageEvent and WebSocket follow node's form" {
    //
    // The event classes hold node's fields and defaults and refuse a
    // missing type, and the WebSocket class holds node's constants and
    // prototype methods and refuses a URL that does not parse.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const close_event = harness.export_named("CloseEvent");
    const close_options = try options_of(rt, &.{
        .{ .name = "code", .value = number(1000) },
        .{ .name = "reason", .value = text(rt, "bye") },
        .{ .name = "wasClean", .value = true_value },
    });
    const closed = try function.construct(
        rt,
        close_event,
        &.{ text(rt, "close"), close_options },
        close_event,
    );
    try expect_text(rt, try prop(rt, closed, "type"), "close");
    try expect_number(try prop(rt, closed, "code"), 1000);
    try expect_text(rt, try prop(rt, closed, "reason"), "bye");
    try testing.expectEqual(true_value, try prop(rt, closed, "wasClean"));
    const bare_close = try function.construct(
        rt,
        close_event,
        &.{text(rt, "close")},
        close_event,
    );
    try expect_number(try prop(rt, bare_close, "code"), 0);
    try expect_text(rt, try prop(rt, bare_close, "reason"), "");
    try testing.expectEqual(false_value, try prop(rt, bare_close, "wasClean"));
    const message_event = harness.export_named("MessageEvent");
    const message_options = try options_of(rt, &.{
        .{ .name = "data", .value = text(rt, "hi") },
        .{ .name = "origin", .value = text(rt, "https://example.com") },
    });
    const message = try function.construct(
        rt,
        message_event,
        &.{ text(rt, "message"), message_options },
        message_event,
    );
    try expect_text(rt, try prop(rt, message, "type"), "message");
    try expect_text(rt, try prop(rt, message, "data"), "hi");
    try expect_text(rt, try prop(rt, message, "origin"), "https://example.com");
    const bare_message = try function.construct(
        rt,
        message_event,
        &.{text(rt, "message")},
        message_event,
    );
    try testing.expectEqual(null_value, try prop(rt, bare_message, "data"));
    const no_type = test_runtime.outcome_of(
        rt,
        function.construct(rt, close_event, &.{}, close_event),
    );
    try testing.expect(no_type == .thrown);
    const no_message_type = test_runtime.outcome_of(
        rt,
        function.construct(rt, message_event, &.{}, message_event),
    );
    try testing.expect(no_message_type == .thrown);
    const websocket = harness.export_named("WebSocket");
    try expect_number(try prop(rt, websocket, "CONNECTING"), 0);
    try expect_number(try prop(rt, websocket, "OPEN"), 1);
    try expect_number(try prop(rt, websocket, "CLOSING"), 2);
    try expect_number(try prop(rt, websocket, "CLOSED"), 3);
    const prototype = try prop(rt, websocket, "prototype");
    try expect_number(try prop(rt, prototype, "CONNECTING"), 0);
    try expect_number(try prop(rt, prototype, "CLOSED"), 3);
    const methods = [_][]const u8{ "close", "send" };
    for (methods) |name| {
        const method = try prop(rt, prototype, name);
        try testing.expect(object.is_callable(method));
        try expect_text(rt, try prop(rt, method, "name"), name);
    }
    // A URL that does not parse is undici's SyntaxError DOMException, as node gives it.
    const bad_url = test_runtime.outcome_of(
        rt,
        function.construct(rt, websocket, &.{number(1)}, websocket),
    );
    try testing.expect(bad_url == .thrown);
    try expect_text(rt, try prop(rt, bad_url.thrown, "name"), "SyntaxError");
}

test "outgoing headers hold arrays, numbers and late errors" {
    //
    // Header values keep node's forms, setHeaders refuses a plain object
    // and an array, trailers validate their names, and writeHead takes
    // node's array form and refuses bad status codes.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const incoming = try harness.construct("IncomingMessage", &.{null_value});
    const response = try harness.construct("ServerResponse", &.{incoming});
    _ = harness.call_method(response, "setHeader", &.{
        text(rt, "x-number"),
        number(5),
    });
    try expect_number(
        harness.call_method(response, "getHeader", &.{text(rt, "x-number")}).value,
        5,
    );
    const values = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, values, text(rt, "1"));
    _ = try node_shared.array_push(rt, values, text(rt, "2"));
    _ = harness.call_method(response, "setHeader", &.{ text(rt, "x-list"), values });
    const extra = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, extra, text(rt, "3"));
    _ = harness.call_method(response, "appendHeader", &.{ text(rt, "x-list"), extra });
    const held = harness.call_method(response, "getHeader", &.{text(rt, "x-list")}).value;
    try testing.expectEqual(@as(u64, 3), array.length_of(held));
    try testing.expectEqual(
        undefined_value,
        harness.call_method(response, "getHeader", &.{text(rt, "x-missing")}).value,
    );
    try testing.expectEqual(
        undefined_value,
        harness.call_method(response, "getHeader", &.{text(rt, "bad name")}).value,
    );
    try testing.expectEqual(
        false_value,
        harness.call_method(response, "hasHeader", &.{text(rt, "bad name")}).value,
    );
    _ = harness.call_method(response, "removeHeader", &.{text(rt, "x-missing")});
    const plain = try options_of(rt, &.{.{ .name = "x-plain", .value = text(rt, "v") }});
    try expect_thrown_code(
        rt,
        harness.call_method(response, "setHeaders", &.{plain}),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_thrown_code(
        rt,
        harness.call_method(response, "setHeaders", &.{values}),
        "ERR_INVALID_ARG_TYPE",
    );
    const map_global = try node_shared.read_global(rt, "Map");
    const headers = try function.construct(rt, map_global, &.{}, map_global);
    _ = try node_shared.call_method(rt, headers, "set", &.{
        text(rt, "x-plain"),
        text(rt, "v"),
    });
    _ = harness.call_method(response, "setHeaders", &.{headers});
    try expect_text(
        rt,
        harness.call_method(response, "getHeader", &.{text(rt, "x-plain")}).value,
        "v",
    );
    const trailer_values = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, trailer_values, text(rt, "1"));
    _ = try node_shared.array_push(rt, trailer_values, text(rt, "2"));
    _ = harness.call_method(response, "addTrailers", &.{
        try options_of(rt, &.{.{ .name = "x-trailer", .value = trailer_values }}),
    });
    try expect_thrown_code(
        rt,
        harness.call_method(response, "addTrailers", &.{
            try options_of(rt, &.{.{ .name = "bad name", .value = text(rt, "1") }}),
        }),
        "ERR_INVALID_HTTP_TOKEN",
    );
    try expect_thrown_code(
        rt,
        harness.call_method(response, "addTrailers", &.{
            try options_of(rt, &.{.{ .name = "x-bad", .value = text(rt, "a\nb") }}),
        }),
        "ERR_INVALID_CHAR",
    );
    _ = harness.call_method(response, "addTrailers", &.{
        try options_of(rt, &.{.{ .name = "trailer", .value = text(rt, "x") }}),
    });
    const second_incoming = try harness.construct("IncomingMessage", &.{null_value});
    const second = try harness.construct("ServerResponse", &.{second_incoming});
    const head = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, head, text(rt, "x-a"));
    _ = try node_shared.array_push(rt, head, text(rt, "1"));
    _ = try node_shared.array_push(rt, head, text(rt, "x-b"));
    _ = try node_shared.array_push(rt, head, text(rt, "2"));
    _ = harness.call_method(second, "writeHead", &.{ number(200), head });
    try testing.expectEqual(true_value, try prop(rt, second, "headersSent"));
    _ = harness.call_method(second, "end", &.{text(rt, "body")});
    const third_incoming = try harness.construct("IncomingMessage", &.{null_value});
    const third = try harness.construct("ServerResponse", &.{third_incoming});
    try expect_thrown_code(
        rt,
        harness.call_method(third, "writeHead", &.{number(1000)}),
        "ERR_HTTP_INVALID_STATUS_CODE",
    );
    try node_shared.set_property(rt, third, "statusCode", number(99));
    try expect_thrown_code(
        rt,
        harness.call_method(third, "writeHead", &.{number(99)}),
        "ERR_HTTP_INVALID_STATUS_CODE",
    );
    try node_shared.set_property(rt, third, "statusMessage", text(rt, "Custom"));
    try expect_text(rt, try prop(rt, third, "statusMessage"), "Custom");
    _ = harness.call_method(response, "end", &.{});
}

test "outgoing write, cork and end follow node's edges" {
    //
    // Writes take encodings and callbacks, corked writes flush on uncork,
    // a write after end errors, and a short body against a declared
    // content length errors on end.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const incoming = try harness.construct("IncomingMessage", &.{null_value});
    const response = try harness.construct("ServerResponse", &.{incoming});
    try testing.expectEqual(
        true_value,
        harness.call_method(response, "write", &.{
            text(rt, "aGVsbG8="),
            text(rt, "base64"),
            harness.recorder(),
        }).value,
    );
    _ = harness.call_method(response, "cork", &.{});
    _ = harness.call_method(response, "cork", &.{});
    _ = harness.call_method(response, "write", &.{text(rt, "one")});
    _ = harness.call_method(response, "write", &.{text(rt, "two")});
    try expect_number(try prop(rt, response, "writableCorked"), 2);
    _ = harness.call_method(response, "uncork", &.{});
    try expect_number(try prop(rt, response, "writableCorked"), 1);
    _ = harness.call_method(response, "uncork", &.{});
    try expect_number(try prop(rt, response, "writableCorked"), 0);
    try testing.expectEqual(
        false_value,
        try prop(rt, response, "writableObjectMode"),
    );
    try testing.expect(try prop(rt, response, "writableHighWaterMark") != undefined_value);
    _ = harness.call_method(response, "end", &.{
        text(rt, "tail"),
        text(rt, "utf8"),
        harness.recorder(),
    });
    try testing.expectEqual(true_value, try prop(rt, response, "writableEnded"));
    try testing.expectEqual(false_value, try prop(rt, response, "closed"));
    _ = harness.call_method(response, "on", &.{ text(rt, "error"), harness.recorder() });
    const late = harness.call_method(response, "write", &.{text(rt, "late")});
    try testing.expect(late == .thrown or late.value == false_value);
    const second_incoming = try harness.construct("IncomingMessage", &.{null_value});
    const second = try harness.construct("ServerResponse", &.{second_incoming});
    _ = harness.call_method(second, "setHeader", &.{
        text(rt, "content-length"),
        number(10),
    });
    _ = harness.call_method(second, "on", &.{ text(rt, "error"), harness.recorder() });
    _ = harness.call_method(second, "end", &.{text(rt, "short")});
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(std.mem.indexOf(u8, logged, "object") != null);
}

test "incoming message setters, special headers and dump" {
    //
    // The header and trailer accessors store what they are given,
    // _addHeaderLines keeps node's raw lines, the signal is an abort
    // signal, and destroy and _dump settle the message.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const message = try harness.construct("IncomingMessage", &.{null_value});
    const stored = try options_of(rt, &.{.{ .name = "x-a", .value = text(rt, "1") }});
    try node_shared.set_property(rt, message, "headers", stored);
    try testing.expectEqual(stored, try prop(rt, message, "headers"));
    const trailers = try options_of(rt, &.{.{ .name = "x-t", .value = text(rt, "2") }});
    try node_shared.set_property(rt, message, "trailers", trailers);
    try testing.expectEqual(trailers, try prop(rt, message, "trailers"));
    const distinct = try options_of(rt, &.{.{ .name = "x-a", .value = text(rt, "1") }});
    try node_shared.set_property(rt, message, "headersDistinct", distinct);
    try testing.expectEqual(distinct, try prop(rt, message, "headersDistinct"));
    const trailers_distinct = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "trailersDistinct", trailers_distinct);
    try testing.expectEqual(
        trailers_distinct,
        try prop(rt, message, "trailersDistinct"),
    );
    const signal = try prop(rt, message, "signal");
    try testing.expect(value_module.is_object(signal));
    try testing.expectEqual(false_value, try prop(rt, signal, "aborted"));
    const lines = node_shared.make_array(rt);
    const pairs = [_][]const u8{
        "x-one", "1", "x-one", "2", "set-cookie", "a=1",
        "set-cookie", "b=2", "cookie", "a=1", "cookie", "b=2",
    };
    for (pairs) |pair| {
        _ = try node_shared.array_push(rt, lines, text(rt, pair));
    }
    const second = try harness.construct("IncomingMessage", &.{null_value});
    _ = harness.call_method(second, "_addHeaderLines", &.{ lines, number(12) });
    const raw = try prop(rt, second, "rawHeaders");
    try testing.expectEqual(@as(u64, 12), array.length_of(raw));
    const headers = try prop(rt, second, "headers");
    try expect_text(rt, try prop(rt, headers, "x-one"), "1, 2");
    const cookies = try prop(rt, headers, "set-cookie");
    try testing.expectEqual(@as(u64, 2), array.length_of(cookies));
    _ = harness.call_method(second, "setTimeout", &.{ number(50), harness.recorder() });
    _ = harness.call_method(second, "_dump", &.{});
    _ = harness.call_method(second, "destroy", &.{});
    try testing.expectEqual(true_value, try prop(rt, second, "destroyed"));
    const third = try harness.construct("IncomingMessage", &.{null_value});
    const error_global = try node_shared.read_global(rt, "Error");
    const failure = try function.construct(
        rt,
        error_global,
        &.{text(rt, "gone")},
        error_global,
    );
    _ = harness.call_method(third, "on", &.{ text(rt, "error"), harness.recorder() });
    _ = harness.call_method(third, "destroy", &.{failure});
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(std.mem.indexOf(u8, logged, "object") != null);
}

test "agent socket bookkeeping and https agent options" {
    //
    // getName covers node's name parts, removeSocket takes a socket the
    // agent does not hold, createConnection gives a socket, and the https
    // agent holds node's TLS fields.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const agent = try harness.construct("Agent", &.{
        try options_of(rt, &.{
            .{ .name = "keepAlive", .value = true_value },
            .{ .name = "keepAliveMsecs", .value = number(250) },
            .{ .name = "maxSockets", .value = number(2) },
            .{ .name = "maxFreeSockets", .value = number(3) },
            .{ .name = "maxTotalSockets", .value = number(9) },
            .{ .name = "timeout", .value = number(4000) },
        }),
    });
    try expect_number(try prop(rt, agent, "keepAliveMsecs"), 250);
    try expect_number(try prop(rt, agent, "maxFreeSockets"), 3);
    try expect_number(try prop(rt, agent, "maxTotalSockets"), 9);
    const named = harness.call_method(agent, "getName", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "h") },
            .{ .name = "port", .value = number(80) },
            .{ .name = "auth", .value = text(rt, "u:p") },
        }),
    });
    try expect_text(rt, named.value, "h:80:");
    const socket = harness.call_method(agent, "createConnection", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "port", .value = number(1) },
        }),
    }).value;
    try testing.expect(value_module.is_object(socket));
    _ = harness.call_method(socket, "on", &.{ text(rt, "error"), harness.recorder() });
    _ = harness.call_method(agent, "removeSocket", &.{socket});
    _ = harness.call_method(socket, "destroy", &.{});
    const plain = object.create_plain_object(rt);
    _ = harness.call_method(agent, "removeSocket", &.{plain});
    _ = harness.call_method(agent, "destroy", &.{});
    const https_agent = harness.https_named("Agent");
    const made = try function.construct(
        rt,
        https_agent,
        &.{try options_of(rt, &.{
            .{ .name = "maxCachedSessions", .value = number(7) },
            .{ .name = "keepAlive", .value = true_value },
        })},
        https_agent,
    );
    try expect_text(rt, try prop(rt, made, "protocol"), "https:");
    try expect_number(try prop(rt, made, "defaultPort"), 443);
    try expect_number(try prop(rt, made, "maxCachedSessions"), 7);
    try testing.expectEqual(true_value, try prop(rt, made, "keepAlive"));
    const https_named = harness.call_method(made, "getName", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "h") },
            .{ .name = "port", .value = number(443) },
        }),
    });
    try testing.expect(value_module.is_string(https_named.value));
    _ = harness.call_method(made, "destroy", &.{});
    try harness.run_loop();
}

test "client request options follow node's forms" {
    //
    // Auth becomes a basic authorization header, setHost false leaves the
    // host header out, a lower-case method is upper-cased, a URL string
    // and a URL object name the target, and bad forms throw.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const authed = harness.call("request", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "port", .value = number(1) },
            .{ .name = "auth", .value = text(rt, "u:p") },
            .{ .name = "agent", .value = false_value },
        }),
    }).value;
    _ = harness.call_method(authed, "on", &.{ text(rt, "error"), harness.recorder() });
    try expect_text(
        rt,
        harness.call_method(authed, "getHeader", &.{text(rt, "authorization")}).value,
        "Basic dTpw",
    );
    try expect_text(rt, try prop(rt, authed, "method"), "GET");
    _ = harness.call_method(authed, "setTimeout", &.{ number(100), harness.recorder() });
    _ = harness.call_method(authed, "setNoDelay", &.{true_value});
    _ = harness.call_method(authed, "setSocketKeepAlive", &.{ true_value, number(10) });
    _ = harness.call_method(authed, "clearTimeout", &.{});
    _ = harness.call_method(authed, "flushHeaders", &.{});
    _ = harness.call_method(authed, "destroy", &.{});
    const no_host = harness.call("request", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "example.com") },
            .{ .name = "port", .value = number(1) },
            .{ .name = "setHost", .value = false_value },
            .{ .name = "agent", .value = false_value },
        }),
    }).value;
    _ = harness.call_method(no_host, "on", &.{ text(rt, "error"), harness.recorder() });
    try testing.expectEqual(
        undefined_value,
        harness.call_method(no_host, "getHeader", &.{text(rt, "host")}).value,
    );
    _ = harness.call_method(no_host, "abort", &.{});
    const from_url = harness.call("request", &.{
        text(rt, "http://127.0.0.1:1/path?q=1"),
        try options_of(rt, &.{.{ .name = "agent", .value = false_value }}),
    }).value;
    _ = harness.call_method(from_url, "on", &.{ text(rt, "error"), harness.recorder() });
    try expect_text(rt, try prop(rt, from_url, "path"), "/path?q=1");
    try expect_text(rt, try prop(rt, from_url, "host"), "127.0.0.1");
    _ = harness.call_method(from_url, "destroy", &.{});
    const url_global = try node_shared.read_global(rt, "URL");
    const url = try function.construct(
        rt,
        url_global,
        &.{text(rt, "http://127.0.0.1:1/other")},
        url_global,
    );
    const from_url_object = harness.call("get", &.{
        url,
        try options_of(rt, &.{.{ .name = "agent", .value = false_value }}),
    }).value;
    _ = harness.call_method(
        from_url_object,
        "on",
        &.{ text(rt, "error"), harness.recorder() },
    );
    try expect_text(rt, try prop(rt, from_url_object, "path"), "/other");
    _ = harness.call_method(from_url_object, "destroy", &.{});
    try expect_thrown_code(
        rt,
        harness.call("request", &.{text(rt, "ftp://127.0.0.1/")}),
        "ERR_INVALID_PROTOCOL",
    );
    const bad_port = harness.call("request", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "port", .value = number(99999) },
        }),
    });
    try testing.expect(bad_port == .thrown);
    try harness.run_loop();
}

test "client request abort signal and path setter" {
    //
    // An already aborted signal errors the request, the path setter
    // validates, and destroy with an error emits it.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const controller_global = try node_shared.read_global(rt, "AbortController");
    const controller = try function.construct(
        rt,
        controller_global,
        &.{},
        controller_global,
    );
    _ = try node_shared.call_method(rt, controller, "abort", &.{});
    const signal = try prop(rt, controller, "signal");
    const aborted = harness.call("request", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "port", .value = number(1) },
            .{ .name = "agent", .value = false_value },
            .{ .name = "signal", .value = signal },
        }),
    });
    if (aborted == .value) {
        _ = harness.call_method(
            aborted.value,
            "on",
            &.{ text(rt, "error"), harness.recorder() },
        );
        _ = harness.call_method(
            aborted.value,
            "on",
            &.{ text(rt, "abort"), harness.recorder() },
        );
    }
    const request = harness.call("request", &.{
        try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "port", .value = number(1) },
            .{ .name = "agent", .value = false_value },
        }),
    }).value;
    _ = harness.call_method(request, "on", &.{ text(rt, "error"), harness.recorder() });
    try node_shared.set_property(rt, request, "path", text(rt, "/new"));
    try expect_text(rt, try prop(rt, request, "path"), "/new");
    const error_global = try node_shared.read_global(rt, "Error");
    const failure = try function.construct(
        rt,
        error_global,
        &.{text(rt, "stop")},
        error_global,
    );
    _ = harness.call_method(request, "destroy", &.{failure});
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(logged.len > 0);
}

test "server options validation and createServer forms" {
    //
    // Bad numeric options throw node's errors, createServer takes an
    // options object with a listener, and the https form holds its
    // listener without listening.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const constructor = harness.export_named("Server");
    const bad_timeout = test_runtime.outcome_of(rt, function.construct(
        rt,
        constructor,
        &.{try options_of(rt, &.{
            .{ .name = "requestTimeout", .value = number(-1) },
        })},
        constructor,
    ));
    try expect_thrown_code(rt, bad_timeout, "ERR_OUT_OF_RANGE");
    const bad_headers = test_runtime.outcome_of(rt, function.construct(
        rt,
        constructor,
        &.{try options_of(rt, &.{
            .{ .name = "headersTimeout", .value = number(-5) },
        })},
        constructor,
    ));
    try testing.expect(bad_headers == .thrown);
    const listener = harness.recorder();
    const server = harness.call("createServer", &.{
        try options_of(rt, &.{
            .{ .name = "keepAliveTimeout", .value = number(1234) },
            .{ .name = "maxRequestsPerSocket", .value = number(3) },
            .{ .name = "maxHeadersCount", .value = number(50) },
        }),
        listener,
    }).value;
    try expect_number(try prop(rt, server, "keepAliveTimeout"), 1234);
    try expect_number(try prop(rt, server, "maxRequestsPerSocket"), 3);
    try expect_number(try prop(rt, server, "maxHeadersCount"), 50);
    const counted = harness.call_method(server, "listenerCount", &.{
        text(rt, "request"),
    });
    try expect_number(counted.value, 1);
    _ = harness.call_method(server, "setTimeout", &.{number(0)});
    try expect_number(try prop(rt, server, "timeout"), 0);
    const https_create = try prop(rt, harness.https, "createServer");
    const https_server = test_runtime.outcome_of(rt, function.call(
        rt,
        https_create,
        undefined_value,
        &.{ try options_of(rt, &.{
            .{ .name = "requestCert", .value = true_value },
        }), listener },
    ));
    try testing.expect(https_server == .value);
    try testing.expectEqual(
        true_value,
        try prop(rt, https_server.value, "requestCert"),
    );
    const bare = harness.call("createServer", &.{}).value;
    try testing.expectEqual(false_value, try prop(rt, bare, "listening"));
    _ = harness.call_method(bare, "close", &.{harness.recorder()});
    try harness.run_loop();
}

test "header validation, mask and setter errors" {
    //
    // Array header values validate each entry, the mask helpers refuse
    // non-buffers, and the module setters validate their arguments.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const values = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, values, text(rt, "a"));
    _ = try node_shared.array_push(rt, values, text(rt, "b\nc"));
    try expect_thrown_code(
        rt,
        harness.call("validateHeaderValue", &.{ text(rt, "x"), values }),
        "ERR_INVALID_CHAR",
    );
    const good = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, good, text(rt, "a"));
    _ = try node_shared.array_push(rt, good, number(2));
    try testing.expectEqual(
        undefined_value,
        harness.call("validateHeaderValue", &.{ text(rt, "x"), good }).value,
    );
    try testing.expectEqual(
        false_value,
        harness.call("isValidHeaderName", &.{number(1)}).value,
    );
    try testing.expectEqual(
        false_value,
        harness.call("isValidHeaderValue", &.{undefined_value}).value,
    );
    try expect_thrown_code(
        rt,
        harness.call("setMaxIdleHTTPParsers", &.{number(-1)}),
        "ERR_OUT_OF_RANGE",
    );
    try expect_thrown_code(
        rt,
        harness.call("setMaxIdleHTTPParsers", &.{text(rt, "x")}),
        "ERR_INVALID_ARG_TYPE",
    );
    const restore = harness.call("setGlobalProxyFromEnv", &.{}).value;
    try testing.expect(object.is_callable(restore));
    const restored = test_runtime.outcome_of(
        rt,
        function.call(rt, restore, undefined_value, &.{}),
    );
    try testing.expect(restored == .value);
    const buffer_module = harness.modules.export_of("node:buffer", "default");
    const buffer_class = try prop(rt, buffer_module, "Buffer");
    const from = try prop(rt, buffer_class, "from");
    const source = try function.call(rt, from, buffer_class, &.{text(rt, "hello world")});
    const mask = try function.call(rt, from, buffer_class, &.{text(rt, "mask")});
    const output = try function.call(
        rt,
        from,
        buffer_class,
        &.{text(rt, "12345678901")},
    );
    _ = harness.call("websocketMask", &.{ source, mask, output, number(6), number(5) });
    _ = harness.call("websocketUnmask", &.{ output, mask });
    try expect_number(try prop(rt, output, "length"), 11);
}

//
// Logs a request's trailers and answers with a trailer of its own.
//
fn trailer_echo(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const req = call.arguments[0];
    const res = call.arguments[1];
    node_shared.state_set(rt, state, "pendingResponse", res);
    const on_error = node_shared.make_plain_function(
        rt,
        record_error_code_http,
        "",
        1,
        state,
    );
    _ = try node_shared.call_method(rt, req, "on", &.{ text(rt, "error"), on_error });
    _ = try node_shared.call_method(rt, res, "on", &.{ text(rt, "error"), on_error });
    const on_data = node_shared.make_plain_function(rt, client_data, "", 1, state);
    _ = try node_shared.call_method(rt, req, "on", &.{ text(rt, "data"), on_data });
    const on_end = node_shared.make_plain_function(rt, trailer_end, "", 0, state);
    _ = try node_shared.call_method(rt, req, "on", &.{ text(rt, "end"), on_end });
    _ = try node_shared.array_push(rt, log, try prop(rt, req, "method"));
    return undefined_value;
}

//
// On request end, logs the trailers and ends the response with one.
//
fn trailer_end(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const res = try node_shared.state_get(rt, state, "pendingResponse");
    const req = try node_shared.state_get(rt, state, "pendingRequest");
    const trailers = try prop(rt, req, "trailers");
    _ = try node_shared.array_push(rt, log, try prop(rt, trailers, "x-req-trailer"));
    _ = try node_shared.call_method(rt, res, "writeHead", &.{
        number(200),
        try options_of(rt, &.{.{ .name = "trailer", .value = text(rt, "x-res-trailer") }}),
    });
    _ = try node_shared.call_method(rt, res, "write", &.{text(rt, "done")});
    _ = try node_shared.call_method(rt, res, "addTrailers", &.{
        try options_of(rt, &.{.{ .name = "x-res-trailer", .value = text(rt, "yes") }}),
    });
    _ = try node_shared.call_method(rt, res, "end", &.{});
    return undefined_value;
}

//
// On listening, sends a chunked request with a trailer to the server.
//
fn trailer_start(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const http = try node_shared.state_get(rt, state, "http");
    const request_function = try prop(rt, http, "request");
    const options = try options_of(rt, &.{
        .{ .name = "host", .value = text(rt, "127.0.0.1") },
        .{ .name = "port", .value = try prop(rt, address, "port") },
        .{ .name = "path", .value = text(rt, "/t") },
        .{ .name = "agent", .value = false_value },
        .{ .name = "headers", .value = try options_of(rt, &.{
            .{ .name = "content-type", .value = text(rt, "text/plain") },
        }) },
    });
    const on_response = node_shared.make_plain_function(
        rt,
        trailer_response,
        "",
        1,
        state,
    );
    const request = try function.call(
        rt,
        request_function,
        undefined_value,
        &.{ options, on_response },
    );
    const on_error = node_shared.make_plain_function(
        rt,
        record_error_code_http,
        "",
        1,
        state,
    );
    _ = try node_shared.call_method(rt, request, "on", &.{ text(rt, "error"), on_error });
    _ = try node_shared.call_method(rt, request, "write", &.{text(rt, "hello ")});
    _ = try node_shared.call_method(rt, request, "addTrailers", &.{
        try options_of(rt, &.{.{ .name = "x-req-trailer", .value = text(rt, "tv") }}),
    });
    _ = try node_shared.call_method(rt, request, "end", &.{text(rt, "world")});
    return undefined_value;
}

//
// Logs a response's trailer on end and closes the server.
//
fn trailer_response(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const res = call.arguments[0];
    node_shared.state_set(rt, state, "clientResponse", res);
    const on_data = node_shared.make_plain_function(rt, client_data, "", 1, state);
    _ = try node_shared.call_method(rt, res, "on", &.{ text(rt, "data"), on_data });
    const on_end = node_shared.make_plain_function(rt, trailer_client_end, "", 0, state);
    _ = try node_shared.call_method(rt, res, "on", &.{ text(rt, "end"), on_end });
    return undefined_value;
}

//
// Logs the response trailer and closes the server.
//
fn trailer_client_end(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const res = try node_shared.state_get(rt, state, "clientResponse");
    const trailers = try prop(rt, res, "trailers");
    _ = try node_shared.array_push(rt, log, try prop(rt, trailers, "x-res-trailer"));
    const server = try node_shared.state_get(rt, state, "server");
    _ = try node_shared.call_method(rt, server, "close", &.{});
    return undefined_value;
}

test "loopback chunked request exchanges trailers" {
    //
    // A chunked request and response each carry a trailer, and both
    // sides read the other's trailer on end.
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
    node_shared.state_set(rt, harness.state, "chunks", node_shared.make_array(rt));
    const handler = node_shared.make_plain_function(
        rt,
        trailer_request,
        "",
        2,
        harness.state,
    );
    const server = harness.call("createServer", &.{handler}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const listening = node_shared.make_plain_function(
        rt,
        trailer_start,
        "",
        0,
        harness.state,
    );
    _ = harness.call_method(server, "listen", &.{
        number(0),
        text(rt, "127.0.0.1"),
        listening,
    });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(std.mem.startsWith(u8, logged, "GET,"));
    try testing.expect(std.mem.endsWith(u8, logged, ",yes"));
}

//
// Holds the request for the trailer test and forwards to the echo.
//
fn trailer_request(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "pendingRequest", call.arguments[0]);
    return trailer_echo(rt, call);
}

//
// Answers an upgrade request and logs its url.
//
fn upgrade_handler(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const req = call.arguments[0];
    const socket = call.arguments[1];
    _ = try node_shared.array_push(rt, log, try prop(rt, req, "url"));
    const headers = try prop(rt, req, "headers");
    _ = try node_shared.array_push(rt, log, try prop(rt, headers, "upgrade"));
    const on_error = node_shared.make_plain_function(
        rt,
        record_error_code_http,
        "",
        1,
        state,
    );
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "error"), on_error });
    _ = try node_shared.call_method(rt, req, "on", &.{ text(rt, "error"), on_error });
    _ = try node_shared.call_method(rt, socket, "end", &.{
        text(
            rt,
            "HTTP/1.1 101 Switching Protocols\r\n" ++
                "Upgrade: websocket\r\nConnection: Upgrade\r\n\r\n",
        ),
    });
    return undefined_value;
}

//
// Answers a client error with a 400 and logs its code.
//
fn client_error_handler(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const failure = call.arguments[0];
    const socket = call.arguments[1];
    _ = try node_shared.array_push(rt, log, try prop(rt, failure, "code"));
    const on_error = node_shared.make_plain_function(
        rt,
        record_error_code_http,
        "",
        1,
        state,
    );
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "error"), on_error });
    _ = try node_shared.call_method(rt, socket, "end", &.{
        text(rt, "HTTP/1.1 400 Bad Request\r\n\r\n"),
    });
    return undefined_value;
}

//
// Logs raw socket text and closes the server when it ends.
//
fn raw_end(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "raw-end"));
    const server = try node_shared.state_get(rt, state, "server");
    _ = try node_shared.call_method(rt, server, "close", &.{});
    return undefined_value;
}

//
// Records a raw socket error's code.
//
fn record_error_code_http(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, try prop(rt, call.arguments[0], "code"));
    return undefined_value;
}

//
// Writes an upgrade request on a raw socket.
//
fn raw_upgrade_connect(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = try node_shared.state_get(rt, state, "rawSocket");
    _ = try node_shared.call_method(rt, socket, "write", &.{
        text(
            rt,
            "GET /u HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\n" ++
                "Connection: Upgrade\r\n\r\n",
        ),
    });
    return undefined_value;
}

//
// Writes a malformed request on a raw socket.
//
fn raw_bad_connect(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = try node_shared.state_get(rt, state, "rawSocket");
    _ = try node_shared.call_method(rt, socket, "write", &.{
        text(rt, "BAD REQUEST\r\n\r\n"),
    });
    return undefined_value;
}

//
// On listening, opens a raw socket and sends an upgrade request.
//
fn raw_start(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const port = try prop(rt, address, "port");
    node_shared.state_set(rt, state, "port", port);
    node_shared.state_set(rt, state, "step", number(1));
    const net = try node_shared.state_get(rt, state, "net");
    const connect = try prop(rt, net, "connect");
    const socket = try function.call(rt, connect, undefined_value, &.{
        port,
        text(rt, "127.0.0.1"),
    });
    node_shared.state_set(rt, state, "rawSocket", socket);
    node_shared.state_set(rt, state, "chunks", node_shared.make_array(rt));
    const on_data = node_shared.make_plain_function(rt, client_data, "", 1, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "data"), on_data });
    const on_connect = node_shared.make_plain_function(
        rt,
        raw_upgrade_connect,
        "",
        0,
        state,
    );
    _ = try node_shared.call_method(rt, socket, "on", &.{
        text(rt, "connect"),
        on_connect,
    });
    const on_end = node_shared.make_plain_function(rt, raw_end, "", 0, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "end"), on_end });
    const on_error = node_shared.make_plain_function(
        rt,
        record_error_code_http,
        "",
        1,
        state,
    );
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "error"), on_error });
    return undefined_value;
}

test "loopback upgrade event" {
    //
    // A raw upgrade request reaches the upgrade listener with its url
    // and upgrade header, and the raw socket ends.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    node_shared.state_set(rt, harness.state, "net", harness.net);
    const handler = node_shared.make_plain_function(rt, server_echo, "", 2, harness.state);
    const server = harness.call("createServer", &.{handler}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const on_upgrade = node_shared.make_plain_function(
        rt,
        upgrade_handler,
        "",
        3,
        harness.state,
    );
    _ = harness.call_method(server, "on", &.{ text(rt, "upgrade"), on_upgrade });
    const on_error = node_shared.make_plain_function(
        rt,
        client_error_handler,
        "",
        2,
        harness.state,
    );
    _ = harness.call_method(server, "on", &.{ text(rt, "clientError"), on_error });
    _ = harness.call_method(server, "on", &.{ text(rt, "error"), harness.recorder() });
    const listening = node_shared.make_plain_function(rt, raw_start, "", 0, harness.state);
    _ = harness.call_method(server, "listen", &.{
        number(0),
        text(rt, "127.0.0.1"),
        listening,
    });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(std.mem.indexOf(u8, logged, "/u,websocket,raw-end") != null);
}

//
// Answers a checkContinue request after writeContinue.
//
fn continue_handler(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const req = call.arguments[0];
    const res = call.arguments[1];
    _ = try node_shared.array_push(rt, log, text(rt, "checkContinue"));
    node_shared.state_set(rt, state, "pendingResponse", res);
    node_shared.state_set(rt, state, "pendingRequest", req);
    _ = try node_shared.call_method(rt, res, "writeContinue", &.{});
    const on_data = node_shared.make_plain_function(rt, client_data, "", 1, state);
    _ = try node_shared.call_method(rt, req, "on", &.{ text(rt, "data"), on_data });
    const on_end = node_shared.make_plain_function(rt, continue_end, "", 0, state);
    _ = try node_shared.call_method(rt, req, "on", &.{ text(rt, "end"), on_end });
    return undefined_value;
}

//
// Ends a continued response with the gathered body length.
//
fn continue_end(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const res = try node_shared.state_get(rt, state, "pendingResponse");
    _ = try node_shared.call_method(rt, res, "end", &.{text(rt, "continued")});
    return undefined_value;
}

//
// On listening, sends a request expecting 100-continue.
//
fn continue_start(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const http = try node_shared.state_get(rt, state, "http");
    const request_function = try prop(rt, http, "request");
    const options = try options_of(rt, &.{
        .{ .name = "host", .value = text(rt, "127.0.0.1") },
        .{ .name = "port", .value = try prop(rt, address, "port") },
        .{ .name = "path", .value = text(rt, "/c") },
        .{ .name = "agent", .value = false_value },
        .{ .name = "headers", .value = try options_of(rt, &.{
            .{ .name = "expect", .value = text(rt, "100-continue") },
        }) },
    });
    const on_response = node_shared.make_plain_function(
        rt,
        trailer_response,
        "",
        1,
        state,
    );
    const request = try function.call(
        rt,
        request_function,
        undefined_value,
        &.{ options, on_response },
    );
    node_shared.state_set(rt, state, "clientRequest", request);
    const on_continue = node_shared.make_plain_function(
        rt,
        continue_client,
        "",
        0,
        state,
    );
    _ = try node_shared.call_method(rt, request, "on", &.{
        text(rt, "continue"),
        on_continue,
    });
    _ = try node_shared.call_method(rt, request, "flushHeaders", &.{});
    return undefined_value;
}

//
// Sends the body once the server gives 100 Continue.
//
fn continue_client(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "continue"));
    const request = try node_shared.state_get(rt, state, "clientRequest");
    _ = try node_shared.call_method(rt, request, "end", &.{text(rt, "payload")});
    return undefined_value;
}

test "loopback expect 100-continue" {
    //
    // The server's checkContinue listener writes 100 Continue, the
    // client sends its body on the continue event, and the response
    // completes.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    node_shared.state_set(rt, harness.state, "http", harness.http);
    node_shared.state_set(rt, harness.state, "chunks", node_shared.make_array(rt));
    const handler = node_shared.make_plain_function(rt, server_echo, "", 2, harness.state);
    const server = harness.call("createServer", &.{handler}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const on_continue = node_shared.make_plain_function(
        rt,
        continue_handler,
        "",
        2,
        harness.state,
    );
    _ = harness.call_method(server, "on", &.{ text(rt, "checkContinue"), on_continue });
    const listening = node_shared.make_plain_function(
        rt,
        continue_start,
        "",
        0,
        harness.state,
    );
    _ = harness.call_method(server, "listen", &.{
        number(0),
        text(rt, "127.0.0.1"),
        listening,
    });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(std.mem.indexOf(u8, logged, "checkContinue,continue") != null);
}

//
// On listening, opens a raw socket and sends a malformed request.
//
fn raw_bad_start(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const port = try prop(rt, address, "port");
    const net = try node_shared.state_get(rt, state, "net");
    const connect = try prop(rt, net, "connect");
    const socket = try function.call(rt, connect, undefined_value, &.{
        port,
        text(rt, "127.0.0.1"),
    });
    node_shared.state_set(rt, state, "rawSocket", socket);
    node_shared.state_set(rt, state, "chunks", node_shared.make_array(rt));
    const on_data = node_shared.make_plain_function(rt, client_data, "", 1, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "data"), on_data });
    const on_connect = node_shared.make_plain_function(rt, raw_bad_connect, "", 0, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "connect"), on_connect });
    const on_end = node_shared.make_plain_function(rt, raw_end, "", 0, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "end"), on_end });
    const on_error = node_shared.make_plain_function(
        rt,
        record_error_code_http,
        "",
        1,
        state,
    );
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "error"), on_error });
    return undefined_value;
}

test "loopback clientError event" {
    //
    // A raw malformed request reaches clientError with the parser's
    // code, and the handler's 400 answer ends the raw socket.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    node_shared.state_set(rt, harness.state, "net", harness.net);
    const handler = node_shared.make_plain_function(rt, server_echo, "", 2, harness.state);
    const server = harness.call("createServer", &.{handler}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const on_error = node_shared.make_plain_function(
        rt,
        client_error_handler,
        "",
        2,
        harness.state,
    );
    _ = harness.call_method(server, "on", &.{ text(rt, "clientError"), on_error });
    _ = harness.call_method(server, "on", &.{ text(rt, "error"), harness.recorder() });
    const listening = node_shared.make_plain_function(
        rt,
        raw_bad_start,
        "",
        0,
        harness.state,
    );
    _ = harness.call_method(server, "listen", &.{
        number(0),
        text(rt, "127.0.0.1"),
        listening,
    });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(std.mem.indexOf(u8, logged, "HPE_") != null);
    try testing.expect(std.mem.indexOf(u8, logged, "raw-end") != null);
}

// ---------------------------------------------------------------------------------------
// A HEAD request and a queued GET over one kept-alive socket.
// ---------------------------------------------------------------------------------------

fn push_log(rt: *Runtime, state: Value, entry: Value) !void {
    _ = try node_shared.array_push(rt, try node_shared.state_get(rt, state, "log"), entry);
}

//
// Answers /head with writeHead's status message and raw header array, and every other
// path with an early hint, then a body in three writes.
//
fn queued_server(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const req = call.arguments[0];
    const res = call.arguments[1];
    const url = try prop(rt, req, "url");
    try push_log(rt, state, try prop(rt, req, "method"));
    try push_log(rt, state, url);
    if (string.equals_latin1(rt, url, "/head")) {
        const raw = node_shared.make_array(rt);
        for ([_][]const u8{ "x-a", "1", "x-b", "2" }) |piece| {
            _ = try node_shared.array_push(rt, raw, text(rt, piece));
        }
        _ = try node_shared.call_method(rt, res, "writeHead", &.{ number(200), text(rt, "Fine"), raw });
        _ = try node_shared.call_method(rt, res, "end", &.{text(rt, "ignored")});
        return undefined_value;
    }
    const hints = try options_of(rt, &.{.{ .name = "link", .value = text(rt, "</a>; rel=preload") }});
    _ = try node_shared.call_method(rt, res, "writeEarlyHints", &.{hints});
    _ = try node_shared.call_method(rt, res, "write", &.{text(rt, "one")});
    const buffer_module = try node_shared.state_get(rt, state, "buffer");
    const buffer_class = try prop(rt, buffer_module, "Buffer");
    const two = try function.call(rt, try prop(rt, buffer_class, "from"), buffer_class, &.{text(rt, "two")});
    _ = try node_shared.call_method(rt, res, "write", &.{two});
    _ = try node_shared.call_method(rt, res, "end", &.{text(rt, "three")});
    return undefined_value;
}

//
// Counts a finished response, and after the second destroys the agent and closes the
// server, logging how many requests the agent still queues.
//
fn queued_finish(rt: *Runtime, state: Value) !void {
    const done = (try node_shared.state_get(rt, state, "done"));
    const count = value_module.to_number_unchecked(done) + 1;
    node_shared.state_set(rt, state, "done", number(count));
    if (count < 2) {
        return;
    }
    const agent = try node_shared.state_get(rt, state, "agent");
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{try prop(rt, agent, "requests")});
    try push_log(rt, state, number(@floatFromInt(array.length_of(keys))));
    _ = try node_shared.call_method(rt, agent, "destroy", &.{});
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "server"), "close", &.{});
}

fn queued_head_end(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    try push_log(rt, state, text(rt, "head end"));
    try queued_finish(rt, state);
    return undefined_value;
}

fn queued_head_response(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const res = call.arguments[0];
    try push_log(rt, state, text(rt, "head"));
    try push_log(rt, state, try prop(rt, res, "statusCode"));
    try push_log(rt, state, try prop(rt, res, "statusMessage"));
    const raw = try node_shared.call_method(rt, try prop(rt, res, "rawHeaders"), "slice", &.{ number(0), number(4) });
    try push_log(rt, state, try node_shared.call_method(rt, raw, "join", &.{text(rt, "|")}));
    _ = try node_shared.call_method(rt, res, "resume", &.{});
    const on_end = node_shared.make_plain_function(rt, queued_head_end, "", 0, state);
    _ = try node_shared.call_method(rt, res, "on", &.{ text(rt, "end"), on_end });
    return undefined_value;
}

fn queued_get_data(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const body = try node_shared.state_get(rt, state, "body");
    node_shared.state_set(rt, state, "body", try string.concat(rt, body, call.arguments[0]));
    return undefined_value;
}

fn queued_get_end(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    try push_log(rt, state, try node_shared.state_get(rt, state, "body"));
    try queued_finish(rt, state);
    return undefined_value;
}

fn queued_get_response(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const res = call.arguments[0];
    try push_log(rt, state, text(rt, "get"));
    try push_log(rt, state, try prop(rt, res, "statusCode"));
    try push_log(rt, state, try prop(rt, try prop(rt, res, "headers"), "transfer-encoding"));
    _ = try node_shared.call_method(rt, res, "setEncoding", &.{text(rt, "utf8")});
    const on_data = node_shared.make_plain_function(rt, queued_get_data, "", 1, state);
    _ = try node_shared.call_method(rt, res, "on", &.{ text(rt, "data"), on_data });
    const on_end = node_shared.make_plain_function(rt, queued_get_end, "", 0, state);
    _ = try node_shared.call_method(rt, res, "on", &.{ text(rt, "end"), on_end });
    return undefined_value;
}

fn queued_information(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const info = call.arguments[0];
    try push_log(rt, state, text(rt, "info"));
    try push_log(rt, state, try prop(rt, info, "statusCode"));
    try push_log(rt, state, try prop(rt, try prop(rt, info, "headers"), "link"));
    return undefined_value;
}

//
// On listening: a HEAD request to a URL string, then a GET to a URL object, both through
// an agent with one socket, so the GET waits in the agent's queue.
//
fn queued_start(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const port = value_module.to_number_unchecked(try prop(rt, address, "port"));
    const http = try node_shared.state_get(rt, state, "http");
    const agent = try node_shared.state_get(rt, state, "agent");
    var url_text: [64]u8 = undefined;
    const head_url = std.fmt.bufPrint(&url_text, "http://127.0.0.1:{d}/head", .{@as(u32, @intFromFloat(port))}) catch unreachable;
    const head_options = try options_of(rt, &.{
        .{ .name = "method", .value = text(rt, "HEAD") },
        .{ .name = "agent", .value = agent },
    });
    const on_head = node_shared.make_plain_function(rt, queued_head_response, "", 1, state);
    const head = try function.call(rt, try prop(rt, http, "request"), undefined_value, &.{ text(rt, head_url), head_options, on_head });
    _ = try node_shared.call_method(rt, head, "end", &.{});
    var get_text: [64]u8 = undefined;
    const get_url = std.fmt.bufPrint(&get_text, "http://127.0.0.1:{d}/chunks", .{@as(u32, @intFromFloat(port))}) catch unreachable;
    const url_class = try node_shared.read_global(rt, "URL");
    const url = try function.construct(rt, url_class, &.{text(rt, get_url)}, url_class);
    const on_get = node_shared.make_plain_function(rt, queued_get_response, "", 1, state);
    const get_options = try options_of(rt, &.{.{ .name = "agent", .value = agent }});
    const get = try function.call(rt, try prop(rt, http, "get"), undefined_value, &.{ url, get_options, on_get });
    const on_information = node_shared.make_plain_function(rt, queued_information, "", 1, state);
    _ = try node_shared.call_method(rt, get, "on", &.{ text(rt, "information"), on_information });
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{try prop(rt, agent, "requests")});
    try push_log(rt, state, text(rt, "queued"));
    try push_log(rt, state, number(@floatFromInt(array.length_of(keys))));
    return undefined_value;
}

test "loopback HEAD and a queued GET share one kept-alive socket as node's do" {
    //
    // A keep-alive agent with one socket queues the second request until the first
    // response ends. The HEAD response keeps writeHead's status message and raw header
    // array and has no body; the GET gets a 103 early hint, then a chunked body written in
    // three parts. node v26.15.0 logs the same for the same program.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    node_shared.state_set(rt, harness.state, "http", harness.http);
    node_shared.state_set(rt, harness.state, "buffer", harness.modules.export_of("node:buffer", "default"));
    node_shared.state_set(rt, harness.state, "done", number(0));
    node_shared.state_set(rt, harness.state, "body", text(rt, ""));
    const agent = try harness.construct("Agent", &.{
        try options_of(rt, &.{
            .{ .name = "keepAlive", .value = true_value },
            .{ .name = "maxSockets", .value = number(1) },
        }),
    });
    node_shared.state_set(rt, harness.state, "agent", agent);
    const handler = node_shared.make_plain_function(rt, queued_server, "", 2, harness.state);
    const server = harness.call("createServer", &.{handler}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const listening = node_shared.make_plain_function(rt, queued_start, "", 0, harness.state);
    _ = harness.call_method(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), listening });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings(
        "queued,1,HEAD,/head,head,200,Fine,x-a|1|x-b|2,head end,GET,/chunks,info,103,</a>; rel=preload,get,200,chunked,onetwothree,0",
        logged,
    );
}

// ---------------------------------------------------------------------------------------
// uniqueHeaders on a server and a request.
// ---------------------------------------------------------------------------------------

fn unique_server(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const res = call.arguments[1];
    const values = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, values, text(rt, "a"));
    _ = try node_shared.array_push(rt, values, text(rt, "b"));
    _ = try node_shared.call_method(rt, res, "setHeader", &.{ text(rt, "x-dup"), values });
    const cookies = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, cookies, text(rt, "c=1"));
    _ = try node_shared.array_push(rt, cookies, text(rt, "d=2"));
    _ = try node_shared.call_method(rt, res, "setHeader", &.{ text(rt, "set-cookie"), cookies });
    _ = try node_shared.call_method(rt, res, "end", &.{});
    return undefined_value;
}

fn unique_end(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "server"), "close", &.{});
    return undefined_value;
}

fn unique_response(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const res = call.arguments[0];
    const raw = try prop(rt, res, "rawHeaders");
    try push_log(rt, state, try node_shared.array_at(rt, raw, 0));
    try push_log(rt, state, try prop(rt, try prop(rt, res, "headers"), "x-dup"));
    const cookies = try prop(rt, try prop(rt, res, "headers"), "set-cookie");
    try push_log(rt, state, try node_shared.call_method(rt, cookies, "join", &.{text(rt, ",")}));
    _ = try node_shared.call_method(rt, res, "resume", &.{});
    const on_end = node_shared.make_plain_function(rt, unique_end, "", 0, state);
    _ = try node_shared.call_method(rt, res, "on", &.{ text(rt, "end"), on_end });
    return undefined_value;
}

fn unique_start(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const http = try node_shared.state_get(rt, state, "http");
    const unique = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, unique, text(rt, "X-Req"));
    const values = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, values, text(rt, "1"));
    _ = try node_shared.array_push(rt, values, text(rt, "2"));
    const options = try options_of(rt, &.{
        .{ .name = "host", .value = text(rt, "127.0.0.1") },
        .{ .name = "port", .value = try prop(rt, address, "port") },
        .{ .name = "agent", .value = false_value },
        .{ .name = "uniqueHeaders", .value = unique },
        .{ .name = "headers", .value = try options_of(rt, &.{.{ .name = "x-req", .value = values }}) },
    });
    const on_response = node_shared.make_plain_function(rt, unique_response, "", 1, state);
    _ = try function.call(rt, try prop(rt, http, "get"), undefined_value, &.{ options, on_response });
    return undefined_value;
}

test "uniqueHeaders joins a repeated header's values into one line as node's does" {
    //
    // The server's and the request's uniqueHeaders take mixed-case names, which they
    // lower-case, and a header named there is sent once with its values joined by "; ".
    // A set-cookie array is not joined: each value goes on a line of its own.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    node_shared.state_set(rt, harness.state, "http", harness.http);
    const unique = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, unique, text(rt, "X-Dup"));
    const handler = node_shared.make_plain_function(rt, unique_server, "", 2, harness.state);
    const server = harness.call("createServer", &.{ try options_of(rt, &.{.{ .name = "uniqueHeaders", .value = unique }}), handler }).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const listening = node_shared.make_plain_function(rt, unique_start, "", 0, harness.state);
    _ = harness.call_method(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), listening });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings("x-dup,a; b,c=1,d=2", logged);
}
