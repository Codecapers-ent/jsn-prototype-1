//
// Tests of node-cluster.zig: node:cluster. The primary half runs against stand-in worker
// processes, EventEmitters whose send and kill record their arguments, so its Worker class,
// settings, messages, exits and disconnects run without forking a process.
//

const std = @import("std");
const cluster_module = @import("node-cluster.zig");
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
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

test "the policies are node's" {
    try testing.expectEqual(@as(f64, 1), cluster_module.sched_none);
    try testing.expectEqual(@as(f64, 2), cluster_module.sched_rr);
}

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn number(held: f64) Value {
    return value_module.from_number(held);
}

fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

fn set(rt: *Runtime, target: Value, name: []const u8, value: Value) !void {
    try node_shared.set_property(rt, target, name, value);
}

fn call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

fn length_of(rt: *Runtime, list: Value) !f64 {
    return value_module.to_number_unchecked(try prop(rt, list, "length"));
}

// Runs the process.nextTick queue and the microtasks, without the timers some modules
// start when they are evaluated.
fn run_ticks(rt: *Runtime) !void {
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
}

// A Set and its add method bound to it, which records the first argument of each call.
const Recorder = struct {
    seen: Value,
    record: Value,

    fn init(rt: *Runtime) !Recorder {
        const set_class = test_runtime.lookup(rt, "Set");
        const seen = try function.construct(rt, set_class, &.{}, set_class);
        const add = try prop(rt, seen, "add");
        return .{ .seen = seen, .record = try call(rt, add, "bind", &.{seen}) };
    }

    fn count(self: Recorder, rt: *Runtime) !f64 {
        return value_module.to_number_unchecked(try prop(rt, self.seen, "size"));
    }

    fn at(self: Recorder, rt: *Runtime, index: u64) !Value {
        const list = try call(rt, test_runtime.lookup(rt, "Array"), "from", &.{self.seen});
        return node_shared.array_at(rt, list, index);
    }
};

// A stand-in worker process: an EventEmitter that is connected and alive, whose send and
// kill record their first argument.
fn make_process(rt: *Runtime, emitter: Value, sent: Recorder, killed: Recorder) !Value {
    const made = try function.construct(rt, emitter, &.{}, emitter);
    try set(rt, made, "connected", true_value);
    try set(rt, made, "exitCode", null_value);
    try set(rt, made, "signalCode", null_value);
    try set(rt, made, "send", sent.record);
    try set(rt, made, "kill", killed.record);
    return made;
}

