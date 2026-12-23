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
const runtime = @import("../runtime.zig");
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
    // is validated, kill with signal 0 to this process group gives true away
    // from Windows and throws ESRCH on Windows, where pid 0 names no process,
    // and a bad signal or pid throws, chdir to "." works and to a missing
    // directory throws ENOENT with its dest, and umask takes an octal string.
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
    if (rt.platform.os == .windows) {
        try test_runtime.expect_thrown(rt, killed, "Error");
        const kill_code = try property(rt, killed.thrown, "code");
        try testing.expect(string.equals_latin1(rt, kill_code, "ESRCH"));
    } else {
        try testing.expectEqual(value_module.true_value, killed.value);
    }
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
}

test "report numbers are written as C++'s ostream writes them" {
    //
    // An integer is its digits, and a fraction has six significant digits, in the
    // exponent form %g uses past its range, as node's JSONWriter writes them.
    //
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("5", process_module.format_report_number(5, &buffer));
    try testing.expectEqualStrings("-12", process_module.format_report_number(-12, &buffer));
    try testing.expectEqualStrings("2.5", process_module.format_report_number(2.5, &buffer));
    try testing.expectEqualStrings("0.0403162", process_module.format_report_number(0.04031623, &buffer));
    try testing.expectEqualStrings("1.23457e+06", process_module.format_report_number(1234567.5, &buffer));
    try testing.expectEqualStrings("1.234e-05", process_module.format_report_number(0.00001234, &buffer));
    try testing.expectEqualStrings("nan", process_module.format_report_number(std.math.nan(f64), &buffer));
    try testing.expectEqualStrings("-inf", process_module.format_report_number(-std.math.inf(f64), &buffer));
}

test "writeReport writes node's report file and validates its arguments" {
    //
    // writeReport writes the report as node's JSONWriter does, starting on a new line,
    // into report.directory, compact when report.compact is set, gives "" for a file
    // it cannot open, and throws node's errors for a bad file or error argument.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const fs = modules.export_of("node:fs", "default");
    const report = try mod_prop(rt, process, "report");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [256]u8 = undefined;
    const directory = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}", .{temporary.sub_path});
    try object.set_property(rt, report, define.key_of(rt, "directory"), mod_text(rt, directory));
    // Leaving the environment out keeps the test quick; getReport's test reads it.
    try object.set_property(rt, report, define.key_of(rt, "excludeEnv"), value_module.true_value);
    const written = mod_call(rt, report, "writeReport", &.{mod_text(rt, "pretty.json")});
    try testing.expect(written == .value);
    try mod_expect_text(rt, written.value, "pretty.json");
    var file_buffer: [300]u8 = undefined;
    const pretty_path = try std.fmt.bufPrint(&file_buffer, "{s}/pretty.json", .{directory});
    const pretty = mod_call(rt, fs, "readFileSync", &.{ mod_text(rt, pretty_path), mod_text(rt, "utf8") });
    try testing.expect(pretty == .value);
    var pretty_bytes = try process_module.text_bytes(rt, pretty.value);
    defer pretty_bytes.deinit(runtime_state.system_allocator(rt));
    try testing.expect(std.mem.startsWith(u8, pretty_bytes.items, "\n{\n  \"header\": {\n    \"reportVersion\": 5,"));
    try testing.expect(std.mem.indexOf(u8, pretty_bytes.items, "\"trigger\": \"API\"") != null);
    try testing.expect(std.mem.indexOf(u8, pretty_bytes.items, "\"nativeStack\": [\n  ],") != null);
    try testing.expect(std.mem.endsWith(u8, pretty_bytes.items, "\n}\n"));
    try object.set_property(rt, report, define.key_of(rt, "compact"), value_module.true_value);
    const compact = mod_call(rt, report, "writeReport", &.{ mod_text(rt, "compact.json"), object.create_plain_object(rt) });
    try testing.expect(compact == .value);
    const compact_path = try std.fmt.bufPrint(&file_buffer, "{s}/compact.json", .{directory});
    const compact_text = mod_call(rt, fs, "readFileSync", &.{ mod_text(rt, compact_path), mod_text(rt, "utf8") });
    try testing.expect(compact_text == .value);
    var compact_bytes = try process_module.text_bytes(rt, compact_text.value);
    defer compact_bytes.deinit(runtime_state.system_allocator(rt));
    try testing.expect(std.mem.startsWith(u8, compact_bytes.items, "{\"header\":{\"reportVersion\":5,"));
    try testing.expect(std.mem.endsWith(u8, compact_bytes.items, "]}\n"));
    var missing_buffer: [300]u8 = undefined;
    const missing_directory = try std.fmt.bufPrint(&missing_buffer, "{s}/missing", .{directory});
    try object.set_property(rt, report, define.key_of(rt, "directory"), mod_text(rt, missing_directory));
    const failed = mod_call(rt, report, "writeReport", &.{mod_text(rt, "lost.json")});
    try testing.expect(failed == .value);
    try mod_expect_text(rt, failed.value, "");
    try mod_expect_thrown(rt, mod_call(rt, report, "writeReport", &.{test_runtime.number(5)}), "TypeError", "ERR_INVALID_ARG_TYPE");
    try mod_expect_thrown(rt, mod_call(rt, report, "writeReport", &.{ mod_text(rt, "a"), test_runtime.number(5) }), "TypeError", "ERR_INVALID_ARG_TYPE");
    try mod_expect_thrown(rt, mod_call(rt, report, "writeReport", &.{ mod_text(rt, "a"), value_module.null_value }), "TypeError", "ERR_INVALID_ARG_TYPE");
    try mod_expect_thrown(rt, mod_call(rt, report, "writeReport", &.{ mod_text(rt, "a"), try node_shared.read_global(rt, "Object") }), "TypeError", "ERR_INVALID_ARG_TYPE");
    try mod_expect_thrown(rt, mod_call(rt, report, "writeReport", &.{mod_text(rt, "a\x00b")}), "TypeError", "ERR_INVALID_ARG_VALUE");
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

//
// The tests below drive node:process through the native module harness, as a
// compiled program importing the module does. exit, abort and the setuid family
// are checked for presence only and never called, and every setting a test
// changes is put back before the test ends.
//
const node_modules_test = @import("node-modules.test.zig");

//
// Returns property `name` of `target` for the module tests.
//
fn mod_prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text for the module tests.
//
fn mod_text(rt: *Runtime, bytes: []const u8) Value {
    return test_runtime.text(rt, bytes);
}

//
// Calls method `name` of `target` and returns its outcome.
//
fn mod_call(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, node_shared.call_method(rt, target, name, arguments));
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn mod_expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `outcome` threw an error whose name is `name` and whose code is
// `code`, when a code is given.
//
fn mod_expect_thrown(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: ?[]const u8,
) !void {
    try testing.expect(outcome == .thrown);
    try mod_expect_text(rt, try mod_prop(rt, outcome.thrown, "name"), name);
    if (code) |expected| {
        try mod_expect_text(rt, try mod_prop(rt, outcome.thrown, "code"), expected);
    }
}

