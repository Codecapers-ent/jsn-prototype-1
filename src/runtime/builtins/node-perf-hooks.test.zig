//
// Tests node-perf-hooks.zig: the export names and constants, the performance
// object's marks, measures and entries, the observer records, the illegal
// constructors, timerify, event loop utilization, resource timing, and the
// histograms with their readings, percentiles and statistics, against a full
// runtime. The module state is made from the real error constructors, event
// target classes and DOMException, with a structured clone the tests make
// that copies an object the way the real one copies a detail.
//

const std = @import("std");
const array = @import("../array.zig");
const bigint_module = @import("../bigint.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const inspect_module = @import("../inspect.zig");
const node_dom_exception = @import("node-dom-exception.zig");
const node_errors = @import("node-errors.zig");
const node_histogram = @import("node-histogram.zig");
const node_perf_hooks = @import("node-perf-hooks.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const promise_module = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it
// throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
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
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `value` is the number `expected`.
//
fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Returns the own enumerable string keys of `target` in Object.keys order, as
// an array value.
//
fn keys_of(rt: *Runtime, target: Value) !Value {
    const object_global = try node_shared.read_global(rt, "Object");
    return node_shared.call_method(rt, object_global, "keys", &.{target});
}

//
// Checks that the own enumerable string keys of `target`, in Object.keys
// order, are `expected`.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const keys = try keys_of(rt, target);
    try testing.expectEqual(@as(u64, expected.len), array.length_of(keys));
    for (expected, 0..) |name, index| {
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        try expect_text(rt, key, name);
    }
}

//
// Calls `target` with `this` and `arguments`, failing the test when it
// throws.
//
fn call(rt: *Runtime, target: Value, this: Value, arguments: []const Value) !Value {
    return function.call(rt, target, this, arguments);
}

//
// Calls method `name` of `target` with `arguments`.
//
fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    const method = try property(rt, target, name);
    return call(rt, method, target, arguments);
}

//
// Returns the value a call threw, failing the test when it returns instead.
// The pending exception is cleared, so later calls start clean.
//
fn thrown_of(rt: *Runtime, target: Value, this: Value, arguments: []const Value) !Value {
    _ = function.call(rt, target, this, arguments) catch {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        return thrown;
    };
    return error.TestExpectedThrow;
}

//
// Returns the value constructing `target` with `arguments` threw, failing
// the test when it returns instead.
//
fn construct_thrown(rt: *Runtime, target: Value, arguments: []const Value) !Value {
    _ = function.construct(rt, target, arguments, target) catch {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        return thrown;
    };
    return error.TestExpectedThrow;
}

//
// Checks that an error value holds the code `expected`.
//
fn expect_code(rt: *Runtime, thrown: Value, expected: []const u8) !void {
    try expect_text(rt, try property(rt, thrown, "code"), expected);
}

//
// Makes the module state and every module value, as the globals module
// evaluates, from the real error constructors, event target classes and
// DOMException, and a structured clone the tests make. Returns the state;
// the values are in it under their export names.
//
//
// Returns the getter of the own accessor property `name` of `target`, so a
// test can call it with a receiver node's getter refuses.
//
fn descriptor_getter(rt: *Runtime, target: Value, name: []const u8) !Value {
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, target, define.key_of(rt, name), &descriptor);
    try testing.expect(found);
    try testing.expect(descriptor.getter != undefined_value);
    return descriptor.getter;
}

fn make_module(rt: *Runtime) !Value {
    const errors_state = try node_errors.create_errors(rt);
    rt.node_errors_state = errors_state;
    const histogram_state = try node_histogram.create_module(rt);
    const dom_exception = try node_dom_exception.create_dom_exception(rt);
    const event_state = try @import("node-event-target.test.zig").make_event_target_state(rt);
    const event = try node_shared.state_get(rt, event_state, "Event");
    const event_target = try node_shared.state_get(rt, event_state, "EventTarget");
    const dependencies = node_shared.make_state(rt);
    for (node_perf_hooks.histogram_names) |name| {
        node_shared.state_set(rt, dependencies, name, try node_shared.state_get(rt, histogram_state, name));
    }
    node_shared.state_set(rt, dependencies, "EventTarget", event_target);
    node_shared.state_set(rt, dependencies, "Event", event);
    node_shared.state_set(rt, dependencies, "kTrustEvent", try node_shared.state_get(rt, event_state, "kTrustEvent"));
    node_shared.state_set(rt, dependencies, "DOMException", dom_exception);
    const clone = node_shared.make_plain_function(
        rt,
        clone_body,
        "structuredClone",
        1,
        dependencies,
    );
    node_shared.state_set(rt, dependencies, "structuredClone", clone);
    const state = try node_perf_hooks.init_module_state(rt, dependencies);
    _ = try node_perf_hooks.create_module_values(rt, state);
    return state;
}

//
// The structured clone the tests give the module: a shallow copy of an
// object, and the value itself otherwise, which is what a detail test reads.
//
fn clone_body(rt: *Runtime, native_call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = node_shared.state_of(native_call);
    const value = define.argument(native_call, 0);
    if (!node_shared.has_object_type(value)) {
        return value;
    }
    const object_global = try node_shared.read_global(rt, "Object");
    const made = object.create_plain_object(rt);
    return node_shared.call_method(rt, object_global, "assign", &.{ made, value });
}

//
// Returns a module value by its export name from the state make_module made.
//
fn module_value(rt: *Runtime, state: Value, name: []const u8) !Value {
    return node_shared.state_get(rt, state, name);
}

//
// Checks the export names, the class names and lengths, the performance
// object's prototype and methods, and the constants with their values and
// attributes.
//
test "the module values hold node's names, lengths and constants" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const cases = [_]struct { []const u8, []const u8, f64 }{
        .{ "Performance", "Performance", 0 },
        .{ "PerformanceEntry", "PerformanceEntry", 0 },
        .{ "PerformanceMark", "PerformanceMark", 1 },
        .{ "PerformanceMeasure", "PerformanceMeasure", 0 },
        .{ "PerformanceObserver", "PerformanceObserver", 1 },
        .{ "PerformanceObserverEntryList", "PerformanceObserverEntryList", 0 },
        .{ "PerformanceResourceTiming", "PerformanceResourceTiming", 0 },
        .{ "monitorEventLoopDelay", "monitorEventLoopDelay", 0 },
        .{ "eventLoopUtilization", "eventLoopUtilization", 2 },
        .{ "timerify", "timerify", 1 },
        .{ "createHistogram", "createHistogram", 0 },
        .{ "createSlidingWindowHistogram", "createSlidingWindowHistogram", 1 },
        .{ "importHistogram", "importHistogram", 1 },
    };
    for (cases) |case| {
        const held = try module_value(rt, state, case[0]);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try property(rt, held, "name"), case[1]);
        try expect_number(try property(rt, held, "length"), case[2]);
    }
    const performance = try module_value(rt, state, "performance");
    const performance_class = try module_value(rt, state, "Performance");
    const prototype = try property(rt, performance_class, "prototype");
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, performance));
    const method_names = [_][]const u8{
        "clearMarks", "clearMeasures", "clearResourceTimings", "getEntries",
        "getEntriesByName", "getEntriesByType", "mark", "measure", "now",
        "setResourceTimingBufferSize", "timeOrigin", "toJSON",
        "eventLoopUtilization", "nodeTiming", "markResourceTiming", "timerify",
        "onresourcetimingbufferfull",
    };
    const enumerable_names = [_][]const u8{
        "clearMarks", "clearMeasures", "clearResourceTimings", "getEntries",
        "getEntriesByName", "getEntriesByType", "mark", "measure", "now",
        "setResourceTimingBufferSize", "timeOrigin", "toJSON",
        "onresourcetimingbufferfull",
    };
    try expect_keys(rt, prototype, &enumerable_names);
    for (method_names) |name| {
        if (std.mem.eql(u8, name, "timeOrigin")) {
            continue;
        }
        if (std.mem.eql(u8, name, "onresourcetimingbufferfull")) {
            continue;
        }
        const held = try property(rt, prototype, name);
        try testing.expect(held != undefined_value);
    }
    const origin_getter = try descriptor_getter(rt, prototype, "timeOrigin");
    try expect_code(rt, try thrown_of(rt, origin_getter, prototype, &.{}), "ERR_INVALID_THIS");
    const full_getter = try descriptor_getter(
        rt,
        prototype,
        "onresourcetimingbufferfull",
    );
    try expect_code(rt, try thrown_of(rt, full_getter, prototype, &.{}), "ERR_INVALID_THIS");
    const utilization = try module_value(rt, state, "eventLoopUtilization");
    try testing.expectEqual(utilization, try property(rt, prototype, "eventLoopUtilization"));
    const timerify = try module_value(rt, state, "timerify");
    try testing.expectEqual(timerify, try property(rt, prototype, "timerify"));
    const now = try call_method(rt, performance, "now", &.{});
    try testing.expect(value_module.to_number_unchecked(now) >= 0);
    const origin = try property(rt, performance, "timeOrigin");
    try testing.expect(value_module.to_number_unchecked(origin) > 0);
    const node_timing = try property(rt, performance, "nodeTiming");
    try expect_text(rt, try property(rt, node_timing, "name"), "node");
    try expect_text(rt, try property(rt, node_timing, "entryType"), "node");
    try expect_number(try property(rt, node_timing, "startTime"), 0);
    try expect_number(try property(rt, node_timing, "loopStart"), -1);
    const constants = try module_value(rt, state, "constants");
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try testing.expectEqual(
        object_prototype,
        try object.get_prototype_of(rt, constants),
    );
    for (node_perf_hooks.constants_table) |constant| {
        try expect_number(try property(rt, constants, constant.name), constant.value);
        var descriptor: object.PropertyDescriptor = .{};
        const found = try object.get_own_property(
            rt,
            constants,
            define.key_of(rt, constant.name),
            &descriptor,
        );
        try testing.expect(found);
        const fields = object.descriptor_field;
        try testing.expect(descriptor.fields & fields.writable == 0);
        try testing.expect(descriptor.fields & fields.configurable == 0);
        try testing.expectEqual(
            constant.enumerable,
            descriptor.fields & fields.enumerable != 0,
        );
    }
    const observer = try module_value(rt, state, "PerformanceObserver");
    const supported = try property(rt, observer, "supportedEntryTypes");
    try testing.expectEqual(
        @as(u64, node_perf_hooks.supported_entry_types.len),
        array.length_of(supported),
    );
}

