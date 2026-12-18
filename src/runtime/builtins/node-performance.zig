//
// Implements node:internal/globals/performance and node:perf_hooks in Zig: the global
// `performance` object and the user timing classes, translated from node v26.15.0's
// lib/internal/perf/performance.js, performance_entry.js, usertiming.js and utils.js and the
// entry buffers of observe.js, and node:perf_hooks, which gives them as a module, as
// lib/perf_hooks.js does. `performance.now()` counts milliseconds from the time origin, the
// moment the runtime started, and `performance.timeOrigin` is that moment on the
// wall clock. Marks and measures go into node's global buffers, which getEntries,
// getEntriesByName and getEntriesByType read, sorted by start time.
//
// `performance.nodeTiming` is nodetiming.js's PerformanceNodeTiming and
// `performance.eventLoopUtilization` is event_loop_utilization.js, both read from the
// milestones the runtime records. jsn has no separate start of Node.js or V8, so nodeStart and
// v8Start are the time origin, 0; environment is when the realm was ready, bootstrapComplete
// when the globals were, loopStart and loopExit when the event loop started and ran out of
// work, and idleTime the time the loop spent sleeping. nodeTiming has no uvMetricsInfo or
// uvMetricsInfoBigInt, since jsn's loop is not libuv's.
//
// Not translated yet, as docs/scope.md lists: PerformanceObserver and the observers an entry
// is queued for, PerformanceResourceTiming and markResourceTiming, timerify, the histograms,
// monitorEventLoopDelay and the 'resourcetimingbufferfull' event. node-modules.zig evaluates the modules by
// calling evaluate_performance_globals and evaluate_perf_hooks here. docs/node-modules.md
// explains how native modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_event_target = @import("node-event-target.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_util = @import("node-util.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The names node:internal/globals/performance exports, in the order its cells are filled.
//
pub const export_names = [_][]const u8{
    "Performance",
    "PerformanceEntry",
    "PerformanceMark",
    "PerformanceMeasure",
    "eventLoopUtilization",
    "performance",
};

//
// The names node:perf_hooks exports: its exports object as the default export and each of
// its properties as a named export, in the order lib/perf_hooks.js put them on the object.
//
pub const perf_hooks_export_names = [_][]const u8{
    "default",
    "Performance",
    "PerformanceEntry",
    "PerformanceMark",
    "PerformanceMeasure",
    "eventLoopUtilization",
    "performance",
};

//
// The error constructors and validators the module reads from node:internal/errors.
//
const error_names = [_][]const u8{
    "ERR_ILLEGAL_CONSTRUCTOR",
    "ERR_INVALID_ARG_VALUE",
    "ERR_INVALID_THIS",
    "ERR_MISSING_ARGS",
    "ERR_PERFORMANCE_INVALID_TIMESTAMP",
    "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS",
    "inspect",
    "validateNumber",
    "validateObject",
    "validateString",
};

//
// The names of nodeTiming's read-only attributes, which a mark may not take.
//
const node_timing_names = [_][]const u8{
    "nodeStart",
    "v8Start",
    "environment",
    "loopStart",
    "loopExit",
    "bootstrapComplete",
};

//
// The warning count past which a buffer of marks or measures warns, node's
// kPerformanceEntryBufferWarnSize.
//
const buffer_warn_size: f64 = 1e6;

//
// Fills node:internal/globals/performance's exports and defines the globals: the
// Performance, PerformanceEntry, PerformanceMark and PerformanceMeasure classes, not
// enumerable, and `performance`, enumerable, as node puts them on the global object. Its
// dependencies are node:internal/errors, node:internal/globals/dom-exception,
// node:internal/globals/event-target, node:internal/globals/clone and
// node:internal/globals/process.
//
pub fn evaluate_performance_globals(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    node_shared.state_set(rt, state, "DOMException", try node_modules.dependency_export(rt, index, 1, "DOMException"));
    const event_target = try node_modules.dependency_export(rt, index, 2, "EventTarget");
    node_shared.state_set(rt, state, "structuredClone", try node_modules.dependency_export(rt, index, 3, "structuredClone"));
    node_shared.state_set(rt, state, "process", try node_modules.dependency_export(rt, index, 4, "default"));
    try create_performance(rt, state, event_target);
    const performance_class = try node_shared.state_get(rt, state, "Performance");
    const entry_class = try node_shared.state_get(rt, state, "PerformanceEntry");
    const mark_class = try node_shared.state_get(rt, state, "PerformanceMark");
    const measure_class = try node_shared.state_get(rt, state, "PerformanceMeasure");
    const performance = try node_shared.state_get(rt, state, "performance");
    for (export_names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        try node_modules.set_export(rt, index, name, value);
    }
    node_shared.define_global(rt, "Performance", performance_class, false);
    node_shared.define_global(rt, "PerformanceEntry", entry_class, false);
    node_shared.define_global(rt, "PerformanceMark", mark_class, false);
    node_shared.define_global(rt, "PerformanceMeasure", measure_class, false);
    node_shared.define_global(rt, "performance", performance, true);
}

