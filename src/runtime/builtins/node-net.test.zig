//
// Tests for node-net.zig's own tables and endpoint helpers: the export names
// in node's order, the system error table, and the endpoint forms the
// platform layer takes. Behaviour is covered by the examples and smoke
// tests against node.
//

const std = @import("std");
const builtin = @import("builtin");
const net_core = @import("node-net-core.zig");
const node_net = @import("node-net.zig");

const testing = std.testing;

test "export names hold node order" {
    try testing.expectEqual(@as(usize, 19), node_net.export_names.len);
    try testing.expectEqualStrings("_createServerHandle", node_net.export_names[0]);
    try testing.expectEqualStrings("BlockList", node_net.export_names[3]);
    try testing.expectEqualStrings("connect", node_net.export_names[6]);
    try testing.expectEqualStrings("Socket", node_net.export_names[13]);
    try testing.expectEqualStrings(
        "setDefaultAutoSelectFamilyAttemptTimeout",
        node_net.export_names[18],
    );
}

test "error table holds node names" {
    const refused = node_net.error_name_of(111).?;
    try testing.expectEqualStrings("ECONNREFUSED", refused.name);
    try testing.expectEqualStrings("connection refused", refused.description);
    const in_use = node_net.error_name_of(98).?;
    try testing.expectEqualStrings("EADDRINUSE", in_use.name);
    try testing.expect(node_net.error_name_of(9999) == null);
}

test "endpoint of an ipv4 address" {
    const parsed = net_core.parse_address("127.0.0.1").?;
    const endpoint = node_net.endpoint_of(parsed, 8080);
    try testing.expectEqual(@as(u32, 4), endpoint.family);
    try testing.expectEqual(@as(u32, 8080), endpoint.port);
    try testing.expectEqual(@as(u8, 127), endpoint.bytes[0]);
    try testing.expectEqual(@as(u8, 1), endpoint.bytes[3]);
}

test "endpoint of a unix path" {
    const endpoint = node_net.endpoint_of_path("/tmp/example.sock").?;
    try testing.expectEqual(@as(u32, 0), endpoint.family);
    try testing.expectEqual(@as(u32, 17), endpoint.path_length);
    try testing.expectEqualStrings("/tmp/example.sock", endpoint.path[0..17]);
    var long_path: [120]u8 = undefined;
    @memset(&long_path, 'a');
    try testing.expect(node_net.endpoint_of_path(&long_path) == null);
}

test "Windows pipe names and the socket file they map to" {
    try testing.expect(node_net.is_windows_pipe_name("\\\\.\\pipe\\example"));
    try testing.expect(node_net.is_windows_pipe_name("\\\\?\\PIPE\\example"));
    try testing.expect(!node_net.is_windows_pipe_name("\\\\.\\pipe\\"));
    try testing.expect(!node_net.is_windows_pipe_name("/tmp/example.sock"));
    try testing.expect(!node_net.is_windows_pipe_name("\\\\.\\pipes\\example"));
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    var buffer: [512]u8 = undefined;
    const mapped = node_net.socket_path_for(harness.rt, "\\\\.\\pipe\\a:b", &buffer);
    if (builtin.os.tag == .windows) {
        try testing.expect(std.mem.endsWith(u8, mapped, "\\jsn-pipe-a_b"));
    } else {
        try testing.expectEqualStrings("\\\\.\\pipe\\a:b", mapped);
    }
    const plain = node_net.socket_path_for(harness.rt, "/tmp/example.sock", &buffer);
    try testing.expectEqualStrings("/tmp/example.sock", plain);
}

test "error table is sorted and complete" {
    var index: usize = 1;
    while (index < node_net.error_names.len) {
        try testing.expect(
            node_net.error_names[index].number > node_net.error_names[index - 1].number,
        );
        index += 1;
    }
    try testing.expectEqualStrings("EADDRINUSE", node_net.error_name_of(98).?.name);
    try testing.expectEqualStrings("ECONNRESET", node_net.error_name_of(104).?.name);
    try testing.expectEqualStrings("EPIPE", node_net.error_name_of(32).?.name);
    try testing.expect(node_net.error_name_of(9999) == null);
}

test "endpoint of an ipv6 address" {
    const parsed = net_core.parse_address("::1").?;
    const endpoint = node_net.endpoint_of(parsed, 443);
    try testing.expectEqual(@as(u32, 6), endpoint.family);
    try testing.expectEqual(@as(u32, 443), endpoint.port);
    try testing.expectEqual(@as(u8, 1), endpoint.bytes[15]);
    try testing.expectEqual(@as(u8, 0), endpoint.bytes[0]);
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
const platform_module = @import("../platform.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The harness every export test uses: a full runtime with every native
// module evaluated, the node:net default export, and a log array recording
// callbacks record into.
//
const Harness = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    rt: *Runtime,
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
    // Returns export `name` of node:net.
    //
    fn export_named(self: *Harness, name: []const u8) Value {
        return prop(self.rt, self.net, name) catch unreachable;
    }

    //
    // Calls export `name` with `arguments` and returns the outcome.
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

test "exports hold node's names, lengths and order" {
    //
    // The default export's keys are node's nineteen names in order, each
    // function has node's name and length, the named exports are the same
    // values, Stream is Socket and createConnection is connect.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{harness.net});
    try testing.expectEqual(@as(u64, 19), array.length_of(keys));
    const names = [_][]const u8{
        "_createServerHandle", "_normalizeArgs", "_TransferredBoundSocket",
        "BlockList",           "SocketAddress",  "BoundSocket",
        "connect",             "createConnection", "createServer",
        "isIP",                "isIPv4",         "isIPv6",
        "Server",              "Socket",         "Stream",
        "getDefaultAutoSelectFamily", "setDefaultAutoSelectFamily",
        "getDefaultAutoSelectFamilyAttemptTimeout",
        "setDefaultAutoSelectFamilyAttemptTimeout",
    };
    const function_names = [_][]const u8{
        "createServerHandle", "normalizeArgs", "_TransferredBoundSocket",
        "BlockList",          "SocketAddress", "BoundSocket",
        "connect",            "connect",       "createServer",
        "isIP",               "isIPv4",        "isIPv6",
        "Server",             "Socket",        "Socket",
        "getDefaultAutoSelectFamily", "setDefaultAutoSelectFamily",
        "getDefaultAutoSelectFamilyAttemptTimeout",
        "setDefaultAutoSelectFamilyAttemptTimeout",
    };
    const lengths = [_]f64{ 5, 1, 0, 0, 0, 0, 0, 0, 2, 1, 1, 1, 2, 1, 1, 0, 1, 0, 1 };
    for (names, function_names, lengths, 0..) |name, function_name, length, index| {
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        try expect_text(rt, key, name);
        const held = harness.export_named(name);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try prop(rt, held, "name"), function_name);
        try expect_number(try prop(rt, held, "length"), length);
        const named = harness.modules.export_of("node:net", name);
        try testing.expectEqual(held, named);
    }
    try testing.expectEqual(harness.export_named("Socket"), harness.export_named("Stream"));
    try testing.expectEqual(
        harness.export_named("connect"),
        harness.export_named("createConnection"),
    );
}

test "isIP, isIPv4 and isIPv6 follow node's checks" {
    //
    // Plain, mapped and zone forms give node's family numbers, and text
    // that names no address and non-strings give zero and false.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const cases = [_]struct { given: Value, family: f64 }{
        .{ .given = text(rt, "127.0.0.1"), .family = 4 },
        .{ .given = text(rt, "::1"), .family = 6 },
        .{ .given = text(rt, "::ffff:127.0.0.1"), .family = 6 },
        .{ .given = text(rt, "256.0.0.1"), .family = 0 },
        .{ .given = text(rt, "1.2.3"), .family = 0 },
        .{ .given = text(rt, "example.com"), .family = 0 },
        .{ .given = text(rt, ""), .family = 0 },
        .{ .given = number(123), .family = 0 },
        .{ .given = undefined_value, .family = 0 },
    };
    for (cases) |case| {
        const outcome = harness.call("isIP", &.{case.given});
        try testing.expect(outcome == .value);
        try expect_number(outcome.value, case.family);
    }
    try testing.expectEqual(
        false_value,
        harness.call("isIPv4", &.{text(rt, "01.2.3.4")}).value,
    );
    try testing.expectEqual(
        true_value,
        harness.call("isIPv4", &.{text(rt, "10.0.0.1")}).value,
    );
    try testing.expectEqual(
        true_value,
        harness.call("isIPv6", &.{text(rt, "fe80::1%eth0")}).value,
    );
    try testing.expectEqual(
        false_value,
        harness.call("isIPv6", &.{text(rt, "127.0.0.1")}).value,
    );
}