//
// Checks marks and measures: making them, reading the entries sorted by
// start time, measuring between marks and with options, clearing them, and
// the errors a missing mark and invalid options throw.
//
test "marks and measures are recorded and read back" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const performance = try module_value(rt, state, "performance");
    const detail = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        detail,
        "x",
        number(1),
        property_table.attribute.default_data,
    );
    const options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        options,
        "startTime",
        number(10),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        options,
        "detail",
        detail,
        property_table.attribute.default_data,
    );
    const mark_a = try call_method(rt, performance, "mark", &.{ text(rt, "a"), options });
    try expect_text(rt, try property(rt, mark_a, "name"), "a");
    try expect_text(rt, try property(rt, mark_a, "entryType"), "mark");
    try expect_number(try property(rt, mark_a, "startTime"), 10);
    try expect_number(try property(rt, mark_a, "duration"), 0);
    const held_detail = try property(rt, mark_a, "detail");
    try testing.expect(held_detail != detail);
    try expect_number(try property(rt, held_detail, "x"), 1);
    const mark_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        mark_options,
        "startTime",
        number(25),
        property_table.attribute.default_data,
    );
    _ = try call_method(rt, performance, "mark", &.{ text(rt, "b"), mark_options });
    const measure = try call_method(
        rt,
        performance,
        "measure",
        &.{ text(rt, "m"), text(rt, "a"), text(rt, "b") },
    );
    try expect_number(try property(rt, measure, "startTime"), 10);
    try expect_number(try property(rt, measure, "duration"), 15);
    try testing.expectEqual(value_module.null_value, try property(rt, measure, "detail"));
    const entries = try call_method(rt, performance, "getEntries", &.{});
    try testing.expectEqual(@as(u64, 3), array.length_of(entries));
    const by_name = try call_method(
        rt,
        performance,
        "getEntriesByName",
        &.{ text(rt, "a"), text(rt, "mark") },
    );
    try testing.expectEqual(@as(u64, 1), array.length_of(by_name));
    const by_type = try call_method(
        rt,
        performance,
        "getEntriesByType",
        &.{text(rt, "measure")},
    );
    try testing.expectEqual(@as(u64, 1), array.length_of(by_type));
    const measure_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        measure_options,
        "start",
        number(5),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        measure_options,
        "duration",
        number(7),
        property_table.attribute.default_data,
    );
    const second = try call_method(
        rt,
        performance,
        "measure",
        &.{ text(rt, "m2"), measure_options },
    );
    try expect_number(try property(rt, second, "startTime"), 5);
    try expect_number(try property(rt, second, "duration"), 7);
    const sorted = try call_method(rt, performance, "getEntries", &.{});
    const first = try object.get_property(rt, sorted, object.index_key(0));
    try expect_text(rt, try property(rt, first, "name"), "m2");
    const missing = try thrown_of(
        rt,
        try property(rt, performance, "measure"),
        performance,
        &.{ text(rt, "x"), text(rt, "nope") },
    );
    try expect_text(rt, try property(rt, missing, "name"), "SyntaxError");
    try expect_number(try property(rt, missing, "code"), 12);
    const bad_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        bad_options,
        "start",
        number(0),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        bad_options,
        "end",
        number(2),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        bad_options,
        "duration",
        number(1),
        property_table.attribute.default_data,
    );
    const invalid = try thrown_of(
        rt,
        try property(rt, performance, "measure"),
        performance,
        &.{ text(rt, "x"), bad_options },
    );
    try expect_code(rt, invalid, "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS");
    _ = try call_method(rt, performance, "clearMarks", &.{text(rt, "a")});
    const after_clear = try call_method(rt, performance, "getEntriesByType", &.{text(rt, "mark")});
    try testing.expectEqual(@as(u64, 1), array.length_of(after_clear));
    _ = try call_method(rt, performance, "clearMeasures", &.{});
    _ = try call_method(rt, performance, "clearMarks", &.{});
    const empty = try call_method(rt, performance, "getEntries", &.{});
    try testing.expectEqual(@as(u64, 0), array.length_of(empty));
    const no_name = try thrown_of(
        rt,
        try property(rt, performance, "mark"),
        performance,
        &.{},
    );
    try expect_code(rt, no_name, "ERR_MISSING_ARGS");
}

//
// Checks the entry classes: a PerformanceMark a program makes, its toJSON,
// and the illegal constructors of the other classes.
//
test "entry classes construct and refuse as node's do" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const mark_class = try module_value(rt, state, "PerformanceMark");
    const options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        options,
        "startTime",
        number(5),
        property_table.attribute.default_data,
    );
    const mark = try function.construct(
        rt,
        mark_class,
        &.{ text(rt, "made"), options },
        mark_class,
    );
    try expect_text(rt, try property(rt, mark, "name"), "made");
    try expect_number(try property(rt, mark, "startTime"), 5);
    const json = try call_method(rt, mark, "toJSON", &.{});
    try expect_keys(rt, json, &.{ "name", "entryType", "startTime", "duration", "detail" });
    const entry_class = try module_value(rt, state, "PerformanceEntry");
    const entry_prototype = try property(rt, entry_class, "prototype");
    const mark_prototype = try property(rt, mark_class, "prototype");
    try testing.expectEqual(
        entry_prototype,
        try object.get_prototype_of(rt, mark_prototype),
    );
    try testing.expectEqual(entry_class, try object.get_prototype_of(rt, mark_class));
    const illegal_names = [_][]const u8{
        "Performance", "PerformanceEntry", "PerformanceMeasure",
        "PerformanceObserverEntryList", "PerformanceResourceTiming",
    };
    for (illegal_names) |name| {
        const constructor = try module_value(rt, state, name);
        const thrown = try construct_thrown(rt, constructor, &.{});
        try expect_code(rt, thrown, "ERR_ILLEGAL_CONSTRUCTOR");
        const called = try thrown_of(rt, constructor, undefined_value, &.{});
        try expect_text(rt, try property(rt, called, "name"), "TypeError");
    }
    const negative = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        negative,
        "startTime",
        number(-1),
        property_table.attribute.default_data,
    );
    const thrown = try construct_thrown(rt, mark_class, &.{ text(rt, "x"), negative });
    try expect_code(rt, thrown, "ERR_PERFORMANCE_INVALID_TIMESTAMP");
}

//
// Checks the observer: observing marks, taking the records, the buffered
// form, disconnecting, and the errors invalid options throw. The callback
// records what it receives in an array the test reads after the delivery
// immediate runs through the event loop helpers the runtime gives tests.
//
test "the observer queues records and validates its options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const performance = try module_value(rt, state, "performance");
    const observer_class = try module_value(rt, state, "PerformanceObserver");
    const received = node_shared.make_array(rt);
    const callback = node_shared.make_plain_function(
        rt,
        observer_callback,
        "callback",
        2,
        received,
    );
    const observer = try function.construct(rt, observer_class, &.{callback}, observer_class);
    const options = object.create_plain_object(rt);
    const types = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, types, text(rt, "mark"));
    node_shared.define_data(
        rt,
        options,
        "entryTypes",
        types,
        property_table.attribute.default_data,
    );
    _ = try call_method(rt, observer, "observe", &.{options});
    _ = try call_method(rt, performance, "mark", &.{text(rt, "seen")});
    const records = try call_method(rt, observer, "takeRecords", &.{});
    try testing.expectEqual(@as(u64, 1), array.length_of(records));
    const record = try object.get_property(rt, records, object.index_key(0));
    try expect_text(rt, try property(rt, record, "name"), "seen");
    const empty = try call_method(rt, observer, "takeRecords", &.{});
    try testing.expectEqual(@as(u64, 0), array.length_of(empty));
    const buffered = try function.construct(rt, observer_class, &.{callback}, observer_class);
    const buffered_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        buffered_options,
        "type",
        text(rt, "mark"),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        buffered_options,
        "buffered",
        value_module.true_value,
        property_table.attribute.default_data,
    );
    _ = try call_method(rt, buffered, "observe", &.{buffered_options});
    const buffered_records = try call_method(rt, buffered, "takeRecords", &.{});
    try testing.expectEqual(@as(u64, 1), array.length_of(buffered_records));
    _ = try call_method(rt, observer, "disconnect", &.{});
    _ = try call_method(rt, performance, "mark", &.{text(rt, "unseen")});
    const after = try call_method(rt, observer, "takeRecords", &.{});
    try testing.expectEqual(@as(u64, 0), array.length_of(after));
    const bad_callback = try construct_thrown(rt, observer_class, &.{number(1)});
    try expect_code(rt, bad_callback, "ERR_INVALID_ARG_TYPE");
    const no_options = try thrown_of(
        rt,
        try property(rt, observer, "observe"),
        observer,
        &.{},
    );
    try expect_code(rt, no_options, "ERR_MISSING_ARGS");
    const both = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        both,
        "entryTypes",
        types,
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        both,
        "type",
        text(rt, "mark"),
        property_table.attribute.default_data,
    );
    const both_thrown = try thrown_of(
        rt,
        try property(rt, observer, "observe"),
        observer,
        &.{both},
    );
    try expect_code(rt, both_thrown, "ERR_INVALID_ARG_VALUE");
}

//
// The observer callback the tests give: records the entry names of the list
// it receives in the array in its first slot.
//
fn observer_callback(
    rt: *Runtime,
    native_call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const received = define.slots_of(native_call.callee)[0];
    const list = define.argument(native_call, 0);
    const entries = try node_shared.call_method(rt, list, "getEntries", &.{});
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, entries, index);
        const name = try node_shared.property(rt, entry, "name");
        _ = try node_shared.array_push(rt, received, name);
    }
    return undefined_value;
}

