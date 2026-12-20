//
// Tests for node:child_process's own tables and helpers: the signal table and
// the shell quoting, which the module's behaviour rests on.
//
const std = @import("std");
const child_process = @import("node-child-process.zig");

const testing = std.testing;

test "signal table holds the common signals" {
    var found_term = false;
    var found_kill = false;
    for (child_process.signal_names) |entry| {
        if (std.mem.eql(u8, entry.name, "SIGTERM")) {
            found_term = entry.linux == 15 and entry.macos == 15;
        }
        if (std.mem.eql(u8, entry.name, "SIGKILL")) {
            found_kill = entry.linux == 9 and entry.windows == 9;
        }
    }
    try testing.expect(found_term);
    try testing.expect(found_kill);
}

test "export names are in node's order" {
    try testing.expectEqualStrings("_forkChild", child_process.export_names[0]);
    try testing.expectEqualStrings("spawnSync", child_process.export_names[8]);
    try testing.expectEqual(@as(usize, 9), child_process.export_names.len);
}

test "signal names are unique and numbered" {
    for (child_process.signal_names, 0..) |entry, index| {
        try testing.expect(entry.name.len > 3);
        try testing.expect(std.mem.startsWith(u8, entry.name, "SIG"));
        try testing.expect(entry.linux > 0 or entry.macos > 0 or entry.windows > 0);
        for (child_process.signal_names[index + 1 ..]) |other| {
            try testing.expect(!std.mem.eql(u8, entry.name, other.name));
        }
    }
}

test "every export name is present once" {
    const expected = [_][]const u8{
        "_forkChild", "ChildProcess", "exec",     "execFile", "execFileSync",
        "execSync",   "fork",         "spawn",    "spawnSync",
    };
    try testing.expectEqual(expected.len, child_process.export_names.len);
    for (expected, child_process.export_names) |want, got| {
        try testing.expectEqualStrings(want, got);
    }
}

test "stdio entry defaults to a pipe" {
    const entry = child_process.StdioEntry{};
    try testing.expectEqual(child_process.StdioKind.pipe, entry.kind);
    try testing.expectEqual(@as(i64, -1), entry.descriptor);
}

test "normalized options default to node's defaults" {
    const options = child_process.Normalized{};
    try testing.expectEqual(@as(f64, 0), options.timeout);
    try testing.expect(!options.detached);
    try testing.expect(options.windows_hide);
    try testing.expectEqual(@as(?u32, null), options.ipc_index);
    try testing.expectEqualStrings("SIGTERM", options.kill_signal);
    try testing.expectEqualStrings("json", options.serialization);
    try testing.expectEqual(@as(f64, 1024 * 1024), options.max_buffer);
    try testing.expectEqual(@as(?i64, null), options.uid);
    try testing.expectEqual(@as(?i64, null), options.gid);
    try testing.expectEqual(@as(u32, 3), options.stdio_count);
    try testing.expectEqual(@as(usize, 0), options.arguments.items.len);
    try testing.expectEqual(@as(?std.ArrayList(u8), null), options.cwd);
}

const array = @import("../array.zig");
const builtin = @import("builtin");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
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
// module evaluated, the node:child_process default export, and a log array
// recording callbacks record into.
//
const Harness = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    rt: *Runtime,
    child_process: Value,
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
        self.child_process = self.modules.export_of("node:child_process", "default");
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
    // Returns export `name` of node:child_process.
    //
    fn export_named(self: *Harness, name: []const u8) Value {
        return prop(self.rt, self.child_process, name) catch unreachable;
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
};

//
// Returns property `name` of `target`.
//
fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Sets property `name` of `target` to `value`.
//
fn set_prop(rt: *Runtime, target: Value, name: []const u8, value: Value) !void {
    try node_shared.set_property(rt, target, name, value);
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
// Makes an array value holding `entries`.
//
fn array_of(rt: *Runtime, entries: []const Value) !Value {
    const made = node_shared.make_array(rt);
    for (entries) |entry| {
        _ = try node_shared.array_push(rt, made, entry);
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
    // The default export's keys are node's nine names in order, each
    // function has node's name and length, the named exports are the same
    // values, and _forkChild with no descriptor gives undefined.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{
        harness.child_process,
    });
    try testing.expectEqual(@as(u64, 9), array.length_of(keys));
    const names = [_][]const u8{
        "_forkChild", "ChildProcess", "exec",     "execFile", "execFileSync",
        "execSync",   "fork",         "spawn",    "spawnSync",
    };
    const lengths = [_]f64{ 2, 0, 3, 4, 3, 2, 1, 3, 3 };
    for (names, lengths, 0..) |name, length, index| {
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        try expect_text(rt, key, name);
        const held = harness.export_named(name);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try prop(rt, held, "name"), name);
        try expect_number(try prop(rt, held, "length"), length);
        const named = harness.modules.export_of("node:child_process", name);
        try testing.expectEqual(held, named);
    }
    const fork_child = harness.call("_forkChild", &.{ number(-1), number(2) });
    try testing.expect(fork_child == .value);
    try testing.expectEqual(undefined_value, fork_child.value);
}