test "autoSelectFamily defaults read, write and validate" {
    //
    // The defaults start as node's, the setters change them and give
    // undefined, and bad values throw node's errors.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try testing.expectEqual(true_value, harness.call("getDefaultAutoSelectFamily", &.{}).value);
    try expect_number(
        harness.call("getDefaultAutoSelectFamilyAttemptTimeout", &.{}).value,
        500,
    );
    const set_family = harness.call("setDefaultAutoSelectFamily", &.{false_value});
    try testing.expectEqual(undefined_value, set_family.value);
    try testing.expectEqual(false_value, harness.call("getDefaultAutoSelectFamily", &.{}).value);
    _ = harness.call("setDefaultAutoSelectFamily", &.{true_value});
    _ = harness.call("setDefaultAutoSelectFamilyAttemptTimeout", &.{number(250)});
    try expect_number(
        harness.call("getDefaultAutoSelectFamilyAttemptTimeout", &.{}).value,
        250,
    );
    _ = harness.call("setDefaultAutoSelectFamilyAttemptTimeout", &.{number(500)});
    try expect_thrown_code(
        rt,
        harness.call("setDefaultAutoSelectFamily", &.{text(rt, "x")}),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_thrown_code(
        rt,
        harness.call("setDefaultAutoSelectFamilyAttemptTimeout", &.{number(0)}),
        "ERR_OUT_OF_RANGE",
    );
    try expect_thrown_code(
        rt,
        harness.call("setDefaultAutoSelectFamilyAttemptTimeout", &.{number(-1)}),
        "ERR_OUT_OF_RANGE",
    );
}

test "BlockList rules add, check, list and remove as node's do" {
    //
    // Every rule kind in both families, the rules list in node's kind and
    // family order, toJSON and fromJSON, the statics, and the errors a
    // bad address and a bad family give.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const constructor = harness.export_named("BlockList");
    const list = try function.construct(rt, constructor, &.{}, constructor);
    const is_block_list = try prop(rt, constructor, "isBlockList");
    try testing.expectEqual(
        true_value,
        test_runtime.outcome_of(
            rt,
            function.call(rt, is_block_list, undefined_value, &.{list}),
        ).value,
    );
    try testing.expectEqual(
        false_value,
        test_runtime.outcome_of(
            rt,
            function.call(rt, is_block_list, undefined_value, &.{object.create_plain_object(rt)}),
        ).value,
    );
    const private_ranges = try prop(rt, constructor, "PRIVATE_RANGES");
    try testing.expectEqual(@as(u64, 8), array.length_of(private_ranges));
    _ = harness.call_method(list, "addAddress", &.{text(rt, "127.0.0.1")});
    _ = harness.call_method(list, "addRange", &.{ text(rt, "10.0.0.1"), text(rt, "10.0.0.9") });
    _ = harness.call_method(list, "addSubnet", &.{ text(rt, "192.168.0.0"), number(16) });
    _ = harness.call_method(list, "addAddress", &.{ text(rt, "::1"), text(rt, "ipv6") });
    _ = harness.call_method(list, "addCIDR", &.{text(rt, "172.16.0.0/12")});
    try expect_number(try prop(rt, list, "size"), 5);
    try testing.expectEqual(
        true_value,
        harness.call_method(list, "check", &.{text(rt, "127.0.0.1")}).value,
    );
    try testing.expectEqual(
        true_value,
        harness.call_method(list, "check", &.{text(rt, "10.0.0.5")}).value,
    );
    try testing.expectEqual(
        true_value,
        harness.call_method(list, "check", &.{text(rt, "192.168.9.9")}).value,
    );
    try testing.expectEqual(
        true_value,
        harness.call_method(list, "check", &.{text(rt, "172.20.1.1")}).value,
    );
    try testing.expectEqual(
        false_value,
        harness.call_method(list, "check", &.{text(rt, "8.8.8.8")}).value,
    );
    const rules = try prop(rt, list, "rules");
    try testing.expectEqual(@as(u64, 5), array.length_of(rules));
    try expect_text(rt, try node_shared.array_at(rt, rules, 0), "Address: IPv6 ::1");
    try expect_text(rt, try node_shared.array_at(rt, rules, 1), "Address: IPv4 127.0.0.1");
    try expect_text(rt, try node_shared.array_at(rt, rules, 2), "Subnet: IPv4 192.168.0.0/16");
    try expect_text(rt, try node_shared.array_at(rt, rules, 4), "Range: IPv4 10.0.0.1-10.0.0.9");
    const json = harness.call_method(list, "toJSON", &.{}).value;
    const copy = try function.construct(rt, constructor, &.{}, constructor);
    _ = harness.call_method(copy, "fromJSON", &.{json});
    try expect_number(try prop(rt, copy, "size"), 5);
    _ = harness.call_method(list, "removeAddress", &.{text(rt, "127.0.0.1")});
    _ = harness.call_method(list, "removeRange", &.{ text(rt, "10.0.0.1"), text(rt, "10.0.0.9") });
    _ = harness.call_method(list, "removeSubnet", &.{ text(rt, "192.168.0.0"), number(16) });
    _ = harness.call_method(list, "removeCIDR", &.{text(rt, "172.16.0.0/12")});
    try expect_number(try prop(rt, list, "size"), 1);
    _ = harness.call_method(list, "clear", &.{});
    try expect_number(try prop(rt, list, "size"), 0);
    try expect_thrown_code(
        rt,
        harness.call_method(list, "addAddress", &.{text(rt, "nope")}),
        "ERR_INVALID_ADDRESS",
    );
    try expect_thrown_code(
        rt,
        harness.call_method(list, "addAddress", &.{ text(rt, "127.0.0.1"), text(rt, "ipv9") }),
        "ERR_INVALID_ARG_VALUE",
    );
}

test "SocketAddress holds node's fields and parses text" {
    //
    // The defaults, an IPv6 address with flowlabel, toJSON, parse in its
    // forms and giving undefined for bad text, the statics, and the
    // errors a bad port, address and family give.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const constructor = harness.export_named("SocketAddress");
    const defaults = try function.construct(rt, constructor, &.{}, constructor);
    try expect_text(rt, try prop(rt, defaults, "address"), "127.0.0.1");
    try expect_number(try prop(rt, defaults, "port"), 0);
    try expect_text(rt, try prop(rt, defaults, "family"), "ipv4");
    const options = try options_of(rt, &.{
        .{ .name = "address", .value = text(rt, "::1") },
        .{ .name = "port", .value = number(8080) },
        .{ .name = "family", .value = text(rt, "ipv6") },
        .{ .name = "flowlabel", .value = number(3) },
    });
    const made = try function.construct(rt, constructor, &.{options}, constructor);
    try expect_text(rt, try prop(rt, made, "address"), "::1");
    try expect_number(try prop(rt, made, "port"), 8080);
    try expect_text(rt, try prop(rt, made, "family"), "ipv6");
    try expect_number(try prop(rt, made, "flowlabel"), 3);
    const json = harness.call_method(made, "toJSON", &.{}).value;
    try expect_text(rt, try prop(rt, json, "address"), "::1");
    try expect_number(try prop(rt, json, "port"), 8080);
    const is_socket_address = try prop(rt, constructor, "isSocketAddress");
    try testing.expectEqual(
        true_value,
        test_runtime.outcome_of(
            rt,
            function.call(rt, is_socket_address, undefined_value, &.{made}),
        ).value,
    );
    const parse = try prop(rt, constructor, "parse");
    const parsed = test_runtime.outcome_of(
        rt,
        function.call(rt, parse, undefined_value, &.{text(rt, "[::1]:8080")}),
    ).value;
    try expect_text(rt, try prop(rt, parsed, "address"), "::1");
    try expect_number(try prop(rt, parsed, "port"), 8080);
    const parsed_v4 = test_runtime.outcome_of(
        rt,
        function.call(rt, parse, undefined_value, &.{text(rt, "127.0.0.1:80")}),
    ).value;
    try expect_text(rt, try prop(rt, parsed_v4, "family"), "ipv4");
    try testing.expectEqual(
        undefined_value,
        test_runtime.outcome_of(
            rt,
            function.call(rt, parse, undefined_value, &.{text(rt, "nope")}),
        ).value,
    );
    try expect_thrown_code(
        rt,
        test_runtime.outcome_of(rt, function.call(rt, parse, undefined_value, &.{number(1)})),
        "ERR_INVALID_ARG_TYPE",
    );
    const bad_port = try options_of(rt, &.{.{ .name = "port", .value = number(99999) }});
    try expect_thrown_code(
        rt,
        test_runtime.outcome_of(
            rt,
            function.construct(rt, constructor, &.{bad_port}, constructor),
        ),
        "ERR_SOCKET_BAD_PORT",
    );
    const bad_address = try options_of(rt, &.{.{ .name = "address", .value = text(rt, "nope") }});
    try expect_thrown_code(
        rt,
        test_runtime.outcome_of(
            rt,
            function.construct(rt, constructor, &.{bad_address}, constructor),
        ),
        "ERR_INVALID_ADDRESS",
    );
}

test "BoundSocket binds, closes and throws after adoption" {
    //
    // A bound socket holds a real descriptor and its address, close
    // makes later calls throw the adopted error, and bad options throw
    // node's errors.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const constructor = harness.export_named("BoundSocket");
    const options = try options_of(rt, &.{
        .{ .name = "host", .value = text(rt, "127.0.0.1") },
        .{ .name = "port", .value = number(0) },
    });
    const bound = try function.construct(rt, constructor, &.{options}, constructor);
    try testing.expectEqual(false_value, try prop(rt, bound, "isPipe"));
    const fd = harness.call_method(bound, "fd", &.{}).value;
    // libuv gives no descriptor for a Windows socket, so node's fd is -1 there.
    if (builtin.os.tag == .windows) {
        try testing.expectEqual(@as(f64, -1), value_module.to_number_unchecked(fd));
    } else {
        try testing.expect(value_module.to_number_unchecked(fd) > 0);
    }
    const address = harness.call_method(bound, "address", &.{}).value;
    try expect_text(rt, try prop(rt, address, "address"), "127.0.0.1");
    try expect_text(rt, try prop(rt, address, "family"), "IPv4");
    try testing.expect(value_module.to_number_unchecked(try prop(rt, address, "port")) > 0);
    _ = harness.call_method(bound, "close", &.{});
    try expect_thrown_code(
        rt,
        harness.call_method(bound, "close", &.{}),
        "ERR_SOCKET_HANDLE_ADOPTED",
    );
    try expect_thrown_code(
        rt,
        harness.call_method(bound, "fd", &.{}),
        "ERR_SOCKET_HANDLE_ADOPTED",
    );
    const bad_host = try options_of(rt, &.{.{ .name = "host", .value = text(rt, "nope") }});
    try expect_thrown_code(
        rt,
        test_runtime.outcome_of(
            rt,
            function.construct(rt, constructor, &.{bad_host}, constructor),
        ),
        "ERR_INVALID_ARG_VALUE",
    );
    const bad_port = try options_of(rt, &.{.{ .name = "port", .value = number(99999) }});
    try expect_thrown_code(
        rt,
        test_runtime.outcome_of(
            rt,
            function.construct(rt, constructor, &.{bad_port}, constructor),
        ),
        "ERR_SOCKET_BAD_PORT",
    );
    try expect_thrown_code(
        rt,
        test_runtime.outcome_of(
            rt,
            function.construct(rt, constructor, &.{text(rt, "x")}, constructor),
        ),
        "ERR_INVALID_ARG_TYPE",
    );
}

test "Server and Socket classes hold node's form" {
    //
    // The prototype methods in node's order with node's lengths, a bare
    // server's and socket's fields, and _normalizeArgs and
    // _createServerHandle in node's forms.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const server_constructor = harness.export_named("Server");
    const server_prototype = try prop(rt, server_constructor, "prototype");
    const server_methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "listen", .length = 0 },
        .{ .name = "address", .length = 0 },
        .{ .name = "getConnections", .length = 1 },
        .{ .name = "close", .length = 1 },
        .{ .name = "ref", .length = 0 },
        .{ .name = "unref", .length = 0 },
    };
    for (server_methods) |method| {
        const held = try prop(rt, server_prototype, method.name);
        try expect_text(rt, try prop(rt, held, "name"), method.name);
        try expect_number(try prop(rt, held, "length"), method.length);
    }
    const server = harness.call("createServer", &.{}).value;
    try testing.expectEqual(false_value, try prop(rt, server, "listening"));
    try testing.expectEqual(null_value, harness.call_method(server, "address", &.{}).value);
    try testing.expectEqual(server, harness.call_method(server, "ref", &.{}).value);
    try testing.expectEqual(server, harness.call_method(server, "unref", &.{}).value);
    const socket_constructor = harness.export_named("Socket");
    const socket_prototype = try prop(rt, socket_constructor, "prototype");
    const socket_methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "setTimeout", .length = 2 },
        .{ .name = "setNoDelay", .length = 1 },
        .{ .name = "setKeepAlive", .length = 4 },
        .{ .name = "setTypeOfService", .length = 1 },
        .{ .name = "getTypeOfService", .length = 0 },
        .{ .name = "address", .length = 0 },
        .{ .name = "end", .length = 3 },
        .{ .name = "resetAndDestroy", .length = 0 },
        .{ .name = "pause", .length = 0 },
        .{ .name = "resume", .length = 0 },
        .{ .name = "destroySoon", .length = 0 },
        .{ .name = "connect", .length = 0 },
        .{ .name = "ref", .length = 0 },
        .{ .name = "unref", .length = 0 },
    };
    for (socket_methods) |method| {
        const held = try prop(rt, socket_prototype, method.name);
        try expect_text(rt, try prop(rt, held, "name"), method.name);
        try expect_number(try prop(rt, held, "length"), method.length);
    }
    const socket = try function.construct(rt, socket_constructor, &.{}, socket_constructor);
    try testing.expectEqual(true_value, try prop(rt, socket, "pending"));
    try testing.expectEqual(false_value, try prop(rt, socket, "connecting"));
    try testing.expectEqual(false_value, try prop(rt, socket, "destroyed"));
    try expect_text(rt, try prop(rt, socket, "readyState"), "open");
    try expect_number(try prop(rt, socket, "bytesRead"), 0);
    try expect_number(try prop(rt, socket, "bytesWritten"), 0);
    _ = harness.call_method(socket, "destroy", &.{});
    try harness.run_loop();
    try testing.expectEqual(true_value, try prop(rt, socket, "destroyed"));
    const args = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, args, number(8080));
    _ = try node_shared.array_push(rt, args, text(rt, "127.0.0.1"));
    const normalized = harness.call("_normalizeArgs", &.{args}).value;
    const normalized_options = try node_shared.array_at(rt, normalized, 0);
    try expect_number(try prop(rt, normalized_options, "port"), 8080);
    try expect_text(rt, try prop(rt, normalized_options, "host"), "127.0.0.1");
    try testing.expectEqual(null_value, try node_shared.array_at(rt, normalized, 1));
    const handle = harness.call("_createServerHandle", &.{
        text(rt, "127.0.0.1"),
        number(0),
        number(4),
    }).value;
    try testing.expectEqual(false_value, try prop(rt, handle, "reading"));
    try testing.expectEqual(null_value, try prop(rt, handle, "onconnection"));
    try expect_number(
        harness.call_method(handle, "bind", &.{ text(rt, "127.0.0.1"), number(0) }).value,
        0,
    );
    const out = object.create_plain_object(rt);
    try expect_number(harness.call_method(handle, "getsockname", &.{out}).value, 0);
    try expect_text(rt, try prop(rt, out, "address"), "127.0.0.1");
    _ = harness.call_method(handle, "close", &.{});
}

