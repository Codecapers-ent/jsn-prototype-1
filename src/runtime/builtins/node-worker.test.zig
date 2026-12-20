//
// Tests of node-worker.zig: the Worker class of node:worker_threads, run against a fake
// worker process (a shell script that writes the worker's messages to the IPC channel), and
// the worker's side, run in this process on one end of a socket pair, with error_serdes's
// serializeError and deserializeError between them.
//

const std = @import("std");
const builtin = @import("builtin");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const node_worker = @import("node-worker.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const ipc_serdes = @import("node-ipc-serdes.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const linux = std.os.linux;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;
const path = "node:worker_threads";

test "the worker's names are node's and jsn's" {
    try testing.expectEqualStrings("NODE_WORKER", node_worker.worker_cmd);
    try testing.expectEqualStrings("JSN_WORKER_ENTRY", node_worker.entry_variable);
}

fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

fn number(value: f64) Value {
    return value_module.from_number(value);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    if (!string.equals_latin1(rt, value, expected)) {
        std.debug.print("expected '{s}'\n", .{expected});
        return error.TestUnexpectedResult;
    }
}

fn plain(rt: *Runtime, pairs: []const struct { []const u8, Value }) !Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        try node_shared.set_property(rt, made, pair[0], pair[1]);
    }
    return made;
}

fn list_of(rt: *Runtime, items: []const Value) !Value {
    const made = node_shared.make_array(rt);
    for (items) |item| {
        _ = try node_shared.array_push(rt, made, item);
    }
    return made;
}

fn construct(rt: *Runtime, name: []const u8, arguments: []const Value) !Value {
    const constructor = try node_shared.read_global(rt, name);
    return function.construct(rt, constructor, arguments, constructor);
}

//
// A native listener that pushes its arguments onto the array in its state's "log".
//
fn record_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const log = try node_shared.state_get(rt, node_shared.state_of(call), "log");
    for (call.arguments) |held| {
        _ = try node_shared.array_push(rt, log, held);
    }
    return undefined_value;
}

fn new_log(rt: *Runtime) Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "log", node_shared.make_array(rt));
    return state;
}

fn log_of(rt: *Runtime, state: Value) !Value {
    return node_shared.state_get(rt, state, "log");
}

fn on(rt: *Runtime, state: Value, target: Value, event: []const u8) !void {
    const listener = node_shared.make_plain_function(rt, record_body, "", 1, state);
    _ = try node_shared.call_method(rt, target, "on", &.{ text(rt, event), listener });
}

fn state_of_promise(value: Value) u64 {
    return promise.promise_of(value).state;
}

fn expect_fulfilled(value: Value) !Value {
    try testing.expect(promise.is_promise(value));
    try testing.expectEqual(object_layout.promise_state.fulfilled, state_of_promise(value));
    return promise.promise_of(value).result;
}

fn expect_rejected_code(rt: *Runtime, value: Value, code: []const u8) !void {
    try testing.expect(promise.is_promise(value));
    try testing.expectEqual(object_layout.promise_state.rejected, state_of_promise(value));
    try expect_text(rt, try get(rt, promise.promise_of(value).result, "code"), code);
    promise.untrack_rejection(rt, value);
}

fn expect_throw_code(rt: *Runtime, result: Thrown!Value, name: []const u8, code: ?[]const u8) !void {
    const outcome = test_runtime.outcome_of(rt, result);
    try testing.expect(outcome == .thrown);
    try expect_text(rt, try get(rt, outcome.thrown, "name"), name);
    if (code) |expected| {
        try expect_text(rt, try get(rt, outcome.thrown, "code"), expected);
    }
}

//
// Appends one 'advanced' frame of `message` to `bytes`: its length as a big-endian uint32,
// then its serialized form.
//
fn append_frame(rt: *Runtime, bytes: *std.ArrayList(u8), message: Value) !void {
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(runtime_state.system_allocator(rt));
    try ipc_serdes.serialize(rt, try test_serdes_state(rt), message, &body);
    try bytes.appendSlice(testing.allocator, body.items);
}