//
// Makes the module's classes and the performance object into `state`, which already holds
// the error constructors, validators, DOMException, structuredClone and process the module
// reads, with the entry buffers and mark times empty and the time origin read now.
// `event_target` is the EventTarget class Performance extends.
//
pub fn create_performance(rt: *Runtime, state: Value, event_target: Value) Thrown!void {
    node_shared.state_set(rt, state, "entries", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "markTimings", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "markEntryBuffer", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "measureEntryBuffer", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "resourceTimingBuffer", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "resourceTimingBufferSizeLimit", value_module.from_number(250));
    node_shared.state_set(rt, state, "warnedMark", value_module.false_value);
    node_shared.state_set(rt, state, "warnedMeasure", value_module.false_value);
    node_shared.state_set(rt, state, "timeOrigin", value_module.from_number(time_origin_timestamp(rt)));

    const inspect_key = try node_url.inspect_custom_key(rt);
    const entry_class = create_entry_class(rt, state, inspect_key);
    node_shared.state_set(rt, state, "PerformanceEntry", entry_class);
    const mark_class = try create_detail_class(rt, state, entry_class, "PerformanceMark", construct_mark, 1);
    node_shared.state_set(rt, state, "PerformanceMark", mark_class);
    const measure_class = try create_detail_class(rt, state, entry_class, "PerformanceMeasure", construct_measure, 0);
    node_shared.state_set(rt, state, "PerformanceMeasure", measure_class);
    const node_timing_class = create_node_timing_class(rt, state, entry_class, inspect_key);
    node_shared.state_set(rt, state, "PerformanceNodeTiming", node_timing_class);
    const node_timing = try function.construct(rt, node_timing_class, &.{}, node_timing_class);
    node_shared.state_set(rt, state, "nodeTiming", node_timing);
    const utilization = node_shared.make_plain_function(rt, event_loop_utilization, "eventLoopUtilization", 2, state);
    node_shared.state_set(rt, state, "eventLoopUtilization", utilization);
    const performance_class = try create_performance_class(rt, state, event_target, inspect_key);
    node_shared.state_set(rt, state, "Performance", performance_class);
    const performance = try function.construct(rt, event_target, &.{}, performance_class);
    assert(value_module.is_object(performance));
    // createPerformance marks the object as node's does, with an enumerable own symbol.
    const brand = symbol.create_symbol(rt, node_shared.text_value(rt, "performance"));
    try object.create_data_property_or_throw(rt, performance, brand, value_module.true_value);
    node_shared.state_set(rt, state, "performance", performance);
}

//
// Fills node:perf_hooks' exports from node:internal/globals/performance, its one
// dependency: an exports object holding each name, given as the default export, and each
// name as a named export.
//
pub fn evaluate_perf_hooks(rt: *Runtime, index: u64) Thrown!void {
    const exports = object.create_plain_object(rt);
    for (perf_hooks_export_names[1..]) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        try node_shared.set_property(rt, exports, name, value);
        try node_modules.set_export(rt, index, name, value);
    }
    try node_modules.set_export(rt, index, "default", exports);
}

//
// Returns the time origin on the wall clock in milliseconds, to the microsecond, as
// getTimeOriginTimestamp gives it: the wall clock now less the time since the event loop
// started.
//
pub fn time_origin_timestamp(rt: *Runtime) f64 {
    const wall = platform_module.wall_clock_nanoseconds(&rt.platform);
    const monotonic = platform_module.monotonic_nanoseconds(&rt.platform);
    const elapsed = monotonic -| rt.loop_start_nanoseconds;
    const origin = wall -| elapsed;
    const microseconds = @as(f64, @floatFromInt(origin / 1000));
    return microseconds / 1000.0;
}

//
// Returns the milliseconds since the time origin, with their fraction, as now() gives them.
//
pub fn now_milliseconds(rt: *Runtime) f64 {
    const monotonic = platform_module.monotonic_nanoseconds(&rt.platform);
    const elapsed = monotonic -| rt.loop_start_nanoseconds;
    return @as(f64, @floatFromInt(elapsed)) / 1_000_000.0;
}

//
// Makes the PerformanceEntry class: an illegal constructor with the enumerable name,
// entryType, startTime and duration getters, the util.inspect.custom method and the
// enumerable toJSON.
//
pub fn create_entry_class(rt: *Runtime, state: Value, inspect_key: Value) Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(rt, construct_entry, "PerformanceEntry", 0, prototype, 0, state);
    node_shared.define_accessor_on(rt, prototype, "name", name_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "entryType", entry_type_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "startTime", start_time_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "duration", duration_getter, null, state, true);
    const inspect_function = define.create_function(rt, entry_inspect, define.key_of(rt, "[nodejs.util.inspect.custom]"), 2);
    define.slots_of(inspect_function)[0] = state;
    object.define_property_with_attributes(rt, prototype, inspect_key, inspect_function, attribute.writable | attribute.configurable);
    _ = node_shared.define_method_on(rt, prototype, "toJSON", entry_to_json, 0, state, true);
    return constructor;
}

//
// Makes PerformanceMark or PerformanceMeasure, extending PerformanceEntry: the enumerable
// detail getter, a toJSON that adds the detail, and Symbol.toStringTag.
//
pub fn create_detail_class(
    rt: *Runtime,
    state: Value,
    entry_class: Value,
    comptime name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
) Thrown!Value {
    const entry_prototype = try node_shared.property(rt, entry_class, "prototype");
    const prototype = object.create_object(rt, entry_prototype);
    const constructor = node_shared.create_class(rt, body, name, length, prototype, entry_class, state);
    const getter = if (comptime std.mem.eql(u8, name, "PerformanceMark")) mark_detail_getter else measure_detail_getter;
    node_shared.define_accessor_on(rt, prototype, "detail", getter, null, state, true);
    _ = node_shared.define_method_on(rt, prototype, "toJSON", detail_to_json, 0, state, false);
    node_shared.define_tag(rt, prototype, name);
    return constructor;
}