//
// Records its first argument in the array in its second slot, for the module
// tests of nextTick, listeners and ref and unref.
//
fn mod_record(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const seen = define.slots_of(call.callee)[1];
    _ = try node_shared.array_push(rt, seen, define.argument(call, 0));
    return value_module.undefined_value;
}

//
// Makes a recording function and the array it records into, for the module tests.
//
fn mod_recorder(rt: *Runtime) struct { function: Value, seen: Value } {
    const seen = node_shared.make_array(rt);
    const made = node_shared.make_plain_function(
        rt,
        mod_record,
        "record",
        1,
        node_shared.make_state(rt),
    );
    define.slots_of(made)[1] = seen;
    return .{ .function = made, .seen = seen };
}

//
// Runs the queued ticks of `rt` through its tick hook.
//
fn mod_run_ticks(rt: *Runtime) !void {
    _ = try function.call(rt, rt.tick_hook, value_module.undefined_value, &.{});
}


//
// Sets property `name` of `target` to `value` and returns the outcome, undefined as
// the value when the assignment returns.
//
fn outcome_of_set(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    value: Value,
) test_runtime.Outcome {
    node_shared.set_property(rt, target, name, value) catch {
        const thrown = rt.pending_exception;
        rt.pending_exception = value_module.undefined_value;
        return .{ .thrown = thrown };
    };
    return .{ .value = value_module.undefined_value };
}

test "node:process default export is the global process with node's members" {
    //
    // The default export is the global process object, every named export is the
    // member of that name, and the methods node gives the process are callable
    // with node's lengths. exit and abort are among them and are not called.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    try testing.expect(value_module.is_object(process));
    try testing.expectEqual(process, test_runtime.lookup(rt, "process"));
    // The EventEmitter methods are not here: node:process exports them as
    // wrappers, not as the process's own functions (node-process-module.zig).
    const methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "abort", .length = 0 },
        .{ .name = "chdir", .length = 1 },
        .{ .name = "cpuUsage", .length = 1 },
        .{ .name = "cwd", .length = 0 },
        .{ .name = "emitWarning", .length = 4 },
        .{ .name = "exit", .length = 1 },
        .{ .name = "getActiveResourcesInfo", .length = 0 },
        .{ .name = "hrtime", .length = 1 },
        .{ .name = "kill", .length = 2 },
        .{ .name = "memoryUsage", .length = 0 },
        .{ .name = "nextTick", .length = 1 },
        .{ .name = "openStdin", .length = 0 },
        .{ .name = "ref", .length = 1 },
        .{ .name = "resourceUsage", .length = 0 },
        .{ .name = "setSourceMapsEnabled", .length = 1 },
        .{ .name = "threadCpuUsage", .length = 1 },
        .{ .name = "umask", .length = 1 },
        .{ .name = "unref", .length = 1 },
        .{ .name = "uptime", .length = 0 },
        .{ .name = "availableMemory", .length = 0 },
        .{ .name = "constrainedMemory", .length = 0 },
    };
    for (methods) |method| {
        const held = try mod_prop(rt, process, method.name);
        try testing.expect(object.is_callable(held));
        if (modules.export_of("node:process", method.name) != held) {
            std.debug.print("process method {s} export differs\n", .{method.name});
            return error.TestExpectedEqual;
        }
        const length = try mod_prop(rt, held, "length");
        try testing.expectEqual(method.length, value_module.to_number_unchecked(length));
    }
    const values = [_][]const u8{
        "arch", "argv", "argv0", "config", "debugPort", "env", "execArgv",
        "execPath", "features", "pid", "platform", "ppid", "release", "report",
        "stderr", "stdin", "stdout", "title", "version", "versions",
        "allowedNodeEnvironmentFlags", "finalization", "sourceMapsEnabled",
    };
    for (values) |name| {
        try testing.expectEqual(
            modules.export_of("node:process", name),
            try mod_prop(rt, process, name),
        );
    }
    if (rt.platform.os != .windows) {
        for ([_][]const u8{
            "getuid", "geteuid", "getgid", "getegid", "getgroups",
            "setuid", "seteuid", "setgid", "setegid",
        }) |name| {
            try testing.expect(object.is_callable(try mod_prop(rt, process, name)));
        }
    }
}

test "process facts: version, versions, config, features and release" {
    //
    // version is the v26 version with a leading v, versions.node is the same
    // without it and versions is frozen, config.variables names the processor,
    // features holds jsn's flags and is frozen, and release names node.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const version = try mod_prop(rt, process, "version");
    try testing.expect(value_module.is_string(version));
    const version_units = string.units_of(rt, version);
    try testing.expect(version_units.latin1 != null);
    try testing.expect(std.mem.startsWith(u8, version_units.latin1.?, "v26."));
    const versions = try mod_prop(rt, process, "versions");
    const node_version = try mod_prop(rt, versions, "node");
    try testing.expect(value_module.is_string(node_version));
    const node_units = string.units_of(rt, node_version);
    try testing.expect(std.mem.startsWith(u8, node_units.latin1.?, "26."));
    try testing.expectEqual(version_units.latin1.?.len, node_units.latin1.?.len + 1);
    const frozen = try test_runtime.call_value(
        rt,
        "Object.isFrozen",
        value_module.undefined_value,
        &.{versions},
    );
    try testing.expectEqual(value_module.true_value, frozen);
    const config = try mod_prop(rt, process, "config");
    const variables = try mod_prop(rt, config, "variables");
    const arch = try mod_prop(rt, process, "arch");
    try testing.expect(string.equals(rt, try mod_prop(rt, variables, "host_arch"), arch));
    try testing.expect(string.equals(rt, try mod_prop(rt, variables, "target_arch"), arch));
    try testing.expect(value_module.is_object(try mod_prop(rt, config, "target_defaults")));
    const features = try mod_prop(rt, process, "features");
    const flags = [_]struct { name: []const u8, value: Value }{
        .{ .name = "inspector", .value = value_module.false_value },
        .{ .name = "ipv6", .value = value_module.true_value },
        .{ .name = "tls", .value = value_module.false_value },
        .{ .name = "cached_builtins", .value = value_module.true_value },
        .{ .name = "require_module", .value = value_module.true_value },
        .{ .name = "typescript", .value = value_module.false_value },
    };
    for (flags) |flag| {
        try testing.expectEqual(flag.value, try mod_prop(rt, features, flag.name));
    }
    const features_frozen = try test_runtime.call_value(
        rt,
        "Object.isFrozen",
        value_module.undefined_value,
        &.{features},
    );
    try testing.expectEqual(value_module.true_value, features_frozen);
    const release = try mod_prop(rt, process, "release");
    try mod_expect_text(rt, try mod_prop(rt, release, "name"), "node");
    const platform = try mod_prop(rt, process, "platform");
    try testing.expect(value_module.is_string(platform));
    try testing.expect(string.length_of(platform) > 0);
    const allowed = try mod_prop(rt, process, "allowedNodeEnvironmentFlags");
    const set_class = test_runtime.lookup(rt, "Set");
    const set_prototype = try mod_prop(rt, set_class, "prototype");
    try testing.expectEqual(set_prototype, try object.get_prototype_of(rt, allowed));
    const has = mod_call(rt, allowed, "has", &.{mod_text(rt, "--inspect")});
    try testing.expectEqual(value_module.false_value, has.value);
    try testing.expectEqual(
        value_module.false_value,
        try mod_prop(rt, process, "sourceMapsEnabled"),
    );
    _ = mod_call(rt, process, "setSourceMapsEnabled", &.{value_module.true_value});
    try testing.expectEqual(
        value_module.true_value,
        try mod_prop(rt, process, "sourceMapsEnabled"),
    );
    _ = mod_call(rt, process, "setSourceMapsEnabled", &.{value_module.false_value});
    try testing.expectEqual(
        value_module.false_value,
        try mod_prop(rt, process, "sourceMapsEnabled"),
    );
}