//
// Checks timerify and event loop utilization: the timerified function's
// name, length, result and function entry, and the utilization object's
// fields and differences.
//
test "timerify records a function entry and utilization reads" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const timerify = try module_value(rt, state, "timerify");
    const add = node_shared.make_plain_function(rt, add_body, "add", 2, state);
    const observer_class = try module_value(rt, state, "PerformanceObserver");
    const received = node_shared.make_array(rt);
    const callback = node_shared.make_plain_function(
        rt,
        observer_callback,
        "callback",
        2,
        received,
    );
    const observer = try function.construct(rt, observer_class, &.{callback}, observer_class);
    const observe_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        observe_options,
        "type",
        text(rt, "function"),
        property_table.attribute.default_data,
    );
    _ = try call_method(rt, observer, "observe", &.{observe_options});
    const timerified = try call(rt, timerify, undefined_value, &.{add});
    try expect_text(rt, try property(rt, timerified, "name"), "timerified add");
    try expect_number(try property(rt, timerified, "length"), 2);
    const result = try call(rt, timerified, undefined_value, &.{ number(2), number(3) });
    try expect_number(result, 5);
    const entries = try call_method(rt, observer, "takeRecords", &.{});
    try testing.expectEqual(@as(u64, 1), array.length_of(entries));
    const entry = try object.get_property(rt, entries, object.index_key(0));
    try expect_text(rt, try property(rt, entry, "name"), "add");
    try expect_number(try object.get_property(rt, entry, object.index_key(0)), 2);
    const bad = try thrown_of(rt, timerify, undefined_value, &.{number(1)});
    try expect_code(rt, bad, "ERR_INVALID_ARG_TYPE");
    const utilization_function = try module_value(rt, state, "eventLoopUtilization");
    const reading = try call(rt, utilization_function, undefined_value, &.{});
    try expect_keys(rt, reading, &.{ "idle", "active", "utilization" });
    const utilization = try property(rt, reading, "utilization");
    const value = value_module.to_number_unchecked(utilization);
    try testing.expect(value >= 0);
    try testing.expect(value <= 1);
    const difference = try call(rt, utilization_function, undefined_value, &.{reading});
    const active = try property(rt, difference, "active");
    try testing.expect(value_module.to_number_unchecked(active) >= 0);
}

//
// The function the timerify test wraps: adds its two arguments.
//
fn add_body(rt: *Runtime, native_call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = node_shared.state_of(native_call);
    const first = define.argument(native_call, 0);
    const second = define.argument(native_call, 1);
    const sum = value_module.to_number_unchecked(first) +
        value_module.to_number_unchecked(second);
    return number(sum);
}

//
// Checks resource timing: marking a resource entry, reading it back by type,
// the buffer size refusing entries beyond it, and clearing them.
//
test "resource timing entries are recorded and bounded" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const performance = try module_value(rt, state, "performance");
    const timing = object.create_plain_object(rt);
    const fields = [_]struct { []const u8, f64 }{
        .{ "startTime", 1 }, .{ "postRedirectStartTime", 2 },
        .{ "finalNetworkResponseStartTime", 8 }, .{ "endTime", 9 },
        .{ "encodedBodySize", 10 }, .{ "decodedBodySize", 20 },
    };
    for (fields) |entry| {
        node_shared.define_data(
            rt,
            timing,
            entry[0],
            number(entry[1]),
            property_table.attribute.default_data,
        );
    }
    const made = try call_method(
        rt,
        performance,
        "markResourceTiming",
        &.{
            timing,
            text(rt, "https://example.com/"),
            text(rt, "fetch"),
            undefined_value,
            text(rt, ""),
            undefined_value,
            number(200),
        },
    );
    try expect_text(rt, try property(rt, made, "entryType"), "resource");
    try expect_number(try property(rt, made, "duration"), 8);
    try expect_number(try property(rt, made, "transferSize"), 310);
    try expect_number(try property(rt, made, "responseStatus"), 200);
    try expect_text(rt, try property(rt, made, "initiatorType"), "fetch");
    try expect_number(try property(rt, made, "fetchStart"), 2);
    try expect_number(try property(rt, made, "responseStart"), 8);
    try expect_number(try property(rt, made, "responseEnd"), 9);
    try testing.expectEqual(
        undefined_value,
        try property(rt, made, "nextHopProtocol"),
    );
    const entries = try call_method(
        rt,
        performance,
        "getEntriesByType",
        &.{text(rt, "resource")},
    );
    try testing.expectEqual(@as(u64, 1), array.length_of(entries));
    _ = try call_method(rt, performance, "setResourceTimingBufferSize", &.{number(1)});
    _ = try call_method(
        rt,
        performance,
        "markResourceTiming",
        &.{
            timing,
            text(rt, "https://example.com/other"),
            text(rt, "fetch"),
            undefined_value,
            text(rt, ""),
            undefined_value,
            number(200),
        },
    );
    const bounded = try call_method(
        rt,
        performance,
        "getEntriesByType",
        &.{text(rt, "resource")},
    );
    try testing.expectEqual(@as(u64, 1), array.length_of(bounded));
    _ = try call_method(rt, performance, "clearResourceTimings", &.{});
    const cleared = try call_method(
        rt,
        performance,
        "getEntriesByType",
        &.{text(rt, "resource")},
    );
    try testing.expectEqual(@as(u64, 0), array.length_of(cleared));
}

//
// Checks a recordable histogram: recording, the readings and percentiles,
// reset, add and subtract, corrected recording, export and import, and the
// errors invalid values and options throw.
//
test "a recordable histogram records and reads back" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const create = try module_value(rt, state, "createHistogram");
    const histogram = try call(rt, create, undefined_value, &.{});
    try expect_number(try property(rt, histogram, "count"), 0);
    try expect_number(try property(rt, histogram, "max"), 0);
    const values = [_]f64{ 10, 20, 30, 40 };
    for (values) |value| {
        _ = try call_method(rt, histogram, "record", &.{number(value)});
    }
    try expect_number(try property(rt, histogram, "count"), 4);
    try expect_number(try property(rt, histogram, "min"), 10);
    try expect_number(try property(rt, histogram, "max"), 40);
    try expect_number(try property(rt, histogram, "mean"), 25);
    const stddev = try property(rt, histogram, "stddev");
    try testing.expectApproxEqAbs(
        @as(f64, 11.180339887498949),
        value_module.to_number_unchecked(stddev),
        0.000001,
    );
    try expect_number(try call_method(rt, histogram, "percentile", &.{number(50)}), 20);
    try expect_number(try call_method(rt, histogram, "percentile", &.{number(100)}), 40);
    const percentiles = try property(rt, histogram, "percentiles");
    const at_fifty = try node_shared.call_map(rt, percentiles, "get", &.{number(50)});
    try expect_number(at_fifty, 20);
    const exported = try call_method(rt, histogram, "export", &.{});
    const import_function = try module_value(rt, state, "importHistogram");
    const imported = try call(rt, import_function, undefined_value, &.{exported});
    try expect_number(try property(rt, imported, "count"), 4);
    try expect_number(try property(rt, imported, "min"), 10);
    const other = try call(rt, create, undefined_value, &.{});
    _ = try call_method(rt, other, "record", &.{number(50)});
    _ = try call_method(rt, histogram, "add", &.{other});
    try expect_number(try property(rt, histogram, "count"), 5);
    _ = try call_method(rt, histogram, "subtract", &.{other});
    try expect_number(try property(rt, histogram, "count"), 4);
    const corrected = try call(rt, create, undefined_value, &.{});
    _ = try call_method(
        rt,
        corrected,
        "recordCorrected",
        &.{ number(100), number(10) },
    );
    try expect_number(try property(rt, corrected, "count"), 10);
    _ = try call_method(rt, histogram, "reset", &.{});
    try expect_number(try property(rt, histogram, "count"), 0);
    try expect_number(try property(rt, histogram, "resetCount"), 2);
    const bad_value = try thrown_of(
        rt,
        try property(rt, histogram, "record"),
        histogram,
        &.{number(-1)},
    );
    try expect_code(rt, bad_value, "ERR_OUT_OF_RANGE");
    const bad_type = try thrown_of(
        rt,
        try property(rt, histogram, "record"),
        histogram,
        &.{text(rt, "x")},
    );
    try expect_code(rt, bad_type, "ERR_INVALID_ARG_TYPE");
    const bad_percentile = try thrown_of(
        rt,
        try property(rt, histogram, "percentile"),
        histogram,
        &.{number(0)},
    );
    try expect_code(rt, bad_percentile, "ERR_OUT_OF_RANGE");
    const options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        options,
        "lowest",
        number(0),
        property_table.attribute.default_data,
    );
    const bad_options = try thrown_of(rt, create, undefined_value, &.{options});
    try expect_code(rt, bad_options, "ERR_OUT_OF_RANGE");
}

//
// Checks the event loop delay monitor and the sliding window histogram:
// enabling and disabling, the resolution validation, recording into the
// window and taking its snapshot.
//
test "the delay monitor and sliding window work" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const monitor = try module_value(rt, state, "monitorEventLoopDelay");
    const eld = try call(rt, monitor, undefined_value, &.{});
    try expect_number(try property(rt, eld, "count"), 0);
    const enabled = try call_method(rt, eld, "enable", &.{});
    try testing.expectEqual(value_module.true_value, enabled);
    const enabled_again = try call_method(rt, eld, "enable", &.{});
    try testing.expectEqual(value_module.false_value, enabled_again);
    const disabled = try call_method(rt, eld, "disable", &.{});
    try testing.expectEqual(value_module.true_value, disabled);
    const disabled_again = try call_method(rt, eld, "disable", &.{});
    try testing.expectEqual(value_module.false_value, disabled_again);
    const options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        options,
        "resolution",
        number(0),
        property_table.attribute.default_data,
    );
    const bad = try thrown_of(rt, monitor, undefined_value, &.{options});
    try expect_code(rt, bad, "ERR_OUT_OF_RANGE");
    const create_sliding = try module_value(rt, state, "createSlidingWindowHistogram");
    const sliding_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        sliding_options,
        "chunks",
        number(2),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        sliding_options,
        "recordsPerChunk",
        number(2),
        property_table.attribute.default_data,
    );
    const sliding = try call(rt, create_sliding, undefined_value, &.{sliding_options});
    const values = [_]f64{ 1, 2, 3, 4, 5 };
    for (values) |value| {
        _ = try call_method(rt, sliding, "record", &.{number(value)});
    }
    const snapshot = try call_method(rt, sliding, "snapshot", &.{});
    try expect_number(try property(rt, snapshot, "count"), 3);
    try expect_number(try property(rt, snapshot, "min"), 3);
    try expect_number(try property(rt, snapshot, "max"), 5);
    _ = try call_method(rt, sliding, "reset", &.{});
    const empty = try call_method(rt, sliding, "snapshot", &.{});
    try expect_number(try property(rt, empty, "count"), 0);
    const no_chunks = try thrown_of(rt, create_sliding, undefined_value, &.{});
    try expect_code(rt, no_chunks, "ERR_INVALID_ARG_TYPE");
}