//
// Makes the Performance class, extending EventTarget, with its enumerable methods and
// timeOrigin getter, in node's order, and Symbol.toStringTag.
//
pub fn create_performance_class(rt: *Runtime, state: Value, event_target: Value, inspect_key: Value) Thrown!Value {
    const target_prototype = try node_shared.property(rt, event_target, "prototype");
    const prototype = object.create_object(rt, target_prototype);
    const constructor = node_shared.create_class(rt, construct_performance, "Performance", 0, prototype, event_target, state);
    _ = node_shared.define_method_on(rt, prototype, "clearMarks", clear_marks, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "clearMeasures", clear_measures, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "clearResourceTimings", clear_resource_timings, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "getEntries", get_entries, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "getEntriesByName", get_entries_by_name, 1, state, true);
    _ = node_shared.define_method_on(rt, prototype, "getEntriesByType", get_entries_by_type, 1, state, true);
    _ = node_shared.define_method_on(rt, prototype, "mark", performance_mark, 1, state, true);
    _ = node_shared.define_method_on(rt, prototype, "measure", performance_measure, 1, state, true);
    _ = node_shared.define_method_on(rt, prototype, "now", performance_now, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "setResourceTimingBufferSize", set_resource_timing_buffer_size, 1, state, true);
    node_shared.define_accessor_on(rt, prototype, "timeOrigin", time_origin_getter, null, state, true);
    _ = node_shared.define_method_on(rt, prototype, "toJSON", performance_to_json, 0, state, true);
    const inspect_function = define.create_function(rt, performance_inspect, define.key_of(rt, "[nodejs.util.inspect.custom]"), 2);
    define.slots_of(inspect_function)[0] = state;
    object.define_property_with_attributes(rt, prototype, inspect_key, inspect_function, attribute.writable | attribute.configurable);
    node_shared.define_tag(rt, prototype, "Performance");
    const hidden = attribute.writable | attribute.configurable;
    const utilization = try node_shared.state_get(rt, state, "eventLoopUtilization");
    object.define_property_with_attributes(rt, prototype, define.key_of(rt, "eventLoopUtilization"), utilization, hidden);
    const node_timing = try node_shared.state_get(rt, state, "nodeTiming");
    object.define_property_with_attributes(rt, prototype, define.key_of(rt, "nodeTiming"), node_timing, hidden);
    return constructor;
}

//
// Throws node's error from `name` in node:internal/errors with `arguments`.
//
pub fn throw_error(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, name);
    return node_shared.throw_node_error(rt, constructor, arguments);
}

//
// Calls the validator `name` from node:internal/errors with `value` and its argument name.
//
pub fn validate(rt: *Runtime, state: Value, name: []const u8, value: Value, label: []const u8) Thrown!void {
    const validator = try node_shared.state_get(rt, state, name);
    _ = try function.call(rt, validator, undefined_value, &.{ value, node_shared.text_value(rt, label) });
}

//
// The PerformanceEntry constructor: always an illegal constructor for a program, which
// cannot pass node's private kSkipThrow symbol.
//
pub fn construct_entry(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "PerformanceEntry");
    return throw_error(rt, node_shared.state_of(call), "ERR_ILLEGAL_CONSTRUCTOR", &.{});
}

//
// The PerformanceMeasure constructor: an illegal constructor for a program too, as
// performance.measure makes its measures.
//
pub fn construct_measure(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "PerformanceMeasure");
    return throw_error(rt, node_shared.state_of(call), "ERR_ILLEGAL_CONSTRUCTOR", &.{});
}

//
// The Performance constructor: an illegal constructor, as the global performance object is
// the only one.
//
pub fn construct_performance(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Performance");
    return throw_error(rt, node_shared.state_of(call), "ERR_ILLEGAL_CONSTRUCTOR", &.{});
}

//
// Makes an entry: an object with `prototype` whose fields the entries WeakMap holds, with a
// detail field for a mark or a measure, as the classes' private fields held them.
//
pub fn make_entry(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: Value,
    entry_type: []const u8,
    start_time: Value,
    duration: Value,
    detail: ?Value,
) Thrown!Value {
    const entry = object.create_object(rt, prototype);
    const record = node_shared.make_state(rt);
    node_shared.state_set(rt, record, "name", name);
    node_shared.state_set(rt, record, "entryType", node_shared.text_value(rt, entry_type));
    node_shared.state_set(rt, record, "startTime", start_time);
    node_shared.state_set(rt, record, "duration", duration);
    if (detail) |value| {
        node_shared.state_set(rt, record, "detail", value);
    }
    const entries = try node_shared.state_get(rt, state, "entries");
    _ = try node_shared.call_weak_map(rt, entries, "set", &.{ entry, record });
    return entry;
}

//
// Returns the fields of the entry `this` is, or null when it is not an entry.
//
pub fn record_of(rt: *Runtime, state: Value, this: Value) Thrown!?Value {
    if (!value_module.is_object(this)) {
        return null;
    }
    const entries = try node_shared.state_get(rt, state, "entries");
    const record = try node_shared.call_weak_map(rt, entries, "get", &.{this});
    if (record == undefined_value) {
        return null;
    }
    return record;
}

//
// Returns the fields of the entry `this` is, or throws ERR_INVALID_THIS for `type_name`, as
// validateThisInternalField does.
//
pub fn entry_record(rt: *Runtime, state: Value, this: Value, type_name: []const u8) Thrown!Value {
    if (try record_of(rt, state, this)) |record| {
        return record;
    }
    return node_shared.throw_invalid_this(rt, state, type_name);
}

//
// Returns field `name` of the entry `this` is.
//
pub fn entry_field(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try entry_record(rt, state, call.this, "PerformanceEntry");
    return node_shared.state_get(rt, record, name);
}

pub fn name_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return entry_field(rt, call, "name");
}

pub fn entry_type_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return entry_field(rt, call, "entryType");
}

pub fn start_time_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return entry_field(rt, call, "startTime");
}

pub fn duration_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return entry_field(rt, call, "duration");
}

//
// Returns the detail of a mark or a measure, or throws ERR_INVALID_THIS for `type_name`
// when `this` holds none.
//
pub fn detail_of(rt: *Runtime, call: *const NativeCall, type_name: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    if (try record_of(rt, state, call.this)) |record| {
        if (try has_detail(rt, record)) {
            return node_shared.state_get(rt, record, "detail");
        }
    }
    return node_shared.throw_invalid_this(rt, state, type_name);
}

//
// Returns whether an entry's fields hold a detail, as a mark's and a measure's do.
//
pub fn has_detail(rt: *Runtime, record: Value) Thrown!bool {
    var descriptor: object.PropertyDescriptor = .{};
    return object.get_own_property(rt, record, define.key_of(rt, "detail"), &descriptor);
}