test "process identity, argv, title, exitCode and env" {
    //
    // pid and ppid are numbers with pid above zero, argv holds the executable
    // path first, argv0 and execPath are non-empty strings, debugPort is 9229,
    // title and exitCode read back what they are set to and are put back, an
    // exitCode node refuses throws, and env sets, converts, reads and deletes.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const pid = try mod_prop(rt, process, "pid");
    try testing.expect(value_module.is_number(pid));
    try testing.expect(value_module.to_number_unchecked(pid) > 0);
    const ppid = try mod_prop(rt, process, "ppid");
    try testing.expect(value_module.is_number(ppid));
    try testing.expect(value_module.to_number_unchecked(ppid) >= 0);
    const argv = try mod_prop(rt, process, "argv");
    try testing.expect(try node_shared.array_length(rt, argv) >= 1);
    const exec_path = try mod_prop(rt, process, "execPath");
    try testing.expect(value_module.is_string(exec_path));
    try testing.expect(string.length_of(exec_path) > 0);
    try testing.expect(string.equals(rt, try node_shared.array_at(rt, argv, 0), exec_path));
    const argv0 = try mod_prop(rt, process, "argv0");
    try testing.expect(value_module.is_string(argv0));
    try testing.expect(string.length_of(argv0) > 0);
    const exec_argv = try mod_prop(rt, process, "execArgv");
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, exec_argv));
    try testing.expectEqual(
        @as(f64, 9229),
        value_module.to_number_unchecked(try mod_prop(rt, process, "debugPort")),
    );
    const old_title = try mod_prop(rt, process, "title");
    try testing.expect(value_module.is_string(old_title));
    try node_shared.set_property(rt, process, "title", mod_text(rt, "jsn-test-title"));
    try mod_expect_text(rt, try mod_prop(rt, process, "title"), "jsn-test-title");
    try node_shared.set_property(rt, process, "title", old_title);
    try testing.expectEqual(
        value_module.undefined_value,
        try mod_prop(rt, process, "exitCode"),
    );
    try node_shared.set_property(rt, process, "exitCode", test_runtime.number(3));
    try testing.expectEqual(
        @as(f64, 3),
        value_module.to_number_unchecked(try mod_prop(rt, process, "exitCode")),
    );
    try node_shared.set_property(rt, process, "exitCode", mod_text(rt, "4"));
    try mod_expect_text(rt, try mod_prop(rt, process, "exitCode"), "4");
    const bad_code = outcome_of_set(rt, process, "exitCode", mod_text(rt, "soon"));
    try testing.expect(bad_code == .thrown);
    try node_shared.set_property(rt, process, "exitCode", value_module.undefined_value);
    try testing.expectEqual(
        value_module.undefined_value,
        try mod_prop(rt, process, "exitCode"),
    );
    const env = try mod_prop(rt, process, "env");
    try testing.expect(value_module.is_object(env));
    try node_shared.set_property(rt, env, "JSN_MODULE_TEST", mod_text(rt, "yes"));
    try mod_expect_text(rt, try mod_prop(rt, env, "JSN_MODULE_TEST"), "yes");
    try node_shared.set_property(rt, env, "JSN_MODULE_TEST", test_runtime.number(42));
    try mod_expect_text(rt, try mod_prop(rt, env, "JSN_MODULE_TEST"), "42");
    const deleted = try object.delete(rt, env, define.key_of(rt, "JSN_MODULE_TEST"));
    try testing.expect(deleted);
    try testing.expectEqual(
        value_module.undefined_value,
        try mod_prop(rt, env, "JSN_MODULE_TEST"),
    );
    const path = try mod_prop(rt, env, "PATH");
    try testing.expect(value_module.is_string(path) or path == value_module.undefined_value);
}

test "process cwd, chdir, umask and kill" {
    //
    // cwd gives the current directory, chdir moves and moves back, a missing
    // directory and a non-string throw node's errors, umask reads and restores
    // the mask by number and by octal string, and kill with signal 0 to this
    // process gives true where a bad pid or signal name throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const start = mod_call(rt, process, "cwd", &.{});
    try testing.expect(start == .value);
    try testing.expect(value_module.is_string(start.value));
    try testing.expect(string.length_of(start.value) > 0);
    const dot = mod_call(rt, process, "chdir", &.{mod_text(rt, ".")});
    try testing.expect(dot == .value);
    try testing.expectEqual(value_module.undefined_value, dot.value);
    const still = mod_call(rt, process, "cwd", &.{});
    try testing.expect(string.equals(rt, still.value, start.value));
    if (rt.platform.os != .windows) {
        _ = mod_call(rt, process, "chdir", &.{mod_text(rt, "/tmp")});
        const moved = mod_call(rt, process, "cwd", &.{});
        try testing.expect(string.length_of(moved.value) > 0);
        try testing.expect(!string.equals(rt, moved.value, start.value) or
            string.equals_latin1(rt, start.value, "/tmp"));
        _ = mod_call(rt, process, "chdir", &.{start.value});
        const back = mod_call(rt, process, "cwd", &.{});
        try testing.expect(string.equals(rt, back.value, start.value));
    }
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "chdir", &.{mod_text(rt, "/no-such-directory-jsn")}),
        "Error",
        "ENOENT",
    );
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "chdir", &.{test_runtime.number(5)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const mask = mod_call(rt, process, "umask", &.{});
    try testing.expect(mask == .value);
    try testing.expect(value_module.is_number(mask.value));
    const mask_number = value_module.to_number_unchecked(mask.value);
    try testing.expect(mask_number >= 0 and mask_number <= 0o777);
    const previous = mod_call(rt, process, "umask", &.{test_runtime.number(0o022)});
    try testing.expectEqual(mask_number, value_module.to_number_unchecked(previous.value));
    const now = mod_call(rt, process, "umask", &.{});
    try testing.expectEqual(@as(f64, 0o022), value_module.to_number_unchecked(now.value));
    _ = mod_call(rt, process, "umask", &.{mod_text(rt, "077")});
    const by_string = mod_call(rt, process, "umask", &.{});
    try testing.expectEqual(@as(f64, 0o077), value_module.to_number_unchecked(by_string.value));
    _ = mod_call(rt, process, "umask", &.{mask.value});
    const restored = mod_call(rt, process, "umask", &.{});
    try testing.expectEqual(mask_number, value_module.to_number_unchecked(restored.value));
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "umask", &.{mod_text(rt, "xyz")}),
        "TypeError",
        null,
    );
    const pid = try mod_prop(rt, process, "pid");
    const alive = mod_call(rt, process, "kill", &.{ pid, test_runtime.number(0) });
    try testing.expectEqual(value_module.true_value, alive.value);
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "kill", &.{ pid, mod_text(rt, "SIGFOO") }),
        "TypeError",
        null,
    );
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "kill", &.{mod_text(rt, "x")}),
        "TypeError",
        null,
    );
}