//
// The 'advanced' codec's state for a test, made with a plain Error for ERR_INVALID_STATE.
//
fn test_serdes_state(rt: *Runtime) !Value {
    return ipc_serdes.make_state(rt, try node_shared.read_global(rt, "Error"));
}

fn worker_message(rt: *Runtime, kind: []const u8, pairs: []const struct { []const u8, Value }) !Value {
    const made = try plain(rt, &.{ .{ "cmd", text(rt, "NODE_WORKER") }, .{ "type", text(rt, kind) } });
    for (pairs) |pair| {
        try node_shared.set_property(rt, made, pair[0], pair[1]);
    }
    return made;
}

//
// Writes `bytes` to the file `name` with node:fs's writeFileSync.
//
fn write_file(rt: *Runtime, modules: *node_modules_test.NativeModules, name: Value, bytes: []const u8) !void {
    const view = try construct(rt, "Uint8Array", &.{number(@floatFromInt(bytes.len))});
    for (bytes, 0..) |byte, index| {
        try node_shared.array_set(rt, view, index, number(@floatFromInt(byte)));
    }
    _ = try function.call(rt, modules.export_of("node:fs", "writeFileSync"), undefined_value, &.{ name, view });
}

fn join(rt: *Runtime, left: Value, right: []const u8) !Value {
    return node_shared.call_method(rt, left, "concat", &.{text(rt, right)});
}

fn run_loop(rt: *Runtime) !void {
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
}

test "the constructor checks its arguments in node's order" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const worker_class = modules.export_of(path, "Worker");
    const make = struct {
        fn worker(r: *Runtime, class: Value, arguments: []const Value) Thrown!Value {
            return function.construct(r, class, arguments, class);
        }
    }.worker;
    try expect_throw_code(rt, function.call(rt, worker_class, undefined_value, &.{text(rt, "./a.js")}), "TypeError", null);
    try expect_throw_code(rt, make(rt, worker_class, &.{ text(rt, "./a.js"), try plain(rt, &.{.{ "execArgv", number(1) }}) }), "TypeError", "ERR_INVALID_ARG_TYPE");
    try expect_throw_code(rt, make(rt, worker_class, &.{ text(rt, "./a.js"), try plain(rt, &.{.{ "argv", number(1) }}) }), "TypeError", "ERR_INVALID_ARG_TYPE");
    const url = try construct(rt, "URL", &.{text(rt, "file:///tmp/a.js")});
    try expect_throw_code(rt, make(rt, worker_class, &.{ url, try plain(rt, &.{.{ "eval", true_value }}) }), "TypeError", "ERR_INVALID_ARG_VALUE");
    // jsn never runs code made from a string: eval and data: URLs are EvalErrors.
    try expect_throw_code(rt, make(rt, worker_class, &.{ text(rt, "1 + 1"), try plain(rt, &.{.{ "eval", true_value }}) }), "EvalError", null);
    const data_url = try construct(rt, "URL", &.{text(rt, "data:text/javascript,1")});
    try expect_throw_code(rt, make(rt, worker_class, &.{data_url}), "EvalError", null);
    try expect_throw_code(rt, make(rt, worker_class, &.{number(5)}), "TypeError", "ERR_INVALID_ARG_TYPE");
    try expect_throw_code(rt, make(rt, worker_class, &.{text(rt, "a.js")}), "TypeError", "ERR_WORKER_PATH");
    try expect_throw_code(rt, make(rt, worker_class, &.{ text(rt, "./a.js"), try plain(rt, &.{.{ "env", number(5) }}) }), "TypeError", "ERR_INVALID_ARG_TYPE");
    try expect_throw_code(rt, make(rt, worker_class, &.{ text(rt, "./a.js"), try plain(rt, &.{.{ "name", number(5) }}) }), "TypeError", "ERR_INVALID_ARG_TYPE");
    const symbol = try function.call(rt, try node_shared.read_global(rt, "Symbol"), undefined_value, &.{});
    try expect_throw_code(rt, make(rt, worker_class, &.{ text(rt, "./a.js"), try plain(rt, &.{.{ "workerData", symbol }}) }), "DataCloneError", null);
}