test "the primary's Worker, settings, messages, exits and disconnects follow node" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const cluster = modules.export_of("node:cluster", "default");
    const emitter = modules.export_of("node:events", "EventEmitter");
    const worker_class = modules.export_of("node:cluster", "Worker");
    try testing.expectEqual(true_value, modules.export_of("node:cluster", "isPrimary"));
    try testing.expectEqual(false_value, modules.export_of("node:cluster", "isWorker"));
    const state = define.slots_of(try prop(rt, cluster, "setupPrimary"))[0];
    const sent = try Recorder.init(rt);
    const killed = try Recorder.init(rt);
    const events = try Recorder.init(rt);

    // A policy that is neither SCHED_NONE nor SCHED_RR fails node's assertion on the first
    // setupPrimary; later calls only merge the settings and emit 'setup'.
    try set(rt, cluster, "schedulingPolicy", number(7));
    const bad = test_runtime.outcome_of(rt, call(rt, cluster, "setupPrimary", &.{}));
    try testing.expect(bad == .thrown);
    try expect_text(rt, try prop(rt, bad.thrown, "code"), "ERR_INTERNAL_ASSERTION");
    _ = try call(rt, cluster, "on", &.{ text(rt, "setup"), events.record });
    const options = object.create_plain_object(rt);
    const exec_argv = try function.call(rt, test_runtime.lookup(rt, "Array"), undefined_value, &.{text(rt, "--prof")});
    try set(rt, options, "execArgv", exec_argv);
    try set(rt, options, "silent", true_value);
    _ = try call(rt, cluster, "setupPrimary", &.{options});
    const settings = try prop(rt, cluster, "settings");
    try testing.expectEqual(true_value, try prop(rt, settings, "silent"));
    const merged_argv = try prop(rt, settings, "execArgv");
    try testing.expectEqual(@as(f64, 2), try length_of(rt, merged_argv));
    try expect_text(rt, try node_shared.array_at(rt, merged_argv, 1), "--logfile=v8-%p.log");
    try run_ticks(rt);
    try testing.expectEqual(@as(f64, 1), try events.count(rt));

    // cluster.fork is left out: it copies process.env, which takes many seconds to
    // enumerate in a test runtime.

    // The Worker class: a call without new constructs, options that are not an object
    // count as none, and a process's 'error' and 'message' events are relayed.
    const bare = try function.call(rt, worker_class, undefined_value, &.{number(5)});
    try expect_text(rt, try prop(rt, bare, "state"), "none");
    try testing.expectEqual(number(0), try prop(rt, bare, "id"));
    const process = try make_process(rt, emitter, sent, killed);
    const worker_options = object.create_plain_object(rt);
    try set(rt, worker_options, "id", number(3));
    try set(rt, worker_options, "state", text(rt, "online"));
    try set(rt, worker_options, "process", process);
    const worker = try function.construct(rt, worker_class, &.{worker_options}, worker_class);
    try testing.expectEqual(number(3), try prop(rt, worker, "id"));
    try expect_text(rt, try prop(rt, worker, "state"), "online");
    _ = try call(rt, worker, "on", &.{ text(rt, "message"), events.record });
    _ = try call(rt, worker, "on", &.{ text(rt, "error"), events.record });
    _ = try call(rt, process, "emit", &.{ text(rt, "message"), text(rt, "hi") });
    _ = try call(rt, process, "emit", &.{ text(rt, "error"), number(1) });
    // The 'setup' settings, then the two relayed events.
    try testing.expectEqual(@as(f64, 3), try events.count(rt));
    try testing.expectEqual(false_value, try call(rt, worker, "isDead", &.{}));
    try testing.expectEqual(true_value, try call(rt, worker, "isConnected", &.{}));
    _ = try call(rt, worker, "send", &.{text(rt, "direct")});
    try testing.expectEqual(@as(f64, 1), try sent.count(rt));
    _ = try call(rt, worker, "kill", &.{});
    _ = try call(rt, worker, "destroy", &.{text(rt, "SIGKILL")});
    try expect_text(rt, try killed.at(rt, 0), "SIGTERM");
    try expect_text(rt, try killed.at(rt, 1), "SIGKILL");
    const workers = try prop(rt, cluster, "workers");
    try set(rt, workers, "3", worker);

    // The primary's onmessage for each act, through sendHelper's NODE_CLUSTER wrapping.
    const onmessage = ipc_channel.make_closure(rt, cluster_module.primary_onmessage_body, "onmessage", 2, state, undefined_value, undefined_value);
    const exited = object.create_plain_object(rt);
    try set(rt, exited, "act", text(rt, "exitedAfterDisconnect"));
    try set(rt, exited, "seq", number(9));
    _ = try function.call(rt, onmessage, worker, &.{exited});
    try testing.expectEqual(true_value, try prop(rt, worker, "exitedAfterDisconnect"));
    const acknowledged = try sent.at(rt, 1);
    try expect_text(rt, try prop(rt, acknowledged, "cmd"), "NODE_CLUSTER");
    try testing.expectEqual(number(9), try prop(rt, acknowledged, "ack"));
    const online = object.create_plain_object(rt);
    try set(rt, online, "act", text(rt, "online"));
    _ = try function.call(rt, onmessage, worker, &.{online});
    const listening = object.create_plain_object(rt);
    try set(rt, listening, "act", text(rt, "listening"));
    try set(rt, listening, "port", number(80));
    _ = try function.call(rt, onmessage, worker, &.{listening});
    try expect_text(rt, try prop(rt, worker, "state"), "listening");
    const query = object.create_plain_object(rt);
    try set(rt, query, "act", text(rt, "queryServer"));
    try set(rt, query, "address", text(rt, "::"));
    try set(rt, query, "port", number(0));
    try set(rt, query, "index", number(2));
    try set(rt, query, "seq", number(10));
    // A worker disconnecting gets no answer; one that is not gets UV_ENOTSUP.
    _ = try function.call(rt, onmessage, worker, &.{query});
    try testing.expectEqual(@as(f64, 2), try sent.count(rt));
    try set(rt, worker, "exitedAfterDisconnect", false_value);
    _ = try function.call(rt, onmessage, worker, &.{query});
    const answer = try sent.at(rt, 2);
    try testing.expectEqual(number(cluster_module.uv_enotsup), try prop(rt, answer, "errno"));
    try expect_text(rt, try prop(rt, answer, "key"), ":::0:::2");
    const handles = try node_shared.state_get(rt, state, "handles");
    const handle = object.create_plain_object(rt);
    try set(rt, handle, "remove", test_runtime.lookup(rt, "Boolean"));
    _ = try node_shared.call_map(rt, handles, "set", &.{ text(rt, "k"), handle });
    const close = object.create_plain_object(rt);
    try set(rt, close, "act", text(rt, "close"));
    try set(rt, close, "key", text(rt, "k"));
    _ = try function.call(rt, onmessage, worker, &.{close});
    try testing.expectEqual(false_value, try node_shared.call_map(rt, handles, "has", &.{text(rt, "k")}));
    const other = object.create_plain_object(rt);
    try set(rt, other, "act", text(rt, "other"));
    _ = try function.call(rt, onmessage, worker, &.{other});

    // The internal listener hands a NODE_CLUSTER message to the callback waiting for its
    // ack, or else to its own, and ignores other messages.
    const waiting = try Recorder.init(rt);
    _ = try cluster_module.send_helper(rt, state, process, object.create_plain_object(rt), undefined_value, waiting.record);
    const seq = try prop(rt, try sent.at(rt, 3), "seq");
    const fallback = try Recorder.init(rt);
    const internal = cluster_module.make_internal(rt, state, worker, fallback.record);
    const ignored = object.create_plain_object(rt);
    try set(rt, ignored, "cmd", text(rt, "OTHER"));
    _ = try function.call(rt, internal, undefined_value, &.{ignored});
    const reply = object.create_plain_object(rt);
    try set(rt, reply, "cmd", text(rt, "NODE_CLUSTER"));
    try set(rt, reply, "ack", seq);
    _ = try function.call(rt, internal, undefined_value, &.{reply});
    _ = try function.call(rt, internal, undefined_value, &.{reply});
    try testing.expectEqual(@as(f64, 1), try waiting.count(rt));
    try testing.expectEqual(@as(f64, 1), try fallback.count(rt));

    // The relays the primary adds to a forked worker.
    _ = try call(rt, cluster, "on", &.{ text(rt, "message"), events.record });
    const relay = ipc_channel.make_closure(rt, cluster_module.cluster_message_body, "", 2, state, worker, undefined_value);
    _ = try function.call(rt, relay, worker, &.{text(rt, "m")});
    const emit_fork = ipc_channel.make_closure(rt, cluster_module.emit_fork_body, "emitForkNT", 1, state, undefined_value, undefined_value);
    _ = try function.call(rt, emit_fork, undefined_value, &.{worker});

    // cluster.disconnect with a connected worker tells it to disconnect, which empties the
    // list. The callback waits for the next 'disconnect', since the last worker's came
    // first, which with no workers left comes on the next tick.
    const done = try Recorder.init(rt);
    _ = try call(rt, cluster, "disconnect", &.{done.record});
    try testing.expectEqual(@as(f64, 0), try done.count(rt));
    const told = try sent.at(rt, 4);
    try expect_text(rt, try prop(rt, told, "act"), "disconnect");
    _ = try call(rt, cluster, "disconnect", &.{done.record});
    try run_ticks(rt);
    try testing.expectEqual(@as(f64, 1), try done.count(rt));

    // The worker process's 'disconnect' and 'exit': a dead or disconnected worker leaves
    // the list, and each event is emitted on the worker and on the cluster.
    try set(rt, workers, "3", worker);
    try set(rt, process, "exitCode", number(0));
    try testing.expectEqual(true_value, try call(rt, worker, "isDead", &.{}));
    const on_disconnect = ipc_channel.make_closure(rt, cluster_module.worker_disconnect_event_body, "", 0, state, worker, undefined_value);
    _ = try function.call(rt, on_disconnect, undefined_value, &.{});
    try expect_text(rt, try prop(rt, worker, "state"), "disconnected");
    try set(rt, workers, "3", worker);
    try set(rt, process, "connected", false_value);
    _ = try call(rt, cluster, "on", &.{ text(rt, "exit"), events.record });
    const on_exit = ipc_channel.make_closure(rt, cluster_module.worker_exit_body, "", 2, state, worker, undefined_value);
    _ = try function.call(rt, on_exit, undefined_value, &.{ number(0), null_value });
    try expect_text(rt, try prop(rt, worker, "state"), "dead");
    try testing.expectEqual(undefined_value, try prop(rt, workers, "3"));
    // sendHelper sends nothing on a disconnected process.
    try testing.expectEqual(false_value, try cluster_module.send_helper(rt, state, process, object.create_plain_object(rt), undefined_value, undefined_value));
}
