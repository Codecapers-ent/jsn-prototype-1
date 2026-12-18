//
// Tests for node-performance.zig: the performance object's marks, measures and entry
// buffers, the entry classes and their errors, with fakes in place of the modules it reads.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_performance = @import("node-performance.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const number = test_runtime.number;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

//
// A fake error constructor: an object holding the code it was made for and its first
// argument as `value`.
//
fn fake_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = object.create_plain_object(rt);
    try node_shared.set_property(rt, made, "code", try node_shared.state_get(rt, state, "code"));
    try node_shared.set_property(rt, made, "value", argument(call, 0));
    try node_shared.set_property(rt, made, "second", argument(call, 1));
    return made;
}

//
// A fake validateNumber: throws a fake error with code validateNumber for a value that is
// not a number.
//
fn fake_validate_number(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_number(argument(call, 0))) {
        const constructor = try node_shared.state_get(rt, node_shared.state_of(call), "error");
        return node_shared.throw_node_error(rt, constructor, &.{argument(call, 1)});
    }
    return undefined_value;
}

//
// A fake validator that accepts every value, and a fake structuredClone and inspect.
//
fn fake_accept(_: *Runtime, _: *const NativeCall) Thrown!Value {
    return undefined_value;
}

fn fake_clone(_: *Runtime, call: *const NativeCall) Thrown!Value {
    return argument(call, 0);
}

fn fake_inspect(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    return text(rt, "inspected");
}

//
// A fake EventTarget: a constructor that makes an object from new.target's prototype.
//
fn fake_event_target(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Makes the module's state with fakes for its dependencies, and its classes and
// performance object.
//
fn make_performance(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const codes = [_][]const u8{
        "ERR_ILLEGAL_CONSTRUCTOR",
        "ERR_INVALID_ARG_TYPE",
        "ERR_INVALID_ARG_VALUE",
        "ERR_INVALID_THIS",
        "ERR_MISSING_ARGS",
        "ERR_PERFORMANCE_INVALID_TIMESTAMP",
        "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS",
        "DOMException",
    };
    for (codes) |code| {
        const fake_state = node_shared.make_state(rt);
        node_shared.state_set(rt, fake_state, "code", text(rt, code));
        node_shared.state_set(rt, state, code, node_shared.make_plain_function(rt, fake_error, code, 0, fake_state));
    }
    const number_state = node_shared.make_state(rt);
    const number_error_state = node_shared.make_state(rt);
    node_shared.state_set(rt, number_error_state, "code", text(rt, "validateNumber"));
    node_shared.state_set(rt, number_state, "error", node_shared.make_plain_function(rt, fake_error, "validateNumber", 0, number_error_state));
    node_shared.state_set(rt, state, "validateNumber", node_shared.make_plain_function(rt, fake_validate_number, "validateNumber", 2, number_state));
    node_shared.state_set(rt, state, "validateObject", node_shared.make_plain_function(rt, fake_accept, "validateObject", 2, state));
    node_shared.state_set(rt, state, "validateFunction", node_shared.make_plain_function(rt, fake_accept, "validateFunction", 2, state));
    node_shared.state_set(rt, state, "validateString", node_shared.make_plain_function(rt, fake_accept, "validateString", 2, state));
    node_shared.state_set(rt, state, "inspect", node_shared.make_plain_function(rt, fake_inspect, "inspect", 2, state));
    node_shared.state_set(rt, state, "structuredClone", node_shared.make_plain_function(rt, fake_clone, "structuredClone", 1, state));
    const process = object.create_plain_object(rt);
    try node_shared.set_property(rt, process, "emitWarning", node_shared.make_plain_function(rt, fake_accept, "emitWarning", 1, state));
    node_shared.state_set(rt, state, "process", process);
    const event_target = node_shared.make_plain_function(rt, fake_event_target, "EventTarget", 0, state);
    try node_performance.create_performance(rt, state, event_target);
    return state;
}

//
// Calls method `name` of the performance object with `arguments`.
//
fn call_performance(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) test_runtime.Outcome {
    const performance = node_shared.state_get(rt, state, "performance") catch unreachable;
    const method = node_shared.property(rt, performance, name) catch unreachable;
    return test_runtime.outcome_of(rt, function.call(rt, method, performance, arguments));
}

fn value_of(outcome: test_runtime.Outcome) !Value {
    return switch (outcome) {
        .value => |value| value,
        .thrown => error.TestUnexpectedThrow,
    };
}

//
// Expects `outcome` to have thrown a fake error with code `code`.
//
fn expect_code(rt: *Runtime, outcome: test_runtime.Outcome, code: []const u8) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const given = try node_shared.property(rt, thrown, "code");
            try testing.expect(string.equals_latin1(rt, given, code));
        },
    }
}