//
// Checks the pure helpers the module works its readings out with: measure
// time resolution, the percentile of sorted values, the t value table, the
// normal p-value and the comparison statistics.
//
test "the reading helpers work out node's values" {
    // The distributions of node-histogram.zig, histogram.cc's translation.
    try testing.expectApproxEqAbs(
        @as(f64, 3.182446305284263),
        node_histogram.student_t_upper_quantile(0.025, 3),
        0.000000001,
    );
    try testing.expectApproxEqAbs(
        @as(f64, 1.9623390808264074),
        node_histogram.student_t_upper_quantile(0.025, 1000),
        0.000000001,
    );
    try testing.expectApproxEqAbs(
        @as(f64, 0.975),
        node_histogram.student_t_cdf(node_histogram.student_t_upper_quantile(0.025, 9), 9),
        0.000000001,
    );
    try testing.expectApproxEqAbs(@as(f64, 0.5), node_histogram.regularized_incomplete_beta(2, 2, 0.5), 0.000000001);
    try testing.expectEqual(@as(f64, 0), node_histogram.regularized_incomplete_beta(2, 2, 0));
    try testing.expectEqual(@as(f64, 1), node_histogram.regularized_incomplete_beta(2, 2, 1));
    try testing.expectEqual(@as(f64, 0), node_histogram.c_lgamma(1));
    try testing.expectEqual(@as(f64, 0.5723649429247001), node_histogram.c_lgamma(0.5));
    try testing.expectEqual(@as(f64, 1), 2 * node_histogram.normal_cdf(-0.0));
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const mine = node_histogram.Histogram.create(rt, .{}).?;
    defer mine.release(rt);
    for ([_]i64{ 10, 20, 30, 40 }) |item| _ = mine.record(rt, item);
    const theirs = node_histogram.Histogram.create(rt, .{}).?;
    defer theirs.release(rt);
    for ([_]i64{ 12, 22, 32 }) |item| _ = theirs.record(rt, item);
    try testing.expectEqual(@as(i64, 20), mine.percentile(50));
    try testing.expectEqual(@as(i64, 40), mine.percentile(100));
    try testing.expectEqual(@as(f64, 0.25), mine.ks_test(theirs));
    try testing.expectEqual(@as(f64, 0), mine.cliffs_d(mine));
}

//
// Checks the audit fixes against node's behaviour: a constructor mark
// registering its time without buffering, read-only mark names, a duration
// alone measuring from the origin, name conversion, the frozen supported
// entry types, observer form changes and disconnect, bigint recording,
// subtracting missing values, and invalid export data.
//
test "the audit fixes follow node's checks and orders" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const performance = try module_value(rt, state, "performance");
    const mark_class = try module_value(rt, state, "PerformanceMark");
    const mark_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        mark_options,
        "startTime",
        number(4),
        property_table.attribute.default_data,
    );
    _ = try function.construct(
        rt,
        mark_class,
        &.{ text(rt, "registered"), mark_options },
        mark_class,
    );
    const entries = try call_method(rt, performance, "getEntries", &.{});
    try testing.expectEqual(@as(u64, 0), array.length_of(entries));
    const measure = try call_method(
        rt,
        performance,
        "measure",
        &.{ text(rt, "span"), text(rt, "registered"), number(9) },
    );
    try expect_number(try property(rt, measure, "duration"), 5);
    const readonly = try construct_thrown(rt, mark_class, &.{text(rt, "nodeStart")});
    try expect_code(rt, readonly, "ERR_INVALID_ARG_VALUE");
    const duration_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        duration_options,
        "duration",
        number(-1),
        property_table.attribute.default_data,
    );
    const duration_only = try call_method(
        rt,
        performance,
        "measure",
        &.{ text(rt, "duration-only"), duration_options },
    );
    try expect_number(try property(rt, duration_only, "startTime"), 0);
    const named = try call_method(rt, performance, "mark", &.{number(42)});
    try expect_text(rt, try property(rt, named, "name"), "42");
    const observer_class = try module_value(rt, state, "PerformanceObserver");
    const supported = try property(rt, observer_class, "supportedEntryTypes");
    const supported_again = try property(rt, observer_class, "supportedEntryTypes");
    try testing.expectEqual(supported, supported_again);
    const received = node_shared.make_array(rt);
    const callback = node_shared.make_plain_function(
        rt,
        observer_callback,
        "callback",
        2,
        received,
    );
    const observer = try function.construct(rt, observer_class, &.{callback}, observer_class);
    const type_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        type_options,
        "type",
        text(rt, "mark"),
        property_table.attribute.default_data,
    );
    _ = try call_method(rt, observer, "observe", &.{type_options});
    const types = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, types, text(rt, "mark"));
    const types_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        types_options,
        "entryTypes",
        types,
        property_table.attribute.default_data,
    );
    const change = try thrown_of(
        rt,
        try property(rt, observer, "observe"),
        observer,
        &.{types_options},
    );
    try expect_text(rt, try property(rt, change, "name"), "InvalidModificationError");
    _ = try call_method(rt, observer, "disconnect", &.{});
    _ = try call_method(rt, observer, "observe", &.{types_options});
    _ = try call_method(rt, observer, "disconnect", &.{});
    const create = try module_value(rt, state, "createHistogram");
    const histogram = try call(rt, create, undefined_value, &.{});
    const bigint = @import("../bigint.zig");
    _ = try call_method(rt, histogram, "record", &.{bigint.from_integer(rt, 10)});
    try expect_number(try property(rt, histogram, "count"), 1);
    const other = try call(rt, create, undefined_value, &.{});
    _ = try call_method(rt, other, "record", &.{number(99)});
    _ = try call_method(rt, histogram, "subtract", &.{other});
    try expect_number(try property(rt, histogram, "count"), 1);
    try expect_number(try property(rt, histogram, "resetCount"), 1);
    const import_function = try module_value(rt, state, "importHistogram");
    const uint8 = try node_shared.read_global(rt, "Uint8Array");
    const bytes = try function.construct(rt, uint8, &.{number(3)}, uint8);
    const invalid = try thrown_of(rt, import_function, undefined_value, &.{bytes});
    try expect_code(rt, invalid, "ERR_INVALID_ARG_VALUE");
}

//
// Checks the readings and text node gives where a value is exact: the
// utilization difference of two readings in node's order with no clamping,
// the inspect text of a mark, an observer and a histogram, the internal
// symbol properties of an entry and a histogram, recordDelta recording no
// value on its first call, and the percentiles of one value.
//
test "utilization, inspect text and internal symbols follow node" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const performance = try module_value(rt, state, "performance");
    const utilization_function = try module_value(rt, state, "eventLoopUtilization");
    const first = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        first,
        "idle",
        number(10),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        first,
        "active",
        number(30),
        property_table.attribute.default_data,
    );
    const second = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        second,
        "idle",
        number(30),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        second,
        "active",
        number(70),
        property_table.attribute.default_data,
    );
    const before_loop = try call(
        rt,
        utilization_function,
        undefined_value,
        &.{ first, second },
    );
    try expect_number(try property(rt, before_loop, "idle"), 0);
    try expect_number(try property(rt, before_loop, "active"), 0);
    try expect_number(try property(rt, before_loop, "utilization"), 0);
    node_shared.state_set(rt, state, "loopStarted", value_module.true_value);
    const difference = try call(
        rt,
        utilization_function,
        undefined_value,
        &.{ first, second },
    );
    try expect_number(try property(rt, difference, "idle"), -20);
    try expect_number(try property(rt, difference, "active"), -40);
    const empty = object.create_plain_object(rt);
    const nan_reading = try call(
        rt,
        utilization_function,
        undefined_value,
        &.{ empty, second },
    );
    const nan_idle = try property(rt, nan_reading, "idle");
    try testing.expect(std.math.isNan(value_module.to_number_unchecked(nan_idle)));
    const options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        options,
        "startTime",
        number(1),
        property_table.attribute.default_data,
    );
    const mark = try call_method(rt, performance, "mark", &.{ text(rt, "x"), options });
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const inspect_key = try node_shared.call_method(
        rt,
        symbol_constructor,
        "for",
        &.{text(rt, "nodejs.util.inspect.custom")},
    );
    const inspect_method = try object.get_property(rt, mark, inspect_key);
    const inspect_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        inspect_options,
        "depth",
        number(2),
        property_table.attribute.default_data,
    );
    const shown = try call(rt, inspect_method, mark, &.{ number(2), inspect_options });
    try expect_text(
        rt,
        shown,
        "PerformanceMark {\n  name: 'x',\n  entryType: 'mark',\n" ++
            "  startTime: 1,\n  duration: 0,\n  detail: null\n}",
    );
    const shallow_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        shallow_options,
        "depth",
        number(0),
        property_table.attribute.default_data,
    );
    const shallow = try call(rt, inspect_method, mark, &.{ number(0), shallow_options });
    try expect_text(rt, shallow, "PerformanceMark [Object]");
    const entry_symbols = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "getOwnPropertySymbols",
        &.{mark},
    );
    try testing.expectEqual(@as(u64, 5), array.length_of(entry_symbols));
    const create = try module_value(rt, state, "createHistogram");
    const histogram = try call(rt, create, undefined_value, &. {});
    _ = try call_method(rt, histogram, "recordDelta", &.{});
    try expect_number(try property(rt, histogram, "count"), 0);
    _ = try call_method(rt, histogram, "recordDelta", &.{});
    try expect_number(try property(rt, histogram, "count"), 1);
    _ = try call_method(rt, histogram, "reset", &.{});
    _ = try call_method(rt, histogram, "record", &.{number(100)});
    const percentiles = try property(rt, histogram, "percentiles");
    const size = try property(rt, percentiles, "size");
    try expect_number(size, 2);
    const histogram_symbols = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "getOwnPropertySymbols",
        &.{histogram},
    );
    try testing.expectEqual(@as(u64, 2), array.length_of(histogram_symbols));
    const observer_class = try module_value(rt, state, "PerformanceObserver");
    const prototype = try property(rt, observer_class, "prototype");
    const observer_symbols = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "getOwnPropertySymbols",
        &.{prototype},
    );
    try testing.expectEqual(@as(u64, 4), array.length_of(observer_symbols));
}

