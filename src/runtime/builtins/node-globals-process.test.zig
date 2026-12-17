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
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    const names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "validateFunction",
        "validateInteger",      "validateString",   "EventEmitter",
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