fn field(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Makes an options object { startTime: time }.
//
fn start_options(rt: *Runtime, time: f64) !Value {
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "startTime", number(time));
    return options;
}

test "mark makes a PerformanceMark with its start time, detail and fields" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    const options = try start_options(rt, 10);
    const detail = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "detail", detail);
    const mark = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "start"), options }));
    try testing.expect(string.equals_latin1(rt, try field(rt, mark, "name"), "start"));
    try testing.expect(string.equals_latin1(rt, try field(rt, mark, "entryType"), "mark"));
    try testing.expectEqual(number(10), try field(rt, mark, "startTime"));
    try testing.expectEqual(number(0), try field(rt, mark, "duration"));
    try testing.expectEqual(detail, try field(rt, mark, "detail"));
    const mark_class = try node_shared.state_get(rt, state, "PerformanceMark");
    const prototype = try field(rt, mark_class, "prototype");
    try testing.expectEqual(prototype, object.get_prototype_of(rt, mark) catch unreachable);

    const plain = try value_of(call_performance(rt, state, "mark", &.{ number(7), try start_options(rt, 2) }));
    try testing.expect(string.equals_latin1(rt, try field(rt, plain, "name"), "7"));
    try testing.expectEqual(value_module.null_value, try field(rt, plain, "detail"));
    const json = try node_shared.call_method(rt, plain, "toJSON", &.{});
    try testing.expectEqual(number(2), try field(rt, json, "startTime"));
    try testing.expectEqual(value_module.null_value, try field(rt, json, "detail"));
}

test "measure works out start and duration from marks, numbers and options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    _ = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "a"), try start_options(rt, 5) }));
    _ = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "b"), try start_options(rt, 15) }));

    const between = try value_of(call_performance(rt, state, "measure", &.{ text(rt, "ab"), text(rt, "a"), text(rt, "b") }));
    try testing.expectEqual(number(5), try field(rt, between, "startTime"));
    try testing.expectEqual(number(10), try field(rt, between, "duration"));
    try testing.expect(string.equals_latin1(rt, try field(rt, between, "entryType"), "measure"));

    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "start", text(rt, "a"));
    try node_shared.set_property(rt, options, "duration", number(3));
    const lasting = try value_of(call_performance(rt, state, "measure", &.{ text(rt, "a3"), options }));
    try testing.expectEqual(number(5), try field(rt, lasting, "startTime"));
    try testing.expectEqual(number(3), try field(rt, lasting, "duration"));

    const ending = object.create_plain_object(rt);
    try node_shared.set_property(rt, ending, "end", number(20));
    try node_shared.set_property(rt, ending, "duration", number(4));
    const before = try value_of(call_performance(rt, state, "measure", &.{ text(rt, "e"), ending }));
    try testing.expectEqual(number(16), try field(rt, before, "startTime"));

    try expect_code(rt, call_performance(rt, state, "measure", &.{ text(rt, "x"), text(rt, "nope") }), "DOMException");
    try expect_code(rt, call_performance(rt, state, "measure", &.{ text(rt, "x"), options, text(rt, "b") }), "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS");
    try node_shared.set_property(rt, options, "end", text(rt, "b"));
    try expect_code(rt, call_performance(rt, state, "measure", &.{ text(rt, "x"), options }), "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS");
    const negative = object.create_plain_object(rt);
    try node_shared.set_property(rt, negative, "start", number(-2));
    try expect_code(rt, call_performance(rt, state, "measure", &.{ text(rt, "x"), negative }), "ERR_PERFORMANCE_INVALID_TIMESTAMP");
    try expect_code(rt, call_performance(rt, state, "measure", &.{}), "ERR_MISSING_ARGS");
}