//
// Checks the secondary resource buffer against node's processing: entries
// beyond the buffer size wait in the secondary buffer, and enlarging the
// buffer before the delivery copies them in again on each pass until the
// buffer is full, firing the event on each pass. Also checks the
// Mann-Whitney u statistic is the first histogram's wins and the mean
// confidence interval uses the t distribution value.
//
test "secondary resource buffer and histogram statistics follow node" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const performance = try module_value(rt, state, "performance");
    _ = try call_method(rt, performance, "setResourceTimingBufferSize", &.{number(2)});
    const timing = object.create_plain_object(rt);
    const timing_fields = [_][]const u8{ "startTime", "endTime" };
    for (timing_fields) |name| {
        node_shared.define_data(
            rt,
            timing,
            name,
            number(1),
            property_table.attribute.default_data,
        );
    }
    const global = try node_shared.read_global(rt, "globalThis");
    const names = [_][]const u8{ "u0", "u1", "u2", "u3", "u4" };
    for (names) |name| {
        _ = try call_method(rt, performance, "markResourceTiming", &.{
            timing,
            text(rt, name),
            text(rt, "fetch"),
            global,
            text(rt, ""),
            undefined_value,
            number(200),
        });
    }
    const buffered = try call_method(
        rt,
        performance,
        "getEntriesByType",
        &.{text(rt, "resource")},
    );
    try testing.expectEqual(@as(u64, 2), array.length_of(buffered));
    _ = try call_method(rt, performance, "setResourceTimingBufferSize", &.{number(10)});
    const deliver = define.create_function(
        rt,
        node_perf_hooks.deliver_buffer_full_body,
        text(rt, "deliverBufferFull"),
        0,
    );
    define.slots_of(deliver)[0] = state;
    _ = try call(rt, deliver, undefined_value, &.{});
    const filled = try call_method(
        rt,
        performance,
        "getEntriesByType",
        &.{text(rt, "resource")},
    );
    try testing.expectEqual(@as(u64, 10), array.length_of(filled));
    const third = try node_shared.array_at(rt, filled, 2);
    try expect_text(rt, try property(rt, third, "name"), "u2");
    const eighth = try node_shared.array_at(rt, filled, 7);
    try expect_text(rt, try property(rt, eighth, "name"), "u4");
    const create_histogram = try module_value(rt, state, "createHistogram");
    const mine = try call(rt, create_histogram, undefined_value, &.{});
    const theirs = try call(rt, create_histogram, undefined_value, &.{});
    var value: f64 = 10;
    while (value <= 100) : (value += 10) {
        _ = try call_method(rt, mine, "record", &.{number(value)});
    }
    const their_values = [_]f64{ 15, 25, 35, 45 };
    for (their_values) |their_value| {
        _ = try call_method(rt, theirs, "record", &.{number(their_value)});
    }
    const mann_whitney = try call_method(rt, mine, "mannWhitneyTest", &.{theirs});
    try expect_number(try property(rt, mann_whitney, "uStatistic"), 30);
    const mean_ci = try call_method(rt, mine, "meanCI", &.{});
    const lower = try property(rt, mean_ci, "lower");
    try testing.expectApproxEqAbs(
        @as(f64, 33.34149410331884),
        value_module.to_number_unchecked(lower),
        0.000000001,
    );
    const upper = try property(rt, mean_ci, "upper");
    try testing.expectApproxEqAbs(
        @as(f64, 76.65850589668116),
        value_module.to_number_unchecked(upper),
        0.000000001,
    );
}

//
// The 'resourcetimingbufferfull' listener of the dispatch test: records in
// the array in its first slot the event's type, its isTrusted and whether its
// target is the performance object in its second slot.
//
fn buffer_full_listener(
    rt: *Runtime,
    native_call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const received = define.slots_of(native_call.callee)[0];
    const performance = define.slots_of(native_call.callee)[1];
    const event = define.argument(native_call, 0);
    _ = try node_shared.array_push(rt, received, try property(rt, event, "type"));
    _ = try node_shared.array_push(rt, received, try property(rt, event, "isTrusted"));
    const target = try property(rt, event, "target");
    _ = try node_shared.array_push(rt, received, value_module.from_boolean(target == performance));
    return undefined_value;
}

//
// Checks dispatchBufferFull: a full resource buffer makes the delivery
// dispatch a trusted 'resourcetimingbufferfull' Event on performance, as
// node's bufferResourceTiming schedules it.
//
test "a full resource buffer dispatches a trusted resourcetimingbufferfull event" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const performance = try module_value(rt, state, "performance");
    const received = node_shared.make_array(rt);
    const listener = define.create_function(rt, buffer_full_listener, text(rt, "listener"), 1);
    define.slots_of(listener)[0] = received;
    define.slots_of(listener)[1] = performance;
    _ = try call_method(rt, performance, "addEventListener", &.{
        text(rt, "resourcetimingbufferfull"),
        listener,
    });
    _ = try node_perf_hooks.dispatch_buffer_full(rt, state, "resourcetimingbufferfull");
    try testing.expectEqual(@as(u64, 3), array.length_of(received));
    try expect_text(rt, try node_shared.array_at(rt, received, 0), "resourcetimingbufferfull");
    try testing.expectEqual(value_module.from_boolean(true), try node_shared.array_at(rt, received, 1));
    try testing.expectEqual(value_module.from_boolean(true), try node_shared.array_at(rt, received, 2));
}

//
// The observer callback the delivery test gives: records in the array in its
// first slot whether this is the observer argument and how many entries the
// list holds.
//
fn observer_delivery_callback(
    rt: *Runtime,
    native_call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const received = define.slots_of(native_call.callee)[0];
    const list = define.argument(native_call, 0);
    const observer = define.argument(native_call, 1);
    const same = value_module.from_boolean(native_call.this == observer);
    _ = try node_shared.array_push(rt, received, same);
    const entries = try node_shared.call_method(rt, list, "getEntries", &.{});
    const count = try node_shared.array_length(rt, entries);
    _ = try node_shared.array_push(rt, received, number(@floatFromInt(count)));
    return undefined_value;
}

//
// Checks observer delivery: the callback runs with this set to the observer,
// and an observer whose records were taken, and a buffered observer with no
// buffered entries, still receive a callback with an empty entry list.
//
test "observer callback this is the observer and empty delivery fires" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const performance = try module_value(rt, state, "performance");
    const observer_class = try module_value(rt, state, "PerformanceObserver");
    const received = node_shared.make_array(rt);
    const callback = node_shared.make_plain_function(
        rt,
        observer_delivery_callback,
        "callback",
        2,
        received,
    );
    const taker = try function.construct(rt, observer_class, &.{callback}, observer_class);
    const mark_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        mark_options,
        "type",
        text(rt, "mark"),
        property_table.attribute.default_data,
    );
    _ = try call_method(rt, taker, "observe", &.{mark_options});
    _ = try call_method(rt, performance, "mark", &.{text(rt, "taken")});
    const taken = try call_method(rt, taker, "takeRecords", &.{});
    try testing.expectEqual(@as(u64, 1), array.length_of(taken));
    const buffered = try function.construct(rt, observer_class, &.{callback}, observer_class);
    const buffered_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        buffered_options,
        "type",
        text(rt, "measure"),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        buffered_options,
        "buffered",
        value_module.true_value,
        property_table.attribute.default_data,
    );
    _ = try call_method(rt, buffered, "observe", &.{buffered_options});
    const deliver = node_shared.make_plain_function(
        rt,
        node_perf_hooks.deliver_observers_body,
        "deliver",
        0,
        state,
    );
    _ = try call(rt, deliver, undefined_value, &.{});
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, received));
    try testing.expectEqual(
        value_module.true_value,
        try node_shared.array_at(rt, received, 0),
    );
    try expect_number(try node_shared.array_at(rt, received, 1), 0);
    try testing.expectEqual(
        value_module.true_value,
        try node_shared.array_at(rt, received, 2),
    );
    try expect_number(try node_shared.array_at(rt, received, 3), 0);
}

//
// Checks nodeTiming and event loop utilization read the runtime milestones:
// the loop start, loop exit and idle milliseconds recorded there.
//
test "nodeTiming and utilization read the runtime milestones" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    rt.milestones.loop_start = rt.loop_start_nanoseconds + 5_000_000;
    rt.milestones.loop_exit = rt.loop_start_nanoseconds + 50_000_000;
    rt.milestones.loop_idle_nanoseconds = 30_000_000;
    const performance = try module_value(rt, state, "performance");
    const timing = try property(rt, performance, "nodeTiming");
    try expect_number(try property(rt, timing, "loopStart"), 5);
    try expect_number(try property(rt, timing, "loopExit"), 50);
    try expect_number(try property(rt, timing, "idleTime"), 30);
    const utilization_function = try module_value(rt, state, "eventLoopUtilization");
    const reading = try call(rt, utilization_function, undefined_value, &.{});
    try expect_number(try property(rt, reading, "idle"), 30);
    const active = try property(rt, reading, "active");
    try testing.expect(value_module.to_number_unchecked(active) >= 0);
}

//
// Checks a histogram counts recorded values in buckets as node counts them:
// the empty bigint readings, the bucket readings of large values, the
// percentiles, and the count and distribution at a value.
//
test "histogram readings come from bucket counts" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const create_histogram = try module_value(rt, state, "createHistogram");
    const histogram = try call(rt, create_histogram, undefined_value, &.{});
    const empty_min = try property(rt, histogram, "minBigInt");
    const largest = bigint_module.from_integer(rt, 9223372036854775807);
    try testing.expect(bigint_module.const_of(empty_min).eql(bigint_module.const_of(largest)));
    const values = [_]f64{ 1, 2, 3, 1000, 2047, 2048, 2049, 123456, 1000000000000 };
    for (values) |value| {
        _ = try call_method(rt, histogram, "record", &.{number(value)});
    }
    _ = try call_method(rt, histogram, "record", &.{bigint_module.from_integer(rt, 5)});
    try expect_number(try property(rt, histogram, "count"), 10);
    try expect_number(try property(rt, histogram, "max"), 1000190509055);
    try expect_number(try property(rt, histogram, "mean"), 99992220424.4);
    const stddev = try property(rt, histogram, "stddev");
    try testing.expectApproxEqAbs(
        @as(f64, 299976617725.2022),
        value_module.to_number_unchecked(stddev),
        0.001,
    );
    try expect_number(try call_method(rt, histogram, "countAt", &.{number(2049)}), 2);
    try expect_number(try call_method(rt, histogram, "cdf", &.{number(2048)}), 0.8);
    try expect_number(try call_method(rt, histogram, "percentile", &.{number(75)}), 2049);
    const percentiles = try property(rt, histogram, "percentiles");
    const at_75 = try call_method(rt, percentiles, "get", &.{number(75)});
    try expect_number(at_75, 2048);
    const at_100 = try call_method(rt, percentiles, "get", &.{number(100)});
    try expect_number(at_100, 999653638144);
}

