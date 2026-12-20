//
// Tests node-dgram.zig against a full runtime with every native module evaluated: the
// module's exports and the Socket class's form, the argument checks and errors of an
// unbound, a bound, a connected and a closed socket, and sockets on ephemeral loopback
// ports exchanging datagrams through the event loop, with lookups, BlockLists, an
// AbortSignal and Symbol.asyncDispose. The examples in examples/node/dgram check the same
// behaviours against node itself.
//

const std = @import("std");
const builtin = @import("builtin");
const array = @import("../array.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_dgram = @import("node-dgram.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// A full runtime with every native module evaluated, node:dgram's default export, and
// a log array the recorders push onto.
//
const Harness = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    rt: *Runtime,
    dgram: Value,
    log: Value,
    state: Value,

    fn init(self: *Harness) !void {
        self.host.init();
        self.rt = self.host.rt;
        try self.modules.init(self.rt);
        self.dgram = self.modules.export_of("node:dgram", "default");
        self.state = node_shared.make_state(self.rt);
        self.log = node_shared.make_array(self.rt);
        node_shared.state_set(self.rt, self.state, "log", self.log);
    }

    fn deinit(self: *Harness) void {
        self.modules.deinit(self.rt);
        self.host.deinit();
    }

    //
    // Makes a socket with createSocket and `arguments`.
    //
    fn create(self: *Harness, arguments: []const Value) test_runtime.Outcome {
        const callee = prop(self.rt, self.dgram, "createSocket") catch unreachable;
        return test_runtime.outcome_of(self.rt, function.call(self.rt, callee, undefined_value, arguments));
    }

    //
    // Makes a udp4 socket, failing the test when that throws.
    //
    fn socket(self: *Harness) Value {
        const outcome = self.create(&.{text(self.rt, "udp4")});
        return outcome.value;
    }

    fn call(self: *Harness, target: Value, name: []const u8, arguments: []const Value) test_runtime.Outcome {
        return test_runtime.outcome_of(self.rt, node_shared.call_method(self.rt, target, name, arguments));
    }

    //
    // Makes a recorder: a function pushing its arguments onto the log.
    //
    fn recorder(self: *Harness) Value {
        return node_shared.make_plain_function(self.rt, record, "", 2, self.state);
    }

    fn run_loop(self: *Harness) !void {
        try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(self.rt));
    }

    fn log_at(self: *Harness, position: u64) Value {
        return node_shared.array_at(self.rt, self.log, position) catch unreachable;
    }
};

fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

fn number(held: f64) Value {
    return value_module.from_number(held);
}

fn options_of(rt: *Runtime, pairs: []const struct { name: []const u8, value: Value }) !Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        try node_shared.set_property(rt, made, pair.name, pair.value);
    }
    return made;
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

fn record(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    for (call.arguments) |held| {
        _ = try node_shared.array_push(rt, log, held);
    }
    return undefined_value;
}

//
// Checks an outcome threw an error with `code` and `message`.
//
fn expect_thrown(rt: *Runtime, outcome: test_runtime.Outcome, code: []const u8, message: []const u8) !void {
    try testing.expect(outcome == .thrown);
    try expect_text(rt, try prop(rt, outcome.thrown, "code"), code);
    try expect_text(rt, try prop(rt, outcome.thrown, "message"), message);
}

