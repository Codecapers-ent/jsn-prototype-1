//
// Tests node-globals-process.zig: the process facts and features, exit code validation,
// the tick queue and a stream's write, against a full runtime. The EventEmitter and
// error values a test runtime gives stand in for the module's dependencies where the
// process object itself is not made.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const process_module = @import("node-globals-process.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Makes the module state the way make_module_state does, with the runtime's TypeError
// standing in for node's validators and error constructors, and returns it.
//
fn make_state(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "exitCode", value_module.undefined_value);
    node_shared.state_set(rt, state, "exiting", value_module.false_value);
    node_shared.state_set(rt, state, "tickQueue", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "signalInstalled", object.create_plain_object(rt));
    node_shared.state_set(rt, state, "finalizationCallbacks", node_shared.make_array(rt));
    const before_exit = node_shared.make_array(rt);
    node_shared.state_set(rt, state, "finalizationBeforeExitCallbacks", before_exit);
    node_shared.state_set(rt, state, "sourceMapsEnabled", value_module.false_value);
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    const names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE",  "ERR_INVALID_ARG_VALUE", "ERR_OUT_OF_RANGE",
        "ERR_UNKNOWN_ENCODING",  "validateFunction",      "validateInteger",
        "validateNumber",        "validateString",        "EventEmitter",
        "writeWarning",
    };
    for (names) |name| {
        node_shared.state_set(rt, state, name, type_error);
    }
    return state;
}

test "features object is frozen with node's flags in order" {
    //
    // The features object holds ipv6 true and inspector false, has no prototype, and
    // refuses a new property.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const features = try process_module.make_features(rt);
    try testing.expectEqual(value_module.true_value, try property(rt, features, "ipv6"));
    try testing.expectEqual(value_module.false_value, try property(rt, features, "inspector"));
    const prototype = try object.get_prototype_of(rt, features);
    try testing.expectEqual(value_module.null_value, prototype);
    const extensible = try object.is_extensible(rt, features);
    try testing.expect(!extensible);
}

test "final_code and validate_exit_code" {
    //
    // With no exit code the fallback is given, a set code is given as a 32-bit integer,
    // and undefined, null and a numeric string validate.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    try testing.expectEqual(@as(f64, 3), try process_module.final_code(rt, state, 3));
    try process_module.validate_exit_code(rt, state, value_module.undefined_value);
    try process_module.validate_exit_code(rt, state, value_module.null_value);
    const text = string.string_from_latin1(rt, "5");
    try process_module.validate_exit_code(rt, state, text);
    try node_shared.set_property(rt, state, "exitCode", text);
    try testing.expectEqual(@as(f64, 5), try process_module.final_code(rt, state, 0));
}

test "nextTick queues callbacks and run_ticks runs them in order" {
    //
    // A queued callback runs when the tick hook runs, with its arguments, and run_ticks
    // returns false when the queue is empty.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const process = object.create_plain_object(rt);
    node_shared.state_set(rt, state, "process", process);
    const next_tick = node_shared.make_plain_function(
        rt,
        process_module.process_next_tick,
        "nextTick",
        1,
        state,
    );
    const run_ticks = node_shared.make_plain_function(
        rt,
        process_module.run_ticks,
        "runTicks",
        0,
        state,
    );
    const empty = try function.call(rt, run_ticks, value_module.undefined_value, &.{});
    try testing.expectEqual(value_module.false_value, empty);
    const seen = node_shared.make_array(rt);
    const callback = node_shared.make_plain_function(rt, record_tick, "record", 1, state);
    define.slots_of(callback)[1] = seen;
    _ = try function.call(
        rt,
        next_tick,
        process,
        &.{ callback, value_module.from_number(4) },
    );
    const ran = try function.call(rt, run_ticks, value_module.undefined_value, &.{});
    try testing.expectEqual(value_module.true_value, ran);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, seen));
    try testing.expectEqual(@as(f64, 4), value_module.to_number_unchecked(
        try node_shared.array_at(rt, seen, 0),
    ));
}

//
// Records its first argument in the array in its second slot, for the tick queue test.
//
fn record_tick(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const seen = define.slots_of(call.callee)[1];
    _ = try node_shared.array_push(rt, seen, define.argument(call, 0));
    return value_module.undefined_value;
}