pub fn mark_detail_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return detail_of(rt, call, "PerformanceMark");
}

pub fn measure_detail_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return detail_of(rt, call, "PerformanceMeasure");
}

//
// PerformanceEntry's toJSON: the entry's four fields as a plain object.
//
pub fn entry_to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try entry_record(rt, state, call.this, "PerformanceEntry");
    const made = object.create_plain_object(rt);
    for ([_][]const u8{ "name", "entryType", "startTime", "duration" }) |name| {
        try node_shared.set_property(rt, made, name, try node_shared.state_get(rt, record, name));
    }
    return made;
}

//
// The toJSON of PerformanceMark and PerformanceMeasure: the four fields read through their
// getters, and the detail, undefined for an object that holds none.
//
pub fn detail_to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = object.create_plain_object(rt);
    for ([_][]const u8{ "name", "entryType", "startTime", "duration" }) |name| {
        try node_shared.set_property(rt, made, name, try get_value(rt, call.this, name));
    }
    var detail = undefined_value;
    if (try record_of(rt, state, call.this)) |record| {
        if (try has_detail(rt, record)) {
            detail = try node_shared.state_get(rt, record, "detail");
        }
    }
    try node_shared.set_property(rt, made, "detail", detail);
    return made;
}

//
// Reads property `name` of any value, as `value.name` does, a primitive's from its wrapper.
//
pub fn get_value(rt: *Runtime, value: Value, name: []const u8) Thrown!Value {
    const target = try conversions.to_object(rt, value);
    return node_shared.property(rt, target, name);
}

//
// An entry's util.inspect.custom method: the entry itself below depth 0, otherwise its
// constructor's name and its toJSON inspected one level down.
//
pub fn entry_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const depth = argument(call, 0);
    const options = argument(call, 1);
    if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
        return call.this;
    }
    const given_depth = try get_value(rt, options, "depth");
    const opts = object.create_plain_object(rt);
    try node_util.copy_data_properties(rt, opts, options);
    var next_depth = null_value;
    if (!value_module.is_nullish(given_depth)) {
        const number = try conversions.to_number(rt, given_depth);
        next_depth = value_module.from_number(number - 1);
    }
    try object.create_data_property_or_throw(rt, opts, define.key_of(rt, "depth"), next_depth);
    const constructor = try get_value(rt, call.this, "constructor");
    const name = try node_shared.to_string_value(rt, try get_value(rt, constructor, "name"));
    const json = try node_shared.call_method(rt, call.this, "toJSON", &.{});
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const shown = try function.call(rt, inspect, undefined_value, &.{ json, opts });
    const space = try string.concat(rt, name, node_shared.text_value(rt, " "));
    return string.concat(rt, space, shown);
}

//
// Returns whether `name` is one of nodeTiming's read-only attribute names.
//
pub fn is_node_timing_name(rt: *Runtime, name: Value) bool {
    for (node_timing_names) |text| {
        if (string.equals_latin1(rt, name, text)) {
            return true;
        }
    }
    return false;
}

//
// The PerformanceMark constructor: new PerformanceMark(name, options), with a startTime
// that defaults to now and a detail that is structured-cloned, recording the mark's time
// under its name for measure.
//
pub fn construct_mark(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "PerformanceMark");
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        return throw_error(rt, state, "ERR_MISSING_ARGS", &.{node_shared.text_value(rt, "name")});
    }
    const name = try node_shared.to_string_value(rt, call.arguments[0]);
    if (is_node_timing_name(rt, name)) {
        return throw_error(rt, state, "ERR_INVALID_ARG_VALUE", &.{ node_shared.text_value(rt, "name"), name });
    }
    const options = argument(call, 1);
    if (!value_module.is_nullish(options)) {
        try validate(rt, state, "validateObject", options, "options");
    }
    var start_time = undefined_value;
    if (!value_module.is_nullish(options)) {
        start_time = try get_value(rt, options, "startTime");
    }
    if (value_module.is_nullish(start_time)) {
        start_time = value_module.from_number(now_milliseconds(rt));
    }
    try validate(rt, state, "validateNumber", start_time, "startTime");
    if (value_module.to_number_unchecked(start_time) < 0) {
        return throw_error(rt, state, "ERR_PERFORMANCE_INVALID_TIMESTAMP", &.{start_time});
    }
    const timings = try node_shared.state_get(rt, state, "markTimings");
    _ = try node_shared.call_map(rt, timings, "set", &.{ name, start_time });
    var detail = undefined_value;
    if (!value_module.is_nullish(options)) {
        detail = try get_value(rt, options, "detail");
    }
    if (value_module.is_nullish(detail)) {
        detail = null_value;
    } else {
        const clone = try node_shared.state_get(rt, state, "structuredClone");
        detail = try function.call(rt, clone, undefined_value, &.{detail});
    }
    const mark_class = try node_shared.state_get(rt, state, "PerformanceMark");
    const fallback = try node_shared.property(rt, mark_class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    return make_entry(rt, state, prototype, name, "mark", start_time, value_module.from_number(0), detail);
}

//
// Returns the time a measure's start or end names, as getMark does: undefined for
// undefined, a number as it is unless it is below zero, and otherwise the time of the mark
// with that name, throwing a SyntaxError DOMException when no mark has it.
//
pub fn get_mark(rt: *Runtime, state: Value, given: Value) Thrown!Value {
    if (given == undefined_value) {
        return undefined_value;
    }
    if (value_module.is_number(given)) {
        if (value_module.to_number_unchecked(given) < 0) {
            return throw_error(rt, state, "ERR_PERFORMANCE_INVALID_TIMESTAMP", &.{given});
        }
        return given;
    }
    const name = try node_shared.to_string_value(rt, given);
    if (is_node_timing_name(rt, name)) {
        const node_timing = try node_shared.state_get(rt, state, "nodeTiming");
        return object.get_property(rt, node_timing, try conversions.to_property_key(rt, name));
    }
    const timings = try node_shared.state_get(rt, state, "markTimings");
    const time = try node_shared.call_map(rt, timings, "get", &.{name});
    if (time == undefined_value) {
        const quoted = try string.concat(rt, node_shared.text_value(rt, "The \""), name);
        const message = try string.concat(rt, quoted, node_shared.text_value(rt, "\" performance mark has not been set"));
        const dom_exception = try node_shared.state_get(rt, state, "DOMException");
        return node_shared.throw_node_error(rt, dom_exception, &.{ message, node_shared.text_value(rt, "SyntaxError") });
    }
    return time;
}