test "connect and listen validation throws node's errors" {
    //
    // A missing connect target, bad ports, a bad local address and a
    // listen options object with no port or path.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try expect_thrown_code(rt, harness.call("connect", &.{}), "ERR_MISSING_ARGS");
    try expect_thrown_code(
        rt,
        harness.call("connect", &.{ number(99999), text(rt, "127.0.0.1") }),
        "ERR_SOCKET_BAD_PORT",
    );
    const bad_local = try options_of(rt, &.{
        .{ .name = "port", .value = number(1) },
        .{ .name = "host", .value = text(rt, "127.0.0.1") },
        .{ .name = "localAddress", .value = text(rt, "nope") },
    });
    try expect_thrown_code(
        rt,
        harness.call("connect", &.{bad_local}),
        "ERR_INVALID_IP_ADDRESS",
    );
    const server = harness.call("createServer", &.{}).value;
    try expect_thrown_code(
        rt,
        harness.call_method(server, "listen", &.{number(99999)}),
        "ERR_SOCKET_BAD_PORT",
    );
    const empty = object.create_plain_object(rt);
    try expect_thrown_code(
        rt,
        harness.call_method(server, "listen", &.{empty}),
        "ERR_INVALID_ARG_VALUE",
    );
}

//
// The connection listener of the loopback test: ends the accepted socket
// with the text the log state holds under "reply".
//
fn echo_connection(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = call.arguments[0];
    const reply = try node_shared.state_get(rt, state, "reply");
    _ = try node_shared.call_method(rt, socket, "end", &.{reply});
    return undefined_value;
}