test "the entry buffers sort by start time, filter and clear" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    _ = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "late"), try start_options(rt, 30) }));
    _ = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "early"), try start_options(rt, 1) }));
    _ = try value_of(call_performance(rt, state, "measure", &.{ text(rt, "span"), text(rt, "early"), text(rt, "late") }));
    _ = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "early"), try start_options(rt, 1) }));

    const all = try value_of(call_performance(rt, state, "getEntries", &.{}));
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, all));
    const names = [_][]const u8{ "early", "early", "span", "late" };
    for (names, 0..) |name, index| {
        const entry = try node_shared.array_at(rt, all, index);
        try testing.expect(string.equals_latin1(rt, try field(rt, entry, "name"), name));
    }
    const marks = try value_of(call_performance(rt, state, "getEntriesByType", &.{text(rt, "mark")}));
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, marks));
    const unknown = try value_of(call_performance(rt, state, "getEntriesByType", &.{text(rt, "other")}));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, unknown));
    const named = try value_of(call_performance(rt, state, "getEntriesByName", &.{ text(rt, "early"), text(rt, "measure") }));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, named));

    _ = try value_of(call_performance(rt, state, "clearMarks", &.{text(rt, "early")}));
    const left = try value_of(call_performance(rt, state, "getEntries", &.{}));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, left));
    try expect_code(rt, call_performance(rt, state, "measure", &.{ text(rt, "x"), text(rt, "early") }), "DOMException");
    _ = try value_of(call_performance(rt, state, "clearMeasures", &.{}));
    const last = try value_of(call_performance(rt, state, "getEntries", &.{}));
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, last));
    try expect_code(rt, call_performance(rt, state, "clearMarks", &.{text(rt, "loopStart")}), "ERR_INVALID_ARG_VALUE");
}

test "constructors, brand checks and mark options give node's errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    for ([_][]const u8{ "PerformanceEntry", "PerformanceMeasure", "Performance" }) |name| {
        const constructor = try node_shared.state_get(rt, state, name);
        try expect_code(rt, test_runtime.outcome_of(rt, function.construct(rt, constructor, &.{}, constructor)), "ERR_ILLEGAL_CONSTRUCTOR");
    }
    const mark_class = try node_shared.state_get(rt, state, "PerformanceMark");
    try expect_code(rt, test_runtime.outcome_of(rt, function.construct(rt, mark_class, &.{}, mark_class)), "ERR_MISSING_ARGS");
    try expect_code(rt, test_runtime.outcome_of(rt, function.construct(rt, mark_class, &.{text(rt, "nodeStart")}, mark_class)), "ERR_INVALID_ARG_VALUE");
    try expect_code(rt, call_performance(rt, state, "mark", &.{ text(rt, "x"), try start_options(rt, -1) }), "ERR_PERFORMANCE_INVALID_TIMESTAMP");
    const wrong = object.create_plain_object(rt);
    try node_shared.set_property(rt, wrong, "startTime", text(rt, "soon"));
    try expect_code(rt, call_performance(rt, state, "mark", &.{ text(rt, "x"), wrong }), "validateNumber");
    try expect_code(rt, call_performance(rt, state, "mark", &.{}), "ERR_MISSING_ARGS");

    const performance = try node_shared.state_get(rt, state, "performance");
    const now = try field(rt, performance, "now");
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, now, object.create_plain_object(rt), &.{})), "ERR_INVALID_THIS");
    const entry_class = try node_shared.state_get(rt, state, "PerformanceEntry");
    const entry_prototype = try field(rt, entry_class, "prototype");
    const to_json = try field(rt, entry_prototype, "toJSON");
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, to_json, object.create_plain_object(rt), &.{})), "ERR_INVALID_THIS");
    try expect_code(rt, call_performance(rt, state, "setResourceTimingBufferSize", &.{}), "ERR_MISSING_ARGS");
}