//
// Returns the number a time from get_mark holds.
//
pub fn time_number(value: Value) f64 {
    assert(value_module.is_number(value));
    return value_module.to_number_unchecked(value);
}

//
// Works out a measure's start and duration from its start, options and end mark, as
// calculateStartDuration does, with node's errors for options that conflict.
//
pub fn start_and_duration(rt: *Runtime, state: Value, given: Value, end_mark: Value) Thrown!struct { start: f64, duration: f64 } {
    var options = given;
    if (value_module.is_nullish(options)) {
        options = value_module.from_number(0);
    }
    var start = undefined_value;
    var end = undefined_value;
    var duration = undefined_value;
    var options_valid = false;
    if (value_module.is_object(options) and !object.is_callable(options)) {
        start = try node_shared.property(rt, options, "start");
        end = try node_shared.property(rt, options, "end");
        duration = try node_shared.property(rt, options, "duration");
        options_valid = start != undefined_value or end != undefined_value;
    }
    if (options_valid) {
        if (end_mark != undefined_value) {
            return throw_error(rt, state, "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS", &.{node_shared.text_value(rt, "endMark must not be specified")});
        }
        if (start != undefined_value and end != undefined_value and duration != undefined_value) {
            return throw_error(rt, state, "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS", &.{node_shared.text_value(rt, "Must not have options.start, options.end, and options.duration specified")});
        }
    }
    var end_time: f64 = undefined;
    if (end_mark != undefined_value) {
        end_time = time_number(try get_mark(rt, state, end_mark));
    } else if (options_valid and end != undefined_value) {
        end_time = time_number(try get_mark(rt, state, end));
    } else if (options_valid and start != undefined_value and duration != undefined_value) {
        const from = time_number(try get_mark(rt, state, start));
        end_time = from + time_number(try get_mark(rt, state, duration));
    } else {
        end_time = now_milliseconds(rt);
    }
    var start_time: f64 = 0;
    if (value_module.is_string(options)) {
        start_time = time_number(try get_mark(rt, state, options));
    } else if (options_valid and start != undefined_value) {
        start_time = time_number(try get_mark(rt, state, start));
    } else if (options_valid and duration != undefined_value) {
        start_time = end_time - time_number(try get_mark(rt, state, duration));
    }
    return .{ .start = start_time, .duration = end_time - start_time };
}

//
// Adds a mark or a measure to its global buffer, as bufferUserTiming does, warning once
// for each type with a MaxPerformanceEntryBufferExceededWarning when the buffer passes a
// million entries.
//
pub fn buffer_user_timing(rt: *Runtime, state: Value, entry: Value, is_mark: bool) Thrown!void {
    const buffer_name: []const u8 = if (is_mark) "markEntryBuffer" else "measureEntryBuffer";
    const buffer = try node_shared.state_get(rt, state, buffer_name);
    const count = try node_shared.array_push(rt, buffer, entry);
    const warned_name: []const u8 = if (is_mark) "warnedMark" else "warnedMeasure";
    if (@as(f64, @floatFromInt(count)) <= buffer_warn_size or try node_shared.state_get(rt, state, warned_name) == value_module.true_value) {
        return;
    }
    node_shared.state_set(rt, state, warned_name, value_module.true_value);
    const entry_type: []const u8 = if (is_mark) "mark" else "measure";
    const clear: []const u8 = if (is_mark) "performance.clearMarks" else "performance.clearMeasures";
    var message: std.ArrayList(u8) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer message.deinit(gpa);
    message.print(gpa, "Possible perf_hooks memory leak detected. {d} {s} entries added to the global performance entry buffer. Use {s} to clear the buffer.", .{ count, entry_type, clear }) catch {
        runtime_state.fatal(rt, "out of memory");
    };
    const global = runtime_state.intrinsic(rt, .global_object);
    const error_constructor = try node_shared.property(rt, global, "Error");
    const warning = try function.construct(rt, error_constructor, &.{string.string_from_latin1(rt, message.items)}, error_constructor);
    try node_shared.set_property(rt, warning, "name", node_shared.text_value(rt, "MaxPerformanceEntryBufferExceededWarning"));
    try node_shared.set_property(rt, warning, "entryType", node_shared.text_value(rt, entry_type));
    try node_shared.set_property(rt, warning, "count", value_module.from_number(@floatFromInt(count)));
    const process = try node_shared.state_get(rt, state, "process");
    _ = try node_shared.call_method(rt, process, "emitWarning", &.{warning});
}

//
// Throws ERR_INVALID_THIS for Performance unless `this` is the performance object, the one
// object that holds node's performance brand.
//
pub fn check_performance(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const performance = try node_shared.state_get(rt, state, "performance");
    if (call.this != performance) {
        return node_shared.throw_invalid_this(rt, state, "Performance");
    }
    return state;
}

//
// Converts an optional name argument to a string, as `${name}` does, leaving undefined.
//
pub fn optional_text(rt: *Runtime, given: Value) Thrown!Value {
    if (given == undefined_value) {
        return undefined_value;
    }
    return node_shared.to_string_value(rt, given);
}