test "hrtime pair and memory usage object" {
    //
    // hrtime gives a pair of numbers and memoryUsage an object with rss and the zero
    // external figures.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const hrtime = node_shared.make_plain_function(
        rt,
        process_module.process_hrtime,
        "hrtime",
        0,
        state,
    );
    const pair = try function.call(rt, hrtime, value_module.undefined_value, &.{});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, pair));
    const memory_usage = node_shared.make_plain_function(
        rt,
        process_module.process_memory_usage,
        "memoryUsage",
        0,
        state,
    );
    const usage = try function.call(rt, memory_usage, value_module.undefined_value, &.{});
    try testing.expect(value_module.is_number(try property(rt, usage, "rss")));
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(
        try property(rt, usage, "external"),
    ));
    const bigint = node_shared.make_plain_function(
        rt,
        process_module.hrtime_bigint,
        "bigint",
        0,
        state,
    );
    const stamp = try function.call(rt, bigint, value_module.undefined_value, &.{});
    try testing.expect(value_module.is_bigint(stamp));
}

//
// Calls a process function made with `state` and gives its outcome, for the tests
// of the methods that need no process object.
//
fn call_process(
    rt: *Runtime,
    state: Value,
    comptime body: define.NativeBody,
    arguments: []const Value,
) test_runtime.Outcome {
    const made = node_shared.make_plain_function(rt, body, "test", 1, state);
    return test_runtime.outcome_of(
        rt,
        function.call(rt, made, value_module.undefined_value, arguments),
    );
}

test "signal names and numbers agree with node:os" {
    //
    // SIGINT is 2 on every system jsn runs on, an unknown name has no number, the
    // name of a number is the first name for it, and error names come from the
    // errno table.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(@as(?u32, 2), process_module.signal_number_named(rt, "SIGINT"));
    try testing.expectEqual(@as(?u32, 15), process_module.signal_number_named(rt, "SIGTERM"));
    try testing.expectEqual(@as(?u32, null), process_module.signal_number_named(rt, "SIGFOO"));
    try testing.expectEqualStrings("SIGINT", process_module.signal_name_of(rt, 2));
    try testing.expectEqualStrings("", process_module.signal_name_of(rt, 999));
    try testing.expectEqualStrings("ENOENT", process_module.error_name_of(rt, 2));
    try testing.expectEqualStrings("ENOENT", process_module.error_name_of(rt, -2));
    try testing.expectEqualStrings("UNKNOWN", process_module.error_name_of(rt, 9999));
}

test "argv holds the executable path first" {
    //
    // The executable path is a string and argv[0] is it, with at least the one
    // entry, whatever arguments the test process was started with.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const exec_path = try process_module.executable_path_value(rt);
    try testing.expect(value_module.is_string(exec_path));
    const argv = try process_module.make_argv(rt, exec_path);
    try testing.expect(try node_shared.array_length(rt, argv) >= 1);
    try testing.expectEqual(exec_path, try node_shared.array_at(rt, argv, 0));
    const argv0 = try process_module.argument_zero_value(rt, exec_path);
    try testing.expect(value_module.is_string(argv0));
}

test "env reads, writes and deletes through the proxy traps" {
    //
    // A variable set through the proxy reads back converted to text, is listed in
    // the own keys with a writable enumerable configurable descriptor, and is
    // gone after delete. An empty name is left unset and a symbol key throws on
    // a write and reads as undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const environment = try process_module.make_environment(rt, state);
    const key = object.key_from_string(rt, node_shared.text_value(rt, "JSN_TEST_ENV"));
    try object.set_property(rt, environment, key, value_module.from_number(42));
    const read = try object.get_property(rt, environment, key);
    try testing.expect(string.equals_latin1(rt, read, "42"));
    try testing.expect(try object.has_property(rt, environment, key));
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, environment, key, &descriptor));
    try testing.expect(string.equals_latin1(rt, descriptor.value, "42"));
    const keys = try object.own_property_keys(rt, environment);
    var listed = false;
    for (object.keys_of(keys)) |candidate| {
        if (candidate == key) {
            listed = true;
        }
    }
    try testing.expect(listed);
    try testing.expect(try object.delete(rt, environment, key));
    const gone = try object.get_property(rt, environment, key);
    try testing.expectEqual(value_module.undefined_value, gone);
    const empty_key = object.key_from_string(rt, node_shared.text_value(rt, ""));
    try object.set_property(rt, environment, empty_key, node_shared.text_value(rt, "x"));
    const empty = try object.get_property(rt, environment, empty_key);
    try testing.expectEqual(value_module.undefined_value, empty);
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const symbol = try function.call(
        rt,
        symbol_constructor,
        value_module.undefined_value,
        &.{node_shared.text_value(rt, "x")},
    );
    const symbol_read = try object.get(rt, environment, symbol, environment);
    try testing.expectEqual(value_module.undefined_value, symbol_read);
    const set_outcome = object.set(
        rt,
        environment,
        symbol,
        node_shared.text_value(rt, "y"),
        environment,
    );
    try testing.expectError(error.Thrown, set_outcome);
    rt.pending_exception = value_module.undefined_value;
}