test "the module and the Socket class hold node's form" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try testing.expectEqual(@as(usize, 2), node_dgram.export_names.len);
    const create_socket = try prop(rt, harness.dgram, "createSocket");
    try expect_text(rt, try prop(rt, create_socket, "name"), "createSocket");
    try testing.expectEqual(number(2), try prop(rt, create_socket, "length"));
    const socket_class = try prop(rt, harness.dgram, "Socket");
    try testing.expectEqual(socket_class, harness.modules.export_of("node:dgram", "Socket"));
    try expect_text(rt, try prop(rt, socket_class, "name"), "Socket");
    const emitter = harness.modules.export_of("node:events", "EventEmitter");
    try testing.expectEqual(emitter, try object.get_prototype_of(rt, socket_class));
    const prototype = try prop(rt, socket_class, "prototype");
    const send = try prop(rt, prototype, "send");
    try testing.expectEqual(number(6), try prop(rt, send, "length"));
    try expect_text(rt, try prop(rt, send, "name"), "");
    try testing.expectEqual(undefined_value, try prop(rt, prototype, "sendto"));
    const socket = function.construct(rt, socket_class, &.{text(rt, "udp6")}, socket_class) catch unreachable;
    try expect_text(rt, try prop(rt, socket, "type"), "udp6");
    _ = harness.call(socket, "close", &.{});
    try harness.run_loop();
}

test "createSocket checks its type and options" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const type_message = "Bad socket type specified. Valid types are: udp4, udp6";
    try expect_thrown(rt, harness.create(&.{text(rt, "udp5")}), "ERR_SOCKET_BAD_TYPE", type_message);
    try expect_thrown(rt, harness.create(&.{}), "ERR_SOCKET_BAD_TYPE", type_message);
    const bad_lookup = try options_of(rt, &.{ .{ .name = "type", .value = text(rt, "udp4") }, .{ .name = "lookup", .value = number(5) } });
    try expect_thrown(
        rt,
        harness.create(&.{bad_lookup}),
        "ERR_INVALID_ARG_TYPE",
        "The \"lookup\" argument must be of type function. Received type number (5)",
    );
    const bad_size = try options_of(rt, &.{ .{ .name = "type", .value = text(rt, "udp4") }, .{ .name = "recvBufferSize", .value = number(-1) } });
    try expect_thrown(
        rt,
        harness.create(&.{bad_size}),
        "ERR_OUT_OF_RANGE",
        "The value of \"options.recvBufferSize\" is out of range. It must be >= 0 && <= 4294967295. Received -1",
    );
    const fraction = try options_of(rt, &.{ .{ .name = "type", .value = text(rt, "udp4") }, .{ .name = "sendBufferSize", .value = number(1.5) } });
    try expect_thrown(
        rt,
        harness.create(&.{fraction}),
        "ERR_OUT_OF_RANGE",
        "The value of \"options.sendBufferSize\" is out of range. It must be an integer. Received 1.5",
    );
    const text_size = try options_of(rt, &.{ .{ .name = "type", .value = text(rt, "udp4") }, .{ .name = "sendBufferSize", .value = text(rt, "x") } });
    try testing.expect(harness.create(&.{text_size}) == .thrown);
    const bad_list = try options_of(rt, &.{ .{ .name = "type", .value = text(rt, "udp4") }, .{ .name = "receiveBlockList", .value = object.create_plain_object(rt) } });
    try expect_thrown(
        rt,
        harness.create(&.{bad_list}),
        "ERR_INVALID_ARG_TYPE",
        "The \"options.receiveBlockList\" property must be an net.BlockList. Received an instance of Object",
    );
    const bad_send_list = try options_of(rt, &.{ .{ .name = "type", .value = text(rt, "udp4") }, .{ .name = "sendBlockList", .value = number(1) } });
    try testing.expect(harness.create(&.{bad_send_list}) == .thrown);
    const bad_signal = try options_of(rt, &.{ .{ .name = "type", .value = text(rt, "udp4") }, .{ .name = "signal", .value = number(1) } });
    try testing.expect(harness.create(&.{bad_signal}) == .thrown);
    const listener = harness.recorder();
    const with_listener = harness.create(&.{ text(rt, "udp4"), listener }).value;
    try testing.expectEqual(number(1), harness.call(with_listener, "listenerCount", &.{text(rt, "message")}).value);
    _ = harness.call(with_listener, "close", &.{});
    try harness.run_loop();
}