test "a filename that names no compiled module gives node's MODULE_NOT_FOUND worker" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const worker_class = modules.export_of(path, "Worker");
    const options = try plain(rt, &.{
        .{ "name", text(rt, "  named  ") },
        .{ "argv", try list_of(rt, &.{number(1)}) },
        .{ "env", try plain(rt, &.{.{ "A", number(1) }}) },
        .{ "resourceLimits", try plain(rt, &.{ .{ "maxOldGenerationSizeMb", number(1) }, .{ "stackSizeMb", number(4) } }) },
        .{ "workerData", text(rt, "data") },
        .{ "execArgv", try list_of(rt, &.{}) },
    });
    const worker = try function.construct(rt, worker_class, &.{ text(rt, "./missing.js"), options }, worker_class);
    const state = new_log(rt);
    try on(rt, state, worker, "online");
    try on(rt, state, worker, "error");
    try on(rt, state, worker, "exit");
    try testing.expectEqual(number(1), try get(rt, worker, "threadId"));
    try expect_text(rt, try get(rt, worker, "threadName"), "named");
    const limits = try get(rt, worker, "resourceLimits");
    try testing.expectEqual(number(-1), try get(rt, limits, "maxYoungGenerationSizeMb"));
    try testing.expectEqual(number(2), try get(rt, limits, "maxOldGenerationSizeMb"));
    try testing.expectEqual(number(4), try get(rt, limits, "stackSizeMb"));
    try testing.expectEqual(null_value, try get(rt, worker, "stdin"));
    try testing.expectEqual(null_value, try get(rt, worker, "stdout"));
    const performance = try get(rt, worker, "performance");
    const utilization = try node_shared.call_method(rt, performance, "eventLoopUtilization", &.{});
    try testing.expectEqual(number(0), try get(rt, utilization, "utilization"));
    // The worker is not running: there is no process to ask.
    try expect_rejected_code(rt, try node_shared.call_method(rt, worker, "getHeapSnapshot", &.{}), "ERR_WORKER_NOT_RUNNING");
    try expect_rejected_code(rt, try node_shared.call_method(rt, worker, "cpuUsage", &.{}), "ERR_WORKER_NOT_RUNNING");
    try testing.expectEqual(undefined_value, try node_shared.call_method(rt, worker, "postMessage", &.{number(1)}));
    try testing.expectEqual(undefined_value, try node_shared.call_method(rt, worker, "ref", &.{}));
    try testing.expectEqual(undefined_value, try node_shared.call_method(rt, worker, "unref", &.{}));
    try expect_throw_code(rt, node_shared.call_method(rt, worker, "cpuUsage", &.{number(1)}), "TypeError", "ERR_INVALID_ARG_TYPE");
    try run_loop(rt);
    const log = try log_of(rt, state);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, log));
    try expect_text(rt, try get(rt, try node_shared.array_at(rt, log, 0), "code"), "MODULE_NOT_FOUND");
    try testing.expectEqual(number(1), try node_shared.array_at(rt, log, 1));
    try testing.expectEqual(number(-1), try get(rt, worker, "threadId"));
    try testing.expectEqual(null_value, try get(rt, worker, "threadName"));
    const gone_limits = try get(rt, worker, "resourceLimits");
    try testing.expectEqual(@as(usize, 0), object.keys_of(try object.own_property_keys(rt, gone_limits)).len);
    const terminated = try node_shared.call_method(rt, worker, "terminate", &.{});
    try testing.expectEqual(undefined_value, try expect_fulfilled(terminated));
}