test "cpuUsage, resourceUsage, kill, chdir and umask" {
    //
    // The usage readings hold node's fields as numbers, a previous cpu reading
    // is validated, kill with signal 0 to this process group gives true and a
    // bad signal or pid throws, chdir to "." works and to a missing directory
    // throws ENOENT with its dest, and umask takes an octal string.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const cpu = call_process(rt, state, process_module.process_cpu_usage, &.{}).value;
    try testing.expect(value_module.is_number(try property(rt, cpu, "user")));
    try testing.expect(value_module.is_number(try property(rt, cpu, "system")));
    const bad_previous = object.create_plain_object(rt);
    node_shared.define_data(rt, bad_previous, "user", node_shared.text_value(rt, "x"), 7);
    node_shared.define_data(rt, bad_previous, "system", value_module.from_number(0), 7);
    const bad = call_process(rt, state, process_module.process_cpu_usage, &.{bad_previous});
    try test_runtime.expect_thrown(rt, bad, "TypeError");
    const usage = call_process(rt, state, process_module.process_resource_usage, &.{}).value;
    try testing.expect(value_module.is_number(try property(rt, usage, "userCPUTime")));
    try testing.expect(value_module.is_number(try property(rt, usage, "maxRSS")));
    try testing.expect(value_module.is_number(
        try property(rt, usage, "involuntaryContextSwitches"),
    ));
    const killed = call_process(rt, state, process_module.process_kill, &.{
        value_module.from_number(0),
        value_module.from_number(0),
    });
    try testing.expectEqual(value_module.true_value, killed.value);
    const bad_signal = call_process(rt, state, process_module.process_kill, &.{
        value_module.from_number(0),
        node_shared.text_value(rt, "SIGFOO"),
    });
    try test_runtime.expect_thrown(rt, bad_signal, "TypeError");
    const bad_pid = call_process(rt, state, process_module.process_kill, &.{
        node_shared.text_value(rt, "x"),
    });
    try test_runtime.expect_thrown(rt, bad_pid, "TypeError");
    const dot = call_process(rt, state, process_module.process_chdir, &.{
        node_shared.text_value(rt, "."),
    });
    try testing.expectEqual(value_module.undefined_value, dot.value);
    const missing = call_process(rt, state, process_module.process_chdir, &.{
        node_shared.text_value(rt, "no-such-directory-jsn"),
    });
    try test_runtime.expect_thrown(rt, missing, "Error");
    const code = try property(rt, missing.thrown, "code");
    try testing.expect(string.equals_latin1(rt, code, "ENOENT"));
    const dest = try property(rt, missing.thrown, "dest");
    try testing.expect(string.equals_latin1(rt, dest, "no-such-directory-jsn"));
    const previous = call_process(rt, state, process_module.process_umask, &.{
        node_shared.text_value(rt, "022"),
    }).value;
    try testing.expect(value_module.is_number(previous));
    const restored = call_process(rt, state, process_module.process_umask, &.{});
    try testing.expectEqual(@as(f64, 0o022), value_module.to_number_unchecked(restored.value));
    _ = call_process(rt, state, process_module.process_umask, &.{
        node_shared.text_value(rt, "077"),
    });
    _ = call_process(rt, state, process_module.process_umask, &.{previous});
    const bad_mask = call_process(rt, state, process_module.process_umask, &.{
        node_shared.text_value(rt, "xyz"),
    });
    try test_runtime.expect_thrown(rt, bad_mask, "TypeError");
}

test "finalization callbacks register, unregister and run" {
    //
    // A registered callback runs when the finalization callbacks run, an
    // unregistered one does not, and registering a non-object throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const seen = node_shared.make_array(rt);
    const callback = node_shared.make_plain_function(rt, record_tick, "record", 1, state);
    define.slots_of(callback)[1] = seen;
    const target = object.create_plain_object(rt);
    const register = node_shared.make_plain_function(
        rt,
        process_module.finalization_register,
        "register",
        2,
        state,
    );
    const unregister = try function.call(
        rt,
        register,
        value_module.undefined_value,
        &.{ target, callback },
    );
    try testing.expect(object.is_callable(unregister));
    const bad = test_runtime.outcome_of(rt, function.call(
        rt,
        register,
        value_module.undefined_value,
        &.{ value_module.from_number(42), callback },
    ));
    try test_runtime.expect_thrown(rt, bad, "TypeError");
    try process_module.run_finalization_callbacks(rt, state);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, seen));
    _ = try function.call(rt, register, value_module.undefined_value, &.{ target, callback });
    _ = try function.call(rt, unregister, value_module.undefined_value, &.{});
    const remove = node_shared.make_plain_function(
        rt,
        process_module.finalization_unregister,
        "unregister",
        1,
        state,
    );
    _ = try function.call(rt, remove, value_module.undefined_value, &.{target});
    try process_module.run_finalization_callbacks(rt, state);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, seen));
}