test "an unbound socket's methods give node's errors" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const socket = harness.socket();
    try expect_thrown(rt, harness.call(socket, "address", &.{}), "EBADF", "getsockname EBADF");
    try expect_thrown(rt, harness.call(socket, "remoteAddress", &.{}), "ERR_SOCKET_DGRAM_NOT_CONNECTED", "Not connected");
    try expect_thrown(rt, harness.call(socket, "disconnect", &.{}), "ERR_SOCKET_DGRAM_NOT_CONNECTED", "Not connected");
    try expect_thrown(rt, harness.call(socket, "setTTL", &.{number(5)}), "EBADF", "setTTL EBADF");
    try testing.expect(harness.call(socket, "setTTL", &.{text(rt, "5")}) == .thrown);
    try expect_thrown(rt, harness.call(socket, "setMulticastTTL", &.{number(5)}), "EBADF", "setMulticastTTL EBADF");
    try expect_thrown(rt, harness.call(socket, "setBroadcast", &.{true_value}), "EBADF", "setBroadcast EBADF");
    try expect_thrown(rt, harness.call(socket, "setMulticastLoopback", &.{true_value}), "EBADF", "setMulticastLoopback EBADF");
    try expect_thrown(rt, harness.call(socket, "setMulticastInterface", &.{text(rt, "127.0.0.1")}), "EBADF", "setMulticastInterface EBADF");
    try expect_thrown(rt, harness.call(socket, "setMulticastInterface", &.{text(rt, "nonsense")}), "EINVAL", "setMulticastInterface EINVAL");
    try expect_thrown(rt, harness.call(socket, "addMembership", &.{}), "ERR_MISSING_ARGS", "The \"multicastAddress\" argument must be specified");
    try expect_thrown(rt, harness.call(socket, "dropMembership", &.{text(rt, "")}), "ERR_MISSING_ARGS", "The \"multicastAddress\" argument must be specified");
    try expect_thrown(rt, harness.call(socket, "addMembership", &.{text(rt, "bad")}), "EINVAL", "addMembership EINVAL");
    try testing.expect(harness.call(socket, "addSourceSpecificMembership", &.{ number(1), text(rt, "232.1.1.1") }) == .thrown);
    try testing.expect(harness.call(socket, "dropSourceSpecificMembership", &.{ text(rt, "10.0.0.1"), null_value }) == .thrown);
    try expect_thrown(
        rt,
        harness.call(socket, "addSourceSpecificMembership", &.{ text(rt, "x"), text(rt, "232.1.1.1") }),
        "EINVAL",
        "addSourceSpecificMembership EINVAL",
    );
    try expect_thrown(
        rt,
        harness.call(socket, "dropSourceSpecificMembership", &.{ text(rt, "10.0.0.1"), text(rt, "y") }),
        "EINVAL",
        "dropSourceSpecificMembership EINVAL",
    );
    //
    // A buffer size asked of a handle with no socket is EBADF, -9, on Linux and macOS,
    // and ENOTSOCK, -4050, on Windows, as libuv gives them.
    //
    const windows = builtin.os.tag == .windows;
    const no_socket_code = if (windows) "ENOTSOCK" else "EBADF";
    const no_socket_errno: f64 = if (windows) -4050 else -9;
    const buffer_error = harness.call(socket, "getRecvBufferSize", &.{});
    try expect_thrown(
        rt,
        buffer_error,
        "ERR_SOCKET_BUFFER_SIZE",
        if (windows)
            "Could not get or set buffer size: uv_recv_buffer_size returned ENOTSOCK (socket operation on non-socket)"
        else
            "Could not get or set buffer size: uv_recv_buffer_size returned EBADF (bad file descriptor)",
    );
    try expect_text(rt, try prop(rt, buffer_error.thrown, "name"), "SystemError");
    try testing.expectEqual(number(no_socket_errno), try prop(rt, buffer_error.thrown, "errno"));
    try expect_text(rt, try prop(rt, buffer_error.thrown, "syscall"), "uv_recv_buffer_size");
    try expect_text(rt, try prop(rt, try prop(rt, buffer_error.thrown, "info"), "code"), no_socket_code);
    try testing.expect(harness.call(socket, "getSendBufferSize", &.{}) == .thrown);
    try expect_thrown(rt, harness.call(socket, "setRecvBufferSize", &.{number(-5)}), "ERR_SOCKET_BAD_BUFFER_SIZE", "Buffer size must be a positive integer");
    try expect_thrown(rt, harness.call(socket, "setSendBufferSize", &.{number(2147483648)}), "ERR_SOCKET_BUFFER_SIZE", "Could not get or set buffer size: uv_send_buffer_size returned EINVAL (invalid argument)");
    try testing.expectEqual(number(0), harness.call(socket, "getSendQueueSize", &.{}).value);
    try testing.expectEqual(number(0), harness.call(socket, "getSendQueueCount", &.{}).value);
    try expect_thrown(rt, harness.call(socket, "connect", &.{number(0)}), "ERR_SOCKET_BAD_PORT", "Port should be > 0 and < 65536. Received type number (0).");
    try testing.expect(harness.call(socket, "connect", &.{text(rt, " ")}) == .thrown);
    try testing.expect(harness.call(socket, "connect", &.{number(70000)}) == .thrown);
    try testing.expect(harness.call(socket, "connect", &.{ number(1234), number(5) }) == .thrown);
    try expect_thrown(
        rt,
        harness.call(socket, "connectSync", &.{ number(1234), text(rt, "localhost") }),
        "ERR_INVALID_ARG_VALUE",
        "The argument 'address' must be a numeric IP address; connectSync does not perform DNS resolution. Received 'localhost'",
    );
    try testing.expect(harness.call(socket, "bindSync", &.{null_value}) == .thrown);
    const bad_port = try options_of(rt, &.{.{ .name = "port", .value = number(-1) }});
    try testing.expect(harness.call(socket, "bindSync", &.{bad_port}) == .thrown);
    const named = try options_of(rt, &.{.{ .name = "address", .value = text(rt, "example") }});
    try testing.expect(harness.call(socket, "bindSync", &.{named}) == .thrown);
    try testing.expect(harness.call(socket, "send", &.{text(rt, "x")}) == .thrown);
    try testing.expect(harness.call(socket, "send", &.{ number(5), number(1234), text(rt, "127.0.0.1") }) == .thrown);
    const list = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, list, number(1));
    try testing.expect(harness.call(socket, "send", &.{ list, number(1234), text(rt, "127.0.0.1") }) == .thrown);
    const buffer_class = harness.modules.export_of("node:buffer", "Buffer");
    const four = try node_shared.call_method(rt, buffer_class, "alloc", &.{number(4)});
    try expect_thrown(
        rt,
        harness.call(socket, "send", &.{ four, number(10), number(1), number(1234), text(rt, "127.0.0.1") }),
        "ERR_BUFFER_OUT_OF_BOUNDS",
        "\"offset\" is outside of buffer bounds",
    );
    try expect_thrown(
        rt,
        harness.call(socket, "send", &.{ four, number(2), number(5), number(1234), text(rt, "127.0.0.1") }),
        "ERR_BUFFER_OUT_OF_BOUNDS",
        "\"length\" is outside of buffer bounds",
    );
    try testing.expect(harness.call(socket, "send", &.{ text(rt, "x"), number(1234), number(5) }) == .thrown);
    const fd_options = try options_of(rt, &.{.{ .name = "fd", .value = number(3) }});
    try expect_thrown(rt, harness.call(socket, "bind", &.{fd_options}), "ERR_INVALID_FD_TYPE", "Unsupported fd type: UNKNOWN");
    try testing.expectEqual(socket, harness.call(socket, "ref", &.{}).value);
    try testing.expectEqual(socket, harness.call(socket, "unref", &.{}).value);
    _ = harness.call(socket, "close", &.{});
    try harness.run_loop();
}