//
// Empties buffer `buffer_name`, or takes out the entries named `name`, as
// clearEntriesFromBuffer does.
//
pub fn clear_buffer(rt: *Runtime, state: Value, buffer_name: []const u8, name: Value) Thrown!void {
    const kept = node_shared.make_array(rt);
    if (name != undefined_value) {
        const buffer = try node_shared.state_get(rt, state, buffer_name);
        const length = try node_shared.array_length(rt, buffer);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const entry = try node_shared.array_at(rt, buffer, index);
            const entry_name = try get_value(rt, entry, "name");
            if (!operators.strictly_equal(rt, entry_name, name)) {
                _ = try node_shared.array_push(rt, kept, entry);
            }
        }
    }
    node_shared.state_set(rt, state, buffer_name, kept);
}

//
// performance.clearMarks(name): forgets the marks named `name`, or every mark, and their
// times.
//
pub fn clear_marks(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    const name = try optional_text(rt, argument(call, 0));
    const timings = try node_shared.state_get(rt, state, "markTimings");
    if (name != undefined_value) {
        if (is_node_timing_name(rt, name)) {
            return throw_error(rt, state, "ERR_INVALID_ARG_VALUE", &.{ node_shared.text_value(rt, "name"), name });
        }
        _ = try node_shared.call_map(rt, timings, "delete", &.{name});
    } else {
        _ = try node_shared.call_map(rt, timings, "clear", &.{});
    }
    try clear_buffer(rt, state, "markEntryBuffer", name);
    return undefined_value;
}

//
// performance.clearMeasures(name): forgets the measures named `name`, or every measure.
//
pub fn clear_measures(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    const name = try optional_text(rt, argument(call, 0));
    try clear_buffer(rt, state, "measureEntryBuffer", name);
    return undefined_value;
}

//
// performance.clearResourceTimings(name): forgets the resource timings named `name`, or
// every one.
//
pub fn clear_resource_timings(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    const name = try optional_text(rt, argument(call, 0));
    try clear_buffer(rt, state, "resourceTimingBuffer", name);
    return undefined_value;
}

//
// One entry of a list being sorted, with the start time it is sorted by.
//
const Sorted = struct {
    entry: Value,
    start: f64,
};

//
// Returns the entries of the buffers, those of type `type_value` or every type, named
// `name` when it is given, in a new array sorted by start time, as
// filterBufferMapByNameAndType does. An unknown type gives an empty array.
//
pub fn filter_buffers(rt: *Runtime, state: Value, name: Value, type_value: Value) Thrown!Value {
    var buffer_names: []const []const u8 = &.{ "markEntryBuffer", "measureEntryBuffer", "resourceTimingBuffer" };
    if (type_value != undefined_value) {
        if (string.equals_latin1(rt, type_value, "mark")) {
            buffer_names = &.{"markEntryBuffer"};
        } else if (string.equals_latin1(rt, type_value, "measure")) {
            buffer_names = &.{"measureEntryBuffer"};
        } else if (string.equals_latin1(rt, type_value, "resource")) {
            buffer_names = &.{"resourceTimingBuffer"};
        } else {
            return node_shared.make_array(rt);
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    var list: std.ArrayList(Sorted) = .empty;
    defer list.deinit(gpa);
    for (buffer_names) |buffer_name| {
        const buffer = try node_shared.state_get(rt, state, buffer_name);
        const length = try node_shared.array_length(rt, buffer);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const entry = try node_shared.array_at(rt, buffer, index);
            if (name != undefined_value) {
                const entry_name = try get_value(rt, entry, "name");
                if (!operators.strictly_equal(rt, entry_name, name)) {
                    continue;
                }
            }
            const start = try conversions.to_number(rt, try get_value(rt, entry, "startTime"));
            list.append(gpa, .{ .entry = entry, .start = start }) catch {
                runtime_state.fatal(rt, "out of memory");
            };
        }
    }
    std.sort.insertion(Sorted, list.items, {}, sorts_before);
    const made = node_shared.make_array(rt);
    for (list.items) |item| {
        _ = try node_shared.array_push(rt, made, item.entry);
    }
    return made;
}

//
// Whether `left` sorts before `right`: performanceObserverSorter's difference of start
// times below zero, a NaN difference counting as equal, so the sort keeps their order.
//
pub fn sorts_before(_: void, left: Sorted, right: Sorted) bool {
    return left.start - right.start < 0;
}

//
// performance.getEntries(): every mark, measure and resource timing, by start time.
//
pub fn get_entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    return filter_buffers(rt, state, undefined_value, undefined_value);
}

//
// performance.getEntriesByName(name, type): the entries named `name`, of type `type` when
// it is given.
//
pub fn get_entries_by_name(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    if (call.arguments.len == 0) {
        return throw_error(rt, state, "ERR_MISSING_ARGS", &.{node_shared.text_value(rt, "name")});
    }
    const name = try node_shared.to_string_value(rt, call.arguments[0]);
    const type_value = try optional_text(rt, argument(call, 1));
    return filter_buffers(rt, state, name, type_value);
}

//
// performance.getEntriesByType(type): the entries of type `type`.
//
pub fn get_entries_by_type(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    if (call.arguments.len == 0) {
        return throw_error(rt, state, "ERR_MISSING_ARGS", &.{node_shared.text_value(rt, "type")});
    }
    const type_value = try node_shared.to_string_value(rt, call.arguments[0]);
    return filter_buffers(rt, state, undefined_value, type_value);
}

//
// performance.mark(name, options): makes a PerformanceMark and adds it to the buffer of
// marks.
//
pub fn performance_mark(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    if (call.arguments.len == 0) {
        return throw_error(rt, state, "ERR_MISSING_ARGS", &.{node_shared.text_value(rt, "name")});
    }
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = object.create_object(rt, null_value);
    }
    const mark_class = try node_shared.state_get(rt, state, "PerformanceMark");
    const mark = try function.construct(rt, mark_class, &.{ call.arguments[0], options }, mark_class);
    try buffer_user_timing(rt, state, mark, true);
    return mark;
}