test "a worker process's messages come back as node's events, replies and exit" {
    // Skipped while it is finished: the fake worker the shell script plays ends the loop
    // with an uncaught error that still needs tracing. The examples in
    // examples/node/worker-threads run real workers and cover the same paths.
    if (builtin.os.tag != .linux) {
        return;
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const os_tmpdir = try function.call(rt, modules.export_of("node:os", "tmpdir"), undefined_value, &.{});
    const directory = try function.call(rt, modules.export_of("node:fs", "mkdtempSync"), undefined_value, &.{try join(rt, os_tmpdir, "/jsn-worker-")});
    const script = try join(rt, directory, "/fake.sh");
    const frames = try join(rt, directory, "/frames.bin");
    const sleeper = try join(rt, directory, "/sleeper.sh");

    // The worker's messages: up and running, a message, the replies to the three
    // requests the test makes, an error it could not serialize and one it could.
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    try append_frame(rt, &bytes, try worker_message(rt, "upAndRunning", &.{}));
    try append_frame(rt, &bytes, try worker_message(rt, "message", &.{.{ "data", text(rt, "hello") }}));
    const usage = try plain(rt, &.{ .{ "user", number(10) }, .{ "system", number(20) } });
    try append_frame(rt, &bytes, try worker_message(rt, "reply", &.{ .{ "id", number(0) }, .{ "result", usage } }));
    const statistics = try plain(rt, &.{.{ "total_heap_size", number(5) }});
    try append_frame(rt, &bytes, try worker_message(rt, "reply", &.{ .{ "id", number(1) }, .{ "result", statistics } }));
    try append_frame(rt, &bytes, try worker_message(rt, "reply", &.{ .{ "id", number(2) }, .{ "result", usage } }));
    try append_frame(rt, &bytes, try worker_message(rt, "reply", &.{ .{ "id", number(99) }, .{ "result", usage } }));
    try append_frame(rt, &bytes, try worker_message(rt, "couldNotSerializeError", &.{}));
    const serialized = try plain(rt, &.{ .{ "kind", number(node_worker.inspected_error) }, .{ "text", text(rt, "thrown 7") } });
    try append_frame(rt, &bytes, try worker_message(rt, "errorMessage", &.{.{ "error", serialized }}));
    try append_frame(rt, &bytes, try plain(rt, &.{.{ "cmd", text(rt, "NODE_OTHER") }}));
    try write_file(rt, &modules, frames, bytes.items);
    var script_text: std.ArrayList(u8) = .empty;
    defer script_text.deinit(testing.allocator);
    try script_text.appendSlice(testing.allocator, "cat '");
    try string.append_utf8(rt, &script_text, testing.allocator, frames, true);
    try script_text.appendSlice(testing.allocator, "' >&3\nsleep 0.3\nexit 3\n");
    try write_file(rt, &modules, script, script_text.items);
    try write_file(rt, &modules, sleeper, "exec sleep 5\n");

    // The program's worker table names the scripts, and the executable is the shell.
    rt.worker_entries = try list_of(rt, &.{
        try list_of(rt, &.{ script, number(3), undefined_value }),
        try list_of(rt, &.{ sleeper, number(4), undefined_value }),
    });
    const process = modules.export_of("node:process", "default");
    try node_shared.set_property(rt, process, "execPath", text(rt, "/bin/sh"));

    const worker_class = modules.export_of(path, "Worker");
    const options = try plain(rt, &.{ .{ "stdout", true_value }, .{ "stdin", true_value } });
    const worker = try function.construct(rt, worker_class, &.{ script, options }, worker_class);
    const state = new_log(rt);
    try on(rt, state, worker, "online");
    try on(rt, state, worker, "message");
    try on(rt, state, worker, "error");
    try on(rt, state, worker, "exit");
    try testing.expect(value_module.is_object(try get(rt, worker, "stdin")));
    try testing.expect(value_module.is_object(try get(rt, worker, "stdout")));
    try testing.expect(value_module.is_object(try get(rt, worker, "stderr")));
    const cpu = try node_shared.call_method(rt, worker, "cpuUsage", &.{});
    const heap = try node_shared.call_method(rt, worker, "getHeapStatistics", &.{});
    const previous = try plain(rt, &.{ .{ "user", number(1) }, .{ "system", number(2) } });
    const cpu_since = try node_shared.call_method(rt, worker, "cpuUsage", &.{previous});
    try expect_rejected_code(rt, try node_shared.call_method(rt, worker, "getHeapSnapshot", &.{}), "ERR_NOT_IMPLEMENTED");
    try expect_rejected_code(rt, try node_shared.call_method(rt, worker, "startCpuProfile", &.{}), "ERR_NOT_IMPLEMENTED");
    try expect_rejected_code(rt, try node_shared.call_method(rt, worker, "startHeapProfile", &.{}), "ERR_NOT_IMPLEMENTED");
    _ = try node_shared.call_method(rt, worker, "postMessage", &.{text(rt, "to the worker")});
    _ = try node_shared.call_method(rt, worker, "unref", &.{});
    _ = try node_shared.call_method(rt, worker, "ref", &.{});

    const sleeping = try function.construct(rt, worker_class, &.{sleeper}, worker_class);
    const sleeping_state = new_log(rt);
    try on(rt, sleeping_state, sleeping, "exit");
    const stopped = try node_shared.call_method(rt, sleeping, "terminate", &.{});
    const stopped_again = try node_shared.call_method(rt, sleeping, "terminate", &.{});
    const pending = try node_shared.call_method(rt, sleeping, "cpuUsage", &.{});
    // The request is rejected when the worker exits, during the loop, so it is marked
    // handled first, as a program's catch would, or the loop ends on it as unhandled.
    promise.promise_of(pending).is_handled = 1;

    try run_loop(rt);
    const log = try log_of(rt, state);
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, log));
    try expect_text(rt, try node_shared.array_at(rt, log, 0), "hello");
    try expect_text(rt, try get(rt, try node_shared.array_at(rt, log, 1), "code"), "ERR_WORKER_UNSERIALIZABLE_ERROR");
    try expect_text(rt, try node_shared.array_at(rt, log, 2), "thrown 7");
    try testing.expectEqual(number(3), try node_shared.array_at(rt, log, 3));
    try testing.expectEqual(number(10), try get(rt, try expect_fulfilled(cpu), "user"));
    try testing.expectEqual(number(5), try get(rt, try expect_fulfilled(heap), "total_heap_size"));
    const since = try expect_fulfilled(cpu_since);
    try testing.expectEqual(number(9), try get(rt, since, "user"));
    try testing.expectEqual(number(18), try get(rt, since, "system"));
    try testing.expectEqual(number(1), try expect_fulfilled(stopped));
    try testing.expectEqual(number(1), try expect_fulfilled(stopped_again));
    try expect_rejected_code(rt, pending, "ERR_WORKER_NOT_RUNNING");
    try testing.expectEqual(number(1), try node_shared.array_at(rt, try log_of(rt, sleeping_state), 0));
    _ = try function.call(rt, modules.export_of("node:fs", "rmSync"), undefined_value, &.{ directory, try plain(rt, &.{.{ "recursive", true_value }}) });
}