test "process clocks and usage readings" {
    //
    // uptime gives seconds, hrtime gives a pair and a difference from a previous
    // pair, hrtime.bigint gives a BigInt, memoryUsage and its rss give byte
    // counts, cpuUsage and threadCpuUsage give user and system times and a
    // difference from a previous reading, resourceUsage gives node's fields, and
    // the memory and resource lists give numbers and an array.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const uptime = mod_call(rt, process, "uptime", &.{});
    try testing.expect(uptime == .value);
    try testing.expect(value_module.to_number_unchecked(uptime.value) >= 0);
    const pair = mod_call(rt, process, "hrtime", &.{});
    try testing.expect(pair == .value);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, pair.value));
    for (0..2) |index| {
        const held = try node_shared.array_at(rt, pair.value, index);
        try testing.expect(value_module.is_number(held));
        try testing.expect(value_module.to_number_unchecked(held) >= 0);
    }
    const seconds = value_module.to_number_unchecked(try node_shared.array_at(rt, pair.value, 0));
    const nanos = value_module.to_number_unchecked(try node_shared.array_at(rt, pair.value, 1));
    try testing.expect(nanos < 1_000_000_000);
    _ = seconds;
    const difference = mod_call(rt, process, "hrtime", &.{pair.value});
    try testing.expect(difference == .value);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, difference.value));
    const hrtime = try mod_prop(rt, process, "hrtime");
    const bigint = mod_call(rt, hrtime, "bigint", &.{});
    try testing.expect(bigint == .value);
    try testing.expect(value_module.is_bigint(bigint.value));
    const usage = mod_call(rt, process, "memoryUsage", &.{});
    try testing.expect(usage == .value);
    for ([_][]const u8{ "rss", "heapTotal", "heapUsed", "external", "arrayBuffers" }) |name| {
        const held = try mod_prop(rt, usage.value, name);
        try testing.expect(value_module.is_number(held));
        try testing.expect(value_module.to_number_unchecked(held) >= 0);
    }
    try testing.expect(value_module.to_number_unchecked(try mod_prop(rt, usage.value, "rss")) > 0);
    const memory_usage = try mod_prop(rt, process, "memoryUsage");
    const rss = mod_call(rt, memory_usage, "rss", &.{});
    try testing.expect(rss == .value);
    try testing.expect(value_module.to_number_unchecked(rss.value) > 0);
    for ([_][]const u8{ "cpuUsage", "threadCpuUsage" }) |name| {
        const reading = mod_call(rt, process, name, &.{});
        try testing.expect(reading == .value);
        for ([_][]const u8{ "user", "system" }) |field| {
            const held = try mod_prop(rt, reading.value, field);
            try testing.expect(value_module.is_number(held));
            try testing.expect(value_module.to_number_unchecked(held) >= 0);
        }
        const diff = mod_call(rt, process, name, &.{reading.value});
        try testing.expect(diff == .value);
        try testing.expect(value_module.is_number(try mod_prop(rt, diff.value, "user")));
    }
    const bad_previous = object.create_plain_object(rt);
    node_shared.define_data(rt, bad_previous, "user", mod_text(rt, "x"), 7);
    node_shared.define_data(rt, bad_previous, "system", test_runtime.number(0), 7);
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "cpuUsage", &.{bad_previous}),
        "TypeError",
        null,
    );
    const resources = mod_call(rt, process, "resourceUsage", &.{});
    try testing.expect(resources == .value);
    const fields = [_][]const u8{
        "userCPUTime", "systemCPUTime", "maxRSS", "sharedMemorySize",
        "unsharedDataSize", "unsharedStackSize", "minorPageFault",
        "majorPageFault", "swappedOut", "fsRead", "fsWrite", "ipcSent",
        "ipcReceived", "signalsCount", "voluntaryContextSwitches",
        "involuntaryContextSwitches",
    };
    for (fields) |field| {
        const held = try mod_prop(rt, resources.value, field);
        try testing.expect(value_module.is_number(held));
    }
    for ([_][]const u8{ "constrainedMemory", "availableMemory" }) |name| {
        const held = mod_call(rt, process, name, &.{});
        try testing.expect(held == .value);
        try testing.expect(value_module.is_number(held.value));
        try testing.expect(value_module.to_number_unchecked(held.value) >= 0);
    }
    const active = mod_call(rt, process, "getActiveResourcesInfo", &.{});
    try testing.expect(active == .value);
    _ = try node_shared.array_length(rt, active.value);
    if (rt.platform.os != .windows) {
        for ([_][]const u8{ "getuid", "geteuid", "getgid", "getegid" }) |name| {
            const held = mod_call(rt, process, name, &.{});
            try testing.expect(held == .value);
            try testing.expect(value_module.to_number_unchecked(held.value) >= 0);
        }
        const groups = mod_call(rt, process, "getgroups", &.{});
        try testing.expect(groups == .value);
        const group_count = try node_shared.array_length(rt, groups.value);
        for (0..group_count) |index| {
            const held = try node_shared.array_at(rt, groups.value, index);
            try testing.expect(value_module.is_number(held));
        }
    }
}