test "report gives its fields and validates its signal setting" {
    //
    // getReport holds node's fields in order with a header naming the process,
    // the settings hold node's defaults, and a bad signal name throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const report = try process_module.make_report(rt, state);
    node_shared.state_set(rt, state, "report", report);
    const signal = try property(rt, report, "signal");
    try testing.expect(string.equals_latin1(rt, signal, "SIGUSR2"));
    const get_report = try property(rt, report, "getReport");
    const made = try function.call(rt, get_report, report, &.{});
    const header = try property(rt, made, "header");
    try testing.expectEqual(
        @as(f64, 5),
        value_module.to_number_unchecked(try property(rt, header, "reportVersion")),
    );
    try testing.expect(value_module.is_object(try property(rt, made, "environmentVariables")));
    try testing.expect(value_module.is_object(try property(rt, made, "resourceUsage")));
    const bad = node_shared.set_property(
        rt,
        report,
        "signal",
        node_shared.text_value(rt, "SIGFOO"),
    );
    try testing.expectError(error.Thrown, bad);
    const thrown_code = try property(rt, rt.pending_exception, "code");
    try testing.expect(string.equals_latin1(rt, thrown_code, "ERR_UNKNOWN_SIGNAL"));
    rt.pending_exception = value_module.undefined_value;
    const write_report = try property(rt, report, "writeReport");
    const written = test_runtime.outcome_of(
        rt,
        function.call(rt, write_report, report, &.{}),
    );
    try test_runtime.expect_thrown(rt, written, "Error");
}

test "stdin facts, encoding validation and pause" {
    //
    // stdin has fd 0, is readable and not paused, takes a known encoding and
    // refuses an unknown one, and pause makes it paused. No read is started, so
    // the test never waits for input.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    node_shared.state_set(rt, state, "EventEmitter", try fake_event_emitter(rt, state));
    const stdin = try process_module.make_stdin(rt, state);
    try testing.expectEqual(
        @as(f64, 0),
        value_module.to_number_unchecked(try property(rt, stdin, "fd")),
    );
    try testing.expectEqual(value_module.true_value, try property(rt, stdin, "readable"));
    try testing.expectEqual(value_module.null_value, try property(rt, stdin, "readableFlowing"));
    const is_paused = try property(rt, stdin, "isPaused");
    const paused = try function.call(rt, is_paused, stdin, &.{});
    try testing.expectEqual(value_module.false_value, paused);
    const set_encoding = try property(rt, stdin, "setEncoding");
    _ = try function.call(
        rt,
        set_encoding,
        stdin,
        &.{node_shared.text_value(rt, "utf8")},
    );
    const bad = test_runtime.outcome_of(rt, function.call(
        rt,
        set_encoding,
        stdin,
        &.{node_shared.text_value(rt, "bogus-enc")},
    ));
    try test_runtime.expect_thrown(rt, bad, "TypeError");
    const pause = try property(rt, stdin, "pause");
    _ = try function.call(rt, pause, stdin, &.{});
    const now_paused = try function.call(rt, is_paused, stdin, &.{});
    try testing.expectEqual(value_module.true_value, now_paused);
    const destroy = try property(rt, stdin, "destroy");
    _ = try function.call(rt, destroy, stdin, &.{});
    try testing.expectEqual(value_module.true_value, try property(rt, stdin, "destroyed"));
}

//
// Makes an EventEmitter stand-in for the stdin test: a function whose prototype
// holds emit, on and listenerCount functions that do nothing and give false or 0,
// as the real EventEmitter's do where nothing listens.
//
fn fake_event_emitter(rt: *Runtime, state: Value) !Value {
    const constructor = node_shared.make_plain_function(rt, fake_emit, "EventEmitter", 0, state);
    const prototype = try property(rt, constructor, "prototype");
    const emit = node_shared.make_plain_function(rt, fake_emit, "emit", 1, state);
    node_shared.define_data(rt, prototype, "emit", emit, 7);
    const on = node_shared.make_plain_function(rt, fake_emit, "on", 2, state);
    node_shared.define_data(rt, prototype, "on", on, 7);
    const count = node_shared.make_plain_function(rt, fake_count, "listenerCount", 1, state);
    node_shared.define_data(rt, prototype, "listenerCount", count, 7);
    return constructor;
}

//
// The fake EventEmitter's emit and on: gives false, as emit does with no listener.
//
fn fake_emit(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.false_value;
}

//
// The fake EventEmitter's listenerCount: gives 0.
//
fn fake_count(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(0);
}