test "ChildProcess class form and bare instance fields" {
    //
    // ChildProcess extends EventEmitter, its prototype holds spawn, kill,
    // ref and unref with node's lengths and no send or disconnect, calling
    // it without new throws, and a bare instance holds node's fields.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const constructor = harness.export_named("ChildProcess");
    const prototype = try prop(rt, constructor, "prototype");
    const methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "spawn", .length = 1 },
        .{ .name = "kill", .length = 1 },
        .{ .name = "ref", .length = 0 },
        .{ .name = "unref", .length = 0 },
    };
    for (methods) |method| {
        const held = try prop(rt, prototype, method.name);
        try expect_text(rt, try prop(rt, held, "name"), method.name);
        try expect_number(try prop(rt, held, "length"), method.length);
    }
    try testing.expectEqual(undefined_value, try prop(rt, prototype, "send"));
    try testing.expectEqual(undefined_value, try prop(rt, prototype, "disconnect"));
    const events = harness.modules.export_of("node:events", "default");
    const emitter = try prop(rt, events, "EventEmitter");
    const emitter_prototype = try prop(rt, emitter, "prototype");
    const parent = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "getPrototypeOf",
        &.{prototype},
    );
    try testing.expectEqual(emitter_prototype, parent);
    const plain = harness.call("ChildProcess", &.{});
    try testing.expect(plain == .thrown);
    const made = try function.construct(rt, constructor, &.{}, constructor);
    try testing.expectEqual(false_value, try prop(rt, made, "connected"));
    try testing.expectEqual(null_value, try prop(rt, made, "signalCode"));
    try testing.expectEqual(null_value, try prop(rt, made, "exitCode"));
    try testing.expectEqual(false_value, try prop(rt, made, "killed"));
    try testing.expectEqual(false_value, try prop(rt, made, "timedOut"));
    try testing.expectEqual(null_value, try prop(rt, made, "spawnfile"));
    try testing.expectEqual(undefined_value, try prop(rt, made, "pid"));
    try testing.expectEqual(undefined_value, try prop(rt, made, "stdin"));
    try testing.expectEqual(undefined_value, try prop(rt, made, "stdout"));
    try testing.expectEqual(undefined_value, try prop(rt, made, "stderr"));
    try testing.expectEqual(undefined_value, try prop(rt, made, "stdio"));
}

test "spawnSync runs a shell command and gives node's result" {
    //
    // spawnSync with shell and encoding gives pid, output, stdout, stderr,
    // status and signal, with no error field on success.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const options = object.create_plain_object(rt);
    try set_prop(rt, options, "shell", true_value);
    try set_prop(rt, options, "encoding", text(rt, "utf8"));
    const args = try array_of(rt, &.{text(rt, "hello")});
    const outcome = harness.call("spawnSync", &.{ text(rt, "echo"), args, options });
    try testing.expect(outcome == .value);
    const result = outcome.value;
    try testing.expect(value_module.to_number_unchecked(try prop(rt, result, "pid")) > 0);
    try expect_number(try prop(rt, result, "status"), 0);
    try testing.expectEqual(null_value, try prop(rt, result, "signal"));
    try testing.expectEqual(undefined_value, try prop(rt, result, "error"));
    const stdout = try prop(rt, result, "stdout");
    try testing.expect(value_module.is_string(stdout));
    try testing.expect(string.length_of(stdout) >= 5);
    const output = try prop(rt, result, "output");
    try testing.expectEqual(@as(u64, 3), array.length_of(output));
    try testing.expectEqual(null_value, try object.get_property(rt, output, object.index_key(0)));
}

test "spawnSync of a missing command gives the spawn error" {
    //
    // A missing command gives status null, pid zero and an error holding
    // code, errno, syscall, path and spawnargs, as node gives.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const args = try array_of(rt, &.{text(rt, "arg")});
    const outcome = harness.call("spawnSync", &.{
        text(rt, "definitely-not-a-command-xyz"),
        args,
    });
    try testing.expect(outcome == .value);
    const result = outcome.value;
    try testing.expectEqual(null_value, try prop(rt, result, "status"));
    try expect_number(try prop(rt, result, "pid"), 0);
    const failure = try prop(rt, result, "error");
    try expect_text(rt, try prop(rt, failure, "code"), "ENOENT");
    try expect_text(rt, try prop(rt, failure, "path"), "definitely-not-a-command-xyz");
    const spawnargs = try prop(rt, failure, "spawnargs");
    try testing.expectEqual(@as(u64, 1), array.length_of(spawnargs));
}

test "execSync and execFileSync give stdout and throw on failure" {
    //
    // execSync gives the shell output, execFileSync with shell gives its
    // output, and a failing execSync throws an error holding status,
    // signal, pid, output, stdout and stderr.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const options = object.create_plain_object(rt);
    try set_prop(rt, options, "encoding", text(rt, "utf8"));
    const ran = harness.call("execSync", &.{ text(rt, "echo sync-out"), options });
    try testing.expect(ran == .value);
    try testing.expect(string.length_of(ran.value) >= 8);
    const file_options = object.create_plain_object(rt);
    try set_prop(rt, file_options, "encoding", text(rt, "utf8"));
    try set_prop(rt, file_options, "shell", true_value);
    const args = try array_of(rt, &.{text(rt, "file-out")});
    const filed = harness.call("execFileSync", &.{ text(rt, "echo"), args, file_options });
    try testing.expect(filed == .value);
    try testing.expect(string.length_of(filed.value) >= 8);
    const failed = harness.call("execSync", &.{ text(rt, "exit 7"), options });
    try testing.expect(failed == .thrown);
    try expect_number(try prop(rt, failed.thrown, "status"), 7);
    try testing.expectEqual(null_value, try prop(rt, failed.thrown, "signal"));
    try testing.expect(value_module.is_string(try prop(rt, failed.thrown, "stdout")));
    try testing.expect(value_module.is_string(try prop(rt, failed.thrown, "stderr")));
    const output = try prop(rt, failed.thrown, "output");
    try testing.expectEqual(@as(u64, 3), array.length_of(output));
}