test "process nextTick, listeners and emitWarning" {
    //
    // nextTick queues callbacks with their arguments in order and refuses a
    // non-function, on, once, prependListener, emit, listenerCount, listeners,
    // eventNames, removeListener and removeAllListeners follow the EventEmitter
    // the process is, the listener limit reads and restores, and emitWarning
    // delivers a warning error to a warning listener on the next tick.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const recorder = mod_recorder(rt);
    _ = mod_call(rt, process, "nextTick", &.{ recorder.function, test_runtime.number(1) });
    _ = mod_call(rt, process, "nextTick", &.{ recorder.function, test_runtime.number(2) });
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, recorder.seen));
    try mod_run_ticks(rt);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, recorder.seen));
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try node_shared.array_at(rt, recorder.seen, 0)),
    );
    try testing.expectEqual(
        @as(f64, 2),
        value_module.to_number_unchecked(try node_shared.array_at(rt, recorder.seen, 1)),
    );
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "nextTick", &.{test_runtime.number(5)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const heard = mod_recorder(rt);
    const event = mod_text(rt, "jsn-test-event");
    _ = mod_call(rt, process, "on", &.{ event, heard.function });
    const count = mod_call(rt, process, "listenerCount", &.{event});
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(count.value));
    const emitted = mod_call(rt, process, "emit", &.{ event, mod_text(rt, "payload") });
    try testing.expectEqual(value_module.true_value, emitted.value);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, heard.seen));
    try mod_expect_text(rt, try node_shared.array_at(rt, heard.seen, 0), "payload");
    const listeners = mod_call(rt, process, "listeners", &.{event});
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, listeners.value));
    try testing.expectEqual(heard.function, try node_shared.array_at(rt, listeners.value, 0));
    const raw = mod_call(rt, process, "rawListeners", &.{event});
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, raw.value));
    const names = mod_call(rt, process, "eventNames", &.{});
    try testing.expect(try node_shared.array_length(rt, names.value) >= 1);
    _ = mod_call(rt, process, "removeListener", &.{ event, heard.function });
    const after_remove = mod_call(rt, process, "listenerCount", &.{event});
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(after_remove.value));
    const once_heard = mod_recorder(rt);
    _ = mod_call(rt, process, "once", &.{ event, once_heard.function });
    _ = mod_call(rt, process, "emit", &.{ event, test_runtime.number(9) });
    _ = mod_call(rt, process, "emit", &.{ event, test_runtime.number(10) });
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, once_heard.seen));
    const prepended = mod_recorder(rt);
    _ = mod_call(rt, process, "prependListener", &.{ event, prepended.function });
    _ = mod_call(rt, process, "emit", &.{ event, test_runtime.number(11) });
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, prepended.seen));
    _ = mod_call(rt, process, "removeAllListeners", &.{event});
    const cleared = mod_call(rt, process, "listenerCount", &.{event});
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(cleared.value));
    const no_listener = mod_call(rt, process, "emit", &.{event});
    try testing.expectEqual(value_module.false_value, no_listener.value);
    const limit = mod_call(rt, process, "getMaxListeners", &.{});
    try testing.expect(value_module.is_number(limit.value));
    _ = mod_call(rt, process, "setMaxListeners", &.{test_runtime.number(25)});
    const raised = mod_call(rt, process, "getMaxListeners", &.{});
    try testing.expectEqual(@as(f64, 25), value_module.to_number_unchecked(raised.value));
    _ = mod_call(rt, process, "setMaxListeners", &.{limit.value});
    const warnings = mod_recorder(rt);
    _ = mod_call(rt, process, "once", &.{ mod_text(rt, "warning"), warnings.function });
    const warned = mod_call(rt, process, "emitWarning", &.{
        mod_text(rt, "careful now"),
        mod_text(rt, "JsnWarning"),
        mod_text(rt, "JSN001"),
    });
    try testing.expect(warned == .value);
    try testing.expectEqual(value_module.undefined_value, warned.value);
    try mod_run_ticks(rt);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, warnings.seen));
    const warning = try node_shared.array_at(rt, warnings.seen, 0);
    try mod_expect_text(rt, try mod_prop(rt, warning, "message"), "careful now");
    try mod_expect_text(rt, try mod_prop(rt, warning, "name"), "JsnWarning");
    try mod_expect_text(rt, try mod_prop(rt, warning, "code"), "JSN001");
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "emitWarning", &.{test_runtime.number(5)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
}

test "process streams, report, finalization, ref and unref" {
    //
    // stdin, stdout and stderr are the same objects on every read, with node's
    // file descriptors and readable and writable flags, openStdin gives stdin,
    // report holds its settings and getReport gives a report object,
    // finalization registers and unregisters, and ref and unref call the
    // object's own methods and leave other values alone.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const stdin = try mod_prop(rt, process, "stdin");
    const stdout = try mod_prop(rt, process, "stdout");
    const stderr = try mod_prop(rt, process, "stderr");
    try testing.expectEqual(stdin, try mod_prop(rt, process, "stdin"));
    try testing.expectEqual(stdout, try mod_prop(rt, process, "stdout"));
    try testing.expectEqual(stderr, try mod_prop(rt, process, "stderr"));
    try testing.expect(stdin != stdout and stdout != stderr);
    try testing.expectEqual(
        @as(f64, 0),
        value_module.to_number_unchecked(try mod_prop(rt, stdin, "fd")),
    );
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try mod_prop(rt, stdout, "fd")),
    );
    try testing.expectEqual(
        @as(f64, 2),
        value_module.to_number_unchecked(try mod_prop(rt, stderr, "fd")),
    );
    try testing.expectEqual(value_module.true_value, try mod_prop(rt, stdin, "readable"));
    try testing.expectEqual(value_module.true_value, try mod_prop(rt, stdout, "writable"));
    try testing.expectEqual(value_module.true_value, try mod_prop(rt, stderr, "writable"));
    for ([_][]const u8{ "write", "on", "once", "end" }) |name| {
        try testing.expect(object.is_callable(try mod_prop(rt, stdout, name)));
        try testing.expect(object.is_callable(try mod_prop(rt, stderr, name)));
    }
    for ([_][]const u8{ "read", "pause", "resume", "setEncoding", "isPaused" }) |name| {
        try testing.expect(object.is_callable(try mod_prop(rt, stdin, name)));
    }
    const is_tty = try mod_prop(rt, stdout, "isTTY");
    try testing.expect(value_module.is_boolean(is_tty) or
        is_tty == value_module.undefined_value);
    const opened = mod_call(rt, process, "openStdin", &.{});
    try testing.expectEqual(stdin, opened.value);
    const empty_write = mod_call(rt, stdout, "write", &.{mod_text(rt, "")});
    try testing.expect(empty_write == .value);
    const report = try mod_prop(rt, process, "report");
    try testing.expect(value_module.is_object(report));
    try testing.expectEqual(report, try mod_prop(rt, process, "report"));
    for ([_][]const u8{ "writeReport", "getReport" }) |name| {
        try testing.expect(object.is_callable(try mod_prop(rt, report, name)));
    }
    for ([_][]const u8{ "directory", "filename", "signal" }) |name| {
        try testing.expect(value_module.is_string(try mod_prop(rt, report, name)));
    }
    for ([_][]const u8{
        "compact", "excludeNetwork", "reportOnFatalError", "reportOnSignal",
        "reportOnUncaughtException", "excludeEnv",
    }) |name| {
        try testing.expect(value_module.is_boolean(try mod_prop(rt, report, name)));
    }
    const made_report = mod_call(rt, report, "getReport", &.{});
    try testing.expect(made_report == .value);
    try testing.expect(value_module.is_object(try mod_prop(rt, made_report.value, "header")));
    const old_filename = try mod_prop(rt, report, "filename");
    try node_shared.set_property(rt, report, "filename", mod_text(rt, "jsn-report.json"));
    try mod_expect_text(rt, try mod_prop(rt, report, "filename"), "jsn-report.json");
    try node_shared.set_property(rt, report, "filename", old_filename);
    const bad_signal = outcome_of_set(rt, report, "signal", mod_text(rt, "SIGFOO"));
    try testing.expect(bad_signal == .thrown);
    const finalization = try mod_prop(rt, process, "finalization");
    for ([_][]const u8{ "register", "registerBeforeExit", "unregister" }) |name| {
        try testing.expect(object.is_callable(try mod_prop(rt, finalization, name)));
    }
    const target = object.create_plain_object(rt);
    const recorder = mod_recorder(rt);
    const unregister = mod_call(rt, finalization, "register", &.{ target, recorder.function });
    try testing.expect(unregister == .value);
    try testing.expect(object.is_callable(unregister.value));
    const removed = mod_call(rt, finalization, "unregister", &.{target});
    try testing.expect(removed == .value);
    const ref_recorder = mod_recorder(rt);
    const ref_target = object.create_plain_object(rt);
    node_shared.define_data(rt, ref_target, "ref", ref_recorder.function, 7);
    node_shared.define_data(rt, ref_target, "unref", ref_recorder.function, 7);
    const refed = mod_call(rt, process, "ref", &.{ref_target});
    try testing.expectEqual(value_module.undefined_value, refed.value);
    const unrefed = mod_call(rt, process, "unref", &.{ref_target});
    try testing.expectEqual(value_module.undefined_value, unrefed.value);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, ref_recorder.seen));
    const plain = mod_call(rt, process, "ref", &.{object.create_plain_object(rt)});
    try testing.expectEqual(value_module.undefined_value, plain.value);
    const number_ref = mod_call(rt, process, "unref", &.{test_runtime.number(5)});
    try testing.expectEqual(value_module.undefined_value, number_ref.value);
}