test "now counts from the time origin and timeOrigin is on the wall clock" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    const first = value_module.to_number_unchecked(try value_of(call_performance(rt, state, "now", &.{})));
    const second = value_module.to_number_unchecked(try value_of(call_performance(rt, state, "now", &.{})));
    try testing.expect(first >= 0);
    try testing.expect(second >= first);
    const origin = node_performance.time_origin_timestamp(rt);
    try testing.expect(origin > 1e12);
    try testing.expectEqual(@floor(origin * 1000), origin * 1000);
}

test "nodeTiming reports the runtime's milestones and -1 for one not reached" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    const timing = try node_shared.state_get(rt, state, "nodeTiming");
    try testing.expect(string.equals_latin1(rt, try field(rt, timing, "name"), "node"));
    try testing.expect(string.equals_latin1(rt, try field(rt, timing, "entryType"), "node"));
    try testing.expectEqual(number(0), try field(rt, timing, "startTime"));
    try testing.expectEqual(number(0), try field(rt, timing, "nodeStart"));
    try testing.expectEqual(number(-1), try field(rt, timing, "loopStart"));
    try testing.expectEqual(number(-1), try field(rt, timing, "loopExit"));
    rt.milestones.loop_start = rt.loop_start_nanoseconds + 3_000_000;
    rt.milestones.loop_exit = rt.loop_start_nanoseconds + 9_500_000;
    rt.milestones.loop_idle_nanoseconds = 2_250_000;
    try testing.expectEqual(number(3), try field(rt, timing, "loopStart"));
    try testing.expectEqual(number(9.5), try field(rt, timing, "loopExit"));
    try testing.expectEqual(number(2.25), try field(rt, timing, "idleTime"));
    const json = try node_shared.call_method(rt, timing, "toJSON", &.{});
    try testing.expectEqual(number(9.5), try field(rt, json, "loopExit"));
    const entry_class = try node_shared.state_get(rt, state, "PerformanceEntry");
    const entry_prototype = try field(rt, entry_class, "prototype");
    const timing_prototype = try object.get_prototype_of(rt, timing);
    try testing.expectEqual(entry_prototype, try object.get_prototype_of(rt, timing_prototype));

    const measure = try value_of(call_performance(rt, state, "measure", &.{ text(rt, "loop"), text(rt, "loopStart"), text(rt, "loopExit") }));
    try testing.expectEqual(number(3), try field(rt, measure, "startTime"));
    try testing.expectEqual(number(6.5), try field(rt, measure, "duration"));
}

test "eventLoopUtilization gives zeros before the loop starts and differences of results" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    const zero = try value_of(call_performance(rt, state, "eventLoopUtilization", &.{}));
    try testing.expectEqual(number(0), try field(rt, zero, "idle"));
    try testing.expectEqual(number(0), try field(rt, zero, "utilization"));

    rt.milestones.loop_start = rt.loop_start_nanoseconds;
    rt.milestones.loop_idle_nanoseconds = 4_000_000;
    const first = object.create_plain_object(rt);
    try node_shared.set_property(rt, first, "idle", number(10));
    try node_shared.set_property(rt, first, "active", number(30));
    const second = object.create_plain_object(rt);
    try node_shared.set_property(rt, second, "idle", number(5));
    try node_shared.set_property(rt, second, "active", number(10));
    const difference = try value_of(call_performance(rt, state, "eventLoopUtilization", &.{ first, second }));
    try testing.expectEqual(number(5), try field(rt, difference, "idle"));
    try testing.expectEqual(number(20), try field(rt, difference, "active"));
    try testing.expectEqual(number(0.8), try field(rt, difference, "utilization"));

    const now = try value_of(call_performance(rt, state, "eventLoopUtilization", &.{}));
    try testing.expectEqual(number(4), try field(rt, now, "idle"));
    const since = try value_of(call_performance(rt, state, "eventLoopUtilization", &.{now}));
    try testing.expectEqual(number(0), try field(rt, since, "idle"));
    try testing.expect(value_module.to_number_unchecked(try field(rt, since, "active")) >= 0);
}