//
// The data listener of the loopback test: records the chunk's text.
//
fn record_data(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const chunk_text = try node_shared.call_method(rt, call.arguments[0], "toString", &.{});
    _ = try node_shared.array_push(rt, log, chunk_text);
    return undefined_value;
}

//
// The error listener of the refused test: records the error's code.
//
fn record_error_code(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const code = try prop(rt, call.arguments[0], "code");
    _ = try node_shared.array_push(rt, log, code);
    return undefined_value;
}

//
// The close listener of the loopback test: records hadError and closes
// the server the log state holds.
//
fn record_close(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, call.arguments[0]);
    const server = try node_shared.state_get(rt, state, "server");
    _ = try node_shared.call_method(rt, server, "close", &.{});
    return undefined_value;
}

test "a loopback server and socket exchange text" {
    //
    // A server adopts a bound socket on an ephemeral loopback port,
    // accepts a client, ends it with text, and the client records the
    // text and a clean close and closes the server; the loop then ends.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    node_shared.state_set(rt, harness.state, "reply", text(rt, "echo me"));
    const listener = node_shared.make_plain_function(rt, echo_connection, "", 1, harness.state);
    const server = harness.call("createServer", &.{listener}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const bound_constructor = harness.export_named("BoundSocket");
    const bound_options = try options_of(rt, &.{
        .{ .name = "host", .value = text(rt, "127.0.0.1") },
        .{ .name = "port", .value = number(0) },
    });
    const bound = try function.construct(
        rt,
        bound_constructor,
        &.{bound_options},
        bound_constructor,
    );
    const bound_address = harness.call_method(bound, "address", &.{}).value;
    const port = try prop(rt, bound_address, "port");
    try testing.expect(value_module.to_number_unchecked(port) > 0);
    _ = harness.call_method(server, "listen", &.{bound});
    const socket = harness.call("connect", &.{ port, text(rt, "127.0.0.1") }).value;
    const on_data = node_shared.make_plain_function(rt, record_data, "", 1, harness.state);
    _ = harness.call_method(socket, "on", &.{ text(rt, "data"), on_data });
    const on_close = node_shared.make_plain_function(rt, record_close, "", 1, harness.state);
    _ = harness.call_method(socket, "on", &.{ text(rt, "close"), on_close });
    try harness.run_loop();
    try testing.expectEqual(@as(u64, 2), array.length_of(harness.log));
    try expect_text(rt, try node_shared.array_at(rt, harness.log, 0), "echo me");
    try testing.expectEqual(false_value, try node_shared.array_at(rt, harness.log, 1));
    try testing.expectEqual(false_value, try prop(rt, server, "listening"));
}

test "a refused connect errors and closes with hadError" {
    //
    // Connecting to loopback port 1 gives ECONNREFUSED on the error
    // event and true on close, and the loop ends on its own.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const socket = harness.call("connect", &.{ number(1), text(rt, "127.0.0.1") }).value;
    const on_error = node_shared.make_plain_function(rt, record_error_code, "", 1, harness.state);
    _ = harness.call_method(socket, "on", &.{ text(rt, "error"), on_error });
    const on_close = harness.recorder();
    _ = harness.call_method(socket, "on", &.{ text(rt, "close"), on_close });
    try harness.run_loop();
    try testing.expectEqual(@as(u64, 2), array.length_of(harness.log));
    try expect_text(rt, try node_shared.array_at(rt, harness.log, 0), "ECONNREFUSED");
    try testing.expectEqual(true_value, try node_shared.array_at(rt, harness.log, 1));
    try testing.expectEqual(true_value, try prop(rt, socket, "destroyed"));
}

//
// The connection listener of the destroyed-on-connect test: leaves the
// accepted socket open, so it closes when the client goes.
//
fn ignore_connection(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// The connect listener of the destroyed-on-connect test: destroys the
// socket that connected, which is its `this`.
//
fn destroy_on_connect(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = try node_shared.call_method(rt, call.this, "destroy", &.{});
    return undefined_value;
}

test "a socket that its connect listener destroys closes without an error" {
    //
    // A client with a write waiting is destroyed by its own 'connect'
    // listener, as a program may do. The connect finishes without the
    // socket being connected any more, the waiting write is dropped and
    // the client closes with hadError false.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const listener = node_shared.make_plain_function(rt, ignore_connection, "", 1, harness.state);
    const server = harness.call("createServer", &.{listener}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const bound_constructor = harness.export_named("BoundSocket");
    const bound_options = try options_of(rt, &.{
        .{ .name = "host", .value = text(rt, "127.0.0.1") },
        .{ .name = "port", .value = number(0) },
    });
    const bound = try function.construct(
        rt,
        bound_constructor,
        &.{bound_options},
        bound_constructor,
    );
    const bound_address = harness.call_method(bound, "address", &.{}).value;
    const port = try prop(rt, bound_address, "port");
    _ = harness.call_method(server, "listen", &.{bound});
    const socket = harness.call("connect", &.{ port, text(rt, "127.0.0.1") }).value;
    _ = harness.call_method(socket, "write", &.{text(rt, "dropped")});
    const on_connect = node_shared.make_plain_function(rt, destroy_on_connect, "", 0, harness.state);
    _ = harness.call_method(socket, "on", &.{ text(rt, "connect"), on_connect });
    const on_close = node_shared.make_plain_function(rt, record_close, "", 1, harness.state);
    _ = harness.call_method(socket, "on", &.{ text(rt, "close"), on_close });
    try harness.run_loop();
    try testing.expectEqual(@as(u64, 1), array.length_of(harness.log));
    try testing.expectEqual(false_value, try node_shared.array_at(rt, harness.log, 0));
    try testing.expectEqual(true_value, try prop(rt, socket, "destroyed"));
    try testing.expectEqual(false_value, try prop(rt, server, "listening"));
}

//
// The listening listener of the listen tests: records the address and family the server the
// state holds listens on, and closes it.
//
fn record_address(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    _ = try node_shared.array_push(rt, log, try prop(rt, address, "address"));
    _ = try node_shared.array_push(rt, log, try prop(rt, address, "family"));
    _ = try node_shared.call_method(rt, server, "close", &.{});
    return undefined_value;
}

//
// The close listener of the listen again test: records the close, and the first time listens
// again on the loopback address.
//
fn listen_again(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const server = try node_shared.state_get(rt, state, "server");
    _ = try node_shared.array_push(rt, log, text(rt, "closed"));
    if (array.length_of(log) < 5) {
        _ = try node_shared.call_method(rt, server, "listen", &.{ number(0), text(rt, "127.0.0.1") });
    }
    return undefined_value;
}

//
// The error listener of the listen error tests: records the error's message, its own keys, joined
// with spaces, and its address and port.
//
fn record_listen_error(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const made = call.arguments[0];
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{made});
    _ = try node_shared.array_push(rt, log, try prop(rt, made, "message"));
    _ = try node_shared.array_push(rt, log, try node_shared.call_method(rt, keys, "join", &.{text(rt, " ")}));
    _ = try node_shared.array_push(rt, log, try prop(rt, made, "code"));
    _ = try node_shared.array_push(rt, log, try prop(rt, made, "address"));
    _ = try node_shared.array_push(rt, log, try prop(rt, made, "port"));
    return undefined_value;
}

test "a server given no host listens on IPv4 when the machine has no IPv6" {
    //
    // node tries the unspecified IPv6 address first and then the IPv4 one, so the second server,
    // on a platform that refuses IPv6 sockets, listens on 0.0.0.0. A host asked for by address is
    // not tried on IPv4: its error names it.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.platform.test_without_ipv6 = true;
    const server = harness.call("createServer", &.{}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const on_listening = node_shared.make_plain_function(rt, record_address, "", 0, harness.state);
    _ = harness.call_method(server, "listen", &.{ number(0), on_listening });
    try harness.run_loop();
    const listened = try harness.log_text();
    defer testing.allocator.free(listened);
    try testing.expectEqualStrings("0.0.0.0,IPv4", listened);

    const refused = harness.call("createServer", &.{}).value;
    const on_error = node_shared.make_plain_function(rt, record_listen_error, "", 1, harness.state);
    _ = harness.call_method(refused, "on", &.{ text(rt, "error"), on_error });
    _ = harness.call_method(refused, "listen", &.{ number(0), text(rt, "::1") });
    try harness.run_loop();
    const failed = try harness.log_text();
    defer testing.allocator.free(failed);
    try testing.expectEqualStrings(
        "0.0.0.0,IPv4,listen EAFNOSUPPORT: address family not supported ::1," ++
            "code errno syscall address,EAFNOSUPPORT,::1,undefined",
        failed,
    );
}

test "a listen error holds node's message and fields" {
    //
    // Listening on a port another socket holds gives node's UVExceptionWithHostPort: the system's
    // text after the code, and code, errno, syscall, address and port in that order. A server that
    // failed to listen is free to listen again.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const platform = &rt.platform;
    const holding = platform_module.socket_open(platform, 4);
    try testing.expect(holding >= 0);
    defer _ = platform_module.socket_close(platform, holding);
    var endpoint = std.mem.zeroes(platform_module.SocketEndpoint);
    endpoint.family = 4;
    endpoint.bytes[0] = 127;
    endpoint.bytes[3] = 1;
    try testing.expectEqual(@as(i32, 0), platform_module.socket_bind(platform, holding, &endpoint, false, false));
    try testing.expectEqual(@as(i32, 0), platform_module.socket_listen(platform, holding, 4));
    var local: platform_module.SocketEndpoint = undefined;
    try testing.expectEqual(@as(i32, 0), platform_module.socket_local_endpoint(platform, holding, &local));

    const server = harness.call("createServer", &.{}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const on_error = node_shared.make_plain_function(rt, record_listen_error, "", 1, harness.state);
    _ = harness.call_method(server, "on", &.{ text(rt, "error"), on_error });
    const port = number(@floatFromInt(local.port));
    _ = harness.call_method(server, "listen", &.{ port, text(rt, "127.0.0.1") });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    var buffer: [256]u8 = undefined;
    try testing.expectEqualStrings(
        try std.fmt.bufPrint(
            &buffer,
            "listen EADDRINUSE: address already in use 127.0.0.1:{d}," ++
                "code errno syscall address port,EADDRINUSE,127.0.0.1,{d}",
            .{ local.port, local.port },
        ),
        logged,
    );

    const on_listening = node_shared.make_plain_function(rt, record_address, "", 0, harness.state);
    _ = harness.call_method(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), on_listening });
    try harness.run_loop();
    try testing.expectEqual(@as(u64, 7), array.length_of(harness.log));
    try expect_text(rt, try node_shared.array_at(rt, harness.log, 5), "127.0.0.1");
}

test "a unix path error holds node's message and fields" {
    //
    // libuv gives EACCES for a socket in a folder that does not exist and EINVAL for a path too
    // long for a socket, and node gives both the path as the address and -1 as the port.
    //
    if (builtin.os.tag == .windows) {
        return; // A path there names a pipe, which node does not bind this way.
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const long_path = "/tmp/" ++ "a" ** 200;
    const on_error = node_shared.make_plain_function(rt, record_listen_error, "", 1, harness.state);
    for ([_][]const u8{ "/no-such-folder/a.sock", long_path }) |path| {
        const server = harness.call("createServer", &.{}).value;
        _ = harness.call_method(server, "on", &.{ text(rt, "error"), on_error });
        _ = harness.call_method(server, "listen", &.{text(rt, path)});
        try harness.run_loop();
    }
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    const keys = "code errno syscall address port";
    try testing.expectEqualStrings(
        "listen EACCES: permission denied /no-such-folder/a.sock," ++ keys ++
            ",EACCES,/no-such-folder/a.sock,-1," ++
            "listen EINVAL: invalid argument " ++ long_path ++ "," ++ keys ++
            ",EINVAL," ++ long_path ++ ",-1",
        logged,
    );
}

test "a server listens again after it closed" {
    //
    // The first listen names no host, so an address left from it, or from the second, would show.
    // The loop must stay alive for the second listen and end once that closes too.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.platform.test_without_ipv6 = true;
    const server = harness.call("createServer", &.{}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const on_listening = node_shared.make_plain_function(rt, record_address, "", 0, harness.state);
    _ = harness.call_method(server, "on", &.{ text(rt, "listening"), on_listening });
    const on_close = node_shared.make_plain_function(rt, listen_again, "", 0, harness.state);
    _ = harness.call_method(server, "on", &.{ text(rt, "close"), on_close });
    _ = harness.call_method(server, "listen", &.{number(0)});
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings("0.0.0.0,IPv4,closed,127.0.0.1,IPv4,closed", logged);
    try testing.expectEqual(false_value, try prop(rt, server, "listening"));
}

//
// The microtask the listening listener of the queued-work test queues: records that it ran and
// closes the server the state holds.
//
fn close_in_microtask(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "microtask"));
    const server = try node_shared.state_get(rt, state, "server");
    _ = try node_shared.call_method(rt, server, "close", &.{});
    return undefined_value;
}

//
// The listening listener of the queued-work test: records the listen and queues
// close_in_microtask, as a program that resolves a promise in its listen callback does.
//
fn queue_close(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "listening"));
    const queue_microtask = try node_shared.read_global(rt, "queueMicrotask");
    const closer = node_shared.make_plain_function(rt, close_in_microtask, "", 0, state);
    _ = try function.call(rt, queue_microtask, undefined_value, &.{closer});
    return undefined_value;
}