test "process loadEnvFile reads a file's variables and execve validates and reports refusals" {
    //
    // loadEnvFile sets the variables a file names that the environment does not hold,
    // from a string path, bytes or a file URL, and throws node's errors for a missing
    // file, a directory, a bad argument and a null byte. execve throws node's
    // ErrnoException for a program the system refuses and node's errors for bad
    // arguments, before replacing anything.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [256]u8 = undefined;
    const path = try std.fmt.bufPrint(
        &path_buffer,
        ".zig-cache/tmp/{s}/vars.env",
        .{temporary.sub_path},
    );
    const path_value = mod_text(rt, path);
    const content = mod_text(rt, "JSN_LOAD_A=1\n# note\nexport JSN_LOAD_B=\"two\"\nJSN_LOAD_C=kept\n");
    try testing.expect(mod_call(rt, fs, "writeFileSync", &.{ path_value, content }) == .value);
    const env = try mod_prop(rt, process, "env");
    try object.set_property(rt, env, define.key_of(rt, "JSN_LOAD_C"), mod_text(rt, "first"));
    try testing.expect(mod_call(rt, process, "loadEnvFile", &.{path_value}) == .value);
    try mod_expect_text(rt, try mod_prop(rt, env, "JSN_LOAD_A"), "1");
    try mod_expect_text(rt, try mod_prop(rt, env, "JSN_LOAD_B"), "two");
    try mod_expect_text(rt, try mod_prop(rt, env, "JSN_LOAD_C"), "first");
    const encoder = modules.export_of("node:buffer", "Buffer");
    const bytes = mod_call(rt, encoder, "from", &.{path_value});
    try testing.expect(bytes == .value);
    try testing.expect(mod_call(rt, process, "loadEnvFile", &.{bytes.value}) == .value);
    const missing = mod_call(rt, process, "loadEnvFile", &.{mod_text(rt, "no-such.env")});
    try mod_expect_thrown(rt, missing, "Error", "ENOENT");
    try mod_expect_text(rt, try mod_prop(rt, missing.thrown, "syscall"), "open");
    try mod_expect_text(rt, try mod_prop(rt, missing.thrown, "path"), "no-such.env");
    const default_file = mod_call(rt, process, "loadEnvFile", &.{});
    try testing.expect(default_file == .value or default_file == .thrown);
    if (rt.platform.os != .windows) {
        const directory = mod_call(rt, process, "loadEnvFile", &.{mod_text(rt, "/tmp")});
        try mod_expect_thrown(rt, directory, "TypeError", "ERR_INVALID_ARG_TYPE");
    }
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "loadEnvFile", &.{test_runtime.number(5)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "loadEnvFile", &.{mod_text(rt, "a\x00b")}),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    const url_class = try node_shared.read_global(rt, "URL");
    const http_url = try function.construct(rt, url_class, &.{mod_text(rt, "http://x/y")}, url_class);
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "loadEnvFile", &.{http_url}),
        "TypeError",
        "ERR_INVALID_URL_SCHEME",
    );
    var cwd_buffer: [1024]u8 = undefined;
    const cwd = mod_call(rt, process, "cwd", &.{});
    if (rt.platform.os != .windows) {
        const cwd_text = try process_module.text_bytes(rt, cwd.value);
        defer {
            var owned = cwd_text;
            owned.deinit(runtime_state.system_allocator(rt));
        }
        const href = try std.fmt.bufPrint(&cwd_buffer, "file://{s}/{s}", .{ cwd_text.items, path });
        const file_url = try function.construct(rt, url_class, &.{mod_text(rt, href)}, url_class);
        try testing.expect(mod_call(rt, process, "loadEnvFile", &.{file_url}) == .value);
    }

    if (rt.platform.os == .windows) {
        try mod_expect_thrown(
            rt,
            mod_call(rt, process, "execve", &.{mod_text(rt, "C:\\x.exe")}),
            "TypeError",
            "ERR_FEATURE_UNAVAILABLE_ON_PLATFORM",
        );
        return;
    }
    const refused = mod_call(rt, process, "execve", &.{
        mod_text(rt, "/no-such-program-jsn"),
        node_shared.make_array(rt),
        object.create_plain_object(rt),
    });
    try mod_expect_thrown(rt, refused, "Error", "ENOENT");
    try mod_expect_text(
        rt,
        try mod_prop(rt, refused.thrown, "message"),
        "ENOENT, No such file or directory '/no-such-program-jsn'",
    );
    try mod_expect_text(rt, try mod_prop(rt, refused.thrown, "syscall"), "execve");
    const directory = mod_call(rt, process, "execve", &.{mod_text(rt, "/tmp")});
    try mod_expect_thrown(rt, directory, "Error", "EACCES");
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "execve", &.{test_runtime.number(5)}),
        "TypeError",
        null,
    );
    const bad_args = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, bad_args, test_runtime.number(1));
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "execve", &.{ mod_text(rt, "/bin/true"), bad_args }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    const bad_env = object.create_plain_object(rt);
    try object.set_property(rt, bad_env, define.key_of(rt, "A"), mod_text(rt, "b\x00"));
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "execve", &.{ mod_text(rt, "/bin/true"), node_shared.make_array(rt), bad_env }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    var unknown: [40]u8 = undefined;
    try testing.expectEqualStrings(
        "Too many levels of symbolic links",
        process_module.system_error_description(rt, "ELOOP", 40, &unknown),
    );
    const other = process_module.system_error_description(rt, "EXYZ", 999, &unknown);
    try testing.expect(std.mem.startsWith(u8, other, "Unknown error"));
}