test "toJSON gives nodeTiming, timeOrigin and eventLoopUtilization and checks its receiver" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    const json = try value_of(call_performance(rt, state, "toJSON", &.{}));
    const timing = try node_shared.state_get(rt, state, "nodeTiming");
    try testing.expectEqual(timing, try field(rt, json, "nodeTiming"));
    try testing.expect(value_module.is_number(try field(rt, json, "timeOrigin")));
    const utilization = try field(rt, json, "eventLoopUtilization");
    try testing.expectEqual(number(0), try field(rt, utilization, "active"));
    const performance = try node_shared.state_get(rt, state, "performance");
    const to_json = try field(rt, performance, "toJSON");
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, to_json, object.create_plain_object(rt), &.{})), "ERR_INVALID_THIS");
}

//
// A fake observer callback: keeps the list and observer it was called with, and `this`, in
// its state.
//
fn fake_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "list", argument(call, 0));
    node_shared.state_set(rt, state, "observer", argument(call, 1));
    node_shared.state_set(rt, state, "this", call.this);
    return undefined_value;
}

//
// Makes a PerformanceObserver whose callback records its call in `seen`.
//
fn make_observer(rt: *Runtime, state: Value, seen: Value) !Value {
    const observer_class = try node_shared.state_get(rt, state, "PerformanceObserver");
    const callback = node_shared.make_plain_function(rt, fake_callback, "callback", 2, seen);
    return value_of(test_runtime.outcome_of(rt, function.construct(rt, observer_class, &.{callback}, observer_class)));
}

//
// Makes an array of the given strings.
//
fn string_array(rt: *Runtime, items: []const []const u8) !Value {
    const made = node_shared.make_array(rt);
    for (items) |item| {
        _ = try node_shared.array_push(rt, made, text(rt, item));
    }
    return made;
}

test "an observer gets the marks and measures of its types, sorted, in one immediate" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    const seen = node_shared.make_state(rt);
    const observer = try make_observer(rt, state, seen);
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "entryTypes", try string_array(rt, &.{ "mark", "bogus", "mark" }));
    _ = try value_of(test_runtime.outcome_of(rt, node_shared.call_method(rt, observer, "observe", &.{options})));
    _ = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "late"), try start_options(rt, 20) }));
    _ = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "early"), try start_options(rt, 5) }));
    _ = try value_of(call_performance(rt, state, "measure", &.{ text(rt, "span"), text(rt, "early"), text(rt, "late") }));
    try testing.expectEqual(@as(u64, 1), rt.immediates.items.len);
    try testing.expect(event_loop.run_immediates(rt) == .completed);
    try testing.expectEqual(observer, try node_shared.state_get(rt, seen, "observer"));
    try testing.expectEqual(observer, try node_shared.state_get(rt, seen, "this"));
    const list = try node_shared.state_get(rt, seen, "list");
    const entries = try node_shared.call_method(rt, list, "getEntries", &.{});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, entries));
    try testing.expect(string.equals_latin1(rt, try field(rt, try node_shared.array_at(rt, entries, 0), "name"), "early"));
    const named = try node_shared.call_method(rt, list, "getEntriesByName", &.{ text(rt, "late"), text(rt, "measure") });
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, named));
    const typed = try node_shared.call_method(rt, list, "getEntriesByType", &.{text(rt, "mark")});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, typed));
    try expect_code(rt, test_runtime.outcome_of(rt, node_shared.call_method(rt, list, "getEntriesByType", &.{})), "ERR_MISSING_ARGS");

    _ = try node_shared.call_method(rt, observer, "disconnect", &.{});
    _ = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "after"), try start_options(rt, 30) }));
    try testing.expect(!event_loop.has_pending_immediates(rt));
}