//
// Checks the exponentially weighted readings of a limited histogram and the
// burn rate read from them, and that bigint options are checked as node
// checks them.
//
test "histogram weighted readings and bigint options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const create_histogram = try module_value(rt, state, "createHistogram");
    const options = object.create_plain_object(rt);
    const fields = [_]struct { []const u8, f64 }{
        .{ "lowest", 1 }, .{ "highest", 100 }, .{ "figures", 2 },
        .{ "halfLife", 2 }, .{ "threshold", 10 },
    };
    for (fields) |entry| {
        node_shared.define_data(
            rt,
            options,
            entry[0],
            number(entry[1]),
            property_table.attribute.default_data,
        );
    }
    const histogram = try call(rt, create_histogram, undefined_value, &.{options});
    const values = [_]f64{ 5, 50, 101 };
    for (values) |value| {
        _ = try call_method(rt, histogram, "record", &.{number(value)});
    }
    _ = try call_method(rt, histogram, "record", &.{bigint_module.from_integer(rt, 200)});
    _ = try call_method(rt, histogram, "record", &.{number(7)});
    _ = try call_method(rt, histogram, "record", &.{number(99)});
    const ewma_mean = try property(rt, histogram, "ewmaMean");
    try testing.expectApproxEqAbs(
        @as(f64, 39.53627355414031),
        value_module.to_number_unchecked(ewma_mean),
        0.000000001,
    );
    const burn = try call_method(rt, histogram, "burnRate", &.{number(0.99)});
    try testing.expectApproxEqAbs(
        @as(f64, 43.93398282201783),
        value_module.to_number_unchecked(burn),
        0.000000001,
    );
    const bigint_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        bigint_options,
        "lowest",
        bigint_module.from_integer(rt, 0),
        property_table.attribute.default_data,
    );
    const thrown = try thrown_of(rt, create_histogram, undefined_value, &.{bigint_options});
    try expect_code(rt, thrown, "ERR_OUT_OF_RANGE");
}

//
// Checks the module helpers directly: value makers, field readers and
// writers, name bytes, the read only mark names, timestamp validation,
// entry type support, list membership and measure time resolution for
// every combination of start, end and duration.
//
test "module helpers cover values fields names and measure times" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    try expect_number(node_perf_hooks.number_value(-2.5), -2.5);
    try expect_number(node_perf_hooks.number_value(0), 0);
    try testing.expectEqual(
        value_module.true_value,
        node_perf_hooks.boolean_value(true),
    );
    try testing.expectEqual(
        value_module.false_value,
        node_perf_hooks.boolean_value(false),
    );
    const held = object.create_plain_object(rt);
    node_perf_hooks.set_field(rt, held, "count", number(3));
    node_perf_hooks.set_field(rt, held, "ready", value_module.true_value);
    node_perf_hooks.set_field(rt, held, "label", text(rt, "held"));
    try expect_number(try node_perf_hooks.field(rt, held, "count"), 3);
    try testing.expectEqual(@as(f64, 3), try node_perf_hooks.number_field(rt, held, "count"));
    try testing.expect(try node_perf_hooks.boolean_field(rt, held, "ready"));
    node_perf_hooks.set_field(rt, held, "ready", value_module.false_value);
    try testing.expect(!try node_perf_hooks.boolean_field(rt, held, "ready"));
    try expect_text(rt, try node_perf_hooks.field(rt, held, "label"), "held");
    try testing.expectEqual(
        undefined_value,
        try node_perf_hooks.field(rt, held, "missing"),
    );
    try testing.expectEqualStrings("mark", node_perf_hooks.name_bytes(rt, text(rt, "mark")));
    try testing.expectEqualStrings("", node_perf_hooks.name_bytes(rt, text(rt, "")));
    try testing.expectEqualStrings(
        "measure",
        node_perf_hooks.latin1_bytes(rt, text(rt, "measure")),
    );
    const readonly_names = [_][]const u8{
        "nodeStart", "v8Start", "environment", "loopStart", "loopExit",
        "bootstrapComplete",
    };
    for (readonly_names) |name| {
        try testing.expect(node_perf_hooks.is_readonly_mark(rt, text(rt, name)));
    }
    try testing.expect(!node_perf_hooks.is_readonly_mark(rt, text(rt, "mine")));
    try testing.expect(!node_perf_hooks.is_readonly_mark(rt, text(rt, "")));
    try testing.expect(!node_perf_hooks.is_readonly_mark(rt, text(rt, "nodeStartx")));
    try testing.expectEqual(
        @as(f64, 0),
        try node_perf_hooks.validate_timestamp(rt, state, "startTime", number(0)),
    );
    try testing.expectEqual(
        @as(f64, 12.5),
        try node_perf_hooks.validate_timestamp(rt, state, "startTime", number(12.5)),
    );
    try testing.expectError(
        error.Thrown,
        node_perf_hooks.validate_timestamp(rt, state, "startTime", number(-1)),
    );
    rt.pending_exception = undefined_value;
    try testing.expectError(
        error.Thrown,
        node_perf_hooks.validate_timestamp(rt, state, "startTime", text(rt, "1")),
    );
    rt.pending_exception = undefined_value;
    try testing.expectError(
        error.Thrown,
        node_perf_hooks.validate_timestamp(rt, state, "startTime", undefined_value),
    );
    rt.pending_exception = undefined_value;
    for (node_perf_hooks.supported_entry_types) |name| {
        try testing.expect(node_perf_hooks.is_supported_entry_type(rt, text(rt, name)));
    }
    try testing.expect(!node_perf_hooks.is_supported_entry_type(rt, text(rt, "bogus")));
    try testing.expect(!node_perf_hooks.is_supported_entry_type(rt, number(1)));
    try testing.expect(!node_perf_hooks.is_supported_entry_type(rt, undefined_value));
    const list = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, list, text(rt, "mark"));
    _ = try node_shared.array_push(rt, list, number(7));
    _ = try node_shared.array_push(rt, list, text(rt, "measure"));
    try testing.expect(try node_perf_hooks.array_holds(rt, list, text(rt, "mark")));
    try testing.expect(try node_perf_hooks.array_holds(rt, list, text(rt, "measure")));
    try testing.expect(!try node_perf_hooks.array_holds(rt, list, text(rt, "resource")));
    try testing.expect(!try node_perf_hooks.array_holds(rt, list, number(7)));
    try testing.expect(try node_perf_hooks.array_holds_value(rt, list, number(7)));
    try testing.expect(!try node_perf_hooks.array_holds_value(rt, list, number(8)));
    try testing.expect(!try node_perf_hooks.array_holds_value(rt, list, held));
    const joined = try node_perf_hooks.join_text_number(rt, 12.5, " units");
    try expect_text(rt, joined, "12.5 units");
    const detail = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        detail,
        "x",
        number(9),
        property_table.attribute.default_data,
    );
    const cloned = try node_perf_hooks.clone_detail(rt, state, detail);
    try testing.expect(cloned != detail);
    try expect_number(try property(rt, cloned, "x"), 9);
    try expect_number(try node_perf_hooks.clone_detail(rt, state, number(4)), 4);
    try testing.expectEqual(@as(f64, -1), node_perf_hooks.milestone_milliseconds(rt, 0));
    try testing.expect(node_perf_hooks.now_milliseconds(rt) >= 0);
    try testing.expect(node_perf_hooks.loop_idle_milliseconds(rt) >= 0);
    try testing.expect(node_perf_hooks.time_origin(rt) > 0);
    const reading = node_perf_hooks.current_utilization_reading(rt, 0);
    try testing.expect(reading.idle >= 0);
    try testing.expect(reading.active >= 0);
    const later = node_perf_hooks.current_utilization_reading(
        rt,
        node_perf_hooks.now_milliseconds(rt) + 100000,
    );
    try testing.expectEqual(@as(f64, 0), later.active);
    const resolved_cases = [_]struct {
        start: ?f64,
        end: ?f64,
        duration: ?f64,
        want_start: f64,
        want_end: f64,
    }{
        .{ .start = null, .end = null, .duration = null, .want_start = 0, .want_end = 100 },
        .{ .start = 10, .end = null, .duration = null, .want_start = 10, .want_end = 100 },
        .{ .start = 10, .end = 40, .duration = null, .want_start = 10, .want_end = 40 },
        .{ .start = 10, .end = null, .duration = 5, .want_start = 10, .want_end = 15 },
        .{ .start = null, .end = 40, .duration = null, .want_start = 0, .want_end = 40 },
        .{ .start = null, .end = 40, .duration = 5, .want_start = 35, .want_end = 40 },
        .{ .start = null, .end = null, .duration = 5, .want_start = 0, .want_end = 100 },
        .{ .start = 0, .end = 0, .duration = null, .want_start = 0, .want_end = 0 },
    };
    // calculateStartDuration with each options object, where an end of 100 in the table is
    // the time of the call, now().
    for (resolved_cases) |case| {
        const options = object.create_plain_object(rt);
        if (case.start) |given| try node_shared.set_property(rt, options, "start", number(given));
        if (case.end) |given| try node_shared.set_property(rt, options, "end", number(given));
        if (case.duration) |given| try node_shared.set_property(rt, options, "duration", number(given));
        const before = node_perf_hooks.now_milliseconds(rt);
        const resolved = try node_perf_hooks.calculate_start_duration(rt, state, options, undefined_value);
        const after = node_perf_hooks.now_milliseconds(rt);
        try testing.expectEqual(case.want_start, resolved.start);
        const end = resolved.start + resolved.duration;
        if (case.want_end == 100) {
            try testing.expect(end >= before and end <= after);
        } else {
            try testing.expectEqual(case.want_end, end);
        }
    }
    const valid_types = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, valid_types, text(rt, "mark"));
    _ = try node_shared.array_push(rt, valid_types, text(rt, "bogus"));
    _ = try node_shared.array_push(rt, valid_types, text(rt, "mark"));
    _ = try node_shared.array_push(rt, valid_types, number(3));
    _ = try node_shared.array_push(rt, valid_types, text(rt, "measure"));
    const kept_types = try node_perf_hooks.validate_entry_types(rt, state, valid_types);
    try testing.expectEqual(@as(u64, 2), array.length_of(kept_types));
    const first_type = try object.get_property(rt, kept_types, object.index_key(0));
    try expect_text(rt, first_type, "mark");
    const second_type = try object.get_property(rt, kept_types, object.index_key(1));
    try expect_text(rt, second_type, "measure");
    try testing.expectError(
        error.Thrown,
        node_perf_hooks.validate_entry_types(rt, state, text(rt, "mark")),
    );
    rt.pending_exception = undefined_value;
}