test "bindSync, connectSync, the options and close follow node" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const socket = harness.socket();
    const loopback = try options_of(rt, &.{.{ .name = "address", .value = text(rt, "127.0.0.1") }});
    const bound = harness.call(socket, "bindSync", &.{loopback}).value;
    try expect_text(rt, try prop(rt, bound, "address"), "127.0.0.1");
    try expect_text(rt, try prop(rt, bound, "family"), "IPv4");
    try expect_thrown(rt, harness.call(socket, "bind", &.{}), "ERR_SOCKET_ALREADY_BOUND", "Socket is already bound");
    try expect_thrown(rt, harness.call(socket, "bindSync", &.{}), "ERR_SOCKET_ALREADY_BOUND", "Socket is already bound");
    try expect_thrown(rt, harness.call(socket, "setTTL", &.{number(0)}), "EINVAL", "setTTL EINVAL");
    try testing.expectEqual(number(64), harness.call(socket, "setTTL", &.{number(64)}).value);
    try expect_thrown(rt, harness.call(socket, "setMulticastTTL", &.{number(300)}), "EINVAL", "setMulticastTTL EINVAL");
    try testing.expectEqual(number(2), harness.call(socket, "setMulticastTTL", &.{number(2)}).value);
    try testing.expectEqual(undefined_value, harness.call(socket, "setBroadcast", &.{number(1)}).value);
    try testing.expectEqual(number(0), harness.call(socket, "setMulticastLoopback", &.{number(0)}).value);
    try testing.expectEqual(undefined_value, harness.call(socket, "setMulticastInterface", &.{text(rt, "0.0.0.0")}).value);
    try testing.expect(value_module.is_number(harness.call(socket, "getRecvBufferSize", &.{}).value));
    try testing.expectEqual(undefined_value, harness.call(socket, "setRecvBufferSize", &.{number(65536)}).value);
    try testing.expectEqual(undefined_value, harness.call(socket, "setSendBufferSize", &.{number(65536)}).value);
    try testing.expect(value_module.is_number(harness.call(socket, "getSendBufferSize", &.{}).value));
    const joined = harness.call(socket, "addMembership", &.{ text(rt, "239.255.0.1"), text(rt, "127.0.0.1") });
    if (joined == .value) {
        _ = harness.call(socket, "dropMembership", &.{ text(rt, "239.255.0.1"), text(rt, "127.0.0.1") });
    }
    try testing.expect(harness.call(socket, "dropMembership", &.{text(rt, "239.255.0.2")}) == .thrown);
    try testing.expect(harness.call(socket, "addMembership", &.{ text(rt, "239.255.0.1"), text(rt, "bad") }) == .thrown);
    try testing.expect(harness.call(socket, "addMembership", &.{ text(rt, "ff02::1"), text(rt, "bad") }) == .thrown);
    try testing.expect(harness.call(socket, "dropSourceSpecificMembership", &.{ text(rt, "10.0.0.1"), text(rt, "232.1.1.1") }) == .thrown);
    try testing.expect(harness.call(socket, "addSourceSpecificMembership", &.{ text(rt, "10.0.0.1"), text(rt, "232.1.1.1"), text(rt, "bad") }) == .thrown);
    try testing.expect(harness.call(socket, "addSourceSpecificMembership", &.{ text(rt, "::1"), text(rt, "ff3e::1") }) == .thrown);
    try testing.expect(harness.call(socket, "addSourceSpecificMembership", &.{ text(rt, "10.0.0.1"), text(rt, "ff3e::1") }) == .thrown);
    try testing.expectEqual(undefined_value, harness.call(socket, "connectSync", &.{ number(9), text(rt, "127.0.0.1") }).value);
    const remote = harness.call(socket, "remoteAddress", &.{}).value;
    try testing.expectEqual(number(9), try prop(rt, remote, "port"));
    try expect_thrown(rt, harness.call(socket, "connect", &.{number(9)}), "ERR_SOCKET_DGRAM_IS_CONNECTED", "Already connected");
    try expect_thrown(rt, harness.call(socket, "connectSync", &.{number(9)}), "ERR_SOCKET_DGRAM_IS_CONNECTED", "Already connected");
    try expect_thrown(rt, harness.call(socket, "send", &.{ text(rt, "x"), number(0), number(1), number(1234) }), "ERR_SOCKET_DGRAM_IS_CONNECTED", "Already connected");
    try testing.expectEqual(undefined_value, harness.call(socket, "send", &.{ text(rt, "x"), number(1234) }).value);
    try testing.expectEqual(undefined_value, harness.call(socket, "disconnect", &.{}).value);
    try expect_thrown(rt, harness.call(socket, "disconnect", &.{}), "ERR_SOCKET_DGRAM_NOT_CONNECTED", "Not connected");
    const on_close = harness.recorder();
    _ = harness.call(socket, "close", &.{on_close});
    try expect_thrown(rt, harness.call(socket, "address", &.{}), "ERR_SOCKET_DGRAM_NOT_RUNNING", "Not running");
    try expect_thrown(rt, harness.call(socket, "close", &.{}), "ERR_SOCKET_DGRAM_NOT_RUNNING", "Not running");
    try expect_thrown(rt, harness.call(socket, "send", &.{ text(rt, "x"), number(1234), text(rt, "127.0.0.1") }), "ERR_SOCKET_DGRAM_NOT_RUNNING", "Not running");
    const closed_ttl = harness.call(socket, "setTTL", &.{number(5)});
    try testing.expect(closed_ttl == .thrown);
    try expect_text(rt, try prop(rt, closed_ttl.thrown, "message"), "Cannot read properties of null (reading 'setTTL')");
    try testing.expect(harness.call(socket, "getSendQueueSize", &.{}) == .thrown);
    try testing.expect(harness.call(socket, "getSendQueueCount", &.{}) == .thrown);
    try testing.expect(harness.call(socket, "getRecvBufferSize", &.{}) == .thrown);
    try testing.expectEqual(socket, harness.call(socket, "ref", &.{}).value);
    try testing.expectEqual(socket, harness.call(socket, "unref", &.{}).value);
    const not_socket = object.create_plain_object(rt);
    const prototype = try prop(rt, try prop(rt, harness.dgram, "Socket"), "prototype");
    const address = try prop(rt, prototype, "address");
    const foreign = test_runtime.outcome_of(rt, function.call(rt, address, not_socket, &.{}));
    try testing.expect(foreign == .thrown);
    try expect_text(rt, try prop(rt, foreign.thrown, "message"), "Cannot read properties of undefined (reading 'handle')");
    try harness.run_loop();
    try testing.expectEqual(@as(u64, 0), array.length_of(harness.log));
}