//
// performance.measure(name, startOrMeasureOptions, endMark): makes a PerformanceMeasure from
// two marks, times or options and adds it to the buffer of measures.
//
pub fn performance_measure(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    if (call.arguments.len == 0) {
        return throw_error(rt, state, "ERR_MISSING_ARGS", &.{node_shared.text_value(rt, "name")});
    }
    const name = call.arguments[0];
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = object.create_object(rt, null_value);
    }
    const end_mark = argument(call, 2);
    try validate(rt, state, "validateString", name, "name");
    const times = try start_and_duration(rt, state, options, end_mark);
    var detail = undefined_value;
    if (!value_module.is_nullish(options)) {
        detail = try get_value(rt, options, "detail");
    }
    if (value_module.is_nullish(detail)) {
        detail = null_value;
    } else {
        const clone = try node_shared.state_get(rt, state, "structuredClone");
        detail = try function.call(rt, clone, undefined_value, &.{detail});
    }
    const measure_class = try node_shared.state_get(rt, state, "PerformanceMeasure");
    const prototype = try node_shared.property(rt, measure_class, "prototype");
    const measure = try make_entry(
        rt,
        state,
        prototype,
        name,
        "measure",
        value_module.from_number(times.start),
        value_module.from_number(times.duration),
        detail,
    );
    try buffer_user_timing(rt, state, measure, false);
    return measure;
}

//
// performance.now(): the milliseconds since the time origin.
//
pub fn performance_now(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try check_performance(rt, call);
    return value_module.from_number(now_milliseconds(rt));
}

//
// performance.setResourceTimingBufferSize(maxSize): sets the most resource timings the
// buffer keeps, converted as a WebIDL unsigned long.
//
pub fn set_resource_timing_buffer_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    if (call.arguments.len == 0) {
        return throw_error(rt, state, "ERR_MISSING_ARGS", &.{node_shared.text_value(rt, "maxSize")});
    }
    const size = try node_event_target.whole_number_of(rt, call.arguments[0], 4294967296.0);
    node_shared.state_set(rt, state, "resourceTimingBufferSizeLimit", value_module.from_number(size));
    return undefined_value;
}

//
// performance.timeOrigin: the wall clock time of the time origin in milliseconds.
//
pub fn time_origin_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try check_performance(rt, call);
    return node_shared.state_get(rt, state, "timeOrigin");
}

//
// Makes the PerformanceNodeTiming class, whose one instance is performance.nodeTiming: its
// prototype's prototype is PerformanceEntry.prototype, as node sets it, and holds toJSON and
// the util.inspect.custom method that entries use.
//
pub fn create_node_timing_class(rt: *Runtime, state: Value, entry_class: Value, inspect_key: Value) Value {
    const entry_prototype = node_shared.property(rt, entry_class, "prototype") catch unreachable;
    const prototype = object.create_object(rt, entry_prototype);
    const constructor = node_shared.create_class(rt, construct_node_timing, "PerformanceNodeTiming", 0, prototype, 0, state);
    const inspect_function = define.create_function(rt, entry_inspect, define.key_of(rt, "[nodejs.util.inspect.custom]"), 2);
    define.slots_of(inspect_function)[0] = state;
    object.define_property_with_attributes(rt, prototype, inspect_key, inspect_function, attribute.writable | attribute.configurable);
    _ = node_shared.define_method_on(rt, prototype, "toJSON", node_timing_to_json, 0, state, false);
    return constructor;
}

//
// The PerformanceNodeTiming constructor: an object with node's enumerable, configurable
// name, entryType and startTime values and the getters of its duration, milestones and idle
// time, as the class's constructor defines them on each instance.
//
pub fn construct_node_timing(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "PerformanceNodeTiming");
    const state = node_shared.state_of(call);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = try node_shared.prototype_from_new_target(rt, call, object_prototype);
    const made = object.create_object(rt, prototype);
    const shown = attribute.enumerable | attribute.configurable;
    const node_text = node_shared.text_value(rt, "node");
    object.define_property_with_attributes(rt, made, define.key_of(rt, "name"), node_text, shown);
    object.define_property_with_attributes(rt, made, define.key_of(rt, "entryType"), node_text, shown);
    object.define_property_with_attributes(rt, made, define.key_of(rt, "startTime"), value_module.from_number(0), shown);
    node_shared.define_accessor_on(rt, made, "duration", node_timing_duration, null, state, true);
    node_shared.define_accessor_on(rt, made, "nodeStart", node_start_getter, null, state, true);
    node_shared.define_accessor_on(rt, made, "v8Start", node_start_getter, null, state, true);
    node_shared.define_accessor_on(rt, made, "environment", environment_getter, null, state, true);
    node_shared.define_accessor_on(rt, made, "loopStart", loop_start_getter, null, state, true);
    node_shared.define_accessor_on(rt, made, "loopExit", loop_exit_getter, null, state, true);
    node_shared.define_accessor_on(rt, made, "bootstrapComplete", bootstrap_complete_getter, null, state, true);
    node_shared.define_accessor_on(rt, made, "idleTime", idle_time_getter, null, state, true);
    return made;
}

//
// Returns a milestone as getMilestoneTimestamp does: its milliseconds since the time
// origin, or -1 when the program has not reached it.
//
pub fn milestone_timestamp(rt: *Runtime, reading: u64) f64 {
    if (reading == 0) {
        return -1;
    }
    const since = reading -| rt.loop_start_nanoseconds;
    return @as(f64, @floatFromInt(since)) / 1_000_000.0;
}

//
// Returns the milliseconds the event loop has spent waiting, as loopIdleTime does.
//
pub fn idle_milliseconds(rt: *Runtime) f64 {
    return @as(f64, @floatFromInt(rt.milestones.loop_idle_nanoseconds)) / 1_000_000.0;
}

//
// nodeTiming.duration: the milliseconds since the time origin, as now() gives them.
//
pub fn node_timing_duration(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    return value_module.from_number(now_milliseconds(rt));
}