test "validation errors hold node's codes" {
    //
    // Bad file, args, options and option values throw node's coded
    // errors: invalid type, invalid value, out of range, unknown signal
    // and unknown encoding.
    //
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try expect_thrown_code(rt, harness.call("spawn", &.{number(123)}), "ERR_INVALID_ARG_TYPE");
    try expect_thrown_code(rt, harness.call("spawn", &.{text(rt, "")}), "ERR_INVALID_ARG_VALUE");
    try expect_thrown_code(
        rt,
        harness.call("spawnSync", &.{ text(rt, "echo"), text(rt, "x") }),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_thrown_code(
        rt,
        harness.call("spawnSync", &.{ text(rt, "echo"), try array_of(rt, &.{}), number(1) }),
        "ERR_INVALID_ARG_TYPE",
    );
    const cases = [_]struct { name: []const u8, value: Value, code: []const u8 }{
        .{ .name = "stdio", .value = text(rt, "bogus"), .code = "ERR_INVALID_ARG_VALUE" },
        .{ .name = "timeout", .value = number(-1), .code = "ERR_OUT_OF_RANGE" },
        .{ .name = "timeout", .value = number(1.5), .code = "ERR_OUT_OF_RANGE" },
        .{ .name = "killSignal", .value = text(rt, "SIGXXX"), .code = "ERR_UNKNOWN_SIGNAL" },
        .{ .name = "uid", .value = number(1.5), .code = "ERR_OUT_OF_RANGE" },
        .{ .name = "uid", .value = number(4294967296), .code = "ERR_OUT_OF_RANGE" },
        .{ .name = "gid", .value = text(rt, "x"), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "detached", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "windowsHide", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
        .{
            .name = "windowsVerbatimArguments",
            .value = number(1),
            .code = "ERR_INVALID_ARG_TYPE",
        },
        .{ .name = "shell", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "cwd", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "encoding", .value = text(rt, "bogus"), .code = "ERR_UNKNOWN_ENCODING" },
        .{ .name = "maxBuffer", .value = number(-1), .code = "ERR_OUT_OF_RANGE" },
        .{ .name = "input", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "argv0", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
    };
    for (cases) |case| {
        const options = object.create_plain_object(rt);
        try set_prop(rt, options, case.name, case.value);
        const outcome = harness.call("spawnSync", &.{
            text(rt, "echo"),
            try array_of(rt, &.{}),
            options,
        });
        try expect_thrown_code(rt, outcome, case.code);
    }
    const async_options = object.create_plain_object(rt);
    try set_prop(rt, async_options, "signal", number(123));
    try expect_thrown_code(
        rt,
        harness.call("spawn", &.{ text(rt, "echo"), try array_of(rt, &.{}), async_options }),
        "ERR_INVALID_ARG_TYPE",
    );
    const serialization = object.create_plain_object(rt);
    try set_prop(rt, serialization, "serialization", text(rt, "x"));
    try expect_thrown_code(
        rt,
        harness.call("spawn", &.{ text(rt, "echo"), try array_of(rt, &.{}), serialization }),
        "ERR_INVALID_ARG_VALUE",
    );
    const ipc_twice = try array_of(rt, &.{
        text(rt, "pipe"), text(rt, "pipe"), text(rt, "pipe"),
        text(rt, "ipc"),  text(rt, "ipc"),
    });
    const ipc_options = object.create_plain_object(rt);
    try set_prop(rt, ipc_options, "stdio", ipc_twice);
    try expect_thrown_code(
        rt,
        harness.call("spawn", &.{ text(rt, "echo"), try array_of(rt, &.{}), ipc_options }),
        "ERR_IPC_ONE_PIPE",
    );
    try expect_thrown_code(rt, harness.call("exec", &.{number(123)}), "ERR_INVALID_ARG_TYPE");
    try expect_thrown_code(
        rt,
        harness.call("exec", &.{ text(rt, "echo"), object.create_plain_object(rt), number(1) }),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_thrown_code(rt, harness.call("fork", &.{number(123)}), "ERR_INVALID_ARG_TYPE");
    try expect_thrown_code(
        rt,
        harness.call("fork", &.{ text(rt, "/tmp/x.js"), text(rt, "x") }),
        "ERR_INVALID_ARG_TYPE",
    );
}

test "spawn gives streams, events and exit fields" {
    //
    // An asynchronous shell echo gives a ChildProcess with pid,
    // spawnfile, spawnargs, stdin, stdout and stderr streams, connected
    // false and no send, and data, exit and close arrive in order.
    //
    if (builtin.os.tag == .windows) {
        return;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const options = object.create_plain_object(rt);
    try set_prop(rt, options, "shell", true_value);
    const args = try array_of(rt, &.{text(rt, "async-out")});
    const outcome = harness.call("spawn", &.{ text(rt, "echo"), args, options });
    try testing.expect(outcome == .value);
    const child = outcome.value;
    try testing.expect(value_module.to_number_unchecked(try prop(rt, child, "pid")) > 0);
    try expect_text(rt, try prop(rt, child, "spawnfile"), "echo");
    const spawnargs = try prop(rt, child, "spawnargs");
    try testing.expectEqual(@as(u64, 2), array.length_of(spawnargs));
    try testing.expect(value_module.is_object(try prop(rt, child, "stdin")));
    try testing.expect(value_module.is_object(try prop(rt, child, "stdout")));
    try testing.expect(value_module.is_object(try prop(rt, child, "stderr")));
    try testing.expectEqual(false_value, try prop(rt, child, "connected"));
    try testing.expectEqual(undefined_value, try prop(rt, child, "send"));
    try testing.expectEqual(null_value, try prop(rt, child, "exitCode"));
    const on = try prop(rt, child, "on");
    _ = try function.call(rt, on, child, &.{ text(rt, "exit"), harness.recorder() });
    _ = try function.call(rt, on, child, &.{ text(rt, "close"), harness.recorder() });
    try harness.run_loop();
    try expect_number(try prop(rt, child, "exitCode"), 0);
    try testing.expectEqual(false_value, try prop(rt, child, "killed"));
    try testing.expectEqual(@as(u64, 4), array.length_of(harness.log));
    try expect_number(try object.get_property(rt, harness.log, object.index_key(0)), 0);
}

test "exec callback, failure and maxBuffer" {
    //
    // exec calls back with null error and the output, a failing command
    // calls back with code, killed, signal and cmd, and output past
    // maxBuffer calls back with ERR_CHILD_PROCESS_STDIO_MAXBUFFER and
    // the output cut to maxBuffer.
    //
    if (builtin.os.tag == .windows) {
        return;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    _ = harness.call("exec", &.{ text(rt, "echo exec-out"), harness.recorder() });
    try harness.run_loop();
    try testing.expectEqual(null_value, try object.get_property(
        rt,
        harness.log,
        object.index_key(0),
    ));
    const stdout = try object.get_property(rt, harness.log, object.index_key(1));
    try testing.expect(string.length_of(stdout) >= 8);
    const failed = harness.call("exec", &.{ text(rt, "exit 3"), harness.recorder() });
    try testing.expect(failed == .value);
    try harness.run_loop();
    const failure = try object.get_property(rt, harness.log, object.index_key(3));
    try expect_number(try prop(rt, failure, "code"), 3);
    try testing.expectEqual(false_value, try prop(rt, failure, "killed"));
    try testing.expectEqual(null_value, try prop(rt, failure, "signal"));
    try expect_text(rt, try prop(rt, failure, "cmd"), "exit 3");
    const options = object.create_plain_object(rt);
    try set_prop(rt, options, "maxBuffer", number(1));
    _ = harness.call("exec", &.{ text(rt, "echo hello"), options, harness.recorder() });
    try harness.run_loop();
    const over = try object.get_property(rt, harness.log, object.index_key(6));
    try expect_text(rt, try prop(rt, over, "code"), "ERR_CHILD_PROCESS_STDIO_MAXBUFFER");
    const cut = try object.get_property(rt, harness.log, object.index_key(7));
    try expect_text(rt, cut, "h");
}

test "exec and execFile carry the promisify custom function" {
    //
    // Both hold a Symbol(nodejs.util.promisify.custom) function of their
    // own name and length, and the exec one resolves with stdout and
    // stderr.
    //
    if (builtin.os.tag == .windows) {
        return;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const key = try node_shared.call_method(rt, symbol_global, "for", &.{
        text(rt, "nodejs.util.promisify.custom"),
    });
    for ([_][]const u8{ "exec", "execFile" }) |name| {
        const held = harness.export_named(name);
        const custom = try object.get_property(rt, held, key);
        try testing.expect(object.is_callable(custom));
        try expect_text(rt, try prop(rt, custom, "name"), name);
    }
    const custom = try object.get_property(rt, harness.export_named("exec"), key);
    const promised = try function.call(rt, custom, undefined_value, &.{
        text(rt, "echo promised"),
    });
    const then = try prop(rt, promised, "then");
    _ = try function.call(rt, then, promised, &.{harness.recorder()});
    try harness.run_loop();
    const result = try object.get_property(rt, harness.log, object.index_key(0));
    const stdout = try prop(rt, result, "stdout");
    try testing.expect(string.length_of(stdout) >= 8);
    try expect_text(rt, try prop(rt, result, "stderr"), "");
}

test "kill, timeout and abort end a child" {
    //
    // kill sends SIGTERM and sets killed, a synchronous timeout gives
    // ETIMEDOUT, and an aborted signal gives an AbortError to the exec
    // callback.
    //
    if (builtin.os.tag == .windows) {
        return;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const args = try array_of(rt, &.{text(rt, "5")});
    const spawned = harness.call("spawn", &.{ text(rt, "sleep"), args });
    try testing.expect(spawned == .value);
    const child = spawned.value;
    const kill = try prop(rt, child, "kill");
    const bad = test_runtime.outcome_of(
        rt,
        function.call(rt, kill, child, &.{text(rt, "SIGXXX")}),
    );
    try expect_thrown_code(rt, bad, "ERR_UNKNOWN_SIGNAL");
    const sent = try function.call(rt, kill, child, &.{text(rt, "SIGTERM")});
    try testing.expectEqual(true_value, sent);
    try testing.expectEqual(true_value, try prop(rt, child, "killed"));
    const on = try prop(rt, child, "on");
    _ = try function.call(rt, on, child, &.{ text(rt, "exit"), harness.recorder() });
    try harness.run_loop();
    try expect_text(rt, try prop(rt, child, "signalCode"), "SIGTERM");
    const options = object.create_plain_object(rt);
    try set_prop(rt, options, "timeout", number(50));
    try set_prop(rt, options, "encoding", text(rt, "utf8"));
    const timed = harness.call("spawnSync", &.{ text(rt, "sleep"), args, options });
    try testing.expect(timed == .value);
    const failure = try prop(rt, timed.value, "error");
    try expect_text(rt, try prop(rt, failure, "code"), "ETIMEDOUT");
    try expect_text(rt, try prop(rt, timed.value, "signal"), "SIGTERM");
    const controller_global = try node_shared.read_global(rt, "AbortController");
    const controller = try function.construct(rt, controller_global, &.{}, controller_global);
    const abort = try prop(rt, controller, "abort");
    _ = try function.call(rt, abort, controller, &.{});
    const signal = try prop(rt, controller, "signal");
    const exec_options = object.create_plain_object(rt);
    try set_prop(rt, exec_options, "signal", signal);
    _ = harness.call("exec", &.{
        text(rt, "sleep 5"),
        exec_options,
        harness.recorder(),
    });
    try harness.run_loop();
    const abort_error = try object.get_property(rt, harness.log, object.index_key(2));
    try expect_text(rt, try prop(rt, abort_error, "name"), "AbortError");
    try expect_text(rt, try prop(rt, abort_error, "code"), "ABORT_ERR");
}

test "fork gives an IPC channel with send and disconnect" {
    //
    // fork with execPath naming echo and silent gives connected true,
    // own send and disconnect functions of node's lengths, and
    // disconnect closes the channel.
    //
    if (builtin.os.tag == .windows) {
        return;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const options = object.create_plain_object(rt);
    try set_prop(rt, options, "execPath", text(rt, "/bin/echo"));
    try set_prop(rt, options, "silent", true_value);
    const outcome = harness.call("fork", &.{ text(rt, "module.js"), options });
    try testing.expect(outcome == .value);
    const child = outcome.value;
    try testing.expectEqual(true_value, try prop(rt, child, "connected"));
    const send = try prop(rt, child, "send");
    try testing.expect(object.is_callable(send));
    try expect_number(try prop(rt, send, "length"), 4);
    const disconnect = try prop(rt, child, "disconnect");
    try expect_number(try prop(rt, disconnect, "length"), 0);
    const on = try prop(rt, child, "on");
    _ = try function.call(rt, on, child, &.{ text(rt, "disconnect"), harness.recorder() });
    _ = try function.call(rt, disconnect, child, &.{});
    try testing.expectEqual(false_value, try prop(rt, child, "connected"));
    try harness.run_loop();
    try expect_number(try prop(rt, child, "exitCode"), 0);
}

test "stdio, env, cwd and input options" {
    //
    // Ignored stdio gives null output, env reaches the child, a missing
    // cwd gives the spawn error, and synchronous input reaches cat.
    //
    if (builtin.os.tag == .windows) {
        return;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const ignored = object.create_plain_object(rt);
    try set_prop(rt, ignored, "stdio", text(rt, "ignore"));
    const quiet = harness.call("spawnSync", &.{
        text(rt, "echo"),
        try array_of(rt, &.{}),
        ignored,
    });
    try testing.expect(quiet == .value);
    try testing.expectEqual(null_value, try prop(rt, quiet.value, "stdout"));
    const env = object.create_plain_object(rt);
    try set_prop(rt, env, "JSN_CHILD_VALUE", text(rt, "given"));
    const env_options = object.create_plain_object(rt);
    try set_prop(rt, env_options, "env", env);
    try set_prop(rt, env_options, "encoding", text(rt, "utf8"));
    const shown = harness.call("execSync", &.{
        text(rt, "echo $JSN_CHILD_VALUE"),
        env_options,
    });
    try testing.expect(shown == .value);
    try expect_text(rt, shown.value, "given\n");
    const cwd_options = object.create_plain_object(rt);
    try set_prop(rt, cwd_options, "cwd", text(rt, "/definitely-not-a-directory-xyz"));
    const missing = harness.call("spawnSync", &.{
        text(rt, "echo"),
        try array_of(rt, &.{}),
        cwd_options,
    });
    try testing.expect(missing == .value);
    const failure = try prop(rt, missing.value, "error");
    try expect_text(rt, try prop(rt, failure, "code"), "ENOENT");
    const input_options = object.create_plain_object(rt);
    try set_prop(rt, input_options, "input", text(rt, "through"));
    try set_prop(rt, input_options, "encoding", text(rt, "utf8"));
    const echoed = harness.call("spawnSync", &.{
        text(rt, "cat"),
        try array_of(rt, &.{}),
        input_options,
    });
    try testing.expect(echoed == .value);
    try expect_text(rt, try prop(rt, echoed.value, "stdout"), "through");
}

//
// Checks the module helpers directly: signal number and name reading in
// both directions, shell quoting of each kind of argument, errno names,
// clean text reading, text bytes, coded errors and the default shell.
//
test "module helpers cover signals quoting errno and text" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const signal_cases = [_]struct { name: []const u8, number: u32 }{
        .{ .name = "SIGHUP", .number = 1 },
        .{ .name = "SIGINT", .number = 2 },
        .{ .name = "SIGQUIT", .number = 3 },
        .{ .name = "SIGILL", .number = 4 },
        .{ .name = "SIGABRT", .number = 6 },
        .{ .name = "SIGFPE", .number = 8 },
        .{ .name = "SIGKILL", .number = 9 },
        .{ .name = "SIGSEGV", .number = 11 },
        .{ .name = "SIGPIPE", .number = 13 },
        .{ .name = "SIGALRM", .number = 14 },
        .{ .name = "SIGTERM", .number = 15 },
    };
    for (signal_cases) |case| {
        try testing.expectEqual(
            @as(?u32, case.number),
            child_process.signal_number(rt, case.name),
        );
        try testing.expectEqualStrings(
            case.name,
            child_process.signal_name(rt, case.number).?,
        );
    }
    try testing.expectEqual(
        @as(?u32, null),
        child_process.signal_number(rt, "SIGXXX"),
    );
    try testing.expectEqual(
        @as(?u32, null),
        child_process.signal_number(rt, "sigterm"),
    );
    try testing.expectEqual(
        @as(?u32, null),
        child_process.signal_number(rt, "TERM"),
    );
    try testing.expectEqual(
        @as(?[]const u8, null),
        child_process.signal_name(rt, 999),
    );
    const quote_cases = [_][2][]const u8{
        .{ "echo", "echo" },
        .{ "a-b_c.txt", "a-b_c.txt" },
        .{ "/usr/bin/echo", "/usr/bin/echo" },
        .{ "a:b=c,d", "a:b=c,d" },
        .{ "", "''" },
        .{ "a b", "'a b'" },
        .{ "a;b", "'a;b'" },
        .{ "a|b", "'a|b'" },
        .{ "a$b", "'a$b'" },
        .{ "a\"b", "'a\"b'" },
        .{ "it's", "'it'\\''s'" },
        .{ "'", "''\\'''" },
        .{ "a\\b", "'a\\b'" },
        .{ "*", "'*'" },
        .{ "~", "'~'" },
    };
    for (quote_cases) |case| {
        var command: std.ArrayList(u8) = .empty;
        defer command.deinit(runtime_state.system_allocator(rt));
        child_process.append_shell_quoted(rt, &command, case[0]);
        try testing.expectEqualStrings(case[1], command.items);
    }
    var prefixed: std.ArrayList(u8) = .empty;
    defer prefixed.deinit(runtime_state.system_allocator(rt));
    try prefixed.appendSlice(runtime_state.system_allocator(rt), "echo ");
    child_process.append_shell_quoted(rt, &prefixed, "a b");
    try testing.expectEqualStrings("echo 'a b'", prefixed.items);
    try testing.expectEqualStrings("ENOENT", child_process.errno_name(rt, 2));
    try testing.expectEqualStrings("EACCES", child_process.errno_name(rt, 13));
    try testing.expectEqualStrings("EINVAL", child_process.errno_name(rt, 22));
    try testing.expectEqualStrings("UNKNOWN", child_process.errno_name(rt, 9999));
    try testing.expect(child_process.is_clean_text(rt, text(rt, "echo")));
    try testing.expect(child_process.is_clean_text(rt, text(rt, "")));
    try testing.expect(!child_process.is_clean_text(rt, text(rt, "a\x00b")));
    try testing.expect(!child_process.is_clean_text(rt, number(1)));
    try testing.expect(!child_process.is_clean_text(rt, undefined_value));
    try testing.expect(!child_process.is_clean_text(rt, null_value));
    var bytes = try child_process.text_bytes(rt, text(rt, "hello"));
    defer bytes.deinit(runtime_state.system_allocator(rt));
    try testing.expectEqualStrings("hello", bytes.items);
    var empty_bytes = try child_process.text_bytes(rt, text(rt, ""));
    defer empty_bytes.deinit(runtime_state.system_allocator(rt));
    try testing.expectEqual(@as(usize, 0), empty_bytes.items.len);
    const coded = try child_process.make_coded_error(
        rt,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "bad value",
    );
    try expect_text(rt, try prop(rt, coded, "code"), "ERR_INVALID_ARG_VALUE");
    try expect_text(rt, try prop(rt, coded, "message"), "bad value");
    try expect_text(rt, try prop(rt, coded, "name"), "TypeError");
    const uncoded = try child_process.make_coded_error(rt, "Error", "", "failed");
    try testing.expectEqual(undefined_value, try prop(rt, uncoded, "code"));
    try expect_text(rt, try prop(rt, uncoded, "message"), "failed");
    try testing.expect(child_process.default_shell(rt).len > 0);
    try testing.expectEqual(
        @as(?[]const []const u8, null),
        child_process.environment_items(null),
    );
    var pairs: std.ArrayList([]const u8) = .empty;
    defer pairs.deinit(std.testing.allocator);
    try pairs.append(std.testing.allocator, "A=1");
    try pairs.append(std.testing.allocator, "B=2");
    const items = child_process.environment_items(pairs).?;
    try testing.expectEqual(@as(usize, 2), items.len);
    try testing.expectEqualStrings("A=1", items[0]);
    try testing.expectEqualStrings("B=2", items[1]);
    const held_record = child_process.make_record(rt);
    child_process.set_field(rt, held_record, "name", text(rt, "held"));
    child_process.set_field_number(rt, held_record, "count", 3);
    child_process.set_field_bool(rt, held_record, "ready", true);
    try expect_text(rt, child_process.field(rt, held_record, "name"), "held");
    try testing.expectEqual(@as(f64, 3), child_process.field_number(rt, held_record, "count"));
    try testing.expect(child_process.field_bool(rt, held_record, "ready"));
    child_process.set_field_bool(rt, held_record, "ready", false);
    try testing.expect(!child_process.field_bool(rt, held_record, "ready"));
    try testing.expectEqual(undefined_value, child_process.field(rt, held_record, "missing"));
}

//
// Checks spawnSync and execSync variants: encodings, argument quoting
// through a shell, stderr and exit status, stdio forms, input, a timeout
// with its error, and validation errors for the sync forms.
//
test "sync forms cover encodings quoting stdio and timeout" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const utf8_options = object.create_plain_object(rt);
    try set_prop(rt, utf8_options, "encoding", text(rt, "utf8"));
    const echoed = harness.call("spawnSync", &.{
        text(rt, "echo"),
        try array_of(rt, &.{ text(rt, "hello"), text(rt, "world") }),
        utf8_options,
    });
    try testing.expect(echoed == .value);
    try expect_text(rt, try prop(rt, echoed.value, "stdout"), "hello world\n");
    try expect_text(rt, try prop(rt, echoed.value, "stderr"), "");
    try expect_number(try prop(rt, echoed.value, "status"), 0);
    const hex_options = object.create_plain_object(rt);
    try set_prop(rt, hex_options, "encoding", text(rt, "hex"));
    const hexed = harness.call("spawnSync", &.{
        text(rt, "echo"),
        try array_of(rt, &.{text(rt, "hi")}),
        hex_options,
    });
    try testing.expect(hexed == .value);
    try expect_text(rt, try prop(rt, hexed.value, "stdout"), "68690a");
    const base64_options = object.create_plain_object(rt);
    try set_prop(rt, base64_options, "encoding", text(rt, "base64"));
    const based = harness.call("spawnSync", &.{
        text(rt, "echo"),
        try array_of(rt, &.{text(rt, "hi")}),
        base64_options,
    });
    try testing.expect(based == .value);
    try expect_text(rt, try prop(rt, based.value, "stdout"), "aGkK");
    const buffered = harness.call("spawnSync", &.{
        text(rt, "echo"),
        try array_of(rt, &.{text(rt, "hi")}),
    });
    try testing.expect(buffered == .value);
    const stdout_buffer = try prop(rt, buffered.value, "stdout");
    try testing.expect(value_module.is_object(stdout_buffer));
    try expect_number(try prop(rt, stdout_buffer, "length"), 3);
    const shell_options = object.create_plain_object(rt);
    try set_prop(rt, shell_options, "shell", true_value);
    try set_prop(rt, shell_options, "encoding", text(rt, "utf8"));
    const quoted = harness.call("spawnSync", &.{
        text(rt, "echo"),
        try array_of(rt, &.{ text(rt, "a b"), text(rt, "it's"), text(rt, "$HOME") }),
        shell_options,
    });
    try testing.expect(quoted == .value);
    // On Windows the shell is cmd.exe, which node hands the joined command line unquoted, and
    // its echo ends the line with a carriage return.
    const quoted_expected = if (builtin.os.tag == .windows)
        "a b it's $HOME\r\n"
    else
        "a b it's $HOME\n";
    try expect_text(rt, try prop(rt, quoted.value, "stdout"), quoted_expected);
    const failing = harness.call("spawnSync", &.{
        text(rt, "sh"),
        try array_of(rt, &.{ text(rt, "-c"), text(rt, "echo out; echo err >&2; exit 3") }),
        utf8_options,
    });
    try testing.expect(failing == .value);
    try expect_number(try prop(rt, failing.value, "status"), 3);
    try expect_text(rt, try prop(rt, failing.value, "stdout"), "out\n");
    try expect_text(rt, try prop(rt, failing.value, "stderr"), "err\n");
    try testing.expectEqual(null_value, try prop(rt, failing.value, "signal"));
    const inherit_options = object.create_plain_object(rt);
    try set_prop(rt, inherit_options, "stdio", text(rt, "inherit"));
    const inherited = harness.call("spawnSync", &.{
        text(rt, "true"),
        try array_of(rt, &.{}),
        inherit_options,
    });
    try testing.expect(inherited == .value);
    try expect_number(try prop(rt, inherited.value, "status"), 0);
    try testing.expectEqual(null_value, try prop(rt, inherited.value, "stdout"));
    const stdio_options = object.create_plain_object(rt);
    try set_prop(
        rt,
        stdio_options,
        "stdio",
        try array_of(rt, &.{ text(rt, "pipe"), text(rt, "pipe"), text(rt, "ignore") }),
    );
    try set_prop(rt, stdio_options, "encoding", text(rt, "utf8"));
    try set_prop(rt, stdio_options, "input", text(rt, "through"));
    const piped = harness.call("spawnSync", &.{
        text(rt, "cat"),
        try array_of(rt, &.{}),
        stdio_options,
    });
    try testing.expect(piped == .value);
    try expect_text(rt, try prop(rt, piped.value, "stdout"), "through");
    try testing.expectEqual(null_value, try prop(rt, piped.value, "stderr"));
    const timeout_options = object.create_plain_object(rt);
    try set_prop(rt, timeout_options, "timeout", number(50));
    try set_prop(rt, timeout_options, "killSignal", text(rt, "SIGTERM"));
    try set_prop(rt, timeout_options, "encoding", text(rt, "utf8"));
    const timed = harness.call("spawnSync", &.{
        text(rt, "sleep"),
        try array_of(rt, &.{text(rt, "5")}),
        timeout_options,
    });
    try testing.expect(timed == .value);
    try testing.expectEqual(null_value, try prop(rt, timed.value, "status"));
    try expect_text(rt, try prop(rt, timed.value, "signal"), "SIGTERM");
    const timeout_error = try prop(rt, timed.value, "error");
    try expect_text(rt, try prop(rt, timeout_error, "code"), "ETIMEDOUT");
    // The exec forms run a POSIX shell's command lines, so on Windows they name sh rather than
    // node's default cmd.exe.
    const exec_options = object.create_plain_object(rt);
    try set_prop(rt, exec_options, "encoding", text(rt, "utf8"));
    if (builtin.os.tag == .windows) {
        try set_prop(rt, exec_options, "shell", text(rt, "sh"));
    }
    const exec_out = harness.call("execSync", &.{
        text(rt, "printf 'no newline'"),
        exec_options,
    });
    try testing.expect(exec_out == .value);
    try expect_text(rt, exec_out.value, "no newline");
    // stdio set to pipe keeps the child's "err" off the test's own standard error, where
    // execSync with no stdio option writes it, as node's does, and where the build runner
    // takes it for a failure.
    try set_prop(rt, exec_options, "stdio", text(rt, "pipe"));
    const exec_failed = harness.call("execSync", &.{
        text(rt, "echo out; echo err >&2; exit 4"),
        exec_options,
    });
    try testing.expect(exec_failed == .thrown);
    try expect_number(try prop(rt, exec_failed.thrown, "status"), 4);
    try expect_text(rt, try prop(rt, exec_failed.thrown, "stdout"), "out\n");
    try expect_text(rt, try prop(rt, exec_failed.thrown, "stderr"), "err\n");
    const file_failed = harness.call("execFileSync", &.{
        text(rt, "definitely-not-a-command-xyz"),
        try array_of(rt, &.{}),
        utf8_options,
    });
    try testing.expect(file_failed == .thrown);
    try expect_text(rt, try prop(rt, file_failed.thrown, "code"), "ENOENT");
    const bad_cases = [_]struct { name: []const u8, value: Value, code: []const u8 }{
        .{ .name = "timeout", .value = number(-1), .code = "ERR_OUT_OF_RANGE" },
        .{ .name = "killSignal", .value = text(rt, "SIGXXX"), .code = "ERR_UNKNOWN_SIGNAL" },
        .{ .name = "killSignal", .value = number(999), .code = "ERR_UNKNOWN_SIGNAL" },
        .{ .name = "encoding", .value = text(rt, "bogus"), .code = "ERR_UNKNOWN_ENCODING" },
        .{ .name = "stdio", .value = text(rt, "bogus"), .code = "ERR_INVALID_ARG_VALUE" },
        .{ .name = "cwd", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "shell", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "detached", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "uid", .value = number(2147483648), .code = "ERR_OUT_OF_RANGE" },
        .{ .name = "gid", .value = number(1.5), .code = "ERR_OUT_OF_RANGE" },
        .{ .name = "maxBuffer", .value = number(-1), .code = "ERR_OUT_OF_RANGE" },
        .{ .name = "input", .value = number(1), .code = "ERR_INVALID_ARG_TYPE" },
    };
    for (bad_cases) |case| {
        const options = object.create_plain_object(rt);
        try set_prop(rt, options, case.name, case.value);
        const outcome = harness.call("spawnSync", &.{
            text(rt, "echo"),
            try array_of(rt, &.{}),
            options,
        });
        try expect_thrown_code(rt, outcome, case.code);
    }
    try expect_thrown_code(
        rt,
        harness.call("spawnSync", &.{number(123)}),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_thrown_code(
        rt,
        harness.call("spawnSync", &.{text(rt, "")}),
        "ERR_INVALID_ARG_VALUE",
    );
    try expect_thrown_code(
        rt,
        harness.call("execSync", &.{number(123)}),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_thrown_code(
        rt,
        harness.call("execFileSync", &.{ text(rt, "echo"), text(rt, "x") }),
        "ERR_INVALID_ARG_TYPE",
    );
}

test "cwd and fork's modulePath go through getValidatedPath" {
    //
    // A null cwd is no cwd. A file URL cwd becomes its path, and fileURLToPath's own error
    // is thrown for a URL that is not a file URL. A Uint8Array cwd is taken as its bytes, a
    // view of another kind is ERR_INVALID_ARG_TYPE, and a null byte in a string or a
    // Uint8Array is ERR_INVALID_ARG_VALUE with node's message. fork checks modulePath first,
    // so a bad modulePath is reported before bad args, and null args are no args.
    //
    if (builtin.os.tag == .windows) {
        return;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const url_class = try node_shared.read_global(rt, "URL");
    const buffer_class = try node_shared.read_global(rt, "Buffer");
    const from = try prop(rt, buffer_class, "from");
    const uint16_array = try node_shared.read_global(rt, "Uint16Array");
    const pwd_options = object.create_plain_object(rt);
    try set_prop(rt, pwd_options, "encoding", text(rt, "utf8"));
    try set_prop(rt, pwd_options, "cwd", value_module.null_value);
    const null_cwd = harness.call("execFileSync", &.{
        text(rt, "pwd"),
        try array_of(rt, &.{}),
        pwd_options,
    });
    try testing.expect(null_cwd == .value);
    const file_url = try function.construct(rt, url_class, &.{text(rt, "file:///")}, url_class);
    try set_prop(rt, pwd_options, "cwd", file_url);
    const url_cwd = harness.call("execFileSync", &.{
        text(rt, "pwd"),
        try array_of(rt, &.{}),
        pwd_options,
    });
    try testing.expect(url_cwd == .value);
    try expect_text(rt, url_cwd.value, "/\n");
    const bytes_cwd = try function.call(rt, from, buffer_class, &.{text(rt, "/")});
    try set_prop(rt, pwd_options, "cwd", bytes_cwd);
    const buffer_cwd = harness.call("execFileSync", &.{
        text(rt, "pwd"),
        try array_of(rt, &.{}),
        pwd_options,
    });
    try testing.expect(buffer_cwd == .value);
    try expect_text(rt, buffer_cwd.value, "/\n");
    const http_url = try function.construct(rt, url_class, &.{text(rt, "http://x/")}, url_class);
    const wide = try function.construct(rt, uint16_array, &.{number(2)}, uint16_array);
    const null_bytes = try function.call(rt, from, buffer_class, &.{text(rt, "a\x00b")});
    const cases = [_]struct { value: Value, code: []const u8 }{
        .{ .value = http_url, .code = "ERR_INVALID_URL_SCHEME" },
        .{ .value = wide, .code = "ERR_INVALID_ARG_TYPE" },
        .{ .value = null_bytes, .code = "ERR_INVALID_ARG_VALUE" },
        .{ .value = text(rt, "a\x00b"), .code = "ERR_INVALID_ARG_VALUE" },
    };
    for (cases) |case| {
        const options = object.create_plain_object(rt);
        try set_prop(rt, options, "cwd", case.value);
        const outcome = harness.call("spawnSync", &.{
            text(rt, "echo"),
            try array_of(rt, &.{}),
            options,
        });
        try expect_thrown_code(rt, outcome, case.code);
        if (std.mem.eql(u8, case.code, "ERR_INVALID_ARG_VALUE")) {
            const received = if (value_module.is_string(case.value))
                "'a\\x00b'"
            else
                "<Buffer 61 00 62>";
            var expected: [160]u8 = undefined;
            const message = try std.fmt.bufPrint(
                &expected,
                "The property 'options.cwd' must be a string, Uint8Array, or URL without " ++
                    "null bytes. Received {s}",
                .{received},
            );
            try expect_text(rt, try prop(rt, outcome.thrown, "message"), message);
        }
    }
    const bad_module = harness.call("fork", &.{ number(1), number(2) });
    try expect_thrown_code(rt, bad_module, "ERR_INVALID_ARG_TYPE");
    try expect_text(
        rt,
        try prop(rt, bad_module.thrown, "message"),
        "The \"modulePath\" argument must be of type string or an instance of Buffer or URL. " ++
            "Received type number (1)",
    );
    const bytes_module = try function.call(rt, from, buffer_class, &.{text(rt, "module.js")});
    const bad_args = harness.call("fork", &.{ bytes_module, number(2) });
    try expect_thrown_code(rt, bad_args, "ERR_INVALID_ARG_TYPE");
    try expect_text(
        rt,
        try prop(rt, bad_args.thrown, "message"),
        "The \"args\" argument must be an instance of Array. Received type number (2)",
    );
    const options = object.create_plain_object(rt);
    try set_prop(rt, options, "execPath", text(rt, "/bin/echo"));
    try set_prop(rt, options, "silent", true_value);
    const null_args = harness.call("fork", &.{ bytes_module, value_module.null_value, options });
    try testing.expect(null_args == .value);
    const disconnect = try prop(rt, null_args.value, "disconnect");
    _ = try function.call(rt, disconnect, null_args.value, &.{});
    try harness.run_loop();
}
