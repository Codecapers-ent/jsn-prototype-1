//
// Tests of node-ipc-channel.zig: the IPC channel of node's child_process. Two channels over
// the ends of a Unix socket pair, each on an EventEmitter standing in for a ChildProcess or
// a forked child's process, send messages each way in the json and advanced forms, hand
// internal messages to 'internalMessage', check what they are given and disconnect.
//

const std = @import("std");
const builtin = @import("builtin");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const ipc_channel = @import("node-ipc-channel.zig");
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

test "the internal prefix is node's" {
    try testing.expectEqualStrings("NODE_", ipc_channel.internal_prefix);
}

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

fn call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

// A Set and its add method bound to it, which records the first argument of each call.
fn recorder(rt: *Runtime) ![2]Value {
    const set_class = test_runtime.lookup(rt, "Set");
    const seen = try function.construct(rt, set_class, &.{}, set_class);
    return .{ seen, try call(rt, try prop(rt, seen, "add"), "bind", &.{seen}) };
}

fn count(rt: *Runtime, seen: Value) !f64 {
    return value_module.to_number_unchecked(try prop(rt, seen, "size"));
}

fn first(rt: *Runtime, seen: Value) !Value {
    const list = try call(rt, test_runtime.lookup(rt, "Array"), "from", &.{seen});
    return node_shared.array_at(rt, list, 0);
}

const Pair = struct {
    left: Value,
    right: Value,
    left_record: Value,
    right_record: Value,
};

// Two EventEmitters joined by channels over a socket pair, in `serialization`.
fn make_pair(rt: *Runtime, modules: *node_modules_test.NativeModules, serialization: []const u8) !Pair {
    var fds: [2]i32 = undefined;
    const linux = std.os.linux;
    try testing.expectEqual(@as(usize, 0), linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &fds));
    const spawn = modules.export_of("node:child_process", "spawn");
    const state = define.slots_of(spawn)[0];
    const shared = try node_shared.state_get(rt, state, "ipcShared");
    const emitter = modules.export_of("node:events", "EventEmitter");
    const left = try function.construct(rt, emitter, &.{}, emitter);
    const right = try function.construct(rt, emitter, &.{}, emitter);
    const left_record = try ipc_channel.setup_channel(rt, shared, left, fds[0], serialization, true);
    const right_record = try ipc_channel.setup_channel(rt, shared, right, fds[1], serialization, false);
    return .{ .left = left, .right = right, .left_record = left_record, .right_record = right_record };
}

// Reads what has reached each end and runs the ticks the reads queued.
fn exchange(rt: *Runtime, pair: Pair) !void {
    try ipc_channel.poll(rt, pair.left_record);
    try ipc_channel.poll(rt, pair.right_record);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
}

fn run_pair(rt: *Runtime, modules: *node_modules_test.NativeModules, serialization: []const u8) !void {
    const pair = try make_pair(rt, modules, serialization);
    const messages = try recorder(rt);
    const internal = try recorder(rt);
    const sent = try recorder(rt);
    const disconnected = try recorder(rt);
    _ = try call(rt, pair.right, "on", &.{ text(rt, "message"), messages[1] });
    _ = try call(rt, pair.right, "on", &.{ text(rt, "internalMessage"), internal[1] });
    _ = try call(rt, pair.right, "on", &.{ text(rt, "disconnect"), disconnected[1] });
    // A message, with a callback once it is written, and an internal one.
    const payload = object.create_plain_object(rt);
    try node_shared.set_property(rt, payload, "n", value_module.from_number(5));
    try testing.expectEqual(value_module.true_value, try call(rt, pair.left, "send", &.{ payload, sent[1] }));
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "swallowErrors", value_module.true_value);
    _ = try call(rt, pair.left, "send", &.{ text(rt, "plain"), undefined_value, options });
    const control = object.create_plain_object(rt);
    try node_shared.set_property(rt, control, "cmd", text(rt, "NODE_TEST"));
    _ = try call(rt, pair.left, "_send", &.{control});
    try exchange(rt, pair);
    try exchange(rt, pair);
    try testing.expectEqual(@as(f64, 2), try count(rt, messages[0]));
    try testing.expectEqual(value_module.from_number(5), try prop(rt, try first(rt, messages[0]), "n"));
    try testing.expectEqual(@as(f64, 1), try count(rt, internal[0]));
    try testing.expectEqual(@as(f64, 1), try count(rt, sent[0]));
    // A reply the other way.
    const back = try recorder(rt);
    _ = try call(rt, pair.left, "on", &.{ text(rt, "message"), back[1] });
    _ = try call(rt, pair.right, "send", &.{value_module.true_value});
    try exchange(rt, pair);
    try testing.expectEqual(@as(f64, 1), try count(rt, back[0]));
    // What _send refuses, and send's checks.
    const missing = test_runtime.outcome_of(rt, call(rt, pair.left, "_send", &.{undefined_value}));
    try testing.expect(missing == .thrown);
    const symbol = try function.call(rt, test_runtime.lookup(rt, "Symbol"), undefined_value, &.{});
    const refused = test_runtime.outcome_of(rt, call(rt, pair.left, "send", &.{symbol}));
    try testing.expect(refused == .thrown);
    const bad_options = test_runtime.outcome_of(rt, call(rt, pair.left, "send", &.{ text(rt, "x"), undefined_value, value_module.from_number(1) }));
    try testing.expect(bad_options == .thrown);
    // The control counts references and gives its descriptor.
    const channel = try prop(rt, pair.left, "channel");
    _ = try call(rt, channel, "refCounted", &.{});
    _ = try call(rt, channel, "unrefCounted", &.{});
    _ = try call(rt, channel, "unref", &.{});
    _ = try call(rt, channel, "ref", &.{});
    try testing.expect(value_module.is_number(try prop(rt, channel, "fd")));
    // Disconnecting one end ends the other's channel; a second disconnect is an error, and
    // a send after it reports ERR_IPC_CHANNEL_CLOSED to its callback.
    _ = try call(rt, pair.left, "disconnect", &.{});
    try exchange(rt, pair);
    try exchange(rt, pair);
    try testing.expectEqual(@as(f64, 1), try count(rt, disconnected[0]));
    try testing.expect(ipc_channel.is_closed(rt, pair.right_record));
    const errors = try recorder(rt);
    _ = try call(rt, pair.left, "on", &.{ text(rt, "error"), errors[1] });
    _ = try call(rt, pair.left, "disconnect", &.{});
    const late = try recorder(rt);
    try testing.expectEqual(value_module.false_value, try call(rt, pair.left, "send", &.{ text(rt, "late"), late[1] }));
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
    try testing.expectEqual(@as(f64, 1), try count(rt, errors[0]));
    try testing.expectEqual(@as(f64, 1), try count(rt, late[0]));
    ipc_channel.close_channel(rt, pair.left_record);
}

test "two channels over a socket pair exchange json and advanced messages and disconnect" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    try run_pair(rt, &modules, "json");
    try run_pair(rt, &modules, "advanced");
}