test "the work a listening listener queues runs before the poll waits" {
    //
    // node emits 'listening' from a tick and runs the microtasks its listeners queue at once, so
    // a server that a microtask closes ends the loop, rather than the poll waiting on it forever.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const server = harness.call("createServer", &.{}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const on_listening = node_shared.make_plain_function(rt, queue_close, "", 0, harness.state);
    _ = harness.call_method(server, "listen", &.{ number(0), text(rt, "127.0.0.1"), on_listening });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings("listening,microtask", logged);
    try testing.expectEqual(false_value, try prop(rt, server, "listening"));
}

test "a second listen without a close throws ERR_SERVER_ALREADY_LISTEN" {
    //
    // A listen with no host has its handle at once, so the next listen throws in the same turn.
    // One with a host looks it up first, so the next listen replaces it.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const server = harness.call("createServer", &.{}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const host = text(rt, "127.0.0.1");
    try testing.expectEqual(server, harness.call_method(server, "listen", &.{ number(0), host }).value);
    try testing.expectEqual(server, harness.call_method(server, "listen", &.{number(0)}).value);
    try expect_thrown_code(
        rt,
        harness.call_method(server, "listen", &.{number(0)}),
        "ERR_SERVER_ALREADY_LISTEN",
    );
    _ = harness.call_method(server, "close", &.{});
    try harness.run_loop();
    try testing.expectEqual(false_value, try prop(rt, server, "listening"));
}