//
// A capture callback that gives true, so an auxiliary callback takes what it is given.
//
fn mod_take(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.true_value;
}

//
// A listener that throws, for the uncaught hook's failure.
//
fn mod_throw(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return runtime_state.throw_value(rt, mod_text(rt, "listener failed"));
}

test "uncaught exceptions and rejections reach the capture callbacks and process listeners" {
    //
    // With nothing listening an exception is reported with status 1. A listener for
    // 'uncaughtException' takes an exception and a rejection, wrapped in node's
    // UnhandledPromiseRejection when its reason is not error-like, an 'unhandledRejection'
    // listener takes a rejection first, the entry module's rejection skips that event, the
    // primary capture callback takes everything, an auxiliary one that gives true takes
    // what it is given, and a listener that throws ends the program with status 7.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    rt.platform.standard_error = 999_999;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const boom = test_runtime.construct(rt, "Error", &.{mod_text(rt, "boom")}).value;
    try testing.expectEqual(@as(?u8, 1), runtime.settle_uncaught(rt, boom, null, false));

    const has = mod_call(rt, process, "hasUncaughtExceptionCaptureCallback", &.{});
    try testing.expectEqual(value_module.false_value, has.value);
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "setUncaughtExceptionCaptureCallback", &.{test_runtime.number(5)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "addUncaughtExceptionCaptureCallback", &.{test_runtime.number(5)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );

    const heard = mod_recorder(rt);
    const exception_name = mod_text(rt, "uncaughtException");
    _ = mod_call(rt, process, "on", &.{ exception_name, heard.function });
    const monitor = mod_recorder(rt);
    _ = mod_call(rt, process, "on", &.{ mod_text(rt, "uncaughtExceptionMonitor"), monitor.function });
    try testing.expectEqual(@as(?u8, null), runtime.settle_uncaught(rt, boom, null, false));
    const reasons = [_]Value{
        test_runtime.number(5),
        mod_text(rt, "text"),
        value_module.null_value,
        object.create_plain_object(rt),
        node_shared.make_array(rt),
        try node_shared.read_global(rt, "Error"),
        try function.call(rt, try node_shared.read_global(rt, "Symbol"), value_module.undefined_value, &.{mod_text(rt, "s")}),
    };
    for (reasons) |reason| {
        const rejected = object.create_plain_object(rt);
        try testing.expectEqual(@as(?u8, null), runtime.settle_uncaught(rt, reason, rejected, false));
    }
    try testing.expectEqual(@as(u64, 1 + reasons.len), try node_shared.array_length(rt, heard.seen));
    try testing.expectEqual(@as(u64, 1 + reasons.len), try node_shared.array_length(rt, monitor.seen));
    const wrapped = try node_shared.array_at(rt, heard.seen, 1);
    try mod_expect_text(rt, try mod_prop(rt, wrapped, "code"), "ERR_UNHANDLED_REJECTION");
    try mod_expect_text(rt, try mod_prop(rt, wrapped, "name"), "UnhandledPromiseRejection");
    const plain = try node_shared.array_at(rt, heard.seen, 4);
    const plain_message = try mod_prop(rt, plain, "message");
    var plain_bytes = try process_module.text_bytes(rt, plain_message);
    defer plain_bytes.deinit(runtime_state.system_allocator(rt));
    try testing.expect(std.mem.endsWith(u8, plain_bytes.items, "reason \"#<Object>\"."));
    try testing.expectEqual(@as(?u8, null), runtime.settle_uncaught(rt, boom, object.create_plain_object(rt), true));

    const rejections = mod_recorder(rt);
    _ = mod_call(rt, process, "on", &.{ mod_text(rt, "unhandledRejection"), rejections.function });
    try testing.expectEqual(@as(?u8, null), runtime.settle_uncaught(rt, boom, object.create_plain_object(rt), false));
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, rejections.seen));

    const captured = mod_recorder(rt);
    _ = mod_call(rt, process, "setUncaughtExceptionCaptureCallback", &.{captured.function});
    try testing.expectEqual(value_module.true_value, mod_call(rt, process, "hasUncaughtExceptionCaptureCallback", &.{}).value);
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "setUncaughtExceptionCaptureCallback", &.{captured.function}),
        "Error",
        "ERR_UNCAUGHT_EXCEPTION_CAPTURE_ALREADY_SET",
    );
    try testing.expectEqual(@as(?u8, null), runtime.settle_uncaught(rt, boom, null, false));
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, captured.seen));
    _ = mod_call(rt, process, "setUncaughtExceptionCaptureCallback", &.{value_module.null_value});
    const take = node_shared.make_plain_function(rt, mod_take, "take", 1, node_shared.make_state(rt));
    const passing = mod_recorder(rt);
    _ = mod_call(rt, process, "addUncaughtExceptionCaptureCallback", &.{take});
    _ = mod_call(rt, process, "addUncaughtExceptionCaptureCallback", &.{passing.function});
    _ = mod_call(rt, process, "setUncaughtExceptionCaptureCallback", &.{captured.function});
    _ = mod_call(rt, process, "setUncaughtExceptionCaptureCallback", &.{value_module.null_value});
    const listened = try node_shared.array_length(rt, heard.seen);
    try testing.expectEqual(@as(?u8, null), runtime.settle_uncaught(rt, boom, null, false));
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, passing.seen));
    try testing.expectEqual(listened, try node_shared.array_length(rt, heard.seen));

    const thrower = node_shared.make_plain_function(rt, mod_throw, "thrower", 0, node_shared.make_state(rt));
    _ = mod_call(rt, process, "prependListener", &.{ mod_text(rt, "uncaughtExceptionMonitor"), thrower });
    try testing.expectEqual(@as(?u8, 7), runtime.settle_uncaught(rt, boom, null, false));
    try testing.expectEqual(value_module.undefined_value, rt.exit_hook);
}