test "a single-type observer takes buffered entries and its records, and its options are checked" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    _ = try value_of(call_performance(rt, state, "mark", &.{ text(rt, "old"), try start_options(rt, 1) }));
    const seen = node_shared.make_state(rt);
    const observer = try make_observer(rt, state, seen);
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "type", text(rt, "mark"));
    try node_shared.set_property(rt, options, "buffered", value_module.true_value);
    _ = try value_of(test_runtime.outcome_of(rt, node_shared.call_method(rt, observer, "observe", &.{options})));
    const records = try node_shared.call_method(rt, observer, "takeRecords", &.{});
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, records));
    const empty = try node_shared.call_method(rt, observer, "takeRecords", &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, empty));

    const multiple = object.create_plain_object(rt);
    try node_shared.set_property(rt, multiple, "entryTypes", try string_array(rt, &.{"mark"}));
    try expect_code(rt, test_runtime.outcome_of(rt, node_shared.call_method(rt, observer, "observe", &.{multiple})), "DOMException");
    try node_shared.set_property(rt, multiple, "type", text(rt, "mark"));
    try expect_code(rt, test_runtime.outcome_of(rt, node_shared.call_method(rt, observer, "observe", &.{multiple})), "ERR_INVALID_ARG_VALUE");
    const nothing = object.create_plain_object(rt);
    try expect_code(rt, test_runtime.outcome_of(rt, node_shared.call_method(rt, observer, "observe", &.{nothing})), "ERR_MISSING_ARGS");
    const fresh = try make_observer(rt, state, seen);
    const not_array = object.create_plain_object(rt);
    try node_shared.set_property(rt, not_array, "entryTypes", text(rt, "mark"));
    try expect_code(rt, test_runtime.outcome_of(rt, node_shared.call_method(rt, fresh, "observe", &.{not_array})), "ERR_INVALID_ARG_TYPE");

    const observer_class = try node_shared.state_get(rt, state, "PerformanceObserver");
    const prototype = try field(rt, observer_class, "prototype");
    const take = try field(rt, prototype, "takeRecords");
    switch (test_runtime.outcome_of(rt, function.call(rt, take, object.create_plain_object(rt), &.{}))) {
        .value => return error.TestExpectedThrow,
        .thrown => {},
    }
    const supported = try field(rt, observer_class, "supportedEntryTypes");
    try testing.expectEqual(@as(u64, 10), try node_shared.array_length(rt, supported));
    const list_class = try node_shared.state_get(rt, state, "PerformanceObserverEntryList");
    try expect_code(rt, test_runtime.outcome_of(rt, function.construct(rt, list_class, &.{}, list_class)), "ERR_ILLEGAL_CONSTRUCTOR");
    const list_prototype = try field(rt, list_class, "prototype");
    const get_entries = try field(rt, list_prototype, "getEntries");
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, get_entries, object.create_plain_object(rt), &.{})), "ERR_INVALID_THIS");
}

//
// A fake function to timerify: returns its two arguments added, or for `new` an object
// holding the first as `x`.
//
fn fake_sum(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target != undefined_value) {
        const made = object.create_plain_object(rt);
        try node_shared.set_property(rt, made, "x", argument(call, 0));
        return made;
    }
    const left = value_module.to_number_unchecked(argument(call, 0));
    const right = value_module.to_number_unchecked(argument(call, 1));
    return number(left + right);
}

//
// A fake thenable's finally: keeps the callback it was given in the state and returns
// "chained".
//
fn fake_finally(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    node_shared.state_set(rt, node_shared.state_of(call), "onFinally", argument(call, 0));
    return text(rt, "chained");
}

//
// A fake function that returns the thenable in its state.
//
fn fake_thenable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.state_get(rt, node_shared.state_of(call), "thenable");
}

//
// Starts an observer of 'function' entries that records its call in `seen`.
//
fn observe_functions(rt: *Runtime, state: Value, seen: Value) !Value {
    const observer = try make_observer(rt, state, seen);
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "type", text(rt, "function"));
    _ = try value_of(test_runtime.outcome_of(rt, node_shared.call_method(rt, observer, "observe", &.{options})));
    return observer;
}