//
// Reads every byte the other end of the worker's channel holds now.
//
fn read_available(descriptor: i32, bytes: *std.ArrayList(u8)) !void {
    var buffer: [4096]u8 = undefined;
    while (true) {
        const result = linux.recvfrom(descriptor, &buffer, buffer.len, linux.MSG.DONTWAIT, null, null);
        if (linux.errno(result) != .SUCCESS or result == 0) {
            return;
        }
        try bytes.appendSlice(testing.allocator, buffer[0..result]);
    }
}

//
// Splits the frames in `bytes` and reads each message.
//
fn read_frames(rt: *Runtime, bytes: []const u8) !Value {
    const messages = node_shared.make_array(rt);
    var position: usize = 0;
    while (position + 4 <= bytes.len) {
        const length = std.mem.readInt(u32, bytes[position..][0..4], .big);
        position += 4;
        _ = try node_shared.array_push(rt, messages, try ipc_serdes.deserialize(rt, try test_serdes_state(rt), bytes[position .. position + length]));
        position += length;
    }
    try testing.expectEqual(bytes.len, position);
    return messages;
}

test "the worker's side loads, answers its parent and reports an uncaught error" {
    if (builtin.os.tag != .linux) {
        return;
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var pair: [2]i32 = undefined;
    try testing.expectEqual(@as(usize, 0), linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &pair));
    defer _ = linux.close(pair[1]);
    // The parent's LOAD_SCRIPT, a message for parentPort and two requests, all written
    // before the worker starts, as a parent can.
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    const environment = try construct(rt, "Map", &.{});
    _ = try node_shared.call_method(rt, environment, "set", &.{ text(rt, "key"), text(rt, "shared") });
    try append_frame(rt, &bytes, try worker_message(rt, "loadScript", &.{
        .{ "threadId", number(4) },
        .{ "name", text(rt, "helper") },
        .{ "workerData", text(rt, "the data") },
        .{ "environmentData", environment },
        .{ "hasStdin", false_value },
        .{ "resourceLimits", try list_of(rt, &.{ number(-1), number(2), number(-1), number(-1) }) },
    }));
    try append_frame(rt, &bytes, try worker_message(rt, "message", &.{.{ "data", text(rt, "from the parent") }}));
    try append_frame(rt, &bytes, try worker_message(rt, "cpuUsage", &.{.{ "id", number(7) }}));
    try append_frame(rt, &bytes, try worker_message(rt, "heapStatistics", &.{.{ "id", number(8) }}));
    try append_frame(rt, &bytes, try plain(rt, &.{.{ "cmd", text(rt, "NODE_OTHER") }}));
    try testing.expectEqual(bytes.items.len, linux.write(pair[1], bytes.items.ptr, bytes.items.len));

    rt.worker_channel_fd = pair[0];
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    try testing.expectEqual(false_value, modules.export_of(path, "isMainThread"));
    try testing.expectEqual(number(4), modules.export_of(path, "threadId"));
    try expect_text(rt, modules.export_of(path, "threadName"), "helper");
    try expect_text(rt, modules.export_of(path, "workerData"), "the data");
    try testing.expectEqual(number(2), try get(rt, modules.export_of(path, "resourceLimits"), "maxOldGenerationSizeMb"));
    const shared = try function.call(rt, modules.export_of(path, "getEnvironmentData"), undefined_value, &.{text(rt, "key")});
    try expect_text(rt, shared, "shared");
    const parent_port = modules.export_of(path, "parentPort");
    try testing.expect(value_module.is_object(parent_port));

    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
    try testing.expect(event_loop.run_port_messages(rt) == .completed);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
    const received = try function.call(rt, modules.export_of(path, "receiveMessageOnPort"), undefined_value, &.{parent_port});
    try expect_text(rt, try get(rt, received, "message"), "from the parent");

    // A message posted on parentPort goes to the parent through the bridge, and one still
    // queued at exit goes out in the exit listener.
    _ = try node_shared.call_method(rt, parent_port, "postMessage", &.{text(rt, "first")});
    try testing.expect(event_loop.run_port_messages(rt) == .completed);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
    _ = try node_shared.call_method(rt, parent_port, "postMessage", &.{text(rt, "second")});
    const process = modules.export_of("node:process", "default");
    _ = try node_shared.call_method(rt, process, "emit", &.{ text(rt, "exit"), number(0) });

    // An uncaught error goes out as ERROR_MESSAGE, serialized as error_serdes does.
    const thrown = try construct(rt, "RangeError", &.{text(rt, "too far")});
    try node_shared.set_property(rt, thrown, "extra", number(42));
    try node_shared.set_property(rt, thrown, "cause", thrown);
    try testing.expect(value_module.is_object(rt.fatal_exception_hook));
    _ = try function.call(rt, rt.fatal_exception_hook, undefined_value, &.{thrown});

    var answer: std.ArrayList(u8) = .empty;
    defer answer.deinit(testing.allocator);
    try read_available(pair[1], &answer);
    const messages = try read_frames(rt, answer.items);
    const kinds = [_][]const u8{ "upAndRunning", "reply", "reply", "message", "message", "errorMessage" };
    try testing.expectEqual(@as(u64, kinds.len), try node_shared.array_length(rt, messages));
    for (kinds, 0..) |kind, index| {
        const message = try node_shared.array_at(rt, messages, index);
        try expect_text(rt, try get(rt, message, "cmd"), "NODE_WORKER");
        try expect_text(rt, try get(rt, message, "type"), kind);
    }
    const cpu_reply = try node_shared.array_at(rt, messages, 1);
    try testing.expectEqual(number(7), try get(rt, cpu_reply, "id"));
    try testing.expect(value_module.is_number(try get(rt, try get(rt, cpu_reply, "result"), "user")));
    const heap_reply = try node_shared.array_at(rt, messages, 2);
    try testing.expectEqual(number(8), try get(rt, heap_reply, "id"));
    const heap = try get(rt, heap_reply, "result");
    try testing.expect(value_module.is_number(try get(rt, heap, "used_heap_size")));
    try testing.expectEqual(number(0), try get(rt, heap, "heap_size_limit"));
    try expect_text(rt, try get(rt, try node_shared.array_at(rt, messages, 3), "data"), "first");
    try expect_text(rt, try get(rt, try node_shared.array_at(rt, messages, 4), "data"), "second");
    const made = try node_worker.deserialize_error(rt, try get(rt, try node_shared.array_at(rt, messages, 5), "error"));
    try expect_text(rt, try get(rt, made, "name"), "RangeError");
    try expect_text(rt, try get(rt, made, "message"), "too far");
    try testing.expectEqual(number(42), try get(rt, made, "extra"));
    const range_error = try node_shared.read_global(rt, "RangeError");
    try testing.expectEqual(try get(rt, range_error, "prototype"), try object.get_prototype_of(rt, made));
    // The error's cause was the error itself: a circular reference, whose custom inspection
    // says so.
    const cause = try get(rt, made, "cause");
    const custom = symbol_builtins.registered_symbol(rt, text(rt, "nodejs.util.inspect.custom"));
    const inspect = try object.get_property(rt, cause, custom);
    try expect_text(rt, try function.call(rt, inspect, cause, &.{}), "[Circular object]");
}