test "node:module keeps the source map settings process.sourceMapsEnabled reads" {
    //
    // getSourceMapsSupport gives frozen settings, setSourceMapsSupport validates and
    // replaces them, process.setSourceMapsEnabled sets all three and validates its value.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const module_class = modules.export_of("node:module", "default");
    const first = mod_call(rt, module_class, "getSourceMapsSupport", &.{});
    try testing.expectEqual(value_module.false_value, try mod_prop(rt, first.value, "enabled"));
    try mod_expect_thrown(
        rt,
        mod_call(rt, module_class, "setSourceMapsSupport", &.{test_runtime.number(1)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, define.key_of(rt, "generatedCode"), test_runtime.number(1));
    try mod_expect_thrown(
        rt,
        mod_call(rt, module_class, "setSourceMapsSupport", &.{ value_module.true_value, options }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    try object.set_property(rt, options, define.key_of(rt, "generatedCode"), value_module.true_value);
    const set = mod_call(rt, module_class, "setSourceMapsSupport", &.{ value_module.true_value, options });
    try testing.expect(set == .value);
    const now = mod_call(rt, module_class, "getSourceMapsSupport", &.{});
    try testing.expectEqual(value_module.true_value, try mod_prop(rt, now.value, "generatedCode"));
    try testing.expectEqual(value_module.false_value, try mod_prop(rt, now.value, "nodeModules"));
    try testing.expectEqual(value_module.true_value, try mod_prop(rt, process, "sourceMapsEnabled"));
    _ = mod_call(rt, module_class, "setSourceMapsSupport", &.{value_module.false_value});
    try testing.expectEqual(value_module.false_value, try mod_prop(rt, process, "sourceMapsEnabled"));
    try mod_expect_thrown(
        rt,
        mod_call(rt, process, "setSourceMapsEnabled", &.{test_runtime.number(1)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
}

test "the credential setters check their ids and names before they ask the system" {
    //
    // setgroups, initgroups, setuid, seteuid, setgid and setegid refuse an id that is not a
    // uint32 or a name, and throw ERR_UNKNOWN_CREDENTIAL for a name the user or group
    // database lacks, before any change is asked of the system. Windows has none of them.
    //
    if (@import("builtin").os.tag == .windows) {
        return error.SkipZigTest;
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const missing_group = mod_text(rt, "no-such-group-jsn");
    const missing_user = mod_text(rt, "no-such-user-jsn");
    try mod_expect_thrown(rt, mod_call(rt, process, "setgroups", &.{mod_text(rt, "0")}), "TypeError", "ERR_INVALID_ARG_TYPE");
    const fraction = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, fraction, value_module.from_number(1.5));
    try mod_expect_thrown(rt, mod_call(rt, process, "setgroups", &.{fraction}), "RangeError", "ERR_OUT_OF_RANGE");
    const wrong = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, wrong, object.create_plain_object(rt));
    try mod_expect_thrown(rt, mod_call(rt, process, "setgroups", &.{wrong}), "TypeError", "ERR_INVALID_ARG_TYPE");
    const unknown = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, unknown, value_module.from_number(0));
    _ = try node_shared.array_push(rt, unknown, missing_group);
    try mod_expect_thrown(rt, mod_call(rt, process, "setgroups", &.{unknown}), "Error", "ERR_UNKNOWN_CREDENTIAL");
    const empty_name = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, empty_name, mod_text(rt, ""));
    try mod_expect_thrown(rt, mod_call(rt, process, "setgroups", &.{empty_name}), "Error", "ERR_UNKNOWN_CREDENTIAL");
    try mod_expect_thrown(rt, mod_call(rt, process, "initgroups", &.{ object.create_plain_object(rt), value_module.from_number(0) }), "TypeError", "ERR_INVALID_ARG_TYPE");
    try mod_expect_thrown(rt, mod_call(rt, process, "initgroups", &.{ mod_text(rt, "root"), value_module.from_number(-1) }), "RangeError", "ERR_OUT_OF_RANGE");
    try mod_expect_thrown(rt, mod_call(rt, process, "initgroups", &.{ value_module.from_number(4294967290), value_module.from_number(0) }), "Error", "ERR_UNKNOWN_CREDENTIAL");
    try mod_expect_thrown(rt, mod_call(rt, process, "initgroups", &.{ mod_text(rt, "root"), missing_group }), "Error", "ERR_UNKNOWN_CREDENTIAL");
    for ([_][]const u8{ "setuid", "seteuid" }) |name| {
        try mod_expect_thrown(rt, mod_call(rt, process, name, &.{missing_user}), "Error", "ERR_UNKNOWN_CREDENTIAL");
        try mod_expect_thrown(rt, mod_call(rt, process, name, &.{value_module.true_value}), "TypeError", "ERR_INVALID_ARG_TYPE");
    }
    for ([_][]const u8{ "setgid", "setegid" }) |name| {
        try mod_expect_thrown(rt, mod_call(rt, process, name, &.{missing_group}), "Error", "ERR_UNKNOWN_CREDENTIAL");
        try mod_expect_thrown(rt, mod_call(rt, process, name, &.{value_module.from_number(-1)}), "RangeError", "ERR_OUT_OF_RANGE");
    }
    // node's ErrnoException, as a refused change throws it.
    const thrown = test_runtime.outcome_of(rt, process_module.throw_errno_exception(rt, -1, "setgroups"));
    try testing.expect(thrown == .thrown);
    try mod_expect_text(rt, try mod_prop(rt, thrown.thrown, "code"), "EPERM");
    try mod_expect_text(rt, try mod_prop(rt, thrown.thrown, "syscall"), "setgroups");
    try testing.expectEqual(value_module.from_number(1), try mod_prop(rt, thrown.thrown, "errno"));
}

test "process.getBuiltinModule gives undefined for an id that names no built-in module" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    // A module the program holds is evaluated through the compiled program's module
    // records, which a test runtime has none of, so only the ids that give undefined and
    // the argument check run here; the examples cover the rest.
    for ([_][]const u8{ "nope", "node:nope", "test", "node:" }) |id| {
        const outcome = mod_call(rt, process, "getBuiltinModule", &.{mod_text(rt, id)});
        try testing.expect(outcome == .value);
        try testing.expectEqual(value_module.undefined_value, outcome.value);
    }
    try mod_expect_thrown(rt, mod_call(rt, process, "getBuiltinModule", &.{value_module.from_number(1)}), "TypeError", "ERR_INVALID_ARG_TYPE");
    try testing.expectEqualStrings("test", process_module.normalize_requirable_id("node:test").?);
    try testing.expectEqualStrings("fs", process_module.normalize_requirable_id("fs").?);
    try testing.expect(process_module.normalize_requirable_id("node:test2") == null);
}