test "timerify names its function and queues a function entry with the call's arguments" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    const seen = node_shared.make_state(rt);
    _ = try observe_functions(rt, state, seen);
    const sum = node_shared.make_plain_function(rt, fake_sum, "sum", 2, state);
    const timed = try value_of(call_performance(rt, state, "timerify", &.{sum}));
    try testing.expect(string.equals_latin1(rt, try field(rt, timed, "name"), "timerified sum"));
    try testing.expectEqual(number(2), try field(rt, timed, "length"));
    const result = try value_of(test_runtime.outcome_of(rt, function.call(rt, timed, undefined_value, &.{ number(2), number(3) })));
    try testing.expectEqual(number(5), result);
    const made = try value_of(test_runtime.outcome_of(rt, function.construct(rt, timed, &.{number(7)}, timed)));
    try testing.expectEqual(number(7), try field(rt, made, "x"));
    try testing.expect(event_loop.run_immediates(rt) == .completed);

    const list = try node_shared.state_get(rt, seen, "list");
    const entries = try node_shared.call_method(rt, list, "getEntries", &.{});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, entries));
    const entry = try node_shared.array_at(rt, entries, 0);
    try testing.expect(string.equals_latin1(rt, try field(rt, entry, "name"), "sum"));
    try testing.expect(string.equals_latin1(rt, try field(rt, entry, "entryType"), "function"));
    try testing.expectEqual(number(3), try field(rt, entry, "1"));
    const detail = try field(rt, entry, "detail");
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, detail));
    const json = try node_shared.call_method(rt, entry, "toJSON", &.{});
    try testing.expectEqual(detail, try field(rt, json, "detail"));
    const prototype = try node_shared.property(rt, try node_shared.state_get(rt, state, "PerformanceNodeEntry"), "prototype");
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, prototype, define.key_of(rt, "detail"), &descriptor));
    const bad = function.call(rt, descriptor.getter, object.create_plain_object(rt), &.{});
    try expect_code(rt, test_runtime.outcome_of(rt, bad), "ERR_INVALID_THIS");
}

test "timerify records a thenable's call when it settles and checks its histogram option" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_performance(rt);
    const seen = node_shared.make_state(rt);
    _ = try observe_functions(rt, state, seen);
    const thenable_state = node_shared.make_state(rt);
    const thenable = object.create_plain_object(rt);
    try node_shared.set_property(rt, thenable, "finally", node_shared.make_plain_function(rt, fake_finally, "finally", 1, thenable_state));
    node_shared.state_set(rt, thenable_state, "thenable", thenable);
    const later = node_shared.make_plain_function(rt, fake_thenable, "later", 0, thenable_state);
    const timed = try value_of(call_performance(rt, state, "timerify", &.{later}));
    const result = try value_of(test_runtime.outcome_of(rt, function.call(rt, timed, undefined_value, &.{text(rt, "a")})));
    try testing.expect(string.equals_latin1(rt, result, "chained"));
    try testing.expect(!event_loop.has_pending_immediates(rt));
    const on_finally = try node_shared.state_get(rt, thenable_state, "onFinally");
    _ = try value_of(test_runtime.outcome_of(rt, function.call(rt, on_finally, thenable, &.{})));
    try testing.expect(event_loop.run_immediates(rt) == .completed);
    const list = try node_shared.state_get(rt, seen, "list");
    const entry = try node_shared.array_at(rt, try node_shared.call_method(rt, list, "getEntries", &.{}), 0);
    try testing.expect(string.equals_latin1(rt, try field(rt, entry, "name"), "later"));
    try testing.expect(string.equals_latin1(rt, try field(rt, entry, "0"), "a"));

    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "histogram", object.create_plain_object(rt));
    try expect_code(rt, call_performance(rt, state, "timerify", &.{ later, options }), "ERR_INVALID_ARG_TYPE");
}