//
// The message listener of the echo socket: sends each datagram back to its sender.
//
fn echo_message(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const server = try node_shared.state_get(rt, state, "server");
    const message = define.argument(call, 0);
    const remote = define.argument(call, 1);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, try node_shared.call_method(rt, message, "toString", &.{}));
    _ = try node_shared.call_method(rt, server, "send", &.{
        message,
        try node_shared.property(rt, remote, "port"),
        try node_shared.property(rt, remote, "address"),
    });
    return undefined_value;
}

//
// The message listener of the client: records the reply and closes both sockets.
//
fn client_message(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    const message = define.argument(call, 0);
    _ = try node_shared.array_push(rt, log, try node_shared.call_method(rt, message, "toString", &.{}));
    const remaining = try node_shared.state_get(rt, state, "remaining");
    const left = value_module.to_number_unchecked(remaining) - 1;
    node_shared.state_set(rt, state, "remaining", number(left));
    if (left == 0) {
        _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "client"), "close", &.{});
        _ = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "server"), "close", &.{});
    }
    return undefined_value;
}

test "sockets on loopback echo datagrams through the event loop" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const server = harness.socket();
    node_shared.state_set(rt, harness.state, "server", server);
    const echo = node_shared.make_plain_function(rt, echo_message, "", 2, harness.state);
    _ = harness.call(server, "on", &.{ text(rt, "message"), echo });
    const loopback = try options_of(rt, &.{.{ .name = "address", .value = text(rt, "127.0.0.1") }});
    const bound = harness.call(server, "bindSync", &.{loopback}).value;
    const port = try prop(rt, bound, "port");
    const client = harness.socket();
    node_shared.state_set(rt, harness.state, "client", client);
    node_shared.state_set(rt, harness.state, "remaining", number(3));
    const on_reply = node_shared.make_plain_function(rt, client_message, "", 2, harness.state);
    _ = harness.call(client, "on", &.{ text(rt, "message"), on_reply });
    const sent = harness.recorder();
    _ = harness.call(client, "send", &.{ text(rt, "one"), port, text(rt, "127.0.0.1"), sent });
    try testing.expectEqual(number(0), harness.call(client, "getSendQueueCount", &.{}).value);
    const parts = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, parts, text(rt, "t"));
    _ = try node_shared.array_push(rt, parts, text(rt, "wo"));
    _ = harness.call(client, "send", &.{ parts, port });
    const buffer_class = harness.modules.export_of("node:buffer", "Buffer");
    const padded = try node_shared.call_method(rt, buffer_class, "from", &.{text(rt, "xthreex")});
    _ = harness.call(client, "send", &.{ padded, number(1), number(5), port, text(rt, "127.0.0.1") });
    try harness.run_loop();
    var texts: [8][]const u8 = undefined;
    const count = array.length_of(harness.log);
    try testing.expect(count >= 8);
    var position: u64 = 0;
    var index: usize = 0;
    while (position < count and index < texts.len) : (position += 1) {
        const held = harness.log_at(position);
        if (value_module.is_string(held)) {
            texts[index] = string.units_of(rt, held).latin1 orelse "";
            index += 1;
        }
    }
    var found_three = false;
    for (texts[0..index]) |item| {
        if (std.mem.eql(u8, item, "three")) {
            found_three = true;
        }
    }
    try testing.expect(found_three);
}