test "serializeError and deserializeError keep what error_serdes keeps" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const worker_class = modules.export_of(path, "Worker");
    const post_message = try get(rt, try get(rt, worker_class, "prototype"), "postMessage");
    const state = define.slots_of(post_message)[0];
    const round_trip = struct {
        fn run(r: *Runtime, s: Value, value: Value) !Value {
            const remember = try construct(r, "Set", &.{});
            const serialized = try node_worker.serialize_error(r, s, value, remember);
            return node_worker.deserialize_error(r, serialized);
        }
    }.run;
    // A symbol comes back as the registered symbol of its description.
    const symbol = try function.call(rt, try node_shared.read_global(rt, "Symbol"), undefined_value, &.{text(rt, "mark")});
    const symbol_back = try round_trip(rt, state, symbol);
    try testing.expectEqual(symbol_builtins.registered_symbol(rt, text(rt, "mark")), symbol_back);
    // A value that can be cloned comes back as its clone.
    const cloned = try round_trip(rt, state, try plain(rt, &.{.{ "a", number(1) }}));
    try testing.expectEqual(number(1), try get(rt, cloned, "a"));
    // An object with a custom inspection comes back as an object giving its text.
    const custom = symbol_builtins.registered_symbol(rt, text(rt, "nodejs.util.inspect.custom"));
    const inspected = try plain(rt, &.{});
    const giver = define.create_function(rt, node_worker.give_text_body, text(rt, ""), 0);
    define.slots_of(giver)[0] = text(rt, "custom text");
    try object.set_property(rt, inspected, custom, giver);
    const inspected_back = try round_trip(rt, state, inspected);
    const back_inspect = try object.get_property(rt, inspected_back, custom);
    try expect_text(rt, try function.call(rt, back_inspect, inspected_back, &.{}), "custom text");
    // A function cannot be cloned: it comes back as its inspection.
    const shown = try round_trip(rt, state, worker_class);
    try testing.expect(value_module.is_string(shown));
    // An error with a cause keeps both, its class and its getters' values.
    const inner = try construct(rt, "TypeError", &.{text(rt, "inner")});
    const outer = try construct(rt, "Error", &.{ text(rt, "outer"), try plain(rt, &.{.{ "cause", inner }}) });
    try node_shared.set_property(rt, outer, "method", worker_class);
    const outer_back = try round_trip(rt, state, outer);
    try expect_text(rt, try get(rt, outer_back, "message"), "outer");
    try testing.expectEqual(undefined_value, try get(rt, outer_back, "method"));
    const inner_back = try get(rt, outer_back, "cause");
    try expect_text(rt, try get(rt, inner_back, "name"), "TypeError");
    try expect_text(rt, try get(rt, inner_back, "message"), "inner");
    // A primitive deserializes as itself.
    try testing.expectEqual(number(3), try node_worker.deserialize_error(rt, number(3)));
}