//
// Checks mark and measure validation beyond the recorded forms: read only
// names, bad options, bad timestamps, missing marks at either end, the
// options and end mark combination, and entry reading and clearing by
// name and type, including names with no entries.
//
test "marks measures and entry reading cover validation edges" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const performance = try module_value(rt, state, "performance");
    const mark_method = try property(rt, performance, "mark");
    const measure_method = try property(rt, performance, "measure");
    const readonly_names = [_][]const u8{
        "nodeStart", "v8Start", "environment", "loopStart", "loopExit",
        "bootstrapComplete",
    };
    for (readonly_names) |name| {
        const thrown = try thrown_of(rt, mark_method, performance, &.{text(rt, name)});
        try expect_code(rt, thrown, "ERR_INVALID_ARG_VALUE");
    }
    const bad_options = try thrown_of(
        rt,
        mark_method,
        performance,
        &.{ text(rt, "mine"), number(3) },
    );
    try expect_code(rt, bad_options, "ERR_INVALID_ARG_TYPE");
    const array_options = node_shared.make_array(rt);
    const array_thrown = try thrown_of(
        rt,
        mark_method,
        performance,
        &.{ text(rt, "mine"), array_options },
    );
    try expect_code(rt, array_thrown, "ERR_INVALID_ARG_TYPE");
    const text_start = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        text_start,
        "startTime",
        text(rt, "soon"),
        property_table.attribute.default_data,
    );
    const text_thrown = try thrown_of(
        rt,
        mark_method,
        performance,
        &.{ text(rt, "mine"), text_start },
    );
    try expect_code(rt, text_thrown, "ERR_INVALID_ARG_TYPE");
    const negative_start = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        negative_start,
        "startTime",
        number(-5),
        property_table.attribute.default_data,
    );
    const negative_thrown = try thrown_of(
        rt,
        mark_method,
        performance,
        &.{ text(rt, "mine"), negative_start },
    );
    try expect_code(rt, negative_thrown, "ERR_PERFORMANCE_INVALID_TIMESTAMP");
    const null_options = try call_method(
        rt,
        performance,
        "mark",
        &.{ text(rt, "at-null"), value_module.null_value },
    );
    try expect_text(rt, try property(rt, null_options, "name"), "at-null");
    const numbered = try call_method(rt, performance, "mark", &.{number(42)});
    try expect_text(rt, try property(rt, numbered, "name"), "42");
    const no_measure_name = try thrown_of(rt, measure_method, performance, &.{});
    try expect_code(rt, no_measure_name, "ERR_MISSING_ARGS");
    const numbered_measure = try thrown_of(
        rt,
        measure_method,
        performance,
        &.{number(42)},
    );
    try expect_code(rt, numbered_measure, "ERR_INVALID_ARG_TYPE");
    const missing_start = try thrown_of(
        rt,
        measure_method,
        performance,
        &.{ text(rt, "m"), text(rt, "missing-start") },
    );
    try expect_text(rt, try property(rt, missing_start, "name"), "SyntaxError");
    const start_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        start_options,
        "startTime",
        number(20),
        property_table.attribute.default_data,
    );
    _ = try call_method(rt, performance, "mark", &.{ text(rt, "begin"), start_options });
    const missing_end = try thrown_of(
        rt,
        measure_method,
        performance,
        &.{ text(rt, "m"), text(rt, "begin"), text(rt, "missing-end") },
    );
    try expect_text(rt, try property(rt, missing_end, "name"), "SyntaxError");
    const numeric_end = try call_method(
        rt,
        performance,
        "measure",
        &.{ text(rt, "to-number"), text(rt, "begin"), number(35) },
    );
    try expect_number(try property(rt, numeric_end, "startTime"), 20);
    try expect_number(try property(rt, numeric_end, "duration"), 15);
    const negative_end = try thrown_of(
        rt,
        measure_method,
        performance,
        &.{ text(rt, "m"), text(rt, "begin"), number(-1) },
    );
    try expect_code(rt, negative_end, "ERR_PERFORMANCE_INVALID_TIMESTAMP");
    const options_and_end = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        options_and_end,
        "start",
        number(1),
        property_table.attribute.default_data,
    );
    const both_thrown = try thrown_of(
        rt,
        measure_method,
        performance,
        &.{ text(rt, "m"), options_and_end, text(rt, "begin") },
    );
    try expect_code(rt, both_thrown, "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS");
    const end_duration = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        end_duration,
        "end",
        number(50),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        end_duration,
        "duration",
        number(10),
        property_table.attribute.default_data,
    );
    const from_end = try call_method(
        rt,
        performance,
        "measure",
        &.{ text(rt, "from-end"), end_duration },
    );
    try expect_number(try property(rt, from_end, "startTime"), 40);
    try expect_number(try property(rt, from_end, "duration"), 10);
    const mark_start = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        mark_start,
        "start",
        text(rt, "begin"),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        mark_start,
        "duration",
        number(5),
        property_table.attribute.default_data,
    );
    const from_mark = try call_method(
        rt,
        performance,
        "measure",
        &.{ text(rt, "from-mark"), mark_start },
    );
    try expect_number(try property(rt, from_mark, "startTime"), 20);
    try expect_number(try property(rt, from_mark, "duration"), 5);
    const detail_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        detail_options,
        "start",
        number(1),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        detail_options,
        "end",
        number(2),
        property_table.attribute.default_data,
    );
    node_shared.define_data(
        rt,
        detail_options,
        "detail",
        text(rt, "note"),
        property_table.attribute.default_data,
    );
    const with_detail = try call_method(
        rt,
        performance,
        "measure",
        &.{ text(rt, "noted"), detail_options },
    );
    try expect_text(rt, try property(rt, with_detail, "detail"), "note");
    const by_missing_name = try call_method(
        rt,
        performance,
        "getEntriesByName",
        &.{text(rt, "missing-name")},
    );
    try testing.expectEqual(@as(u64, 0), array.length_of(by_missing_name));
    const by_wrong_type = try call_method(
        rt,
        performance,
        "getEntriesByName",
        &.{ text(rt, "begin"), text(rt, "measure") },
    );
    try testing.expectEqual(@as(u64, 0), array.length_of(by_wrong_type));
    const by_right_type = try call_method(
        rt,
        performance,
        "getEntriesByName",
        &.{ text(rt, "begin"), text(rt, "mark") },
    );
    try testing.expectEqual(@as(u64, 1), array.length_of(by_right_type));
    const by_unknown_type = try call_method(
        rt,
        performance,
        "getEntriesByType",
        &.{text(rt, "bogus")},
    );
    try testing.expectEqual(@as(u64, 0), array.length_of(by_unknown_type));
    const no_by_name = try thrown_of(
        rt,
        try property(rt, performance, "getEntriesByName"),
        performance,
        &.{},
    );
    try expect_code(rt, no_by_name, "ERR_MISSING_ARGS");
    const no_by_type = try thrown_of(
        rt,
        try property(rt, performance, "getEntriesByType"),
        performance,
        &.{},
    );
    try expect_code(rt, no_by_type, "ERR_MISSING_ARGS");
    _ = try call_method(rt, performance, "clearMarks", &.{text(rt, "missing-name")});
    _ = try call_method(rt, performance, "clearMeasures", &.{text(rt, "missing-name")});
    const readonly_clear = try thrown_of(
        rt,
        try property(rt, performance, "clearMarks"),
        performance,
        &.{text(rt, "nodeStart")},
    );
    try expect_code(rt, readonly_clear, "ERR_INVALID_ARG_VALUE");
    _ = try call_method(rt, performance, "clearMeasures", &.{text(rt, "noted")});
    const noted_left = try call_method(
        rt,
        performance,
        "getEntriesByName",
        &.{text(rt, "noted")},
    );
    try testing.expectEqual(@as(u64, 0), array.length_of(noted_left));
    const buffer_method = try property(rt, performance, "setResourceTimingBufferSize");
    const no_size = try thrown_of(rt, buffer_method, performance, &.{});
    try expect_code(rt, no_size, "ERR_MISSING_ARGS");
    _ = try call_method(rt, performance, "setResourceTimingBufferSize", &.{number(2)});
    _ = try call_method(rt, performance, "setResourceTimingBufferSize", &.{number(-1)});
    _ = try call_method(
        rt,
        performance,
        "setResourceTimingBufferSize",
        &.{number(std.math.inf(f64))},
    );
    const now_value = try call_method(rt, performance, "now", &.{});
    try testing.expect(value_module.to_number_unchecked(now_value) >= 0);
    const json = try call_method(rt, performance, "toJSON", &.{});
    try expect_keys(
        rt,
        json,
        &.{ "nodeTiming", "timeOrigin", "eventLoopUtilization" },
    );
}

//
// Inspects a value as util.inspect does and compares the text.
//
fn expect_inspected(rt: *Runtime, value: Value, expected: []const u8) !void {
    var shown: inspect_module.Text = .empty;
    defer shown.deinit(runtime_state.system_allocator(rt));
    try inspect_module.inspect(rt, &shown, value);
    try testing.expectEqualStrings(expected, shown.items);
}

//
// Makes a histogram from createHistogram and records the values into it.
//
fn histogram_of(rt: *Runtime, state: Value, values: []const f64) !Value {
    const create = try module_value(rt, state, "createHistogram");
    const histogram = try call(rt, create, undefined_value, &.{});
    for (values) |value| {
        _ = try call_method(rt, histogram, "record", &.{number(value)});
    }
    return histogram;
}

//
// Makes an array of numbers.
//
fn number_array(rt: *Runtime, values: []const f64) !Value {
    var held: [16]Value = undefined;
    for (values, 0..) |value, index| {
        held[index] = number(value);
    }
    return array.create_array_from(rt, held[0..values.len]);
}