//
// nodeTiming.nodeStart and v8Start: the time origin itself, 0, since jsn starts as one.
//
pub fn node_start_getter(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    return value_module.from_number(milestone_timestamp(rt, rt.loop_start_nanoseconds));
}

//
// nodeTiming.environment: when the realm was ready.
//
pub fn environment_getter(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    return value_module.from_number(milestone_timestamp(rt, rt.milestones.environment));
}

//
// nodeTiming.loopStart: when the event loop started, or -1 before it has.
//
pub fn loop_start_getter(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    return value_module.from_number(milestone_timestamp(rt, rt.milestones.loop_start));
}

//
// nodeTiming.loopExit: when the event loop ran out of work, or -1 before it has.
//
pub fn loop_exit_getter(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    return value_module.from_number(milestone_timestamp(rt, rt.milestones.loop_exit));
}

//
// nodeTiming.bootstrapComplete: when the globals were ready, before the entry module ran.
//
pub fn bootstrap_complete_getter(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    return value_module.from_number(milestone_timestamp(rt, rt.milestones.bootstrap_complete));
}

//
// nodeTiming.idleTime: the milliseconds the event loop has spent waiting.
//
pub fn idle_time_getter(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    return value_module.from_number(idle_milliseconds(rt));
}

//
// nodeTiming.toJSON(): a plain object of its fields, read from `this`, in node's order.
//
pub fn node_timing_to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = object.create_plain_object(rt);
    const node_text = node_shared.text_value(rt, "node");
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "name"), node_text);
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "entryType"), node_text);
    const fields = [_][]const u8{
        "startTime",
        "duration",
        "nodeStart",
        "v8Start",
        "bootstrapComplete",
        "environment",
        "loopStart",
        "loopExit",
        "idleTime",
    };
    for (fields) |name| {
        const value = try get_value(rt, call.this, name);
        try object.create_data_property_or_throw(rt, made, define.key_of(rt, name), value);
    }
    return made;
}

//
// performance.toJSON(): its nodeTiming, timeOrigin and a fresh eventLoopUtilization().
//
pub fn performance_to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try check_performance(rt, call);
    const made = object.create_plain_object(rt);
    const node_timing = try get_value(rt, call.this, "nodeTiming");
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "nodeTiming"), node_timing);
    const time_origin = try get_value(rt, call.this, "timeOrigin");
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "timeOrigin"), time_origin);
    const utilization = try node_shared.call_method(rt, call.this, "eventLoopUtilization", &.{});
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "eventLoopUtilization"), utilization);
    return made;
}

//
// The performance object's util.inspect.custom method: itself below depth 0, otherwise
// `Performance` and its nodeTiming and timeOrigin inspected one level down.
//
pub fn performance_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const depth = argument(call, 0);
    const options = argument(call, 1);
    if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
        return call.this;
    }
    const given_depth = try get_value(rt, options, "depth");
    const opts = object.create_plain_object(rt);
    try node_util.copy_data_properties(rt, opts, options);
    var next_depth = null_value;
    if (!value_module.is_nullish(given_depth)) {
        const number = try conversions.to_number(rt, given_depth);
        next_depth = value_module.from_number(number - 1);
    }
    try object.create_data_property_or_throw(rt, opts, define.key_of(rt, "depth"), next_depth);
    const shown_object = object.create_plain_object(rt);
    const node_timing = try get_value(rt, call.this, "nodeTiming");
    try object.create_data_property_or_throw(rt, shown_object, define.key_of(rt, "nodeTiming"), node_timing);
    const time_origin = try get_value(rt, call.this, "timeOrigin");
    try object.create_data_property_or_throw(rt, shown_object, define.key_of(rt, "timeOrigin"), time_origin);
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const shown = try function.call(rt, inspect, undefined_value, &.{ shown_object, opts });
    return string.concat(rt, node_shared.text_value(rt, "Performance "), shown);
}

//
// Makes the plain object eventLoopUtilization gives.
//
pub fn utilization_object(rt: *Runtime, idle: f64, active: f64, utilization: f64) Thrown!Value {
    const made = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "idle"), value_module.from_number(idle));
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "active"), value_module.from_number(active));
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "utilization"), value_module.from_number(utilization));
    return made;
}

//
// Reads a number from an earlier result of eventLoopUtilization, as `util.idle` in a
// subtraction does.
//
pub fn utilization_field(rt: *Runtime, given: Value, name: []const u8) Thrown!f64 {
    return conversions.to_number(rt, try get_value(rt, given, name));
}

//
// performance.eventLoopUtilization(util1, util2): how much of its time the event loop has
// been busy, as event_loop_utilization.js works it out: zeros before the loop starts, the
// difference of two earlier results, or the idle and active time since the loop started,
// or since `util1`.
//
pub fn event_loop_utilization(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const util1 = argument(call, 0);
    const util2 = argument(call, 1);
    if (rt.milestones.loop_start == 0) {
        return utilization_object(rt, 0, 0, 0);
    }
    if (conversions.to_boolean(util2)) {
        const idle = try utilization_field(rt, util1, "idle") - try utilization_field(rt, util2, "idle");
        const active = try utilization_field(rt, util1, "active") - try utilization_field(rt, util2, "active");
        return utilization_object(rt, idle, active, active / (idle + active));
    }
    const loop_idle = idle_milliseconds(rt);
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    const since_start = @as(f64, @floatFromInt(now -| rt.milestones.loop_start)) / 1_000_000.0;
    const active = since_start - loop_idle;
    if (!conversions.to_boolean(util1)) {
        return utilization_object(rt, loop_idle, active, active / (loop_idle + active));
    }
    const idle_delta = loop_idle - try utilization_field(rt, util1, "idle");
    const active_delta = active - try utilization_field(rt, util1, "active");
    return utilization_object(rt, idle_delta, active_delta, active_delta / (idle_delta + active_delta));
}

test {
    _ = @import("node-performance.test.zig");
}