test "a poll wait counts as event loop idle time" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const started = platform_module.monotonic_nanoseconds(&rt.platform) - 5_000_000;
    node_net.record_poll_idle(rt, started);
    try testing.expect(rt.milestones.loop_idle_nanoseconds >= 5_000_000);
}

test "_normalizeArgs holds node's forms" {
    //
    // Empty, callback, path, port with host and options forms give
    // node's options object and callback or null.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const empty = node_shared.make_array(rt);
    const normalized_empty = harness.call("_normalizeArgs", &.{empty}).value;
    const empty_options = try node_shared.array_at(rt, normalized_empty, 0);
    try testing.expect(value_module.is_object(empty_options));
    try testing.expectEqual(null_value, try node_shared.array_at(rt, normalized_empty, 1));
    const callback = harness.recorder();
    const with_callback = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, with_callback, callback);
    const normalized_callback = harness.call("_normalizeArgs", &.{with_callback}).value;
    try testing.expectEqual(callback, try node_shared.array_at(rt, normalized_callback, 1));
    const with_path = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, with_path, text(rt, "/tmp/example.sock"));
    const normalized_path = harness.call("_normalizeArgs", &.{with_path}).value;
    const path_options = try node_shared.array_at(rt, normalized_path, 0);
    try expect_text(rt, try prop(rt, path_options, "path"), "/tmp/example.sock");
    const full = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, full, number(8080));
    _ = try node_shared.array_push(rt, full, text(rt, "127.0.0.1"));
    _ = try node_shared.array_push(rt, full, callback);
    const normalized_full = harness.call("_normalizeArgs", &.{full}).value;
    const full_options = try node_shared.array_at(rt, normalized_full, 0);
    try expect_number(try prop(rt, full_options, "port"), 8080);
    try expect_text(rt, try prop(rt, full_options, "host"), "127.0.0.1");
    try testing.expectEqual(callback, try node_shared.array_at(rt, normalized_full, 1));
    const transferred = harness.export_named("_TransferredBoundSocket");
    const made = try function.construct(rt, transferred, &.{}, transferred);
    try testing.expect(value_module.is_object(made));
}

test "a bare socket holds node's methods and errors" {
    //
    // Address, type of service, timeout, pause, resume, write, end,
    // cork, ref and destroySoon follow node on an unconnected socket,
    // and bad values throw node's errors.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const constructor = harness.export_named("Socket");
    const socket = try function.construct(rt, constructor, &.{}, constructor);
    const address = harness.call_method(socket, "address", &.{}).value;
    try testing.expect(value_module.is_object(address));
    try expect_number(harness.call_method(socket, "getTypeOfService", &.{}).value, 0);
    try testing.expectEqual(
        socket,
        harness.call_method(socket, "setTypeOfService", &.{number(16)}).value,
    );
    _ = harness.call_method(socket, "setTypeOfService", &.{number(999)});
    try testing.expectEqual(
        socket,
        harness.call_method(socket, "setTimeout", &.{ number(100), harness.recorder() }).value,
    );
    try expect_thrown_code(
        rt,
        harness.call_method(socket, "setTimeout", &.{text(rt, "x")}),
        "ERR_INVALID_ARG_TYPE",
    );
    _ = harness.call_method(socket, "setTimeout", &.{number(0)});
    try testing.expectEqual(
        socket,
        harness.call_method(socket, "setNoDelay", &.{true_value}).value,
    );
    try testing.expectEqual(
        socket,
        harness.call_method(socket, "setKeepAlive", &.{ true_value, number(100) }).value,
    );
    try testing.expectEqual(socket, harness.call_method(socket, "pause", &.{}).value);
    try testing.expectEqual(socket, harness.call_method(socket, "resume", &.{}).value);
    try testing.expectEqual(socket, harness.call_method(socket, "ref", &.{}).value);
    try testing.expectEqual(socket, harness.call_method(socket, "unref", &.{}).value);
    _ = harness.call_method(socket, "cork", &.{});
    _ = harness.call_method(socket, "uncork", &.{});
    const written = harness.call_method(socket, "write", &.{text(rt, "hi")}).value;
    try testing.expect(written == true_value or written == false_value);
    try testing.expectEqual(socket, harness.call_method(socket, "end", &.{}).value);
    const second = try function.construct(rt, constructor, &.{}, constructor);
    _ = harness.call_method(second, "on", &.{ text(rt, "error"), harness.recorder() });
    _ = harness.call_method(second, "destroySoon", &.{});
    const third = try function.construct(
        rt,
        constructor,
        &.{try options_of(rt, &.{
            .{ .name = "allowHalfOpen", .value = true_value },
            .{ .name = "readable", .value = true_value },
            .{ .name = "writable", .value = true_value },
        })},
        constructor,
    );
    try testing.expectEqual(true_value, try prop(rt, third, "allowHalfOpen"));
    _ = harness.call_method(third, "destroy", &.{});
    try harness.run_loop();
}

test "server options, close and getConnections follow node" {
    //
    // Options land on the server, closing a server that never listened
    // calls back with an error, and getConnections reports zero.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const server = harness.call("createServer", &.{
        try options_of(rt, &.{
            .{ .name = "allowHalfOpen", .value = true_value },
            .{ .name = "pauseOnConnect", .value = true_value },
            .{ .name = "noDelay", .value = false_value },
            .{ .name = "keepAlive", .value = true_value },
            .{ .name = "highWaterMark", .value = number(1024) },
        }),
        harness.recorder(),
    }).value;
    try testing.expectEqual(true_value, try prop(rt, server, "allowHalfOpen"));
    try testing.expectEqual(true_value, try prop(rt, server, "pauseOnConnect"));
    try testing.expectEqual(false_value, try prop(rt, server, "noDelay"));
    try testing.expectEqual(true_value, try prop(rt, server, "keepAlive"));
    try expect_number(try prop(rt, server, "highWaterMark"), 1024);
    try node_shared.set_property(rt, server, "maxConnections", number(5));
    try expect_number(try prop(rt, server, "maxConnections"), 5);
    _ = harness.call_method(server, "getConnections", &.{harness.recorder()});
    _ = harness.call_method(server, "close", &.{harness.recorder()});
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(std.mem.indexOf(u8, logged, "0") != null);
    try testing.expect(std.mem.indexOf(u8, logged, "object") != null);
}