//
// Checks node v26's histogram analysis methods against what node gives for the same
// values: welchTest, logBuckets, linearBuckets, percentileCI, percentilesAt and diff, each
// shown through inspect, and the errors each throws for a bad argument.
//
test "histogram analysis methods give node's results and errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    // The expected readings are x86_64 node's, which rounds each multiply and add twice.
    node_histogram.fuses_multiply_add = false;
    defer node_histogram.note_platform(rt);
    const histogram = try histogram_of(rt, state, &.{ 1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144, 233 });
    const small = try histogram_of(rt, state, &.{ 2, 3, 5, 8 });
    const other = try histogram_of(rt, state, &.{ 2, 3, 4, 6, 9 });
    // The p-value and interval rest on the log gamma function, whose last digits differ
    // between C libraries, so they are compared to twelve significant digits.
    const welch = try call_method(rt, histogram, "welchTest", &.{other});
    const welch_interval = try property(rt, welch, "confidenceInterval");
    const welch_expected = [_]struct { Value, []const u8, f64 }{
        .{ welch, "tStatistic", 2.202632900564079 },
        .{ welch, "degreesOfFreedom", 11.078163992422168 },
        .{ welch, "pValue", 0.04969101053228786 },
        .{ welch_interval, "lower", 0.07373513589751468 },
        .{ welch_interval, "upper", 91.65959819743583 },
    };
    for (welch_expected) |entry| {
        const found = value_module.to_number_unchecked(try property(rt, entry[0], entry[1]));
        try testing.expectApproxEqRel(entry[2], found, 1e-12);
    }
    try expect_inspected(rt, try call_method(rt, histogram, "logBuckets", &.{ number(1), number(2) }),
        "Map(9) {\n  1 => 1,\n  2 => 1,\n  4 => 1,\n  8 => 2,\n  16 => 1,\n  32 => 1,\n  64 => 2,\n  128 => 1,\n  256 => 2\n}");
    try expect_inspected(rt, try call_method(rt, histogram, "logBuckets", &.{ number(10), number(10) }),
        "Map(3) { 10 => 5, 100 => 5, 1000 => 2 }");
    const sparse = try histogram_of(rt, state, &.{ 3, 7 });
    try expect_inspected(rt, try call_method(rt, sparse, "logBuckets", &.{ number(2), number(3) }),
        "Map(3) { 2 => 0, 6 => 1, 18 => 1 }");
    try expect_inspected(rt, try call_method(rt, sparse, "linearBuckets", &.{number(2)}),
        "Map(4) { 2 => 0, 4 => 1, 6 => 0, 8 => 1 }");
    try expect_inspected(rt, try call_method(rt, histogram, "linearBuckets", &.{number(50)}),
        "Map(5) { 50 => 8, 100 => 2, 150 => 1, 200 => 0, 250 => 1 }");
    try expect_inspected(rt, try call_method(rt, histogram, "percentileCI", &.{number(50)}),
        "[Object: null prototype] { value: 13, lower: 3, upper: 89 }");
    const confidence = object.create_plain_object(rt);
    node_shared.define_data(rt, confidence, "confidence", number(0.9), property_table.attribute.default_data);
    try expect_inspected(rt, try call_method(rt, histogram, "percentileCI", &.{ number(90), confidence }),
        "[Object: null prototype] { value: 144, lower: 55, upper: 233 }");
    try expect_inspected(rt, try call_method(rt, histogram, "percentilesAt", &.{try number_array(rt, &.{ 99, 10, 50 })}),
        "Map(3) { 10 => 1, 50 => 13, 99 => 233 }");
    try expect_inspected(rt, try call_method(rt, histogram, "diff", &.{small}),
        "Histogram {\n  min: 1,\n  max: 233,\n  mean: 73.75,\n  exceeds: 0,\n  stddev: 74.35178209027676,\n  skewness: 1.0837056037574944,\n  kurtosis: -0.056850476131570904,\n  count: 8,\n  percentiles: Map(6) {\n    0 => 1,\n    50 => 34,\n    75 => 89,\n    87.5 => 144,\n    93.75 => 233,\n    100 => 233\n  }\n}");
    try expect_inspected(rt, histogram,
        "Histogram {\n  min: 1,\n  max: 233,\n  mean: 50.666666666666664,\n  exceeds: 0,\n  stddev: 68.9411987775734,\n  skewness: 1.6093503270759475,\n  kurtosis: 1.466172260555977,\n  count: 12,\n  percentiles: Map(6) {\n    0 => 1,\n    50 => 13,\n    75 => 55,\n    87.5 => 144,\n    93.75 => 233,\n    100 => 233\n  }\n}");
    const plain = object.create_plain_object(rt);
    const bad_confidence = object.create_plain_object(rt);
    node_shared.define_data(rt, bad_confidence, "confidence", number(2), property_table.attribute.default_data);
    const bad_calls = [_]struct { []const u8, []const Value, []const u8 }{
        .{ "diff", &.{other}, "ERR_INVALID_ARG_VALUE" },
        .{ "diff", &.{plain}, "ERR_INVALID_ARG_TYPE" },
        .{ "welchTest", &.{number(1)}, "ERR_INVALID_ARG_TYPE" },
        .{ "logBuckets", &.{ number(0), number(2) }, "ERR_OUT_OF_RANGE" },
        .{ "logBuckets", &.{ number(1), number(1) }, "ERR_OUT_OF_RANGE" },
        .{ "logBuckets", &.{}, "ERR_INVALID_ARG_TYPE" },
        .{ "linearBuckets", &.{number(0)}, "ERR_OUT_OF_RANGE" },
        .{ "percentileCI", &.{number(101)}, "ERR_OUT_OF_RANGE" },
        .{ "percentileCI", &.{ number(50), bad_confidence }, "ERR_OUT_OF_RANGE" },
        .{ "percentileCI", &.{ number(50), number(0.99) }, "ERR_INVALID_ARG_TYPE" },
        .{ "percentilesAt", &.{number(5)}, "ERR_INVALID_ARG_TYPE" },
        .{ "percentilesAt", &.{try number_array(rt, &.{200})}, "ERR_OUT_OF_RANGE" },
    };
    for (bad_calls) |case| {
        const method = try property(rt, histogram, case[0]);
        const thrown = try thrown_of(rt, method, histogram, case[1]);
        try expect_code(rt, thrown, case[2]);
    }
}

//
// Calls qrde with options and returns the settled promise's state and result, after the
// queued jobs run, or the thrown value as a rejection where the call throws at once.
//
fn qrde_outcome(rt: *Runtime, histogram: Value, options: Value) !struct { u64, Value } {
    const method = try property(rt, histogram, "qrde");
    const result = function.call(rt, method, histogram, &.{options}) catch {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        return .{ 2, thrown };
    };
    // The QRDE job's AfterThreadPoolWork resolves the promise from an immediate, as node's
    // resolves it once the thread pool is done.
    _ = promise_module.run_jobs(rt);
    _ = @import("../event-loop.zig").run_immediates(rt);
    _ = promise_module.run_jobs(rt);
    const layout = promise_module.promise_of(result);
    return .{ layout.state, layout.result };
}

//
// Checks qrde's representation and option checks as node's: the probabilities a bins
// option or the default hundred bins give, the quantile ends at the smallest and largest
// values, the counts and dequantize form, and the rejections for bad options.
//
test "histogram qrde gives node's representation and rejects bad options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const histogram = try histogram_of(rt, state, &.{ 1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144, 233 });
    const default_outcome = try qrde_outcome(rt, histogram, undefined_value);
    try testing.expectEqual(@as(u64, 1), default_outcome[0]);
    const result = default_outcome[1];
    try expect_number(try property(rt, try property(rt, result, "probabilities"), "length"), 101);
    try expect_number(try property(rt, try property(rt, result, "densities"), "length"), 100);
    try expect_number(try property(rt, result, "bucketCount"), 12);
    try expect_number(try property(rt, result, "corrections"), 0);
    try expect_text(rt, try property(rt, result, "dequantize"), "hdr");
    try expect_inspected(rt, try property(rt, result, "count"), "12n");
    const bins = object.create_plain_object(rt);
    node_shared.define_data(rt, bins, "bins", number(4), property_table.attribute.default_data);
    const binned = try qrde_outcome(rt, histogram, bins);
    try testing.expectEqual(@as(u64, 1), binned[0]);
    try expect_inspected(rt, try property(rt, binned[1], "probabilities"),
        "Float64Array(5) [ 0, 0.25, 0.5, 0.75, 1 ]");
    const quantiles = try property(rt, binned[1], "quantiles");
    try expect_number(try property(rt, quantiles, "0"), 1);
    try expect_number(try property(rt, quantiles, "4"), 233);
    const chosen = object.create_plain_object(rt);
    node_shared.define_data(rt, chosen, "probabilities", try number_array(rt, &.{ 0, 0.5, 1 }), property_table.attribute.default_data);
    node_shared.define_data(rt, chosen, "dequantize", text(rt, "all"), property_table.attribute.default_data);
    node_shared.define_data(rt, chosen, "cache", value_module.true_value, property_table.attribute.default_data);
    const picked = try qrde_outcome(rt, histogram, chosen);
    try testing.expectEqual(@as(u64, 1), picked[0]);
    try expect_text(rt, try property(rt, picked[1], "dequantize"), "all");
    try expect_inspected(rt, try property(rt, picked[1], "probabilities"), "Float64Array(3) [ 0, 0.5, 1 ]");
    const bad = [_]struct { []const u8, Value, []const u8 }{
        .{ "probabilities", try number_array(rt, &.{ 0.25, 0.75 }), "ERR_INVALID_ARG_VALUE" },
        .{ "probabilities", try number_array(rt, &.{ 0, 0.5, 0.2, 1 }), "ERR_INVALID_ARG_VALUE" },
        .{ "dequantize", text(rt, "x"), "ERR_INVALID_ARG_VALUE" },
        .{ "cache", number(1), "ERR_INVALID_ARG_TYPE" },
        .{ "bins", number(0), "ERR_OUT_OF_RANGE" },
    };
    for (bad) |case| {
        const options = object.create_plain_object(rt);
        node_shared.define_data(rt, options, case[0], case[1], property_table.attribute.default_data);
        const outcome = try qrde_outcome(rt, histogram, options);
        try testing.expectEqual(@as(u64, 2), outcome[0]);
        try expect_code(rt, outcome[1], case[2]);
    }
    const both = object.create_plain_object(rt);
    node_shared.define_data(rt, both, "bins", number(2), property_table.attribute.default_data);
    node_shared.define_data(rt, both, "probabilities", try number_array(rt, &.{ 0, 1 }), property_table.attribute.default_data);
    const mixed = try qrde_outcome(rt, histogram, both);
    try testing.expectEqual(@as(u64, 2), mixed[0]);
    try expect_code(rt, mixed[1], "ERR_INVALID_ARG_VALUE");
}