test "connect, lookups, BlockLists, an AbortSignal and asyncDispose follow node" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const server = harness.socket();
    const loopback = try options_of(rt, &.{.{ .name = "address", .value = text(rt, "127.0.0.1") }});
    const port = try prop(rt, harness.call(server, "bindSync", &.{loopback}).value, "port");

    // connect with a callback, then a send on the connected socket.
    const connected = harness.socket();
    const on_connect = harness.recorder();
    _ = harness.call(connected, "connect", &.{ port, text(rt, "127.0.0.1"), on_connect });
    const sent = harness.recorder();
    _ = harness.call(connected, "send", &.{ text(rt, "hi"), sent });

    // A send BlockList refuses the address.
    const block_list_class = try prop(rt, harness.modules.export_of("node:net", "default"), "BlockList");
    const block_list = try function.construct(rt, block_list_class, &.{}, block_list_class);
    _ = try node_shared.call_method(rt, block_list, "addAddress", &.{text(rt, "127.0.0.1")});
    const blocked_options = try options_of(rt, &.{
        .{ .name = "type", .value = text(rt, "udp4") },
        .{ .name = "sendBlockList", .value = block_list },
        .{ .name = "receiveBlockList", .value = block_list },
    });
    const blocked = harness.create(&.{blocked_options}).value;
    const blocked_send = harness.recorder();
    _ = harness.call(blocked, "send", &.{ text(rt, "no"), port, text(rt, "127.0.0.1"), blocked_send });
    const blocked_sync = harness.call(blocked, "connectSync", &.{ port, text(rt, "127.0.0.1") });
    try testing.expect(blocked_sync == .thrown);

    // An AbortSignal that is already aborted closes the socket.
    const abort_signal_class = try node_shared.read_global(rt, "AbortSignal");
    const aborted_signal = try node_shared.call_method(rt, abort_signal_class, "abort", &.{});
    const aborted_options = try options_of(rt, &.{
        .{ .name = "type", .value = text(rt, "udp4") },
        .{ .name = "signal", .value = aborted_signal },
    });
    const aborted = harness.create(&.{aborted_options}).value;
    try testing.expect(harness.call(aborted, "address", &.{}) == .thrown);
    const controller_class = try node_shared.read_global(rt, "AbortController");
    const controller = try function.construct(rt, controller_class, &.{}, controller_class);
    const live_options = try options_of(rt, &.{
        .{ .name = "type", .value = text(rt, "udp4") },
        .{ .name = "signal", .value = try prop(rt, controller, "signal") },
    });
    const watched = harness.create(&.{live_options}).value;
    _ = try node_shared.call_method(rt, controller, "abort", &.{});

    // A custom lookup is called with the address and the family.
    const custom_options = try options_of(rt, &.{
        .{ .name = "type", .value = text(rt, "udp4") },
        .{ .name = "lookup", .value = node_shared.make_plain_function(rt, lookup_loopback, "", 3, harness.state) },
    });
    const custom = harness.create(&.{custom_options}).value;
    const custom_sent = harness.recorder();
    _ = harness.call(custom, "send", &.{ text(rt, "via"), port, text(rt, "echo-host"), custom_sent });

    // Symbol.asyncDispose closes a bound socket.
    const disposable = harness.socket();
    _ = harness.call(disposable, "bindSync", &.{loopback});
    const dispose_key = runtime_state.well_known_symbol(rt, .async_dispose);
    const dispose = try object.get_property(rt, disposable, dispose_key);
    const disposed = try function.call(rt, dispose, disposable, &.{});
    try testing.expect(value_module.is_object(disposed));
    try testing.expect(value_module.is_object(try function.call(rt, dispose, disposable, &.{})));
    const rejected = try function.call(rt, dispose, object.create_plain_object(rt), &.{});
    _ = try node_shared.call_method(rt, rejected, "then", &.{ undefined_value, harness.recorder() });

    const closer = node_shared.make_plain_function(rt, close_all, "", 0, harness.state);
    const everyone = node_shared.make_array(rt);
    for ([_]Value{ server, connected, blocked, custom, watched }) |socket| {
        _ = try node_shared.array_push(rt, everyone, socket);
    }
    node_shared.state_set(rt, harness.state, "everyone", everyone);
    const set_timeout = try node_shared.read_global(rt, "setTimeout");
    _ = try function.call(rt, set_timeout, undefined_value, &.{ closer, number(100) });
    try harness.run_loop();
    try testing.expect(array.length_of(harness.log) >= 5);
}

//
// A custom lookup that records the address and family it is asked for and answers
// 127.0.0.1 on the next tick.
//
fn lookup_loopback(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, define.argument(call, 0));
    _ = try node_shared.array_push(rt, log, define.argument(call, 1));
    const process = try node_shared.read_global(rt, "process");
    _ = try node_shared.call_method(rt, process, "nextTick", &.{
        define.argument(call, 2),
        null_value,
        node_shared.text_value(rt, "127.0.0.1"),
        value_module.from_number(4),
    });
    return undefined_value;
}

//
// Closes every socket the state's list holds that still has a handle.
//
fn close_all(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const everyone = try node_shared.state_get(rt, state, "everyone");
    const length = array.length_of(everyone);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const socket = try node_shared.array_at(rt, everyone, index);
        _ = node_shared.call_method(rt, socket, "close", &.{}) catch {
            rt.pending_exception = value_module.undefined_value;
        };
    }
    return undefined_value;
}