test "BlockList and SocketAddress edges follow node" {
    //
    // SocketAddress arguments, IPv6 rules, bad JSON, a reversed range, a
    // bad prefix and parse forms give node's results and errors.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const block_constructor = harness.export_named("BlockList");
    const list = try function.construct(rt, block_constructor, &.{}, block_constructor);
    const address_constructor = harness.export_named("SocketAddress");
    const address = try function.construct(
        rt,
        address_constructor,
        &.{try options_of(rt, &.{.{ .name = "address", .value = text(rt, "1.2.3.4") }})},
        address_constructor,
    );
    _ = harness.call_method(list, "addAddress", &.{address});
    try testing.expectEqual(
        true_value,
        harness.call_method(list, "check", &.{text(rt, "1.2.3.4")}).value,
    );
    _ = harness.call_method(list, "addSubnet", &.{
        text(rt, "2001:db8::"),
        number(32),
        text(rt, "ipv6"),
    });
    try testing.expectEqual(
        true_value,
        harness.call_method(list, "check", &.{ text(rt, "2001:db8::1"), text(rt, "ipv6") }).value,
    );
    _ = harness.call_method(list, "addRange", &.{
        text(rt, "::1"),
        text(rt, "::9"),
        text(rt, "ipv6"),
    });
    try testing.expectEqual(
        true_value,
        harness.call_method(list, "check", &.{ text(rt, "::5"), text(rt, "ipv6") }).value,
    );
    try testing.expectEqual(
        false_value,
        harness.call_method(list, "check", &.{text(rt, "nope")}).value,
    );
    const json = harness.call_method(list, "toJSON", &.{}).value;
    const copy = try function.construct(rt, block_constructor, &.{}, block_constructor);
    _ = harness.call_method(copy, "fromJSON", &.{json});
    try expect_number(try prop(rt, copy, "size"), 3);
    const bad_json = harness.call_method(copy, "fromJSON", &.{text(rt, "nope")});
    try testing.expect(bad_json == .thrown);
    _ = harness.call_method(copy, "fromJSON", &.{object.create_plain_object(rt)});
    try expect_thrown_code(
        rt,
        harness.call_method(list, "addRange", &.{ text(rt, "10.0.0.9"), text(rt, "10.0.0.1") }),
        "ERR_INVALID_ARG_VALUE",
    );
    try expect_thrown_code(
        rt,
        harness.call_method(list, "addSubnet", &.{ text(rt, "10.0.0.0"), number(99) }),
        "ERR_OUT_OF_RANGE",
    );
    const bad_cidr = harness.call_method(list, "addCIDR", &.{text(rt, "10.0.0.0/99")});
    try testing.expect(bad_cidr == .thrown);
    const parse = try prop(rt, address_constructor, "parse");
    const parsed = test_runtime.outcome_of(
        rt,
        function.call(rt, parse, undefined_value, &.{text(rt, "127.0.0.1")}),
    ).value;
    try expect_text(rt, try prop(rt, parsed, "address"), "127.0.0.1");
    try expect_number(try prop(rt, parsed, "port"), 0);
    try testing.expectEqual(
        undefined_value,
        test_runtime.outcome_of(
            rt,
            function.call(rt, parse, undefined_value, &.{text(rt, "::1")}),
        ).value,
    );
    const mismatch = try options_of(rt, &.{
        .{ .name = "address", .value = text(rt, "::1") },
        .{ .name = "family", .value = text(rt, "ipv4") },
    });
    try expect_thrown_code(
        rt,
        test_runtime.outcome_of(
            rt,
            function.construct(rt, address_constructor, &.{mismatch}, address_constructor),
        ),
        "ERR_INVALID_ADDRESS",
    );
    const is_socket_address = try prop(rt, address_constructor, "isSocketAddress");
    try testing.expectEqual(
        false_value,
        test_runtime.outcome_of(
            rt,
            function.call(rt, is_socket_address, undefined_value, &.{list}),
        ).value,
    );
}

test "BoundSocket ipv6 and connect validation edges" {
    //
    // An IPv6 bound socket reports its family, and connect refuses a bad
    // lookup and a bad local port.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const constructor = harness.export_named("BoundSocket");
    const made = test_runtime.outcome_of(rt, function.construct(
        rt,
        constructor,
        &.{try options_of(rt, &.{
            .{ .name = "host", .value = text(rt, "::1") },
            .{ .name = "port", .value = number(0) },
        })},
        constructor,
    ));
    // A machine with no IPv6, such as some containers, cannot bind ::1: the test is skipped
    // there, rather than failing the unit and coverage runs, which print a note saying so.
    if (made == .thrown) {
        const code = try prop(rt, made.thrown, "code");
        if (value_module.is_string(code) and (string.equals_latin1(rt, code, "EADDRNOTAVAIL") or
            string.equals_latin1(rt, code, "EAFNOSUPPORT")))
        {
            return error.SkipZigTest;
        }
    }
    try testing.expect(made == .value);
    const bound = made.value;
    const address = harness.call_method(bound, "address", &.{}).value;
    try expect_text(rt, try prop(rt, address, "family"), "IPv6");
    _ = harness.call_method(bound, "close", &.{});
    const bad_lookup = harness.call("connect", &.{
        try options_of(rt, &.{
            .{ .name = "port", .value = number(1) },
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "lookup", .value = number(5) },
        }),
    });
    if (bad_lookup == .value) {
        _ = harness.call_method(
            bad_lookup.value,
            "on",
            &.{ text(rt, "error"), harness.recorder() },
        );
        _ = harness.call_method(bad_lookup.value, "destroy", &.{});
    }
    const bad_local_port = harness.call("connect", &.{
        try options_of(rt, &.{
            .{ .name = "port", .value = number(1) },
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "localPort", .value = number(99999) },
        }),
    });
    if (bad_local_port == .value) {
        _ = harness.call_method(
            bad_local_port.value,
            "on",
            &.{ text(rt, "error"), harness.recorder() },
        );
        _ = harness.call_method(bad_local_port.value, "destroy", &.{});
    }
    var missing_path_text: []const u8 = "/tmp/jsn-missing-socket-for-test.sock";
    if (builtin.os.tag == .windows) {
        missing_path_text = "\\\\.\\pipe\\jsn-missing-socket-for-test";
    }
    const missing_path = harness.call("connect", &.{
        text(rt, missing_path_text),
    });
    try testing.expect(missing_path == .value);
    _ = harness.call_method(
        missing_path.value,
        "on",
        &.{ text(rt, "error"), harness.recorder() },
    );
    _ = harness.call_method(missing_path.value, "on", &.{ text(rt, "close"), harness.recorder() });
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(logged.len > 0);
}

//
// The connection listener for the exchange test: echoes data back and
// logs the peer address family.
//
fn exchange_connection(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const socket = call.arguments[0];
    node_shared.state_set(rt, state, "serverSocket", socket);
    _ = try node_shared.array_push(rt, log, try prop(rt, socket, "remoteFamily"));
    _ = try node_shared.array_push(rt, log, try prop(rt, socket, "remoteAddress"));
    const on_data = node_shared.make_plain_function(rt, exchange_data, "", 1, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "data"), on_data });
    const on_error = node_shared.make_plain_function(rt, record_error_code, "", 1, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "error"), on_error });
    return undefined_value;
}

//
// Echoes a chunk back with a prefix and ends the socket.
//
fn exchange_data(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = try node_shared.state_get(rt, state, "serverSocket");
    const chunk_text = try node_shared.call_method(rt, call.arguments[0], "toString", &.{});
    const reply = try node_shared.call_method(rt, text(rt, "echo:"), "concat", &.{chunk_text});
    _ = try node_shared.call_method(rt, socket, "end", &.{reply});
    return undefined_value;
}

//
// On listening, connects, writes, pauses and resumes, and logs the reply.
//
fn exchange_start(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const net = try node_shared.state_get(rt, state, "net");
    const connect = try prop(rt, net, "connect");
    const options = try options_of(rt, &.{
        .{ .name = "port", .value = try prop(rt, address, "port") },
        .{ .name = "host", .value = text(rt, "127.0.0.1") },
        .{ .name = "family", .value = number(4) },
    });
    const on_connect = node_shared.make_plain_function(rt, exchange_connected, "", 0, state);
    const socket = try function.call(rt, connect, undefined_value, &.{ options, on_connect });
    node_shared.state_set(rt, state, "clientSocket", socket);
    const on_data = node_shared.make_plain_function(rt, record_data, "", 1, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "data"), on_data });
    const on_close = node_shared.make_plain_function(rt, record_close, "", 1, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "close"), on_close });
    const on_error = node_shared.make_plain_function(rt, record_error_code, "", 1, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "error"), on_error });
    _ = try node_shared.call_method(rt, socket, "setTimeout", &.{number(5000)});
    _ = try node_shared.call_method(rt, socket, "setNoDelay", &.{true_value});
    _ = try node_shared.call_method(rt, socket, "setKeepAlive", &.{true_value});
    return undefined_value;
}

//
// Writes the exchange text once connected and logs the local address.
//
fn exchange_connected(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const socket = try node_shared.state_get(rt, state, "clientSocket");
    _ = try node_shared.array_push(rt, log, try prop(rt, socket, "localAddress"));
    _ = try node_shared.array_push(rt, log, try prop(rt, socket, "remotePort"));
    _ = try node_shared.call_method(rt, socket, "pause", &.{});
    _ = try node_shared.call_method(rt, socket, "resume", &.{});
    _ = try node_shared.call_method(rt, socket, "write", &.{text(rt, "ping")});
    return undefined_value;
}

test "a loopback exchange echoes with socket fields" {
    //
    // A client connects with an options object, writes text, and reads
    // the echo; both sides log their address fields.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    node_shared.state_set(rt, harness.state, "net", harness.net);
    const listener = node_shared.make_plain_function(
        rt,
        exchange_connection,
        "",
        1,
        harness.state,
    );
    const server = harness.call("createServer", &.{listener}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const listening = node_shared.make_plain_function(
        rt,
        exchange_start,
        "",
        0,
        harness.state,
    );
    _ = harness.call_method(server, "listen", &.{
        try options_of(rt, &.{
            .{ .name = "port", .value = number(0) },
            .{ .name = "host", .value = text(rt, "127.0.0.1") },
            .{ .name = "backlog", .value = number(16) },
        }),
        listening,
    });
    try testing.expectEqual(false_value, try prop(rt, server, "listening"));
    try harness.run_loop();
    const logged = try harness.log_text();
    defer testing.allocator.free(logged);
    try testing.expect(std.mem.indexOf(u8, logged, "IPv4,127.0.0.1") != null);
    try testing.expect(std.mem.indexOf(u8, logged, "echo:ping") != null);
    const client = try node_shared.state_get(rt, harness.state, "clientSocket");
    try testing.expect(value_module.to_number_unchecked(try prop(rt, client, "bytesRead")) > 0);
    try testing.expect(
        value_module.to_number_unchecked(try prop(rt, client, "bytesWritten")) > 0,
    );
}

//
// The connection listener for the timeout test: holds the socket open.
//
fn hold_connection(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "serverSocket", call.arguments[0]);
    const on_error = node_shared.make_plain_function(rt, record_error_code, "", 1, state);
    _ = try node_shared.call_method(rt, call.arguments[0], "on", &.{
        text(rt, "error"),
        on_error,
    });
    return undefined_value;
}

//
// Logs a socket timeout, destroys the client and closes the server.
//
fn timeout_fired(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, text(rt, "timeout"));
    const client = try node_shared.state_get(rt, state, "clientSocket");
    _ = try node_shared.call_method(rt, client, "destroy", &.{});
    const server_socket = try node_shared.state_get(rt, state, "serverSocket");
    _ = try node_shared.call_method(rt, server_socket, "destroy", &.{});
    const server = try node_shared.state_get(rt, state, "server");
    _ = try node_shared.call_method(rt, server, "close", &.{});
    return undefined_value;
}

//
// On listening, connects with a short idle timeout.
//
fn timeout_start(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const net = try node_shared.state_get(rt, state, "net");
    const connect = try prop(rt, net, "connect");
    const socket = try function.call(rt, connect, undefined_value, &.{
        try prop(rt, address, "port"),
        text(rt, "127.0.0.1"),
    });
    node_shared.state_set(rt, state, "clientSocket", socket);
    const on_timeout = node_shared.make_plain_function(rt, timeout_fired, "", 0, state);
    _ = try node_shared.call_method(rt, socket, "setTimeout", &.{ number(250), on_timeout });
    const on_error = node_shared.make_plain_function(rt, record_error_code, "", 1, state);
    _ = try node_shared.call_method(rt, socket, "on", &.{ text(rt, "error"), on_error });
    return undefined_value;
}

test "a socket idle timeout fires" {
    //
    // A connected socket with no traffic emits timeout after its idle
    // period, and destroying both ends closes the server.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    node_shared.state_set(rt, harness.state, "net", harness.net);
    const listener = node_shared.make_plain_function(
        rt,
        hold_connection,
        "",
        1,
        harness.state,
    );
    const server = harness.call("createServer", &.{listener}).value;
    node_shared.state_set(rt, harness.state, "server", server);
    const listening = node_shared.make_plain_function(
        rt,
        timeout_start,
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
    try testing.expect(std.mem.indexOf(u8, logged, "timeout") != null);
}

//
// Waits up to five seconds for `handle` to be ready for `wanted`.
//
fn wait_ready(platform: *const platform_module.Platform, handle: i64, wanted: u32) !void {
    var polls = [_]platform_module.SocketPoll{.{ .handle = handle, .wanted = wanted, .ready = 0 }};
    _ = platform_module.socket_poll(platform, &polls, 5000);
    try testing.expect(polls[0].ready & wanted != 0);
}

test "loopback_fill_from reads the rest of the program's own bytes into the same chunk" {
    //
    // A loopback pair made with the platform calls. The receiving holder counts the
    // bytes the program sent it (`loopbackInbound`) against those it read (`bytesRead`),
    // as the macOS loopback wait keeps them.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const platform = &rt.platform;
    const listener = platform_module.socket_open(platform, 4);
    try testing.expect(listener >= 0);
    defer _ = platform_module.socket_close(platform, listener);
    var bind_endpoint = std.mem.zeroes(platform_module.SocketEndpoint);
    bind_endpoint.family = 4;
    bind_endpoint.bytes[0] = 127;
    bind_endpoint.bytes[3] = 1;
    try testing.expectEqual(@as(i32, 0), platform_module.socket_bind(platform, listener, &bind_endpoint, true, false));
    try testing.expectEqual(@as(i32, 0), platform_module.socket_listen(platform, listener, 4));
    var local: platform_module.SocketEndpoint = undefined;
    try testing.expectEqual(@as(i32, 0), platform_module.socket_local_endpoint(platform, listener, &local));
    const client = platform_module.socket_open(platform, 4);
    try testing.expect(client >= 0);
    defer _ = platform_module.socket_close(platform, client);
    if (platform_module.socket_connect(platform, client, &local) != 0) {
        try wait_ready(platform, client, platform_module.socket_poll_write);
    }
    try wait_ready(platform, listener, platform_module.socket_poll_read);
    var accepted: platform_module.SocketEndpoint = undefined;
    const server = platform_module.socket_accept(platform, listener, &accepted);
    try testing.expect(server >= 0);
    defer _ = platform_module.socket_close(platform, server);
    const holder = node_net.make_record(rt);
    var buffer: [16]u8 = undefined;

    // Every byte is there: the rest is read into the same buffer.
    try testing.expectEqual(@as(i64, 6), platform_module.socket_write(platform, client, "abcdef"));
    node_net.set_field_number(rt, holder, "loopbackInbound", 6);
    try wait_ready(platform, server, platform_module.socket_poll_read);
    const first = platform_module.socket_read(platform, server, buffer[0..1]);
    try testing.expectEqual(@as(i64, 1), first);
    const whole = node_net.loopback_fill_from(rt, holder, server, &buffer, 1);
    try testing.expectEqualStrings("abcdef", buffer[0..whole]);
    try testing.expect(!node_net.field_bool(rt, holder, "loopbackHeld"));

    // Two of the bytes the holder awaits never come: the wait gives up and keeps what came.
    node_net.set_field_number(rt, holder, "bytesRead", 6);
    node_net.set_field_number(rt, holder, "loopbackInbound", 10);
    try testing.expectEqual(@as(i64, 2), platform_module.socket_write(platform, client, "gh"));
    try wait_ready(platform, server, platform_module.socket_poll_read);
    try testing.expectEqual(@as(i64, 1), platform_module.socket_read(platform, server, buffer[0..1]));
    const partial = node_net.loopback_fill_from(rt, holder, server, &buffer, 1);
    try testing.expectEqualStrings("gh", buffer[0..partial]);
    try testing.expect(!node_net.field_bool(rt, holder, "loopbackHeld"));

    // The other end finishes instead: the end of file is held for after the chunk.
    node_net.set_field_number(rt, holder, "bytesRead", 8);
    node_net.set_field_number(rt, holder, "loopbackInbound", 12);
    try testing.expectEqual(@as(i64, 2), platform_module.socket_write(platform, client, "ij"));
    try testing.expectEqual(@as(i32, 0), platform_module.socket_shutdown(platform, client, false, true));
    try wait_ready(platform, server, platform_module.socket_poll_read);
    try testing.expectEqual(@as(i64, 1), platform_module.socket_read(platform, server, buffer[0..1]));
    const ended = node_net.loopback_fill_from(rt, holder, server, &buffer, 1);
    try testing.expectEqualStrings("ij", buffer[0..ended]);
    try testing.expect(node_net.field_bool(rt, holder, "loopbackHeld"));
    try testing.expectEqual(@as(f64, 0), node_net.field_number(rt, holder, "loopbackHeldResult"));

    // Off macOS, loopback_fill keeps what the first read gave.
    try testing.expect(!node_net.loopback_wait(rt) or builtin.os.tag == .macos);
    if (!node_net.loopback_wait(rt)) {
        try testing.expectEqual(@as(usize, 3), node_net.loopback_fill(rt, holder, server, &buffer, 3));
    }
}
