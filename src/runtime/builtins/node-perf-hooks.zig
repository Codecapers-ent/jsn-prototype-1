//
// Implements node:perf_hooks and node:internal/globals/performance in Zig: the
// performance global and the Performance, PerformanceEntry, PerformanceMark,
// PerformanceMeasure, PerformanceObserver, PerformanceObserverEntryList and
// PerformanceResourceTiming globals, with monitorEventLoopDelay, timerify,
// eventLoopUtilization, createHistogram, createSlidingWindowHistogram,
// importHistogram and constants. The globals module makes every value once and
// defines the globals; node:perf_hooks depends on it and gives the same values
// as its exports, so the module's performance is the global performance. The
// dependencies are node:internal/errors for the coded errors,
// node:internal/globals/event-target for the EventTarget the Performance class
// extends, node:internal/globals/dom-exception for the DOMException errors a
// missing mark and a changed observer throw, and node:internal/globals/clone
// for the structured clone of a mark or measure detail, and
// node:internal/histogram (node-histogram.zig) for the histograms, which
// monitorEventLoopDelay's ELDHistogram extends and timerify records into, as
// perf_hooks.js and event_loop_delay.js import them. Entry and observer state
// lives in WeakMaps only this file reaches, through the shared state in its
// functions' slots. node-modules.zig
// evaluates the two modules by
// calling evaluate_performance_globals and evaluate_perf_hooks here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect_module = @import("../inspect.zig");
const node_errors = @import("node-errors.zig");
const node_histogram = @import("node-histogram.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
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
// The names node:perf_hooks exports besides the default export, in the order
// node's module object holds them, which is the order evaluate_perf_hooks
// fills their cells in and the order the globals module exports them in.
//
pub const export_names = [_][]const u8{
    "Performance",
    "PerformanceEntry",
    "PerformanceMark",
    "PerformanceMeasure",
    "PerformanceObserver",
    "PerformanceObserverEntryList",
    "PerformanceResourceTiming",
    "monitorEventLoopDelay",
    "eventLoopUtilization",
    "timerify",
    "createHistogram",
    "createSlidingWindowHistogram",
    "importHistogram",
    "performance",
    "constants",
};

//
// The global names the globals module defines, in the order it defines them:
// the performance object first, as node installs it, then the classes.
//
pub const global_names = [_][]const u8{
    "performance",
    "Performance",
    "PerformanceEntry",
    "PerformanceMark",
    "PerformanceMeasure",
    "PerformanceObserver",
    "PerformanceObserverEntryList",
    "PerformanceResourceTiming",
};

//
// The entry types a PerformanceObserver can observe, in the order
// PerformanceObserver.supportedEntryTypes lists them.
//
pub const supported_entry_types = [_][]const u8{
    "dns", "function", "gc", "http", "http2",
    "mark", "measure", "net", "quic", "resource",
};

//
// One constant of perf_hooks.constants: its name, its value, and whether the
// property is enumerable, as node's constants object holds the garbage
// collection constants enumerable and the entry type and milestone constants
// not enumerable. Every constant is not writable and not configurable.
//
pub const PerfConstant = struct {
    //
    // The constant's name, such as NODE_PERFORMANCE_GC_MAJOR.
    //
    name: []const u8,

    //
    // The constant's value.
    //
    value: f64,

    //
    // Whether the property is enumerable.
    //
    enumerable: bool,
};

//
// The constants of perf_hooks.constants, in node's order.
//
pub const constants_table = [_]PerfConstant{
    .{ .name = "NODE_PERFORMANCE_GC_MAJOR", .value = 4, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_GC_MINOR", .value = 1, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_GC_MINOR_MARK_SWEEP", .value = 2, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_GC_INCREMENTAL", .value = 8, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_GC_WEAKCB", .value = 16, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_GC_FLAGS_NO", .value = 0, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_GC_FLAGS_CONSTRUCT_RETAINED", .value = 2, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_GC_FLAGS_FORCED", .value = 4, .enumerable = true },
    .{
        .name = "NODE_PERFORMANCE_GC_FLAGS_SYNCHRONOUS_PHANTOM_PROCESSING",
        .value = 8,
        .enumerable = true,
    },
    .{ .name = "NODE_PERFORMANCE_GC_FLAGS_ALL_AVAILABLE_GARBAGE", .value = 16, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_GC_FLAGS_ALL_EXTERNAL_MEMORY", .value = 32, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_GC_FLAGS_SCHEDULE_IDLE", .value = 64, .enumerable = true },
    .{ .name = "NODE_PERFORMANCE_ENTRY_TYPE_GC", .value = 0, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_ENTRY_TYPE_HTTP", .value = 1, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_ENTRY_TYPE_HTTP2", .value = 2, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_ENTRY_TYPE_NET", .value = 3, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_ENTRY_TYPE_DNS", .value = 4, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_ENTRY_TYPE_QUIC", .value = 5, .enumerable = false },
    .{
        .name = "NODE_PERFORMANCE_MILESTONE_TIME_ORIGIN_TIMESTAMP",
        .value = 0,
        .enumerable = false,
    },
    .{ .name = "NODE_PERFORMANCE_MILESTONE_TIME_ORIGIN", .value = 1, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_MILESTONE_ENVIRONMENT", .value = 2, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_MILESTONE_NODE_START", .value = 3, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_MILESTONE_V8_START", .value = 4, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_MILESTONE_LOOP_START", .value = 5, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_MILESTONE_LOOP_EXIT", .value = 6, .enumerable = false },
    .{ .name = "NODE_PERFORMANCE_MILESTONE_BOOTSTRAP_COMPLETE", .value = 7, .enumerable = false },
};

//
// The fields a PerformanceResourceTiming reads through getters, in the order
// its prototype holds them after name, startTime and duration, which
// PerformanceEntry's getters give with other attributes on this prototype.
//
pub const resource_fields = [_][]const u8{
    "initiatorType", "workerStart", "redirectStart", "redirectEnd",
    "fetchStart", "domainLookupStart", "domainLookupEnd", "connectStart",
    "connectEnd", "secureConnectionStart", "nextHopProtocol", "requestStart",
    "finalResponseHeadersStart", "firstInterimResponseStart", "responseStart",
    "responseEnd", "encodedBodySize", "decodedBodySize", "transferSize",
    "deliveryType", "responseStatus", "renderBlockingStatus", "contentType",
    "contentEncoding",
};

//
// Evaluates node:internal/globals/performance: makes the classes, the
// performance object, the module functions and the constants, defines the
// globals with node's attributes, and fills the module's exports with the
// values of export_names, in that order. The dependencies, in the order the
// module table lists them, are node:internal/errors,
// node:internal/globals/event-target, node:internal/globals/dom-exception and
// node:internal/globals/clone.
//
pub fn evaluate_performance_globals(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const performance = try create_module_values(rt, state);
    try define_performance_global(rt, state, performance);
    for (global_names[1..]) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value_module.is_object(value));
        node_shared.define_global(rt, name, value, false);
    }
    for (export_names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
    assert(value_module.is_object(performance));
}

//
// Makes every value of the module and keeps each in the shared state under
// its export name: the classes, the performance object, the module functions
// and the constants. Returns the performance object.
//
pub fn create_module_values(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    try create_classes(rt, state);
    const performance = try create_performance(rt, state);
    node_shared.state_set(rt, state, "performance", performance);
    try create_module_functions(rt, state);
    const constants = create_constants(rt);
    node_shared.state_set(rt, state, "constants", constants);
    try schedule_loop_start(rt, state);
    assert(value_module.is_object(performance));
    return performance;
}

//
// Schedules the loop start on the next immediate, as node's event loop
// starts after the main script and its microtasks: until it runs,
// eventLoopUtilization gives zero readings and nodeTiming.loopStart is -1,
// as node's do before its loop starts.
//
pub fn schedule_loop_start(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const mark = define.create_function(rt, loop_start_body, text(rt, "markLoopStart"), 0);
    define.slots_of(mark)[0] = state;
    const set_immediate = try node_shared.state_get(rt, state, "setImmediate");
    _ = try function.call(rt, set_immediate, undefined_value, &.{mark});
    assert(object.is_callable(mark));
}

//
// Marks the event loop started in the shared state and the mark timings
// registry a measure reads, at the moment the event loop recorded as its
// start, or now where it recorded none. eventLoopUtilization and
// nodeTiming.loopStart read that moment from the runtime milestones.
//
pub fn loop_start_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "loopStarted", boolean_value(true));
    if (rt.milestones.loop_start == 0) {
        rt.milestones.loop_start = platform_module.monotonic_nanoseconds(&rt.platform);
    }
    const at = milestone_milliseconds(rt, rt.milestones.loop_start);
    const node_timing = try node_shared.state_get(rt, state, "nodeTiming");
    const held = try held_state(rt, state, "entriesState", node_timing, "PerformanceNodeTiming");
    set_field(rt, held, "loopStart", number_value(at));
    const mark_timings = try node_shared.state_get(rt, state, "markTimings");
    const pair = &.{ text(rt, "loopStart"), number_value(at) };
    _ = try node_shared.call_map(rt, mark_timings, "set", pair);
    assert(at >= 0);
    return undefined_value;
}

//
// Evaluates node:perf_hooks: the module object as the default export and each
// of its properties as a named export with the same value, taken from the one
// dependency, node:internal/globals/performance, so the values are the
// globals themselves. The module object holds the exports in node's order,
// writable, enumerable and configurable, except constants, which is not
// writable and not configurable, as node's module object holds them.
//
pub fn evaluate_perf_hooks(rt: *Runtime, index: u64) Thrown!void {
    const made = object.create_plain_object(rt);
    assert(value_module.is_object(made));
    for (export_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        assert(value != value_module.empty_value);
        var attributes = attribute.default_data;
        if (std.mem.eql(u8, name, "constants")) {
            attributes = attribute.enumerable;
        }
        node_shared.define_data(rt, made, name, value, attributes);
        try node_modules.set_export(rt, index, name, value);
    }
    try node_modules.set_export(rt, index, "default", made);
    assert(value_module.is_object(made));
}

//
// The values node:internal/histogram gives that event_loop_delay.js,
// timerify.js and perf_hooks.js take from it.
//
pub const histogram_names = [_][]const u8{
    "Histogram",                    "kHandle",         "kMaxInt64",
    "kSkipThrow",                   "validateHistogramOptions", "isHistogram",
    "createHistogram",              "createSlidingWindowHistogram", "importHistogram",
};

//
// Gathers the values the module's dependencies give and makes the shared
// state from them with init_module_state.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const dependencies = node_shared.make_state(rt);
    // node:internal/errors, the first dependency, makes the coded errors
    // node_errors.throw_code throws.
    _ = try node_modules.dependency_export(rt, index, 0, "codes");
    for (histogram_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 4, name);
        node_shared.state_set(rt, dependencies, name, value);
    }
    const event_target = try node_modules.dependency_export(rt, index, 1, "EventTarget");
    node_shared.state_set(rt, dependencies, "EventTarget", event_target);
    const event = try node_modules.dependency_export(rt, index, 1, "Event");
    node_shared.state_set(rt, dependencies, "Event", event);
    const trust_event = try node_modules.dependency_export(rt, index, 1, "kTrustEvent");
    node_shared.state_set(rt, dependencies, "kTrustEvent", trust_event);
    const dom_exception = try node_modules.dependency_export(rt, index, 2, "DOMException");
    node_shared.state_set(rt, dependencies, "DOMException", dom_exception);
    const clone = try node_modules.dependency_export(rt, index, 3, "structuredClone");
    node_shared.state_set(rt, dependencies, "structuredClone", clone);
    return init_module_state(rt, dependencies);
}

//
// Makes the shared state of the module from the values its dependencies
// give, held in `dependencies` under their names: the WeakMaps of entry,
// observer, entry list, performance and histogram state, the entry and
// observer lists, the resource timing buffer size, the time origin, and the
// timer and immediate functions the observer delivery and the event loop
// delay monitor schedule with, read from the global object.
//
pub fn init_module_state(rt: *Runtime, dependencies: Value) Thrown!Value {
    assert(value_module.is_object(dependencies));
    const state = node_shared.make_state(rt);
    const map_names = [_][]const u8{
        "entriesState", "observersState", "listsState",
        "performanceState",
    };
    for (map_names) |name| {
        node_shared.state_set(rt, state, name, try node_shared.make_weak_map(rt));
    }
    const symbol_names = [_]struct { []const u8, []const u8 }{
        .{ "entryNameSymbol", "PerformanceEntry.Name" },
        .{ "entryTypeSymbol", "PerformanceEntry.EntryType" },
        .{ "entryStartTimeSymbol", "PerformanceEntry.StartTime" },
        .{ "entryDurationSymbol", "PerformanceEntry.Duration" },
        .{ "detailSymbol", "kDetail" },
        .{ "nodeDetailSymbol", "NodePerformanceEntry.Detail" },
        .{ "initiatorTypeSymbol", "kInitiatorType" },
        .{ "requestedUrlSymbol", "kRequestedUrl" },
        .{ "timingInfoSymbol", "kTimingInfo" },
        .{ "cacheModeSymbol", "kCacheMode" },
        .{ "bodyInfoSymbol", "kBodyInfo" },
        .{ "deliveryTypeSymbol", "kDeliveryType" },
        .{ "responseStatusSymbol", "kResponseStatus" },
        .{ "bufferSymbol", "kBuffer" },
        .{ "maybeBufferSymbol", "kMaybeBuffer" },
        .{ "dispatchSymbol", "kDispatch" },
    };
    for (symbol_names) |pair| {
        node_shared.state_set(rt, state, pair[0], try make_symbol(rt, pair[1]));
    }
    node_shared.state_set(rt, state, "entryBuffer", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "observerList", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "pendingObservers", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "deliveryScheduled", boolean_value(false));
    node_shared.state_set(rt, state, "secondaryResourceBuffer", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "loopStarted", boolean_value(false));
    const elapsed = now_milliseconds(rt);
    node_shared.state_set(rt, state, "milestoneElapsed", number_value(elapsed));
    const mark_timings = try node_shared.make_map(rt);
    const milestones = [_][]const u8{
        "nodeStart", "v8Start", "environment", "bootstrapComplete",
    };
    for (milestones) |name| {
        var at: f64 = 0;
        if (std.mem.eql(u8, name, "environment")) {
            at = elapsed;
        }
        if (std.mem.eql(u8, name, "bootstrapComplete")) {
            at = elapsed;
        }
        const pair = &.{ text(rt, name), number_value(at) };
        _ = try node_shared.call_map(rt, mark_timings, "set", pair);
    }
    const loop_milestones = [_][]const u8{ "loopStart", "loopExit" };
    for (loop_milestones) |name| {
        const pair = &.{ text(rt, name), number_value(-1) };
        _ = try node_shared.call_map(rt, mark_timings, "set", pair);
    }
    node_shared.state_set(rt, state, "markTimings", mark_timings);
    const supported = node_shared.make_array(rt);
    for (supported_entry_types) |name| {
        _ = try node_shared.array_push(rt, supported, text(rt, name));
    }
    _ = try object.set_integrity_level(rt, supported, true);
    node_shared.state_set(rt, state, "supportedEntryTypes", supported);
    node_shared.state_set(rt, state, "resourceBufferSize", number_value(250));
    node_shared.state_set(rt, state, "timeOrigin", number_value(time_origin(rt)));
    const dependency_names = [_][]const u8{
        "EventTarget", "Event", "kTrustEvent", "DOMException", "structuredClone",
    } ++ histogram_names;
    // kEmptyObject of internal/util: ObjectFreeze({ __proto__: null }).
    const empty = object.create_object(rt, null_value);
    _ = try object.set_integrity_level(rt, empty, true);
    node_shared.state_set(rt, state, "kEmptyObject", empty);
    for (dependency_names) |name| {
        const value = try node_shared.state_get(rt, dependencies, name);
        assert(value != value_module.empty_value);
        node_shared.state_set(rt, state, name, value);
    }
    const timer_names = [_][]const u8{
        "setInterval", "clearInterval", "setImmediate", "queueMicrotask",
    };
    for (timer_names) |name| {
        const timer = try node_shared.read_global(rt, name);
        assert(object.is_callable(timer));
        node_shared.state_set(rt, state, name, timer);
    }
    assert(value_module.is_object(state));
    return state;
}

//
// Returns the string value of Latin-1 text of this module's own words.
//
pub fn text(rt: *Runtime, bytes: []const u8) Value {
    assert(bytes.len <= 0xffff_ffff);
    const made = node_shared.text_value(rt, bytes);
    assert(value_module.is_string(made));
    return made;
}

//
// Returns a new symbol with the description `description`, as node's
// internal symbols of this module are made.
//
pub fn make_symbol(rt: *Runtime, description: []const u8) Thrown!Value {
    assert(description.len > 0);
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const made = try function.call(
        rt,
        symbol_constructor,
        undefined_value,
        &.{text(rt, description)},
    );
    assert(value_module.is_symbol(made));
    return made;
}

//
// Defines the internal symbol property kept in the shared state under
// `symbol_name` on `instance`, holding `value`, writable, enumerable and
// configurable, as node holds its internal symbol properties.
//
pub fn define_symbol_data(
    rt: *Runtime,
    state: Value,
    instance: Value,
    symbol_name: []const u8,
    value: Value,
) Thrown!void {
    assert(symbol_name.len > 0);
    const symbol = try node_shared.state_get(rt, state, symbol_name);
    assert(value_module.is_symbol(symbol));
    object.define_property_with_attributes(
        rt,
        instance,
        symbol,
        value,
        attribute.default_data,
    );
    assert(value_module.is_object(instance));
}

//
// Defines a method under the internal symbol kept in the shared state under
// `symbol_name` on `prototype`, running `body`, named [description] with the
// given length, not enumerable, writable and configurable, as node defines
// its internal symbol methods.
//
pub fn define_symbol_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    symbol_name: []const u8,
    description: []const u8,
    comptime body: define.NativeBody,
    length: u32,
) Thrown!void {
    assert(symbol_name.len > 0);
    assert(description.len > 0);
    const symbol = try node_shared.state_get(rt, state, symbol_name);
    assert(value_module.is_symbol(symbol));
    const name = try string.concat(rt, text(rt, "["), text(rt, description));
    const full_name = try string.concat(rt, name, text(rt, "]"));
    const made = define.create_function(rt, body, full_name, length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(
        rt,
        prototype,
        symbol,
        made,
        attribute.writable | attribute.configurable,
    );
    assert(object.is_callable(made));
}

//
// Defines the internal symbol properties of an entry on `instance` from its
// held state, in node's order: name, entry type, start time and duration,
// then the detail or the resource fields. The node timing holds none, as
// node's holds none.
//
pub fn define_entry_symbols(
    rt: *Runtime,
    state: Value,
    instance: Value,
    held: Value,
) Thrown!void {
    assert(value_module.is_object(instance));
    const kind = try field(rt, held, "kind");
    if (string.equals_latin1(rt, kind, "node")) {
        return;
    }
    try define_symbol_data(rt, state, instance, "entryNameSymbol", try field(rt, held, "name"));
    const entry_type = try field(rt, held, "entryType");
    try define_symbol_data(rt, state, instance, "entryTypeSymbol", entry_type);
    var start_time = try field(rt, held, "startTime");
    var duration = try field(rt, held, "duration");
    if (string.equals_latin1(rt, kind, "resource")) {
        start_time = undefined_value;
        duration = undefined_value;
    }
    try define_symbol_data(rt, state, instance, "entryStartTimeSymbol", start_time);
    try define_symbol_data(rt, state, instance, "entryDurationSymbol", duration);
    if (string.equals_latin1(rt, kind, "mark")) {
        const detail = try field(rt, held, "detail");
        try define_symbol_data(rt, state, instance, "detailSymbol", detail);
    }
    if (string.equals_latin1(rt, kind, "measure")) {
        const detail = try field(rt, held, "detail");
        try define_symbol_data(rt, state, instance, "detailSymbol", detail);
    }
    if (string.equals_latin1(rt, kind, "function")) {
        const detail = try field(rt, held, "detail");
        try define_symbol_data(rt, state, instance, "nodeDetailSymbol", detail);
    }
    if (string.equals_latin1(rt, kind, "resource")) {
        const pairs = [_]struct { []const u8, []const u8 }{
            .{ "initiatorTypeSymbol", "initiatorType" },
            .{ "requestedUrlSymbol", "name" },
            .{ "timingInfoSymbol", "timingInfo" },
            .{ "cacheModeSymbol", "cacheMode" },
            .{ "bodyInfoSymbol", "bodyInfo" },
            .{ "deliveryTypeSymbol", "deliveryType" },
            .{ "responseStatusSymbol", "responseStatus" },
        };
        for (pairs) |pair| {
            const value = try field(rt, held, pair[1]);
            try define_symbol_data(rt, state, instance, pair[0], value);
        }
    }
    assert(value_module.is_object(held));
}

//
// Returns the number value of a floating point number.
//
pub fn number_value(number: f64) Value {
    const made = value_module.from_number(number);
    assert(value_module.is_number(made));
    return made;
}

//
// Returns the boolean value of a condition.
//
pub fn boolean_value(condition: bool) Value {
    const made = value_module.from_boolean(condition);
    assert(value_module.is_boolean(made));
    return made;
}

//
// Returns field `name` of a state object this module made.
//
pub fn field(rt: *Runtime, held: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(held));
    return node_shared.property(rt, held, name);
}

//
// Stores `value` in field `name` of a state object this module made.
//
pub fn set_field(rt: *Runtime, held: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(held));
    node_shared.state_set(rt, held, name, value);
}

//
// Returns the number in field `name` of a state object, which this module
// stored as a number.
//
pub fn number_field(rt: *Runtime, held: Value, name: []const u8) Thrown!f64 {
    const value = try field(rt, held, name);
    assert(value_module.is_number(value));
    return value_module.to_number_unchecked(value);
}

//
// Returns whether field `name` of a state object holds true.
//
pub fn boolean_field(rt: *Runtime, held: Value, name: []const u8) Thrown!bool {
    const value = try field(rt, held, name);
    assert(value_module.is_boolean(value));
    return conversions.to_boolean(value);
}

//
// Returns the state object `this` holds in the WeakMap the shared state keeps
// under `map_name`, or throws ERR_INVALID_THIS for `type_name` when the map
// holds no state for `this`.
//
pub fn held_state(
    rt: *Runtime,
    state: Value,
    map_name: []const u8,
    this: Value,
    type_name: []const u8,
) Thrown!Value {
    assert(map_name.len > 0);
    assert(type_name.len > 0);
    if (!value_module.is_object(this)) {
        return node_errors.throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, type_name)});
    }
    const map = try node_shared.state_get(rt, state, map_name);
    const held = try node_shared.call_weak_map(rt, map, "get", &.{this});
    if (held == undefined_value) {
        return node_errors.throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, type_name)});
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Registers `held` as the state of `instance` in the WeakMap the shared state
// keeps under `map_name`, and returns the instance.
//
pub fn register_state(
    rt: *Runtime,
    state: Value,
    map_name: []const u8,
    instance: Value,
    held: Value,
) Thrown!Value {
    assert(map_name.len > 0);
    assert(value_module.is_object(instance));
    assert(value_module.is_object(held));
    const map = try node_shared.state_get(rt, state, map_name);
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    return instance;
}

//
// Throws the ERR_INVALID_ARG_TYPE error for argument `name`, which must be of
// the type `expected` names and received `value`, as node throws it.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: []const u8,
    value: Value,
) Thrown {
    assert(name.len > 0);
    assert(expected.len > 0);
    assert(value_module.is_object(state));
    return node_errors.throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{ text(rt, name), text(rt, expected), value });
}

//
// Throws the ERR_OUT_OF_RANGE error for `name`, which must be in the range
// `range` names and received `value`, as node throws it.
//
pub fn throw_out_of_range(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    range: []const u8,
    value: Value,
) Thrown {
    assert(name.len > 0);
    assert(range.len > 0);
    assert(value_module.is_object(state));
    return node_errors.throw_code(rt, "ERR_OUT_OF_RANGE", &.{ text(rt, name), text(rt, range), value });
}

//
// Throws the ERR_MISSING_ARGS error for the argument `name`, as node throws it
// when a required argument is left out.
//
pub fn throw_missing_args(rt: *Runtime, state: Value, name: []const u8) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    return node_errors.throw_code(rt, "ERR_MISSING_ARGS", &.{text(rt, name)});
}

//
// Throws an error of the class `kind` names, such as TypeError, with the
// `code` and `message` node gives it, for the performance errors
// node:internal/errors has no constructor for, such as
// ERR_PERFORMANCE_INVALID_TIMESTAMP. The code is an enumerable own property,
// as node's coded errors hold it.
//
pub fn throw_coded(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: Value,
) Thrown {
    assert(kind.len > 0);
    assert(code.len > 0);
    const constructor = try node_shared.read_global(rt, kind);
    const made = try function.construct(rt, constructor, &.{message}, constructor);
    assert(value_module.is_object(made));
    node_shared.define_data(rt, made, "code", text(rt, code), attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// Throws the DOMException of `name` with `message`, as node throws it for a
// mark that has not been set and for an observer changing how it observes.
//
pub fn throw_dom_exception(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    message: Value,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_string(message));
    const constructor = try node_shared.state_get(rt, state, "DOMException");
    const made = try function.construct(
        rt,
        constructor,
        &.{ message, text(rt, name) },
        constructor,
    );
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Returns the milliseconds since the runtime started, on the monotonic clock
// the event loop counts from, which performance.now gives.
//
pub fn now_milliseconds(rt: *Runtime) f64 {
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    assert(now >= rt.loop_start_nanoseconds);
    const elapsed = now - rt.loop_start_nanoseconds;
    return @as(f64, @floatFromInt(elapsed)) / 1_000_000.0;
}

//
// Returns a runtime milestone, a monotonic clock reading, as the
// milliseconds since the runtime started that nodeTiming gives for it, or
// -1 where the program has not reached it and the reading is zero.
//
pub fn milestone_milliseconds(rt: *Runtime, reading: u64) f64 {
    if (reading == 0) {
        return -1;
    }
    assert(reading >= rt.loop_start_nanoseconds);
    const elapsed = reading -| rt.loop_start_nanoseconds;
    return @as(f64, @floatFromInt(elapsed)) / 1_000_000.0;
}

//
// Returns the milliseconds the event loop has spent waiting for a timer, a
// socket or a signal, which nodeTiming.idleTime and the idle part of
// eventLoopUtilization give.
//
pub fn loop_idle_milliseconds(rt: *Runtime) f64 {
    const idle = rt.milestones.loop_idle_nanoseconds;
    assert(idle >= 0);
    return @as(f64, @floatFromInt(idle)) / 1_000_000.0;
}

//
// Returns the current event loop utilization reading: the idle
// milliseconds the loop has waited and the active milliseconds since the
// loop started that were not idle, as node's reading gives them. Where
// the loop start is known only from the shared state, `started_at` holds
// its milliseconds since the runtime started.
//
pub fn current_utilization_reading(rt: *Runtime, started_at: f64) UtilizationReading {
    assert(started_at >= 0);
    const idle = loop_idle_milliseconds(rt);
    const since_start = now_milliseconds(rt) - started_at;
    var active = since_start - idle;
    if (active < 0) {
        active = 0;
    }
    assert(idle >= 0);
    assert(active >= 0);
    return .{
        .idle = idle,
        .active = active,
    };
}

//
// Returns the time origin in wall clock milliseconds: the wall clock now less
// the milliseconds since the runtime started, as performance.timeOrigin gives.
//
pub fn time_origin(rt: *Runtime) f64 {
    const wall = platform_module.wall_clock_nanoseconds(&rt.platform);
    assert(wall > 0);
    const wall_milliseconds = @as(f64, @floatFromInt(wall)) / 1_000_000.0;
    const origin = wall_milliseconds - now_milliseconds(rt);
    assert(origin > 0);
    return origin;
}

//
// Defines an accessor named `name` on `target`, enumerable when `enumerable`
// is set, with a getter running `body` and, when `setter` is given, a setter
// running it. Each function holds the shared state in its first slot and the
// accessor's name in its second slot, for a body that serves several
// accessors. Returns the getter.
//
pub fn define_accessor(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    comptime setter: ?define.NativeBody,
    state: Value,
    enumerable: bool,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    assert(value_module.is_object(state));
    const key = define.key_of(rt, name);
    const getter = define.create_function(rt, body, define.accessor_name(rt, key, "get "), 0);
    define.slots_of(getter)[0] = state;
    define.slots_of(getter)[1] = text(rt, name);
    var setter_function = undefined_value;
    if (setter) |setter_body| {
        setter_function = define.create_function(
            rt,
            setter_body,
            define.accessor_name(rt, key, "set "),
            1,
        );
        define.slots_of(setter_function)[0] = state;
        define.slots_of(setter_function)[1] = text(rt, name);
    }
    var attributes = attribute.configurable;
    if (enumerable) {
        attributes |= attribute.enumerable;
    }
    object.define_accessor_with_attributes(
        rt,
        target,
        key,
        getter,
        setter_function,
        attributes,
    );
    assert(define.slots_of(getter)[0] == state);
    return getter;
}

//
// Defines a method named `name` on `target`, enumerable when `enumerable` is
// set, running `body` with the given length, holding the shared state in its
// first slot and the method's name in its second slot. Returns the function.
//
pub fn define_method_named(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
    enumerable: bool,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    assert(value_module.is_object(state));
    const made = node_shared.define_method_on(rt, target, name, body, length, state, enumerable);
    define.slots_of(made)[1] = text(rt, name);
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Returns the name a method or accessor function was defined with, from its
// second slot, for a body that serves several names.
//
pub fn slot_name(rt: *Runtime, call: *const NativeCall) []const u8 {
    const name = define.slots_of(call.callee)[1];
    assert(value_module.is_string(name));
    assert(string.length_of(name) > 0);
    return name_bytes(rt, name);
}

//
// Returns the bytes of a string of this module's own words, which is Latin-1,
// for comparing a name from a slot with the names a body serves. The bytes
// are read from the string's own storage and stay valid while it lives, which
// the slot keeps it doing.
//
pub fn name_bytes(rt: *Runtime, name: Value) []const u8 {
    assert(value_module.is_string(name));
    const units = string.units_of(rt, name);
    assert(string.units_length(units) == string.length_of(name));
    return latin1_bytes(rt, name);
}

//
// Returns the Latin-1 bytes of a string this module made from Latin-1 text.
// A wide string, which this module's names never are, gives an empty slice,
// so a comparison with a name fails rather than reading the wrong bytes.
//
pub fn latin1_bytes(rt: *Runtime, name: Value) []const u8 {
    assert(value_module.is_string(name));
    const units = string.units_of(rt, name);
    if (units.latin1) |bytes| {
        assert(bytes.len == string.length_of(name));
        return bytes;
    }
    return "";
}

//
// Makes every class of the module and keeps each in the shared state under its
// name: PerformanceEntry and its subclasses PerformanceMark,
// PerformanceMeasure, PerformanceResourceTiming and the node timing class,
// Performance extending EventTarget, PerformanceObserver and
// PerformanceObserverEntryList, and the histogram classes the module functions
// make instances of. Each prototype holds its methods, accessors and
// Symbol.toStringTag in node's order.
//
pub fn create_classes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const entry = create_entry_class(rt, state);
    node_shared.state_set(rt, state, "PerformanceEntry", entry);
    const mark = create_mark_class(rt, state, entry);
    node_shared.state_set(rt, state, "PerformanceMark", mark);
    const measure = create_measure_class(rt, state, entry);
    node_shared.state_set(rt, state, "PerformanceMeasure", measure);
    const resource = create_resource_class(rt, state, entry);
    node_shared.state_set(rt, state, "PerformanceResourceTiming", resource);
    const node_timing = create_node_timing_class(rt, state, entry);
    node_shared.state_set(rt, state, "PerformanceNodeTiming", node_timing);
    const node_entry = create_node_entry_class(rt, state, entry);
    node_shared.state_set(rt, state, "PerformanceNodeEntry", node_entry);
    const performance_class = try create_performance_class(rt, state);
    node_shared.state_set(rt, state, "Performance", performance_class);
    const observer = create_observer_class(rt, state);
    node_shared.state_set(rt, state, "PerformanceObserver", observer);
    const list = create_entry_list_class(rt, state);
    node_shared.state_set(rt, state, "PerformanceObserverEntryList", list);
    assert(value_module.is_object(entry));
}

//
// Makes a class whose constructor is illegal, as node's Performance,
// PerformanceEntry, PerformanceMeasure, PerformanceObserverEntryList and
// PerformanceResourceTiming constructors are: calling it without new throws
// the class constructor TypeError, and calling it with new throws
// ERR_ILLEGAL_CONSTRUCTOR. The prototype's prototype is `prototype_parent`
// and the constructor's own prototype is `parent`, or Function.prototype when
// parent is 0. Returns the constructor; the caller defines the prototype's
// members in node's order.
//
pub fn create_illegal_class(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    length: u32,
    prototype_parent: Value,
    parent: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    assert(value_module.is_object(prototype_parent));
    const prototype = object.create_object(rt, prototype_parent);
    const constructor = node_shared.create_class(
        rt,
        illegal_constructor_body,
        name,
        length,
        prototype,
        parent,
        state,
    );
    define.slots_of(constructor)[1] = text(rt, name);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// The body of an illegal constructor: without new it throws the class
// constructor TypeError naming the class in its second slot, and with new it
// throws ERR_ILLEGAL_CONSTRUCTOR, as node's do.
//
pub fn illegal_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = slot_name(rt, call);
    assert(name.len > 0);
    try node_shared.require_new(rt, call, name);
    assert(value_module.is_object(state));
    return node_errors.throw_code(rt, "ERR_ILLEGAL_CONSTRUCTOR", &.{});
}

//
// Returns the prototype object of a class kept in the shared state, or of a
// constructor value given directly.
//
pub fn prototype_of(rt: *Runtime, constructor: Value) Thrown!Value {
    assert(value_module.is_object(constructor));
    const prototype = try node_shared.property(rt, constructor, "prototype");
    assert(value_module.is_object(prototype));
    return prototype;
}

//
// Makes the PerformanceEntry class: the name, entryType, startTime and
// duration getters and toJSON, enumerable on its prototype in node's order,
// with its Symbol.toStringTag.
//
pub fn create_entry_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const constructor = create_illegal_class(
        rt,
        state,
        "PerformanceEntry",
        0,
        object_prototype,
        0,
    );
    const prototype = prototype_of(rt, constructor) catch unreachable;
    const fields = [_][]const u8{ "name", "entryType", "startTime", "duration" };
    for (fields) |name| {
        const getter = define_accessor(rt, prototype, name, entry_field_getter, null, state, true);
        define.slots_of(getter)[2] = text(rt, "PerformanceEntry");
    }
    _ = define_method_named(rt, prototype, "toJSON", entry_to_json_body, 0, state, true);
    define_inspect_method(rt, prototype, state, entry_inspect_body) catch unreachable;
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the PerformanceMark class, extending PerformanceEntry: its detail
// getter enumerable and its toJSON not enumerable, in node's order, with its
// Symbol.toStringTag. Its constructor is the one entry constructor a program
// can call with new.
//
pub fn create_mark_class(rt: *Runtime, state: Value, entry: Value) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(entry));
    const entry_prototype = prototype_of(rt, entry) catch unreachable;
    const prototype = object.create_object(rt, entry_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_mark,
        "PerformanceMark",
        1,
        prototype,
        entry,
        state,
    );
    const detail = define_accessor(rt, prototype, "detail", entry_field_getter, null, state, true);
    define.slots_of(detail)[2] = text(rt, "PerformanceMark");
    const to_json = define_method_named(
        rt,
        prototype,
        "toJSON",
        entry_to_json_body,
        0,
        state,
        false,
    );
    define.slots_of(to_json)[2] = text(rt, "PerformanceMark");
    node_shared.define_tag(rt, prototype, "PerformanceMark");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the PerformanceMeasure class, extending PerformanceEntry, with the
// detail getter and toJSON a PerformanceMark has and an illegal constructor.
//
pub fn create_measure_class(rt: *Runtime, state: Value, entry: Value) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(entry));
    const entry_prototype = prototype_of(rt, entry) catch unreachable;
    const constructor = create_illegal_class(
        rt,
        state,
        "PerformanceMeasure",
        0,
        entry_prototype,
        entry,
    );
    const prototype = prototype_of(rt, constructor) catch unreachable;
    const detail = define_accessor(rt, prototype, "detail", entry_field_getter, null, state, true);
    define.slots_of(detail)[2] = text(rt, "PerformanceMeasure");
    const to_json = define_method_named(
        rt,
        prototype,
        "toJSON",
        entry_to_json_body,
        0,
        state,
        false,
    );
    define.slots_of(to_json)[2] = text(rt, "PerformanceMeasure");
    node_shared.define_tag(rt, prototype, "PerformanceMeasure");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the PerformanceResourceTiming class, extending PerformanceEntry: the
// name, startTime and duration getters again, not enumerable, then the
// resource timing getters enumerable in node's order, then toJSON enumerable,
// with its Symbol.toStringTag.
//
pub fn create_resource_class(rt: *Runtime, state: Value, entry: Value) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(entry));
    const entry_prototype = prototype_of(rt, entry) catch unreachable;
    const constructor = create_illegal_class(
        rt,
        state,
        "PerformanceResourceTiming",
        0,
        entry_prototype,
        entry,
    );
    const prototype = prototype_of(rt, constructor) catch unreachable;
    const repeated = [_][]const u8{ "name", "startTime", "duration" };
    for (repeated) |name| {
        const getter = define_accessor(rt, prototype, name, entry_field_getter, null, state, false);
        define.slots_of(getter)[2] = text(rt, "PerformanceResourceTiming");
    }
    for (resource_fields) |name| {
        const getter = define_accessor(rt, prototype, name, entry_field_getter, null, state, true);
        define.slots_of(getter)[2] = text(rt, "PerformanceResourceTiming");
    }
    const to_json = define_method_named(
        rt,
        prototype,
        "toJSON",
        entry_to_json_body,
        0,
        state,
        true,
    );
    define.slots_of(to_json)[2] = text(rt, "PerformanceResourceTiming");
    node_shared.define_tag(rt, prototype, "PerformanceResourceTiming");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the PerformanceNodeTiming class of performance.nodeTiming, extending
// PerformanceEntry, with only its toJSON, not enumerable, on its prototype:
// the timing fields themselves are own properties of the one instance, as
// node holds them. The class is not a global and not an export.
//
pub fn create_node_timing_class(rt: *Runtime, state: Value, entry: Value) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(entry));
    const entry_prototype = prototype_of(rt, entry) catch unreachable;
    const constructor = create_illegal_class(
        rt,
        state,
        "PerformanceNodeTiming",
        0,
        entry_prototype,
        0,
    );
    const prototype = prototype_of(rt, constructor) catch unreachable;
    _ = define_method_named(rt, prototype, "toJSON", node_timing_to_json_body, 0, state, false);
    define_inspect_method(rt, prototype, state, entry_inspect_body) catch unreachable;
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the PerformanceNodeEntry class of a timerified function entry,
// extending PerformanceEntry, with its detail getter and toJSON not
// enumerable on its prototype. The class is not a global and not an export,
// and its constructor is illegal.
//
pub fn create_node_entry_class(rt: *Runtime, state: Value, entry: Value) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(entry));
    const entry_prototype = prototype_of(rt, entry) catch unreachable;
    const constructor = create_illegal_class(
        rt,
        state,
        "PerformanceNodeEntry",
        0,
        entry_prototype,
        entry,
    );
    const prototype = prototype_of(rt, constructor) catch unreachable;
    const detail = define_accessor(rt, prototype, "detail", entry_field_getter, null, state, false);
    define.slots_of(detail)[2] = text(rt, "PerformanceNodeEntry");
    const to_json = define_method_named(
        rt,
        prototype,
        "toJSON",
        entry_to_json_body,
        0,
        state,
        false,
    );
    define.slots_of(to_json)[2] = text(rt, "PerformanceNodeEntry");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the Performance class, extending EventTarget: its methods enumerable
// on its prototype in node's order, then eventLoopUtilization, nodeTiming,
// markResourceTiming and timerify not enumerable, then the
// onresourcetimingbufferfull accessor enumerable, then the inspect method and
// Symbol.toStringTag, as node holds them.
//
pub fn create_performance_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const event_target = try node_shared.state_get(rt, state, "EventTarget");
    const target_prototype = try prototype_of(rt, event_target);
    const constructor = create_illegal_class(
        rt,
        state,
        "Performance",
        0,
        target_prototype,
        event_target,
    );
    const prototype = try prototype_of(rt, constructor);
    const methods = [_][]const u8{
        "clearMarks", "clearMeasures", "clearResourceTimings", "getEntries",
        "getEntriesByName", "getEntriesByType", "mark", "measure", "now",
        "setResourceTimingBufferSize",
    };
    const lengths = [_]u32{ 0, 0, 0, 0, 1, 1, 1, 1, 0, 1 };
    for (methods, lengths) |name, length| {
        _ = define_method_named(
            rt,
            prototype,
            name,
            performance_method_body,
            length,
            state,
            true,
        );
    }
    _ = define_accessor(rt, prototype, "timeOrigin", time_origin_getter, null, state, true);
    _ = define_method_named(
        rt,
        prototype,
        "toJSON",
        performance_method_body,
        0,
        state,
        true,
    );
    _ = define_method_named(
        rt,
        prototype,
        "eventLoopUtilization",
        event_loop_utilization_body,
        2,
        state,
        false,
    );
    const node_timing = try create_node_timing(rt, state);
    node_shared.state_set(rt, state, "nodeTiming", node_timing);
    node_shared.define_data(
        rt,
        prototype,
        "nodeTiming",
        node_timing,
        attribute.writable | attribute.configurable,
    );
    _ = define_method_named(
        rt,
        prototype,
        "markResourceTiming",
        performance_method_body,
        7,
        state,
        false,
    );
    _ = define_method_named(rt, prototype, "timerify", timerify_body, 1, state, false);
    _ = define_accessor(
        rt,
        prototype,
        "onresourcetimingbufferfull",
        resource_buffer_full_getter,
        resource_buffer_full_setter,
        state,
        true,
    );
    try define_inspect_method(rt, prototype, state, performance_inspect_body);
    node_shared.define_tag(rt, prototype, "Performance");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Defines the Symbol(nodejs.util.inspect.custom) method on `target`, running
// `body`, not enumerable, writable and configurable, as node defines the
// inspect method of the performance object and of a histogram.
//
pub fn define_inspect_method(
    rt: *Runtime,
    target: Value,
    state: Value,
    comptime body: define.NativeBody,
) Thrown!void {
    assert(value_module.is_object(target));
    assert(value_module.is_object(state));
    const key = try inspect_custom_key(rt);
    const made = define.create_function(rt, body, text(rt, "[nodejs.util.inspect.custom]"), 2);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(
        rt,
        target,
        key,
        made,
        attribute.writable | attribute.configurable,
    );
    assert(object.is_callable(made));
}

//
// Returns the Symbol(nodejs.util.inspect.custom) key, from the global symbol
// registry node keeps it in.
//
pub fn inspect_custom_key(rt: *Runtime) Thrown!Value {
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    assert(value_module.is_object(symbol_constructor));
    const for_function = try node_shared.property(rt, symbol_constructor, "for");
    const name = text(rt, "nodejs.util.inspect.custom");
    const key = try function.call(rt, for_function, symbol_constructor, &.{name});
    assert(value_module.is_symbol(key));
    return key;
}

//
// Makes the PerformanceObserver class: observe, disconnect and takeRecords
// enumerable on its prototype in node's order, its Symbol.toStringTag, and
// the supportedEntryTypes getter on the constructor, not enumerable.
//
pub fn create_observer_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_observer,
        "PerformanceObserver",
        1,
        prototype,
        0,
        state,
    );
    const methods = [_][]const u8{ "observe", "disconnect", "takeRecords" };
    for (methods) |name| {
        _ = define_method_named(rt, prototype, name, observer_method_body, 0, state, true);
    }
    define_symbol_method(
        rt,
        state,
        prototype,
        "maybeBufferSymbol",
        "kMaybeBuffer",
        observer_maybe_buffer_body,
        1,
    ) catch unreachable;
    define_symbol_method(
        rt,
        state,
        prototype,
        "dispatchSymbol",
        "kDispatch",
        observer_dispatch_body,
        0,
    ) catch unreachable;
    define_inspect_method(rt, prototype, state, observer_inspect_body) catch unreachable;
    node_shared.define_tag(rt, prototype, "PerformanceObserver");
    _ = define_accessor(
        rt,
        constructor,
        "supportedEntryTypes",
        supported_entry_types_getter,
        null,
        state,
        false,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the PerformanceObserverEntryList class, with getEntries,
// getEntriesByType and getEntriesByName enumerable on its prototype in node's
// order and its Symbol.toStringTag. Its constructor is illegal; the observer
// delivery makes the instances.
//
pub fn create_entry_list_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const constructor = create_illegal_class(
        rt,
        state,
        "PerformanceObserverEntryList",
        0,
        object_prototype,
        0,
    );
    const prototype = prototype_of(rt, constructor) catch unreachable;
    const methods = [_][]const u8{ "getEntries", "getEntriesByType", "getEntriesByName" };
    const lengths = [_]u32{ 0, 1, 1 };
    for (methods, lengths) |name, length| {
        _ = define_method_named(rt, prototype, name, entry_list_method_body, length, state, true);
    }
    define_inspect_method(rt, prototype, state, entry_list_inspect_body) catch unreachable;
    node_shared.define_tag(rt, prototype, "PerformanceObserverEntryList");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// The supportedEntryTypes getter of PerformanceObserver: the one frozen
// array of the supported entry types, the same at each read, as node gives
// it.
//
pub fn supported_entry_types_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.state_get(rt, state, "supportedEntryTypes");
    assert(value_module.is_object(made));
    assert(try node_shared.array_length(rt, made) == supported_entry_types.len);
    return made;
}

//
// Formats `value` for an inspect method as node formats it: the class name,
// a space, and the value inspected with the options the inspect method was
// given and a depth one less, where a null or undefined depth gives every
// level. A depth below one gives the placeholder node gives, [Object] or
// [Array] where `is_array` is set, after the class name. A depth argument
// below zero gives the object itself, as node's inspect methods give it
// where util.inspect has gone deeper than its depth. Reading the depth of
// undefined or null options throws, as node's inspect methods throw.
//
pub fn format_inspect(
    rt: *Runtime,
    call: *const NativeCall,
    name: []const u8,
    value: Value,
    is_array: bool,
) Thrown!Value {
    assert(name.len > 0);
    const given_depth = argument(call, 0);
    if (value_module.is_number(given_depth)) {
        if (value_module.to_number_unchecked(given_depth) < 0) {
            return call.this;
        }
    }
    const options = argument(call, 1);
    const depth = try node_shared.property(rt, options, "depth");
    var shown_depth = null_value;
    if (depth != undefined_value) {
        if (depth != null_value) {
            const number = try conversions.to_number(rt, depth);
            if (number < 1) {
                var placeholder: []const u8 = " [Object]";
                if (is_array) {
                    placeholder = " [Array]";
                }
                const joined = try string.concat(rt, text(rt, name), text(rt, placeholder));
                assert(value_module.is_string(joined));
                return joined;
            }
            shown_depth = number_value(number - 1);
        }
    }
    const copied = object.create_plain_object(rt);
    const object_global = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(rt, object_global, "assign", &.{ copied, options });
    node_shared.define_data(rt, copied, "depth", shown_depth, attribute.default_data);
    const gpa = runtime_state.system_allocator(rt);
    var shown: inspect_module.Text = .empty;
    defer shown.deinit(gpa);
    inspect_module.append_bytes(rt, &shown, name);
    inspect_module.append_bytes(rt, &shown, " ");
    try inspect_module.inspect_with_options(rt, &shown, value, copied);
    const made = string.string_from_wtf8(rt, shown.items);
    assert(value_module.is_string(made));
    return made;
}

//
// Returns the constructor name of `instance` for its inspect text, as node
// names the class an entry was made by, or `fallback` where the constructor
// holds no string name.
//
pub fn inspect_name(rt: *Runtime, instance: Value, fallback: []const u8) Thrown![]const u8 {
    assert(fallback.len > 0);
    const constructor = try node_shared.property(rt, instance, "constructor");
    if (object.is_callable(constructor)) {
        const name = try node_shared.property(rt, constructor, "name");
        if (value_module.is_string(name)) {
            const bytes = name_bytes(rt, name);
            if (bytes.len > 0) {
                return bytes;
            }
        }
    }
    return fallback;
}

//
// The inspect method of an entry: the entry class name and an object of its
// fields inspected, as node gives it. A mark, measure and function entry
// hold their detail, a resource entry the fields its toJSON gives, and the
// node timing the fields its toJSON gives.
//
pub fn entry_inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = held_state(rt, state, "entriesState", call.this, "PerformanceEntry") catch {
        const made = object.create_plain_object(rt);
        return format_inspect(rt, call, "PerformanceEntry", made, false);
    };
    const kind = try field(rt, held, "kind");
    const made = object.create_plain_object(rt);
    if (string.equals_latin1(rt, kind, "resource")) {
        const fields = [_][]const u8{
            "name", "entryType", "startTime", "duration", "initiatorType",
            "nextHopProtocol", "workerStart", "redirectStart", "redirectEnd",
            "fetchStart", "domainLookupStart", "domainLookupEnd", "connectStart",
            "connectEnd", "secureConnectionStart", "requestStart",
            "finalResponseHeadersStart", "firstInterimResponseStart",
            "responseStart", "responseEnd", "transferSize", "encodedBodySize",
            "decodedBodySize", "deliveryType", "responseStatus",
            "renderBlockingStatus", "contentType", "contentEncoding",
        };
        for (fields) |name| {
            const value = try node_shared.property(rt, call.this, name);
            node_shared.define_data(rt, made, name, value, attribute.default_data);
        }
    } else if (string.equals_latin1(rt, kind, "node")) {
        const fields = [_][]const u8{
            "name", "entryType", "startTime", "duration", "nodeStart", "v8Start",
            "bootstrapComplete", "environment", "loopStart", "loopExit", "idleTime",
        };
        for (fields) |name| {
            const value = try node_shared.property(rt, call.this, name);
            node_shared.define_data(rt, made, name, value, attribute.default_data);
        }
    } else {
        const fields = [_][]const u8{ "name", "entryType", "startTime", "duration" };
        for (fields) |name| {
            const value = try node_shared.property(rt, call.this, name);
            node_shared.define_data(rt, made, name, value, attribute.default_data);
        }
        if (string.equals_latin1(rt, kind, "mark")) {
            try define_entry_detail(rt, made, held);
        }
        if (string.equals_latin1(rt, kind, "measure")) {
            try define_entry_detail(rt, made, held);
        }
        if (string.equals_latin1(rt, kind, "function")) {
            try define_entry_detail(rt, made, held);
        }
    }
    const name = try inspect_name(rt, call.this, "PerformanceEntry");
    return format_inspect(rt, call, name, made, false);
}

//
// The inspect method of an observer: the PerformanceObserver name and an
// object of whether it is connected, whether a delivery is pending, the
// entry types it observes and its queued records, inspected as node gives
// them.
//
pub fn observer_inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try held_state(rt, state, "observersState", call.this, "PerformanceObserver");
    const made = object.create_plain_object(rt);
    const connected = try array_holds_value(
        rt,
        try node_shared.state_get(rt, state, "observerList"),
        call.this,
    );
    node_shared.define_data(
        rt,
        made,
        "connected",
        boolean_value(connected),
        attribute.default_data,
    );
    const pending = try array_holds_value(
        rt,
        try node_shared.state_get(rt, state, "pendingObservers"),
        call.this,
    );
    node_shared.define_data(rt, made, "pending", boolean_value(pending), attribute.default_data);
    const entry_types = try field(rt, held, "entryTypes");
    const shown_types = try node_shared.array_copy(rt, entry_types);
    node_shared.define_data(rt, made, "entryTypes", shown_types, attribute.default_data);
    const records = try field(rt, held, "records");
    const shown_records = try node_shared.array_copy(rt, records);
    node_shared.define_data(rt, made, "buffer", shown_records, attribute.default_data);
    return format_inspect(rt, call, "PerformanceObserver", made, false);
}

//
// Returns whether the array `list` holds `value` itself.
//
pub fn array_holds_value(rt: *Runtime, list: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(list));
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const held = try node_shared.array_at(rt, list, index);
        if (held == value) {
            return true;
        }
    }
    assert(index == count);
    return false;
}

//
// The inspect method of an entry list: the PerformanceObserverEntryList name
// and its entries inspected, as node gives them.
//
pub fn entry_list_inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try held_state(
        rt,
        state,
        "listsState",
        call.this,
        "PerformanceObserverEntryList",
    );
    const records = try field(rt, held, "records");
    const entries = try node_shared.array_copy(rt, records);
    return format_inspect(rt, call, "PerformanceObserverEntryList", entries, true);
}

//
// Makes an entry instance of the class `class_name` names in the shared state,
// holding `held` as its state in the entries WeakMap. The held state carries
// name, entryType, startTime and duration, and detail or the resource fields
// where the class has them.
//
pub fn create_entry(
    rt: *Runtime,
    state: Value,
    class_name: []const u8,
    held: Value,
) Thrown!Value {
    assert(class_name.len > 0);
    assert(value_module.is_object(held));
    const constructor = try node_shared.state_get(rt, state, class_name);
    const prototype = try prototype_of(rt, constructor);
    const instance = object.create_object(rt, prototype);
    assert(value_module.is_object(instance));
    try define_entry_symbols(rt, state, instance, held);
    return register_state(rt, state, "entriesState", instance, held);
}

//
// Makes the held state of an entry: its name, entry type, start time and
// duration, and its detail, which is null where the entry has none.
//
pub fn make_entry_state(
    rt: *Runtime,
    name: Value,
    entry_type: []const u8,
    start_time: f64,
    duration: f64,
    detail: Value,
) Value {
    assert(name != value_module.empty_value);
    assert(entry_type.len > 0);
    const held = node_shared.make_state(rt);
    set_field(rt, held, "kind", text(rt, entry_type));
    set_field(rt, held, "name", name);
    set_field(rt, held, "entryType", text(rt, entry_type));
    set_field(rt, held, "startTime", number_value(start_time));
    set_field(rt, held, "duration", number_value(duration));
    set_field(rt, held, "detail", detail);
    assert(value_module.is_object(held));
    return held;
}

//
// A getter of an entry field, named in its second slot with the class whose
// prototype holds it in its third slot. The PerformanceEntry getters read
// the entry fields every entry holds, with a resource entry's startTime and
// duration undefined there and the node timing's duration undefined there,
// as node's internal fields give them. The detail getter belongs to the
// mark and measure classes, and the resource getters compute their values
// from the timing information the entry holds. Where `this` does not hold
// the field, ERR_INVALID_THIS names the class the getter belongs to.
//
pub fn entry_field_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = slot_name(rt, call);
    assert(name.len > 0);
    const class_value = define.slots_of(call.callee)[2];
    var class_name: []const u8 = "PerformanceEntry";
    if (value_module.is_string(class_value)) {
        class_name = name_bytes(rt, class_value);
    }
    const held = held_state(rt, state, "entriesState", call.this, class_name) catch |err| {
        return err;
    };
    const kind = try field(rt, held, "kind");
    if (std.mem.eql(u8, class_name, "PerformanceResourceTiming")) {
        if (!string.equals_latin1(rt, kind, "resource")) {
            return node_errors.throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, class_name)});
        }
        return resource_field(rt, held, name);
    }
    if (std.mem.eql(u8, name, "detail")) {
        if (!string.equals_latin1(rt, kind, "mark")) {
            if (!string.equals_latin1(rt, kind, "measure")) {
                if (!string.equals_latin1(rt, kind, "function")) {
                    return node_errors.throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, class_name)});
                }
            }
        }
        return field(rt, held, "detail");
    }
    if (string.equals_latin1(rt, kind, "resource")) {
        if (std.mem.eql(u8, name, "startTime")) {
            return undefined_value;
        }
        if (std.mem.eql(u8, name, "duration")) {
            return undefined_value;
        }
    }
    if (string.equals_latin1(rt, kind, "node")) {
        if (std.mem.eql(u8, name, "duration")) {
            return undefined_value;
        }
    }
    const value = try field(rt, held, name);
    assert(value != value_module.empty_value);
    return value;
}

//
// Returns a resource timing field computed from the timing information,
// body information, cache mode, response status and delivery type the entry
// holds, as node's getters compute them. The name is the requested URL and
// the initiator type as they were given.
//
pub fn resource_field(rt: *Runtime, held: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(held));
    if (std.mem.eql(u8, name, "name")) {
        return field(rt, held, "name");
    }
    if (std.mem.eql(u8, name, "initiatorType")) {
        return field(rt, held, "initiatorType");
    }
    if (std.mem.eql(u8, name, "deliveryType")) {
        return field(rt, held, "deliveryType");
    }
    if (std.mem.eql(u8, name, "responseStatus")) {
        return field(rt, held, "responseStatus");
    }
    if (std.mem.eql(u8, name, "contentType")) {
        return body_field(rt, held, "contentType");
    }
    if (std.mem.eql(u8, name, "contentEncoding")) {
        return body_field(rt, held, "contentEncoding");
    }
    const timing = try field(rt, held, "timingInfo");
    if (std.mem.eql(u8, name, "startTime")) {
        return node_shared.property(rt, timing, "startTime");
    }
    if (std.mem.eql(u8, name, "duration")) {
        const end = try node_shared.property(rt, timing, "endTime");
        const start = try node_shared.property(rt, timing, "startTime");
        const end_number = try conversions.to_number(rt, end);
        const start_number = try conversions.to_number(rt, start);
        return number_value(end_number - start_number);
    }
    if (std.mem.eql(u8, name, "workerStart")) {
        return node_shared.property(rt, timing, "finalServiceWorkerStartTime");
    }
    if (std.mem.eql(u8, name, "redirectStart")) {
        return node_shared.property(rt, timing, "redirectStartTime");
    }
    if (std.mem.eql(u8, name, "redirectEnd")) {
        return node_shared.property(rt, timing, "redirectEndTime");
    }
    if (std.mem.eql(u8, name, "fetchStart")) {
        return node_shared.property(rt, timing, "postRedirectStartTime");
    }
    if (std.mem.eql(u8, name, "requestStart")) {
        return node_shared.property(rt, timing, "finalNetworkRequestStartTime");
    }
    if (std.mem.eql(u8, name, "finalResponseHeadersStart")) {
        return node_shared.property(rt, timing, "finalNetworkResponseStartTime");
    }
    if (std.mem.eql(u8, name, "firstInterimResponseStart")) {
        const value = try node_shared.property(
            rt,
            timing,
            "firstInterimNetworkResponseStartTime",
        );
        if (value == null_value) {
            return number_value(0);
        }
        if (value == undefined_value) {
            return number_value(0);
        }
        return value;
    }
    if (std.mem.eql(u8, name, "responseStart")) {
        const first = try node_shared.property(
            rt,
            timing,
            "firstInterimNetworkResponseStartTime",
        );
        if (conversions.to_boolean(first)) {
            return first;
        }
        return node_shared.property(rt, timing, "finalNetworkResponseStartTime");
    }
    if (std.mem.eql(u8, name, "responseEnd")) {
        return node_shared.property(rt, timing, "endTime");
    }
    if (std.mem.eql(u8, name, "encodedBodySize")) {
        return node_shared.property(rt, timing, "encodedBodySize");
    }
    if (std.mem.eql(u8, name, "decodedBodySize")) {
        return node_shared.property(rt, timing, "decodedBodySize");
    }
    if (std.mem.eql(u8, name, "transferSize")) {
        const cache_mode = try field(rt, held, "cacheMode");
        if (value_module.is_string(cache_mode)) {
            if (string.equals_latin1(rt, cache_mode, "local")) {
                return number_value(0);
            }
            if (string.equals_latin1(rt, cache_mode, "validated")) {
                return number_value(300);
            }
        }
        const encoded = try node_shared.property(rt, timing, "encodedBodySize");
        const encoded_number = try conversions.to_number(rt, encoded);
        return number_value(encoded_number + 300);
    }
    if (std.mem.eql(u8, name, "renderBlockingStatus")) {
        const blocking = try node_shared.property(rt, timing, "renderBlocking");
        if (blocking == boolean_value(true)) {
            return text(rt, "blocking");
        }
        return text(rt, "non-blocking");
    }
    const connection = try node_shared.property(rt, timing, "finalConnectionTimingInfo");
    if (connection == null_value) {
        return undefined_value;
    }
    if (connection == undefined_value) {
        return undefined_value;
    }
    if (std.mem.eql(u8, name, "domainLookupStart")) {
        return node_shared.property(rt, connection, "domainLookupStartTime");
    }
    if (std.mem.eql(u8, name, "domainLookupEnd")) {
        return node_shared.property(rt, connection, "domainLookupEndTime");
    }
    if (std.mem.eql(u8, name, "connectStart")) {
        return node_shared.property(rt, connection, "connectionStartTime");
    }
    if (std.mem.eql(u8, name, "connectEnd")) {
        return node_shared.property(rt, connection, "connectionEndTime");
    }
    if (std.mem.eql(u8, name, "secureConnectionStart")) {
        return node_shared.property(rt, connection, "secureConnectionStartTime");
    }
    if (std.mem.eql(u8, name, "nextHopProtocol")) {
        return node_shared.property(rt, connection, "ALPNNegotiatedProtocol");
    }
    return errors.throw_type_error(rt, "The resource timing field has no implementation.");
}

//
// Returns a body information field of a resource entry, or an empty string
// where the body information or the field is not there, as node's getters
// give them.
//
pub fn body_field(rt: *Runtime, held: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const body = try field(rt, held, "bodyInfo");
    if (body == null_value) {
        return text(rt, "");
    }
    if (body == undefined_value) {
        return text(rt, "");
    }
    const value = try node_shared.property(rt, body, name);
    if (value == null_value) {
        return text(rt, "");
    }
    if (value == undefined_value) {
        return text(rt, "");
    }
    assert(value != value_module.empty_value);
    return value;
}

//
// The toJSON method of an entry, with the class whose prototype holds it in
// its third slot. The PerformanceEntry toJSON gives the internal name,
// entryType, startTime and duration. A mark or measure toJSON reads name,
// entryType, startTime and duration from the entry and gives its detail. A
// resource toJSON reads those and the resource fields from the entry, with
// the initiator type it holds, checking the entry is a resource entry first.
//
pub fn entry_to_json_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const class_value = define.slots_of(call.callee)[2];
    var class_name: []const u8 = "PerformanceEntry";
    if (value_module.is_string(class_value)) {
        class_name = name_bytes(rt, class_value);
    }
    assert(class_name.len > 0);
    const held = try held_state(rt, state, "entriesState", call.this, class_name);
    const kind = try field(rt, held, "kind");
    const made = object.create_plain_object(rt);
    if (std.mem.eql(u8, class_name, "PerformanceEntry")) {
        const fields = [_][]const u8{ "name", "entryType", "startTime", "duration" };
        for (fields) |name| {
            var value = try field(rt, held, name);
            if (string.equals_latin1(rt, kind, "resource")) {
                if (std.mem.eql(u8, name, "startTime")) {
                    value = undefined_value;
                }
                if (std.mem.eql(u8, name, "duration")) {
                    value = undefined_value;
                }
            }
            if (string.equals_latin1(rt, kind, "node")) {
                if (std.mem.eql(u8, name, "duration")) {
                    value = undefined_value;
                }
            }
            node_shared.define_data(rt, made, name, value, attribute.default_data);
        }
        assert(value_module.is_object(made));
        return made;
    }
    if (std.mem.eql(u8, class_name, "PerformanceResourceTiming")) {
        if (!string.equals_latin1(rt, kind, "resource")) {
            return node_errors.throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, class_name)});
        }
        const fields = [_][]const u8{ "name", "entryType", "startTime", "duration" };
        for (fields) |name| {
            const value = try node_shared.property(rt, call.this, name);
            node_shared.define_data(rt, made, name, value, attribute.default_data);
        }
        const json_fields = [_][]const u8{
            "initiatorType", "nextHopProtocol", "workerStart", "redirectStart",
            "redirectEnd", "fetchStart", "domainLookupStart", "domainLookupEnd",
            "connectStart", "connectEnd", "secureConnectionStart", "requestStart",
            "finalResponseHeadersStart", "firstInterimResponseStart", "responseStart",
            "responseEnd", "transferSize", "encodedBodySize", "decodedBodySize",
            "deliveryType", "responseStatus", "renderBlockingStatus", "contentType",
            "contentEncoding",
        };
        for (json_fields) |name| {
            var value = try node_shared.property(rt, call.this, name);
            if (std.mem.eql(u8, name, "initiatorType")) {
                value = try field(rt, held, "initiatorType");
            }
            node_shared.define_data(rt, made, name, value, attribute.default_data);
        }
        assert(value_module.is_object(made));
        return made;
    }
    if (!string.equals_latin1(rt, kind, "mark")) {
        if (!string.equals_latin1(rt, kind, "measure")) {
            if (!string.equals_latin1(rt, kind, "function")) {
                return node_errors.throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, class_name)});
            }
        }
    }
    const fields = [_][]const u8{ "name", "entryType", "startTime", "duration" };
    for (fields) |name| {
        const value = try node_shared.property(rt, call.this, name);
        node_shared.define_data(rt, made, name, value, attribute.default_data);
    }
    try define_entry_detail(rt, made, held);
    assert(value_module.is_object(made));
    return made;
}

//
// The toJSON method of the node timing: name, entryType, startTime,
// duration, nodeStart, v8Start, bootstrapComplete, environment, loopStart,
// loopExit and idleTime, read from the object it is called on, as node's
// gives them with no check of the object.
//
pub fn node_timing_to_json_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = node_shared.state_of(call);
    assert(call.this != value_module.empty_value);
    const made = object.create_plain_object(rt);
    const fields = [_][]const u8{
        "name", "entryType", "startTime", "duration", "nodeStart", "v8Start",
        "bootstrapComplete", "environment", "loopStart", "loopExit", "idleTime",
    };
    for (fields) |name| {
        const value = try node_shared.property(rt, call.this, name);
        node_shared.define_data(rt, made, name, value, attribute.default_data);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Defines the detail of a mark or measure on its toJSON object.
//
pub fn define_entry_detail(rt: *Runtime, made: Value, held: Value) Thrown!void {
    assert(value_module.is_object(made));
    assert(value_module.is_object(held));
    const detail = try field(rt, held, "detail");
    node_shared.define_data(rt, made, "detail", detail, attribute.default_data);
    assert(try node_shared.property(rt, made, "detail") == detail);
}

//
// The PerformanceMark constructor: a name, converted to a string as node
// converts it, refusing node's read-only milestone names, and options with
// startTime and detail. The options are checked where they are not null or
// undefined. A null or undefined startTime is now; another startTime below
// zero throws ERR_PERFORMANCE_INVALID_TIMESTAMP and one that is not a number
// throws ERR_INVALID_ARG_TYPE. The mark's time is registered for measure
// before the detail is structured-cloned, with null where no detail is
// given or the detail is null. A subclass instance gets the subclass
// prototype, read from the new target first.
//
pub fn construct_mark(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "PerformanceMark");
    const fallback = try node_shared.state_get(rt, state, "PerformanceMark");
    const fallback_prototype = try prototype_of(rt, fallback);
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback_prototype);
    if (call.arguments.len == 0) {
        return throw_missing_args(rt, state, "name");
    }
    const name_text = try conversions.to_string(rt, argument(call, 0));
    if (is_readonly_mark(rt, name_text)) {
        return throw_readonly_mark(rt, state, name_text);
    }
    const options = argument(call, 1);
    var start_time = now_milliseconds(rt);
    var detail = null_value;
    if (options != null_value) {
        if (options != undefined_value) {
            try validate_options_object(rt, state, options);
            const given_start = try node_shared.property(rt, options, "startTime");
            if (given_start != null_value) {
                if (given_start != undefined_value) {
                    start_time = try validate_timestamp(rt, state, "startTime", given_start);
                }
            }
        }
    }
    const mark_timings = try node_shared.state_get(rt, state, "markTimings");
    const pair = &.{ name_text, number_value(start_time) };
    _ = try node_shared.call_map(rt, mark_timings, "set", pair);
    if (options != null_value) {
        if (options != undefined_value) {
            const given_detail = try node_shared.property(rt, options, "detail");
            if (given_detail != null_value) {
                if (given_detail != undefined_value) {
                    detail = try clone_detail(rt, state, given_detail);
                }
            }
        }
    }
    const held = make_entry_state(rt, name_text, "mark", start_time, 0, detail);
    const instance = object.create_object(rt, prototype);
    assert(value_module.is_object(instance));
    try define_entry_symbols(rt, state, instance, held);
    return register_state(rt, state, "entriesState", instance, held);
}

//
// Throws ERR_INVALID_ARG_TYPE unless `options` is an object, as node's
// validateObject checks an options argument: null, a primitive, a function
// and an array are all refused.
//
pub fn validate_options_object(rt: *Runtime, state: Value, options: Value) Thrown!void {
    assert(value_module.is_object(state));
    try call_validator(rt, "validateObject", &.{ options, text(rt, "options") });
}

//
// Returns whether a mark name is one of node's read-only milestone names,
// which a mark cannot be given and clearMarks cannot clear.
//
pub fn is_readonly_mark(rt: *Runtime, name: Value) bool {
    assert(value_module.is_string(name));
    const names = [_][]const u8{
        "nodeStart", "v8Start", "environment", "loopStart", "loopExit",
        "bootstrapComplete",
    };
    for (names) |other| {
        if (string.equals_latin1(rt, name, other)) {
            return true;
        }
    }
    assert(string.length_of(name) >= 0);
    return false;
}

//
// Throws the ERR_INVALID_ARG_VALUE error for a read-only mark name, as node
// throws it from the PerformanceMark constructor and clearMarks.
//
pub fn throw_readonly_mark(rt: *Runtime, state: Value, name: Value) Thrown {
    assert(value_module.is_string(name));
    assert(value_module.is_object(state));
    return node_errors.throw_code(rt, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "name"), name });
}

//
// Returns the timestamp `value` holds for argument `name`: the number itself,
// throwing ERR_INVALID_ARG_TYPE where it is not a number and
// ERR_PERFORMANCE_INVALID_TIMESTAMP where it is below zero. NaN passes, as
// node lets it through.
//
pub fn validate_timestamp(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!f64 {
    assert(name.len > 0);
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, name, "number", value);
    }
    const number = value_module.to_number_unchecked(value);
    if (number < 0) {
        return node_errors.throw_code(rt, "ERR_PERFORMANCE_INVALID_TIMESTAMP", &.{value});
    }
    assert(number >= 0 or std.math.isNan(number));
    return number;
}

//
// Returns the text of a number followed by `suffix`, as an error message
// naming the number holds it, converting the number as a template
// substitution does.
//
pub fn join_text_number(rt: *Runtime, number: f64, suffix: []const u8) Thrown!Value {
    assert(suffix.len > 0);
    const number_text = try conversions.to_string(rt, number_value(number));
    const made = try string.concat(rt, number_text, text(rt, suffix));
    assert(value_module.is_string(made));
    return made;
}

//
// Returns a structured clone of a mark or measure detail, made with the
// structuredClone function of the clone globals module, which throws a
// DataCloneError for a value it cannot copy, as node does.
//
pub fn clone_detail(rt: *Runtime, state: Value, detail: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const clone = try node_shared.state_get(rt, state, "structuredClone");
    assert(object.is_callable(clone));
    const made = try function.call(rt, clone, undefined_value, &.{detail});
    assert(made != value_module.empty_value);
    return made;
}

//
// Makes the one performance object: an EventTarget with the Performance
// prototype, made by constructing EventTarget with Performance as new.target
// so its listeners work as node's do, holding its state in the performance
// WeakMap. The state holds the onresourcetimingbufferfull handler, null at
// first, and whether a buffer full delivery is already scheduled.
//
pub fn create_performance(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const event_target = try node_shared.state_get(rt, state, "EventTarget");
    const performance_class = try node_shared.state_get(rt, state, "Performance");
    const instance = try function.construct(rt, event_target, &.{}, performance_class);
    assert(value_module.is_object(instance));
    const held = node_shared.make_state(rt);
    set_field(rt, held, "onresourcetimingbufferfull", null_value);
    set_field(rt, held, "bufferFullScheduled", boolean_value(false));
    return register_state(rt, state, "performanceState", instance, held);
}

//
// Makes the node timing object of Performance.prototype.nodeTiming: a
// PerformanceNodeTiming entry named node, with name, entryType and startTime
// as own enumerable data properties that are not writable, then duration,
// nodeStart, v8Start, environment, loopStart, loopExit, bootstrapComplete,
// idleTime and uvMetricsInfo as own enumerable getters, and
// uvMetricsInfoBigInt as a getter that is not enumerable, in node's order
// with node's getter names. The held milestones are the runtime start and
// the moment the module evaluated; loopStart, loopExit and idleTime read
// the runtime milestones the event loop records, -1 for a loop time the
// program has not reached. The uv metrics give zero counters.
//
pub fn create_node_timing(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const elapsed_value = try node_shared.state_get(rt, state, "milestoneElapsed");
    const elapsed = value_module.to_number_unchecked(elapsed_value);
    const held = make_entry_state(rt, text(rt, "node"), "node", 0, elapsed, null_value);
    set_field(rt, held, "nodeStart", number_value(0));
    set_field(rt, held, "v8Start", number_value(0));
    set_field(rt, held, "environment", number_value(elapsed));
    set_field(rt, held, "bootstrapComplete", number_value(elapsed));
    set_field(rt, held, "loopStart", number_value(-1));
    set_field(rt, held, "loopExit", number_value(-1));
    set_field(rt, held, "idleTime", number_value(0));
    const instance = try create_entry(rt, state, "PerformanceNodeTiming", held);
    const enumerable = attribute.enumerable | attribute.configurable;
    node_shared.define_data(rt, instance, "name", text(rt, "node"), enumerable);
    node_shared.define_data(rt, instance, "entryType", text(rt, "node"), enumerable);
    node_shared.define_data(rt, instance, "startTime", number_value(0), enumerable);
    const getters = [_][]const u8{
        "duration", "nodeStart", "v8Start", "environment", "loopStart",
        "loopExit", "bootstrapComplete", "idleTime", "uvMetricsInfo",
    };
    const getter_names = [_][]const u8{
        "now", "get", "get", "get", "get", "get", "get", "loopIdleTime", "get",
    };
    for (getters, getter_names) |name, getter_name| {
        const getter = define_accessor(rt, instance, name, node_timing_getter, null, state, true);
        node_shared.define_data(
            rt,
            getter,
            "name",
            text(rt, getter_name),
            attribute.configurable,
        );
    }
    const bigint_getter = define_accessor(
        rt,
        instance,
        "uvMetricsInfoBigInt",
        node_timing_getter,
        null,
        state,
        false,
    );
    node_shared.define_data(rt, bigint_getter, "name", text(rt, "get"), attribute.configurable);
    assert(value_module.is_object(instance));
    return instance;
}

//
// A getter of a node timing field, named in its second slot: duration is the
// milliseconds since the runtime started, loopStart and loopExit are the
// runtime milestones the event loop records, -1 before the loop reaches
// them, idleTime is the milliseconds the loop has waited, environment and
// bootstrapComplete are the runtime milestones where they are recorded and
// the stored milestone otherwise, the uv metrics give a new object of loop
// counters at each read, with bigint values for uvMetricsInfoBigInt, and
// every other field is the stored milestone.
//
pub fn node_timing_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = slot_name(rt, call);
    assert(name.len > 0);
    const held = try held_state(rt, state, "entriesState", call.this, "PerformanceNodeTiming");
    if (std.mem.eql(u8, name, "duration")) {
        return number_value(now_milliseconds(rt));
    }
    if (std.mem.eql(u8, name, "uvMetricsInfo")) {
        return make_uv_metrics(rt, false);
    }
    if (std.mem.eql(u8, name, "uvMetricsInfoBigInt")) {
        return make_uv_metrics(rt, true);
    }
    if (std.mem.eql(u8, name, "loopStart")) {
        if (rt.milestones.loop_start != 0) {
            return number_value(milestone_milliseconds(rt, rt.milestones.loop_start));
        }
    }
    if (std.mem.eql(u8, name, "loopExit")) {
        if (rt.milestones.loop_exit != 0) {
            return number_value(milestone_milliseconds(rt, rt.milestones.loop_exit));
        }
    }
    if (std.mem.eql(u8, name, "idleTime")) {
        return number_value(loop_idle_milliseconds(rt));
    }
    if (std.mem.eql(u8, name, "environment")) {
        if (rt.milestones.environment != 0) {
            return number_value(milestone_milliseconds(rt, rt.milestones.environment));
        }
    }
    if (std.mem.eql(u8, name, "bootstrapComplete")) {
        if (rt.milestones.bootstrap_complete != 0) {
            const at = milestone_milliseconds(rt, rt.milestones.bootstrap_complete);
            return number_value(at);
        }
    }
    const value = try field(rt, held, name);
    assert(value_module.is_number(value));
    return value;
}

//
// Makes the uvMetricsInfo object: loopCount, events and eventsWaiting, each
// zero, as numbers or as bigints where `bigint_values` is set, because jsn's
// event loop keeps no such counters.
//
pub fn make_uv_metrics(rt: *Runtime, bigint_values: bool) Value {
    const made = object.create_plain_object(rt);
    const names = [_][]const u8{ "loopCount", "events", "eventsWaiting" };
    for (names) |name| {
        var value = number_value(0);
        if (bigint_values) {
            value = bigint.from_integer(rt, 0);
        }
        node_shared.define_data(rt, made, name, value, attribute.default_data);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Defines the performance global as node defines it: an enumerable,
// configurable accessor on the global object whose getter gives the current
// performance value and whose setter replaces it, so assigning to
// globalThis.performance changes what later reads give. The current value is
// kept in the shared state.
//
pub fn define_performance_global(rt: *Runtime, state: Value, performance: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(performance));
    node_shared.state_set(rt, state, "globalPerformance", performance);
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    _ = define_accessor(
        rt,
        global,
        "performance",
        performance_global_getter,
        performance_global_setter,
        state,
        true,
    );
}

//
// The getter of the performance global: the current performance value.
//
pub fn performance_global_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = try node_shared.state_get(rt, state, "globalPerformance");
    assert(value != value_module.empty_value);
    return value;
}

//
// The setter of the performance global: stores the assigned value as the
// current performance value and returns undefined.
//
pub fn performance_global_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    assert(value != value_module.empty_value);
    node_shared.state_set(rt, state, "globalPerformance", value);
    return undefined_value;
}

//
// The timeOrigin getter of Performance.prototype: the time origin kept in the
// shared state, throwing ERR_INVALID_THIS where `this` is not the performance
// object.
//
pub fn time_origin_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try held_state(rt, state, "performanceState", call.this, "Performance");
    const value = try node_shared.state_get(rt, state, "timeOrigin");
    assert(value_module.is_number(value));
    return value;
}

//
// The onresourcetimingbufferfull getter: the handler kept in the performance
// object's state, null where none is set, throwing ERR_INVALID_THIS for
// EventTarget where `this` is not the performance object, as node's event
// handler getter checks the EventTarget brand.
//
pub fn resource_buffer_full_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = held_state(rt, state, "performanceState", call.this, "EventTarget") catch |err| {
        return err;
    };
    const value = try field(rt, held, "onresourcetimingbufferfull");
    assert(value != value_module.empty_value);
    return value;
}

//
// The onresourcetimingbufferfull setter: keeps a function or an object as
// the handler and null for anything else, as an event handler setter does,
// taking the old handler out of the listeners and adding the new one, and
// returns undefined.
//
pub fn resource_buffer_full_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = held_state(rt, state, "performanceState", call.this, "EventTarget") catch |err| {
        return err;
    };
    const old = try field(rt, held, "onresourcetimingbufferfull");
    var value = argument(call, 0);
    if (!value_module.is_object(value)) {
        value = null_value;
    }
    set_field(rt, held, "onresourcetimingbufferfull", value);
    if (old != null_value) {
        _ = node_shared.call_method(
            rt,
            call.this,
            "removeEventListener",
            &.{ text(rt, "resourcetimingbufferfull"), old },
        ) catch {
            rt.pending_exception = undefined_value;
        };
    }
    if (value != null_value) {
        _ = node_shared.call_method(
            rt,
            call.this,
            "addEventListener",
            &.{ text(rt, "resourcetimingbufferfull"), value },
        ) catch {
            rt.pending_exception = undefined_value;
        };
    }
    assert(value_module.is_object(held));
    return undefined_value;
}

//
// A method of Performance.prototype, named in its second slot: now, mark,
// measure, getEntries, getEntriesByName, getEntriesByType, clearMarks,
// clearMeasures, clearResourceTimings, setResourceTimingBufferSize, toJSON
// and markResourceTiming. Every one but markResourceTiming throws
// ERR_INVALID_THIS where `this` is not the performance object, as node's
// class methods check their brand and the plain markResourceTiming function
// does not.
//
pub fn performance_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = slot_name(rt, call);
    assert(name.len > 0);
    if (std.mem.eql(u8, name, "markResourceTiming")) {
        return mark_resource_timing(rt, state, call);
    }
    _ = try held_state(rt, state, "performanceState", call.this, "Performance");
    if (std.mem.eql(u8, name, "now")) {
        return number_value(now_milliseconds(rt));
    }
    if (std.mem.eql(u8, name, "mark")) {
        return performance_mark(rt, state, call);
    }
    if (std.mem.eql(u8, name, "measure")) {
        return performance_measure(rt, state, call);
    }
    if (std.mem.eql(u8, name, "getEntries")) {
        return entries_matching(rt, state, null_value, null_value);
    }
    if (std.mem.eql(u8, name, "getEntriesByName")) {
        return performance_entries_by_name(rt, state, call);
    }
    if (std.mem.eql(u8, name, "getEntriesByType")) {
        return performance_entries_by_type(rt, state, call);
    }
    if (std.mem.eql(u8, name, "clearMarks")) {
        return clear_entries(rt, state, "mark", argument(call, 0));
    }
    if (std.mem.eql(u8, name, "clearMeasures")) {
        return clear_entries(rt, state, "measure", argument(call, 0));
    }
    if (std.mem.eql(u8, name, "clearResourceTimings")) {
        return clear_entries(rt, state, "resource", argument(call, 0));
    }
    if (std.mem.eql(u8, name, "setResourceTimingBufferSize")) {
        return set_resource_buffer_size(rt, state, call);
    }
    if (std.mem.eql(u8, name, "toJSON")) {
        return performance_to_json(rt, state, call.this);
    }
    return errors.throw_type_error(rt, "The performance method has no implementation.");
}

//
// performance.mark(name, options): makes a PerformanceMark as the constructor
// does, tells the observers, adds it to the entry buffer, and returns it. A
// missing name throws ERR_MISSING_ARGS, where a name given as undefined is a
// mark named undefined, as node's arguments check gives it.
//
pub fn performance_mark(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    if (call.arguments.len == 0) {
        return throw_missing_args(rt, state, "name");
    }
    const constructor = try node_shared.state_get(rt, state, "PerformanceMark");
    const made = try function.construct(
        rt,
        constructor,
        &.{ argument(call, 0), argument(call, 1) },
        constructor,
    );
    assert(value_module.is_object(made));
    try add_entry(rt, state, made);
    return made;
}

//
// performance.measure(name, startOrMeasureOptions = kEmptyObject, endMark =
// undefined) of internal/perf/performance.js, with measure of
// internal/perf/usertiming.js: validateString(name, 'name'),
// calculateStartDuration, the detail read from the second argument and
// structured-cloned, then the PerformanceMeasure enqueued for the observers
// and buffered.
//
pub fn performance_measure(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    if (call.arguments.len == 0) {
        return throw_missing_args(rt, state, "name");
    }
    var start_or_options = argument(call, 1);
    if (start_or_options == undefined_value) {
        start_or_options = try node_shared.state_get(rt, state, "kEmptyObject");
    }
    const end_mark = argument(call, 2);
    const name = argument(call, 0);
    try call_validator(rt, "validateString", &.{ name, text(rt, "name") });
    const times = try calculate_start_duration(rt, state, start_or_options, end_mark);
    // let detail = startOrMeasureOptions?.detail;
    var detail = undefined_value;
    if (!value_module.is_nullish(start_or_options)) {
        detail = try object.get_property(rt, try conversions.to_object(rt, start_or_options), define.key_of(rt, "detail"));
    }
    detail = if (!value_module.is_nullish(detail)) try clone_detail(rt, state, detail) else null_value;
    const held = make_entry_state(rt, name, "measure", times.start, times.duration, detail);
    const made = try create_entry(rt, state, "PerformanceMeasure", held);
    try add_entry(rt, state, made);
    assert(value_module.is_object(made));
    return made;
}

//
// The start and duration calculateStartDuration gives.
//
pub const StartDuration = struct {
    //
    // The start time in milliseconds.
    //
    start: f64,

    //
    // The duration in milliseconds.
    //
    duration: f64,
};

//
// calculateStartDuration(startOrMeasureOptions, endMark) of
// internal/perf/usertiming.js.
//
pub fn calculate_start_duration(rt: *Runtime, state: Value, given: Value, end_mark: Value) Thrown!StartDuration {
    // startOrMeasureOptions ??= 0;
    const start_or_options = if (value_module.is_nullish(given)) number_value(0) else given;
    var start = undefined_value;
    var end = undefined_value;
    var duration = undefined_value;
    var options_valid = false;
    if (node_shared.has_object_type(start_or_options) and !object.is_callable(start_or_options)) {
        start = try object.get_property(rt, start_or_options, define.key_of(rt, "start"));
        end = try object.get_property(rt, start_or_options, define.key_of(rt, "end"));
        duration = try object.get_property(rt, start_or_options, define.key_of(rt, "duration"));
        options_valid = start != undefined_value or end != undefined_value;
    }
    if (options_valid) {
        if (end_mark != undefined_value) {
            return node_errors.throw_code(rt, "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS", &.{text(rt, "endMark must not be specified")});
        }
        if (start == undefined_value and end == undefined_value) {
            return node_errors.throw_code(rt, "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS", &.{text(rt, "One of options.start or options.end is required")});
        }
        if (start != undefined_value and end != undefined_value and duration != undefined_value) {
            return node_errors.throw_code(rt, "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS", &.{text(rt, "Must not have options.start, options.end, and options.duration specified")});
        }
    }
    var end_time: Value = undefined;
    if (end_mark != undefined_value) {
        end_time = try get_mark(rt, state, end_mark);
    } else if (options_valid and end != undefined_value) {
        end_time = try get_mark(rt, state, end);
    } else if (options_valid and start != undefined_value and duration != undefined_value) {
        end_time = try operators.add(rt, try get_mark(rt, state, start), try get_mark(rt, state, duration));
    } else {
        end_time = number_value(now_milliseconds(rt));
    }
    var start_time: Value = undefined;
    if (value_module.is_string(start_or_options)) {
        start_time = try get_mark(rt, state, start_or_options);
    } else if (options_valid and start != undefined_value) {
        start_time = try get_mark(rt, state, start);
    } else if (options_valid and duration != undefined_value and end_time != undefined_value) {
        start_time = try operators.numeric(rt, .subtract, end_time, try get_mark(rt, state, duration));
    } else {
        start_time = number_value(0);
    }
    const length = try operators.numeric(rt, .subtract, end_time, start_time);
    return .{
        .start = try conversions.to_number(rt, start_time),
        .duration = value_module.to_number_unchecked(length),
    };
}

//
// getMark(name) of internal/perf/usertiming.js: undefined for undefined, a
// timestamp for a number, a read-only milestone name read from nodeTiming,
// and otherwise the time the mark of that name registered, or the
// SyntaxError DOMException where none has.
//
pub fn get_mark(rt: *Runtime, state: Value, name: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (name == undefined_value) return undefined_value;
    if (value_module.is_number(name)) {
        if (value_module.to_number_unchecked(name) < 0) {
            return node_errors.throw_code(rt, "ERR_PERFORMANCE_INVALID_TIMESTAMP", &.{name});
        }
        return name;
    }
    const name_text = try conversions.to_string(rt, name);
    if (is_readonly_mark(rt, name_text)) {
        const node_timing = try node_shared.state_get(rt, state, "nodeTiming");
        return object.get_property(rt, node_timing, try conversions.to_property_key(rt, name_text));
    }
    const mark_timings = try node_shared.state_get(rt, state, "markTimings");
    const ts = try node_shared.call_map(rt, mark_timings, "get", &.{name_text});
    if (ts == undefined_value) {
        const prefix = text(rt, "The \"");
        const middle = try string.concat(rt, prefix, name_text);
        const suffix = text(rt, "\" performance mark has not been set");
        const message = try string.concat(rt, middle, suffix);
        return throw_dom_exception(rt, state, "SyntaxError", message);
    }
    return ts;
}

//
// Gives an entry to the observers whose entry types include its type, then
// adds it to the entry buffer, except a function entry, which node gives
// only to observers. A resource entry beyond the resource timing buffer
// size goes to the secondary resource buffer and the buffer full delivery
// is scheduled, where the observers still receive it, as node enqueues
// before it buffers.
//
pub fn add_entry(rt: *Runtime, state: Value, entry: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(entry));
    const held = try held_state(rt, state, "entriesState", entry, "PerformanceEntry");
    const entry_type = try field(rt, held, "entryType");
    try notify_observers(rt, state, entry, entry_type);
    if (string.equals_latin1(rt, entry_type, "function")) {
        return;
    }
    if (string.equals_latin1(rt, entry_type, "resource")) {
        // bufferResourceTiming(entry) of internal/perf/observe.js.
        const limit = try node_shared.state_get(rt, state, "resourceBufferSize");
        const count = try count_entries_of_type(rt, state, "resource");
        const performance = try node_shared.state_get(rt, state, "performance");
        const performance_held = try held_state(rt, state, "performanceState", performance, "Performance");
        const pending = try boolean_field(rt, performance_held, "bufferFullScheduled");
        if (!(@as(f64, @floatFromInt(count)) < value_module.to_number_unchecked(limit) and !pending)) {
            try schedule_buffer_full(rt, state);
            const secondary = try node_shared.state_get(rt, state, "secondaryResourceBuffer");
            _ = try node_shared.array_push(rt, secondary, entry);
            return;
        }
    }
    const buffer = try node_shared.state_get(rt, state, "entryBuffer");
    _ = try node_shared.array_push(rt, buffer, entry);
    assert(value_module.is_object(buffer));
}

//
// Returns how many entries of type `entry_type` the entry buffer holds.
//
pub fn count_entries_of_type(rt: *Runtime, state: Value, entry_type: []const u8) Thrown!u64 {
    assert(entry_type.len > 0);
    const buffer = try node_shared.state_get(rt, state, "entryBuffer");
    const count = try node_shared.array_length(rt, buffer);
    var found: u64 = 0;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, buffer, index);
        const held = try held_state(rt, state, "entriesState", entry, "PerformanceEntry");
        const held_type = try field(rt, held, "entryType");
        if (string.equals_latin1(rt, held_type, entry_type)) {
            found += 1;
        }
    }
    assert(found <= count);
    return found;
}

//
// Returns a new array of the entries in the buffer whose name and type match
// `name` and `entry_type`, where null matches every value, sorted by start
// time with the order they were added kept between equal start times, as
// getEntries gives them.
//
pub fn entries_matching(
    rt: *Runtime,
    state: Value,
    name: Value,
    entry_type: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const buffer = try node_shared.state_get(rt, state, "entryBuffer");
    const count = try node_shared.array_length(rt, buffer);
    const made = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, buffer, index);
        if (try entry_matches(rt, state, entry, name, entry_type)) {
            try insert_entry_sorted(rt, state, made, entry);
        }
    }
    assert(try node_shared.array_length(rt, made) <= count);
    return made;
}

//
// Returns whether an entry matches a name and a type, where null matches
// every value and a string matches the entry's field of that name.
//
pub fn entry_matches(
    rt: *Runtime,
    state: Value,
    entry: Value,
    name: Value,
    entry_type: Value,
) Thrown!bool {
    assert(value_module.is_object(entry));
    const held = try held_state(rt, state, "entriesState", entry, "PerformanceEntry");
    if (name != null_value) {
        const entry_name = try field(rt, held, "name");
        if (!value_module.is_string(entry_name)) {
            return false;
        }
        if (!string.equals(rt, entry_name, name)) {
            return false;
        }
    }
    if (entry_type != null_value) {
        const held_type = try field(rt, held, "entryType");
        if (!string.equals(rt, held_type, entry_type)) {
            return false;
        }
    }
    return true;
}

//
// Inserts an entry into a list of entries at the place its startTime sorts
// to, after every entry whose startTime is not greater, so entries with
// equal start times keep the order they were added in. The startTime of
// each entry is read from the entry, as node's sorter reads it, so a
// resource entry whose timing information is null throws here.
//
pub fn insert_entry_sorted(rt: *Runtime, state: Value, list: Value, entry: Value) Thrown!void {
    assert(value_module.is_object(list));
    assert(value_module.is_object(entry));
    _ = state;
    const start_value = try node_shared.property(rt, entry, "startTime");
    const start = try conversions.to_number(rt, start_value);
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const other = try node_shared.array_at(rt, list, index);
        const other_value = try node_shared.property(rt, other, "startTime");
        const other_start = try conversions.to_number(rt, other_value);
        if (other_start > start) {
            break;
        }
    }
    _ = try node_shared.array_push(rt, list, entry);
    var at = count;
    while (at > index) {
        const moved = try node_shared.array_at(rt, list, at - 1);
        try node_shared.array_set(rt, list, at, moved);
        at -= 1;
    }
    try node_shared.array_set(rt, list, index, entry);
    assert(try node_shared.array_length(rt, list) == count + 1);
}

//
// performance.getEntriesByName(name, type): the entries of that name, and of
// that type where a type is given, with the name and type converted to
// strings as node converts them. A missing name throws ERR_MISSING_ARGS,
// where a name given as undefined matches the entries named undefined.
//
pub fn performance_entries_by_name(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (call.arguments.len == 0) {
        return throw_missing_args(rt, state, "name");
    }
    const name = try conversions.to_string(rt, argument(call, 0));
    var entry_type = null_value;
    const given_type = argument(call, 1);
    if (given_type != undefined_value) {
        entry_type = try conversions.to_string(rt, given_type);
    }
    assert(value_module.is_string(name));
    return entries_matching(rt, state, name, entry_type);
}

//
// performance.getEntriesByType(type): the entries of that type, with the
// type converted to a string as node converts it. A missing type throws
// ERR_MISSING_ARGS.
//
pub fn performance_entries_by_type(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (call.arguments.len == 0) {
        return throw_missing_args(rt, state, "type");
    }
    const entry_type = try conversions.to_string(rt, argument(call, 0));
    assert(value_module.is_string(entry_type));
    return entries_matching(rt, state, null_value, entry_type);
}

//
// Removes the entries of type `entry_type` from the buffer, or only those
// named `name` where a name is given and is not undefined, converting the
// name to a string as node converts it, and returns undefined, as
// clearMarks, clearMeasures and clearResourceTimings do. Clearing marks
// also clears their registered times, refusing a read-only milestone name
// with ERR_INVALID_ARG_VALUE and keeping the milestone times where every
// mark is cleared.
//
pub fn clear_entries(
    rt: *Runtime,
    state: Value,
    entry_type: []const u8,
    given_name: Value,
) Thrown!Value {
    assert(entry_type.len > 0);
    var name = undefined_value;
    if (given_name != undefined_value) {
        name = try conversions.to_string(rt, given_name);
    }
    const clearing_marks = std.mem.eql(u8, entry_type, "mark");
    if (clearing_marks) {
        if (name != undefined_value) {
            if (is_readonly_mark(rt, name)) {
                return throw_readonly_mark(rt, state, name);
            }
        }
    }
    const buffer = try node_shared.state_get(rt, state, "entryBuffer");
    const count = try node_shared.array_length(rt, buffer);
    var kept: u64 = 0;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, buffer, index);
        const held = try held_state(rt, state, "entriesState", entry, "PerformanceEntry");
        const held_type = try field(rt, held, "entryType");
        var remove = string.equals_latin1(rt, held_type, entry_type);
        if (remove) {
            if (name != undefined_value) {
                const entry_name = try field(rt, held, "name");
                remove = value_module.is_string(entry_name) and string.equals(rt, entry_name, name);
            }
        }
        if (!remove) {
            try node_shared.array_set(rt, buffer, kept, entry);
            kept += 1;
        }
    }
    try node_shared.set_property(rt, buffer, "length", number_value(@floatFromInt(kept)));
    if (clearing_marks) {
        const mark_timings = try node_shared.state_get(rt, state, "markTimings");
        if (name != undefined_value) {
            _ = try node_shared.call_map(rt, mark_timings, "delete", &.{name});
        } else {
            const keys = try node_shared.call_map(rt, mark_timings, "keys", &.{});
            var steps: u64 = 0;
            while (steps < 100000) : (steps += 1) {
                const next = try node_shared.call_method(rt, keys, "next", &.{});
                const done = try node_shared.property(rt, next, "done");
                if (conversions.to_boolean(done)) {
                    break;
                }
                const key = try node_shared.property(rt, next, "value");
                if (!is_readonly_mark(rt, key)) {
                    _ = try node_shared.call_map(rt, mark_timings, "delete", &.{key});
                }
            }
            assert(steps < 100000);
        }
    }
    assert(kept <= count);
    return undefined_value;
}

//
// performance.setResourceTimingBufferSize(maxSize): sets how many resource
// entries the buffer holds, converting the size as the WebIDL unsigned long
// conversion node uses does, so a fraction truncates, a negative size wraps
// modulo two to the thirty-second, and NaN and the infinities give zero. A
// Symbol or BigInt throws ERR_INVALID_ARG_TYPE naming maxSize, and a missing
// size throws ERR_MISSING_ARGS. Returns undefined.
//
pub fn set_resource_buffer_size(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (call.arguments.len == 0) {
        return throw_missing_args(rt, state, "maxSize");
    }
    const given = argument(call, 0);
    if (value_module.is_symbol(given)) {
        const message = text(rt, "maxSize is a Symbol and cannot be converted to a number.");
        return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_TYPE", message);
    }
    if (value_module.is_bigint(given)) {
        const message = text(rt, "maxSize is a BigInt and cannot be converted to a number.");
        return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_TYPE", message);
    }
    const number = try conversions.to_number(rt, given);
    var size: f64 = 0;
    if (std.math.isFinite(number)) {
        const truncated = @trunc(number);
        size = @mod(truncated, 4294967296.0);
    }
    node_shared.state_set(rt, state, "resourceBufferSize", number_value(size));
    assert(size >= 0);
    assert(size < 4294967296.0);
    return undefined_value;
}

//
// performance.toJSON(): an object of nodeTiming, timeOrigin and
// eventLoopUtilization, read and called on the performance object as node
// reads them, in node's order.
//
pub fn performance_to_json(rt: *Runtime, state: Value, instance: Value) Thrown!Value {
    assert(value_module.is_object(instance));
    _ = state;
    const made = object.create_plain_object(rt);
    const node_timing = try node_shared.property(rt, instance, "nodeTiming");
    node_shared.define_data(rt, made, "nodeTiming", node_timing, attribute.default_data);
    const origin = try node_shared.property(rt, instance, "timeOrigin");
    node_shared.define_data(rt, made, "timeOrigin", origin, attribute.default_data);
    const utilization = try node_shared.call_method(rt, instance, "eventLoopUtilization", &.{});
    node_shared.define_data(rt, made, "eventLoopUtilization", utilization, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// The inspect method of the performance object: the Performance name and an
// object of nodeTiming and timeOrigin inspected, as node gives it.
//
pub fn performance_inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try held_state(rt, state, "performanceState", call.this, "Performance");
    const made = object.create_plain_object(rt);
    const node_timing = try node_shared.property(rt, call.this, "nodeTiming");
    node_shared.define_data(rt, made, "nodeTiming", node_timing, attribute.default_data);
    const origin = try node_shared.property(rt, call.this, "timeOrigin");
    node_shared.define_data(rt, made, "timeOrigin", origin, attribute.default_data);
    return format_inspect(rt, call, "Performance", made, false);
}

//
// The PerformanceObserver constructor: a callback function, which must be a
// function or ERR_INVALID_ARG_TYPE is thrown. The observer holds its
// callback, the set of entry types it observes, whether it observes by
// entryTypes or by type, and its queued records, in the observers WeakMap.
// A subclass instance gets the subclass prototype, read from the new target
// first.
//
pub fn construct_observer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "PerformanceObserver");
    const fallback = try node_shared.state_get(rt, state, "PerformanceObserver");
    const fallback_prototype = try prototype_of(rt, fallback);
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback_prototype);
    const callback = argument(call, 0);
    if (!object.is_callable(callback)) {
        return throw_invalid_arg_type(rt, state, "callback", "function", callback);
    }
    const held = node_shared.make_state(rt);
    set_field(rt, held, "callback", callback);
    set_field(rt, held, "entryTypes", node_shared.make_array(rt));
    set_field(rt, held, "type", null_value);
    set_field(rt, held, "records", node_shared.make_array(rt));
    const instance = object.create_object(rt, prototype);
    assert(value_module.is_object(instance));
    return register_state(rt, state, "observersState", instance, held);
}

//
// A method of PerformanceObserver.prototype, named in its second slot:
// observe, disconnect and takeRecords. Observe checks its options before it
// reads the observer's private state, as node's does; where `this` is not
// an observer, the TypeError node throws for reading a private member is
// thrown, naming the member the method reads first.
//
pub fn observer_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = slot_name(rt, call);
    assert(name.len > 0);
    if (std.mem.eql(u8, name, "observe")) {
        return observer_observe(rt, state, call.this, call);
    }
    const held = try observer_state(rt, state, call.this, name);
    if (std.mem.eql(u8, name, "disconnect")) {
        return observer_disconnect(rt, state, call.this, held);
    }
    if (std.mem.eql(u8, name, "takeRecords")) {
        const records = try field(rt, held, "records");
        set_field(rt, held, "records", node_shared.make_array(rt));
        assert(value_module.is_object(records));
        return records;
    }
    return errors.throw_type_error(rt, "The observer method has no implementation.");
}

//
// The kMaybeBuffer method of an observer: queues `entry` where the observer
// observes its entry type and queues a delivery, as node buffers an entry
// for an observer. Returns undefined.
//
pub fn observer_maybe_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try observer_state(rt, state, call.this, "disconnect");
    const entry = argument(call, 0);
    const entry_type = try node_shared.property(rt, entry, "entryType");
    if (try observer_observes(rt, held, entry_type)) {
        const records = try field(rt, held, "records");
        _ = try node_shared.array_push(rt, records, entry);
        try queue_observer_delivery(rt, state, call.this);
    }
    assert(value_module.is_object(held));
    return undefined_value;
}

//
// The kDispatch method of an observer: calls its callback with an entry list
// of its queued records, sorted by start time, and the observer itself,
// taking the records first, as node dispatches an observer. Returns
// undefined.
//
pub fn observer_dispatch_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try observer_state(rt, state, call.this, "disconnect");
    const records = try field(rt, held, "records");
    set_field(rt, held, "records", node_shared.make_array(rt));
    const list = try create_entry_list(rt, state, records);
    const callback = try field(rt, held, "callback");
    assert(object.is_callable(callback));
    _ = try function.call(rt, callback, call.this, &.{ list, call.this });
    return undefined_value;
}

//
// Returns the held state of an observer, or throws the TypeError node throws
// for a private member read on an object the class did not declare, naming
// the member the method `name` reads first.
//
pub fn observer_state(
    rt: *Runtime,
    state: Value,
    this: Value,
    name: []const u8,
) Thrown!Value {
    assert(name.len > 0);
    if (value_module.is_object(this)) {
        const map = try node_shared.state_get(rt, state, "observersState");
        const held = try node_shared.call_weak_map(rt, map, "get", &.{this});
        if (held != undefined_value) {
            assert(value_module.is_object(held));
            return held;
        }
    }
    var member: []const u8 = "#entryTypes";
    if (std.mem.eql(u8, name, "takeRecords")) {
        member = "#buffer";
    }
    if (std.mem.eql(u8, name, "observe")) {
        member = "#type";
    }
    const message = try string.concat(
        rt,
        text(rt, "Cannot read private member "),
        text(rt, member),
    );
    const full = try string.concat(
        rt,
        message,
        text(rt, " from an object whose class did not declare it"),
    );
    return errors.throw_type_error(rt, latin1_bytes(rt, full));
}

//
// observer.observe(options): observes the entry types options.entryTypes
// lists, or the one type options.type names, with options.buffered giving
// the entries already in the buffer of a single type as well. The options
// are spread first, so only their own enumerable properties count, in their
// own order. Giving neither entryTypes nor type throws ERR_MISSING_ARGS,
// giving both where neither is null or undefined throws
// ERR_INVALID_ARG_VALUE, and changing between the two forms throws the
// InvalidModificationError DOMException, as node does, in node's check
// order. An entryTypes observation replaces the observed types with the
// supported ones it lists; a type observation adds the type where it is
// supported and returns where it is not. The observer joins the observer
// list where it observes a type and disconnects where it observes none.
//
pub fn observer_observe(
    rt: *Runtime,
    state: Value,
    instance: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(state));
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try validate_options_object(rt, state, options);
    const spread = object.create_plain_object(rt);
    const object_constructor = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(rt, object_constructor, "assign", &.{ spread, options });
    const entry_types = try node_shared.property(rt, spread, "entryTypes");
    const entry_type = try node_shared.property(rt, spread, "type");
    const buffered = try node_shared.property(rt, spread, "buffered");
    if (entry_types == undefined_value) {
        if (entry_type == undefined_value) {
            return node_errors.throw_code(rt, "ERR_MISSING_ARGS", &.{ text(rt, "options.entryTypes"), text(rt, "options.type") });
        }
    }
    if (entry_types != null_value) {
        if (entry_types != undefined_value) {
            if (entry_type != null_value) {
                if (entry_type != undefined_value) {
                    const reason = text(
                        rt,
                        "options.entryTypes can not set with options.type together",
                    );
                    return node_errors.throw_code(rt, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "options.entryTypes"), entry_types, reason });
                }
            }
        }
    }
    const held = try observer_state(rt, state, instance, "observe");
    const current_type = try field(rt, held, "type");
    if (current_type != null_value) {
        if (string.equals_latin1(rt, current_type, "multiple")) {
            if (entry_type != undefined_value) {
                return throw_observer_change(rt, state, false);
            }
        }
        if (string.equals_latin1(rt, current_type, "single")) {
            if (entry_types != undefined_value) {
                return throw_observer_change(rt, state, true);
            }
        }
    } else {
        if (entry_types != undefined_value) {
            set_field(rt, held, "type", text(rt, "multiple"));
        }
        if (entry_type != undefined_value) {
            set_field(rt, held, "type", text(rt, "single"));
        }
    }
    const observed_type = try field(rt, held, "type");
    if (string.equals_latin1(rt, observed_type, "multiple")) {
        const types = try validate_entry_types(rt, state, entry_types);
        set_field(rt, held, "entryTypes", types);
    } else {
        if (!is_supported_entry_type(rt, entry_type)) {
            return undefined_value;
        }
        const types = try field(rt, held, "entryTypes");
        if (!try array_holds(rt, types, entry_type)) {
            _ = try node_shared.array_push(rt, types, entry_type);
        }
        if (conversions.to_boolean(buffered)) {
            try queue_buffered_entries(rt, state, instance, held, entry_type);
        }
    }
    const types = try field(rt, held, "entryTypes");
    const count = try node_shared.array_length(rt, types);
    if (count > 0) {
        try join_observer_list(rt, state, instance);
    } else {
        _ = try observer_disconnect(rt, state, instance, held);
    }
    assert(value_module.is_object(held));
    return undefined_value;
}

//
// Returns whether a value is one of the supported entry types.
//
pub fn is_supported_entry_type(rt: *Runtime, value: Value) bool {
    if (!value_module.is_string(value)) {
        return false;
    }
    for (supported_entry_types) |name| {
        if (string.equals_latin1(rt, value, name)) {
            return true;
        }
    }
    assert(value_module.is_string(value));
    return false;
}

//
// Returns whether an array of strings holds a string value.
//
pub fn array_holds(rt: *Runtime, list: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(list));
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, list, index);
        if (value_module.is_string(item)) {
            if (value_module.is_string(value)) {
                if (string.equals(rt, item, value)) {
                    return true;
                }
            }
        }
    }
    assert(index == count);
    return false;
}

//
// Throws the InvalidModificationError DOMException an observer changing
// between entryTypes and type observations throws, naming the form it can
// not change to.
//
pub fn throw_observer_change(rt: *Runtime, state: Value, to_multiple: bool) Thrown {
    assert(value_module.is_object(state));
    var message = text(rt, "PerformanceObserver can not change to single observation");
    if (to_multiple) {
        message = text(rt, "PerformanceObserver can not change to multiple observations");
    }
    assert(value_module.is_string(message));
    return throw_dom_exception(rt, state, "InvalidModificationError", message);
}

//
// Returns the supported entry types an observe call listed, checked as node
// checks them: an array, throwing ERR_INVALID_ARG_TYPE where it is not, of
// which only the supported types are kept, each once, and the rest ignored.
//
pub fn validate_entry_types(rt: *Runtime, state: Value, entry_types: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!object.is_array(entry_types)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "options.entryTypes",
            "string[]",
            entry_types,
        );
    }
    const count = try node_shared.array_length(rt, entry_types);
    const made = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, entry_types, index);
        if (is_supported_entry_type(rt, item)) {
            if (!try array_holds(rt, made, item)) {
                _ = try node_shared.array_push(rt, made, item);
            }
        }
    }
    assert(try node_shared.array_length(rt, made) <= count);
    return made;
}

//
// Adds an observer to the observer list where it is not already in it.
//
pub fn join_observer_list(rt: *Runtime, state: Value, instance: Value) Thrown!void {
    assert(value_module.is_object(instance));
    const list = try node_shared.state_get(rt, state, "observerList");
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const other = try node_shared.array_at(rt, list, index);
        if (other == instance) {
            return;
        }
    }
    _ = try node_shared.array_push(rt, list, instance);
    assert(try node_shared.array_length(rt, list) == count + 1);
}

//
// Queues every entry already in the buffer of the given type, sorted by
// start time, for the buffered form of observe, and queues the delivery.
//
pub fn queue_buffered_entries(
    rt: *Runtime,
    state: Value,
    instance: Value,
    held: Value,
    entry_type: Value,
) Thrown!void {
    assert(value_module.is_object(instance));
    assert(value_module.is_string(entry_type));
    const buffered = try entries_matching(rt, state, null_value, entry_type);
    const records = try field(rt, held, "records");
    const count = try node_shared.array_length(rt, buffered);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, buffered, index);
        _ = try node_shared.array_push(rt, records, entry);
    }
    try queue_observer_delivery(rt, state, instance);
    assert(index == count);
}

//
// observer.disconnect(): takes the observer out of the observer list and
// the pending deliveries, drops its queued records, and clears the types
// it observes and the form of observation, returning undefined, so it can
// observe in either form again, as node's does.
//
pub fn observer_disconnect(
    rt: *Runtime,
    state: Value,
    instance: Value,
    held: Value,
) Thrown!Value {
    assert(value_module.is_object(instance));
    try remove_from_list(rt, state, "observerList", instance);
    try remove_from_list(rt, state, "pendingObservers", instance);
    set_field(rt, held, "records", node_shared.make_array(rt));
    set_field(rt, held, "entryTypes", node_shared.make_array(rt));
    set_field(rt, held, "type", null_value);
    assert(value_module.is_object(held));
    return undefined_value;
}

//
// Takes a value out of a list the shared state holds under `name`.
//
pub fn remove_from_list(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    instance: Value,
) Thrown!void {
    assert(name.len > 0);
    const list = try node_shared.state_get(rt, state, name);
    const count = try node_shared.array_length(rt, list);
    var kept: u64 = 0;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const other = try node_shared.array_at(rt, list, index);
        if (other != instance) {
            try node_shared.array_set(rt, list, kept, other);
            kept += 1;
        }
    }
    try node_shared.set_property(rt, list, "length", number_value(@floatFromInt(kept)));
    assert(kept <= count);
}

//
// Returns whether an observer observes entries of type `entry_type`, one of
// the entry types in its set.
//
pub fn observer_observes(rt: *Runtime, held: Value, entry_type: Value) Thrown!bool {
    assert(value_module.is_object(held));
    assert(value_module.is_string(entry_type));
    const types = try field(rt, held, "entryTypes");
    const observes = try array_holds(rt, types, entry_type);
    assert(value_module.is_object(types));
    return observes;
}

//
// Tells every observer in the observer list about a new entry: an observer
// that observes its type queues it and queues a delivery.
//
pub fn notify_observers(
    rt: *Runtime,
    state: Value,
    entry: Value,
    entry_type: Value,
) Thrown!void {
    assert(value_module.is_object(entry));
    assert(value_module.is_string(entry_type));
    const list = try node_shared.state_get(rt, state, "observerList");
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const instance = try node_shared.array_at(rt, list, index);
        const held = try held_state(rt, state, "observersState", instance, "PerformanceObserver");
        if (try observer_observes(rt, held, entry_type)) {
            const records = try field(rt, held, "records");
            _ = try node_shared.array_push(rt, records, entry);
            try queue_observer_delivery(rt, state, instance);
        }
    }
    assert(index == count);
}

//
// Queues an observer for delivery, where it is not already queued, and
// schedules the one delivery of every queued observer on the next
// immediate, as node delivers observer records after the microtasks.
//
pub fn queue_observer_delivery(rt: *Runtime, state: Value, instance: Value) Thrown!void {
    assert(value_module.is_object(instance));
    const pending = try node_shared.state_get(rt, state, "pendingObservers");
    const count = try node_shared.array_length(rt, pending);
    var index: u64 = 0;
    var queued = false;
    while (index < count) : (index += 1) {
        const other = try node_shared.array_at(rt, pending, index);
        if (other == instance) {
            queued = true;
        }
    }
    if (!queued) {
        _ = try node_shared.array_push(rt, pending, instance);
    }
    const scheduled = try node_shared.state_get(rt, state, "deliveryScheduled");
    if (conversions.to_boolean(scheduled)) {
        return;
    }
    node_shared.state_set(rt, state, "deliveryScheduled", boolean_value(true));
    const deliver = define.create_function(
        rt,
        deliver_observers_body,
        text(rt, "deliverObservers"),
        0,
    );
    define.slots_of(deliver)[0] = state;
    const set_immediate = try node_shared.state_get(rt, state, "setImmediate");
    _ = try function.call(rt, set_immediate, undefined_value, &.{deliver});
    assert(object.is_callable(deliver));
}

//
// Delivers every queued observer's records in the order they queued: calls
// each callback, with the observer as its this value, with a
// PerformanceObserverEntryList of its records, sorted by start time, and
// the observer itself. An observer whose records takeRecords took since it
// queued is still called, with an empty list, as node's dispatch does. The
// records are taken before each call, so entries a callback adds queue for
// a later delivery.
//
pub fn deliver_observers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "deliveryScheduled", boolean_value(false));
    const pending = try node_shared.state_get(rt, state, "pendingObservers");
    const queued = try node_shared.array_copy(rt, pending);
    try node_shared.set_property(rt, pending, "length", number_value(0));
    const count = try node_shared.array_length(rt, queued);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const instance = try node_shared.array_at(rt, queued, index);
        const held = try held_state(rt, state, "observersState", instance, "PerformanceObserver");
        const records = try field(rt, held, "records");
        set_field(rt, held, "records", node_shared.make_array(rt));
        const list = try create_entry_list(rt, state, records);
        const callback = try field(rt, held, "callback");
        assert(object.is_callable(callback));
        _ = try function.call(rt, callback, instance, &.{ list, instance });
    }
    assert(index == count);
    return undefined_value;
}

//
// Makes a PerformanceObserverEntryList holding `records` sorted by start
// time, as the observer delivery gives it.
//
pub fn create_entry_list(rt: *Runtime, state: Value, records: Value) Thrown!Value {
    assert(value_module.is_object(records));
    const sorted = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, records);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, records, index);
        try insert_entry_sorted(rt, state, sorted, entry);
    }
    const constructor = try node_shared.state_get(rt, state, "PerformanceObserverEntryList");
    const prototype = try prototype_of(rt, constructor);
    const instance = object.create_object(rt, prototype);
    const held = node_shared.make_state(rt);
    set_field(rt, held, "records", sorted);
    assert(value_module.is_object(instance));
    try define_symbol_data(rt, state, instance, "bufferSymbol", sorted);
    return register_state(rt, state, "listsState", instance, held);
}

//
// A method of PerformanceObserverEntryList.prototype, named in its second
// slot: getEntries gives a copy of the list's records, getEntriesByType the
// records of a type converted to a string, and getEntriesByName the records
// of a name converted to a string and, where a type is given and is not
// null or undefined, of that type as given. A missing argument throws
// ERR_MISSING_ARGS, by the arguments given.
//
pub fn entry_list_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = slot_name(rt, call);
    assert(name.len > 0);
    const held = try held_state(
        rt,
        state,
        "listsState",
        call.this,
        "PerformanceObserverEntryList",
    );
    const records = try field(rt, held, "records");
    if (std.mem.eql(u8, name, "getEntries")) {
        return node_shared.array_copy(rt, records);
    }
    var entry_name = null_value;
    var entry_type = null_value;
    var check_type = false;
    if (std.mem.eql(u8, name, "getEntriesByType")) {
        if (call.arguments.len == 0) {
            return throw_missing_args(rt, state, "type");
        }
        entry_type = try conversions.to_string(rt, argument(call, 0));
        check_type = true;
    }
    if (std.mem.eql(u8, name, "getEntriesByName")) {
        if (call.arguments.len == 0) {
            return throw_missing_args(rt, state, "name");
        }
        entry_name = try conversions.to_string(rt, argument(call, 0));
        const given_type = argument(call, 1);
        if (given_type != null_value) {
            if (given_type != undefined_value) {
                entry_type = given_type;
                check_type = true;
            }
        }
    }
    const made = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, records);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, records, index);
        var matches = true;
        if (entry_name != null_value) {
            matches = try entry_matches(rt, state, entry, entry_name, null_value);
        }
        if (matches) {
            if (check_type) {
                if (!value_module.is_string(entry_type)) {
                    matches = false;
                } else {
                    matches = try entry_matches(rt, state, entry, null_value, entry_type);
                }
            }
        }
        if (matches) {
            _ = try node_shared.array_push(rt, made, entry);
        }
    }
    assert(try node_shared.array_length(rt, made) <= count);
    return made;
}

//
// Schedules the resourcetimingbufferfull delivery on the next immediate,
// where one is not already scheduled: the event is dispatched on the
// performance object and the onresourcetimingbufferfull handler is called,
// as node does when the resource timing buffer fills.
//
pub fn schedule_buffer_full(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const performance = try node_shared.state_get(rt, state, "performance");
    const held = try held_state(rt, state, "performanceState", performance, "Performance");
    if (try boolean_field(rt, held, "bufferFullScheduled")) {
        return;
    }
    set_field(rt, held, "bufferFullScheduled", boolean_value(true));
    const deliver = define.create_function(
        rt,
        deliver_buffer_full_body,
        text(rt, "deliverBufferFull"),
        0,
    );
    define.slots_of(deliver)[0] = state;
    const set_immediate = try node_shared.state_get(rt, state, "setImmediate");
    _ = try function.call(rt, set_immediate, undefined_value, &.{deliver});
    assert(object.is_callable(deliver));
}

//
// The immediate bufferResourceTiming of internal/perf/observe.js schedules:
// while the secondary buffer holds entries, dispatchBufferFull, then the
// entries the buffer has room for copied into it from the front of the
// secondary buffer, which keeps them, and the secondary buffer emptied once
// a pass copies none, then resourceTimingBufferFullPending cleared.
//
pub fn deliver_buffer_full_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const performance = try node_shared.state_get(rt, state, "performance");
    const held = try held_state(rt, state, "performanceState", performance, "Performance");
    while (try node_shared.array_length(rt, try node_shared.state_get(rt, state, "secondaryResourceBuffer")) > 0) {
        const secondary = try node_shared.state_get(rt, state, "secondaryResourceBuffer");
        const excess_number_before = try node_shared.array_length(rt, secondary);
        try dispatch_buffer_full(rt, state, "resourcetimingbufferfull");
        const limit = value_module.to_number_unchecked(try node_shared.state_get(rt, state, "resourceBufferSize"));
        const buffered: f64 = @floatFromInt(try count_entries_of_type(rt, state, "resource"));
        const waiting: f64 = @floatFromInt(try node_shared.array_length(rt, secondary));
        const numbers_to_preserve = @max(@min(limit - buffered, waiting), 0);
        const excess_number_after = waiting - numbers_to_preserve;
        const buffer = try node_shared.state_get(rt, state, "entryBuffer");
        var index: u64 = 0;
        while (@as(f64, @floatFromInt(index)) < numbers_to_preserve) : (index += 1) {
            _ = try node_shared.array_push(rt, buffer, try node_shared.array_at(rt, secondary, index));
        }
        if (@as(f64, @floatFromInt(excess_number_before)) <= excess_number_after) {
            node_shared.state_set(rt, state, "secondaryResourceBuffer", node_shared.make_array(rt));
        }
    }
    set_field(rt, held, "bufferFullScheduled", boolean_value(false));
    return undefined_value;
}

//
// dispatchBufferFull(type) of internal/perf/performance.js: a trusted Event
// of `event_type` dispatched on the performance object.
//
pub fn dispatch_buffer_full(rt: *Runtime, state: Value, event_type: []const u8) Thrown!void {
    const event_constructor = try node_shared.state_get(rt, state, "Event");
    const init = object.create_plain_object(rt);
    _ = try object.set(rt, init, try node_shared.state_get(rt, state, "kTrustEvent"), boolean_value(true), init);
    const event = try function.construct(rt, event_constructor, &.{ text(rt, event_type), init }, event_constructor);
    const performance = try node_shared.state_get(rt, state, "performance");
    _ = try node_shared.call_method(rt, performance, "dispatchEvent", &.{event});
}

//
// performance.markResourceTiming(timingInfo, requestedUrl, initiatorType,
// global, cacheMode, bodyInfo, responseStatus, deliveryType): makes a
// PerformanceResourceTiming holding the timing information, the requested
// URL, the initiator type, the cache mode, the body information, the
// response status and the delivery type as they were given, gives it to the
// observers, buffers it where the resource buffer has room, and returns it,
// as node does for a fetch. The cache mode must be an empty string or
// 'local', checked first, or the ERR_INTERNAL_ASSERTION node throws for its
// own misuse is thrown.
//
pub fn mark_resource_timing(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    const cache_mode = argument(call, 4);
    var cache_ok = false;
    if (value_module.is_string(cache_mode)) {
        if (string.equals_latin1(rt, cache_mode, "")) {
            cache_ok = true;
        }
        if (string.equals_latin1(rt, cache_mode, "local")) {
            cache_ok = true;
        }
    }
    if (!cache_ok) {
        // assert(cacheMode === '' || cacheMode === 'local', ...) of internal/assert.
        const message = text(rt, "cache must be an empty string or 'local'");
        return node_errors.throw_code(rt, "ERR_INTERNAL_ASSERTION", &.{message});
    }
    var delivery_type = argument(call, 7);
    if (delivery_type == undefined_value) {
        delivery_type = text(rt, "");
    }
    const held = make_entry_state(
        rt,
        argument(call, 1),
        "resource",
        0,
        0,
        null_value,
    );
    set_field(rt, held, "timingInfo", argument(call, 0));
    set_field(rt, held, "initiatorType", argument(call, 2));
    set_field(rt, held, "cacheMode", cache_mode);
    set_field(rt, held, "bodyInfo", argument(call, 5));
    set_field(rt, held, "responseStatus", argument(call, 6));
    set_field(rt, held, "deliveryType", delivery_type);
    const made = try create_entry(rt, state, "PerformanceResourceTiming", held);
    try add_entry(rt, state, made);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the number timingInfo holds under `name`, or NaN where it holds no
// number there, for working out a resource entry's duration and sizes.
//
pub fn timing_number(rt: *Runtime, timing: Value, name: []const u8) Thrown!f64 {
    assert(name.len > 0);
    const value = try node_shared.property(rt, timing, name);
    if (!value_module.is_number(value)) {
        return std.math.nan(f64);
    }
    const number = value_module.to_number_unchecked(value);
    assert(number == number or std.math.isNan(number));
    return number;
}

//
// eventLoopUtilization(utilization1, utilization2), the module function and
// the Performance method: an object of idle, active and utilization
// milliseconds. With two readings it gives the first minus the second, as
// node gives it, with no clamping and NaN where a reading holds no number.
// With one reading, or none, the current reading minus that reading, or
// minus zero, is given. The current reading holds the milliseconds the
// event loop has waited for a timer, a socket or a signal as its idle time
// and the rest of the time since the loop started as its active time, as
// node's reading does, and zero for both before its loop starts.
//
pub fn event_loop_utilization_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try event_loop_utilization_value(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Makes the event loop utilization object for the two readings given, either
// of which may be undefined or null, as node's eventLoopUtilization makes it.
// Before the event loop starts it gives zero idle, active and utilization
// without reading either argument, as node's does. Where the second reading
// is null or undefined, the current reading is the
// first and the given first reading, or zero where it is null or undefined,
// is the second.
//
pub fn event_loop_utilization_value(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const started = try node_shared.state_get(rt, state, "loopStarted");
    var loop_started = conversions.to_boolean(started);
    if (rt.milestones.loop_start != 0) {
        loop_started = true;
    }
    if (!loop_started) {
        const made = object.create_plain_object(rt);
        node_shared.define_data(rt, made, "idle", number_value(0), attribute.default_data);
        node_shared.define_data(rt, made, "active", number_value(0), attribute.default_data);
        node_shared.define_data(
            rt,
            made,
            "utilization",
            number_value(0),
            attribute.default_data,
        );
        assert(value_module.is_object(made));
        return made;
    }
    var two_readings = false;
    if (second != undefined_value) {
        if (second != null_value) {
            two_readings = true;
        }
    }
    var started_at = milestone_milliseconds(rt, rt.milestones.loop_start);
    if (started_at < 0) {
        const node_timing = try node_shared.state_get(rt, state, "nodeTiming");
        const held = try held_state(rt, state, "entriesState", node_timing, "PerformanceNodeTiming");
        started_at = try number_field(rt, held, "loopStart");
    }
    if (started_at < 0) {
        started_at = now_milliseconds(rt);
    }
    const current = current_utilization_reading(rt, started_at);
    var later_idle: f64 = current.idle;
    var later_active: f64 = current.active;
    var earlier_idle: f64 = 0;
    var earlier_active: f64 = 0;
    if (two_readings) {
        later_idle = try utilization_field(rt, first, "idle");
        earlier_idle = try utilization_field(rt, second, "idle");
        later_active = try utilization_field(rt, first, "active");
        earlier_active = try utilization_field(rt, second, "active");
    } else {
        if (first != undefined_value) {
            if (first != null_value) {
                earlier_idle = try utilization_field(rt, first, "idle");
                earlier_active = try utilization_field(rt, first, "active");
            }
        }
    }
    const idle = later_idle - earlier_idle;
    const active = later_active - earlier_active;
    const utilization = active / (idle + active);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "idle", number_value(idle), attribute.default_data);
    node_shared.define_data(rt, made, "active", number_value(active), attribute.default_data);
    node_shared.define_data(
        rt,
        made,
        "utilization",
        number_value(utilization),
        attribute.default_data,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// One event loop utilization reading: its idle and active milliseconds.
//
pub const UtilizationReading = struct {
    //
    // The idle milliseconds.
    //
    idle: f64,

    //
    // The active milliseconds.
    //
    active: f64,
};

//
// Reads one field of an event loop utilization reading: the property `name`
// of `value` converted to a number as node's subtraction converts it, so a
// missing property gives NaN and reading a property of null or undefined
// throws.
//
pub fn utilization_field(rt: *Runtime, value: Value, name: []const u8) Thrown!f64 {
    assert(name.len > 0);
    const held = try node_shared.property(rt, value, name);
    const number = try conversions.to_number(rt, held);
    assert(number == number or std.math.isNan(number));
    return number;
}

//
// Reads an event loop utilization reading from a value: its idle and active
// fields, each converted as utilization_field converts it.
//
pub fn utilization_reading(rt: *Runtime, value: Value) Thrown!UtilizationReading {
    const reading = UtilizationReading{
        .idle = try utilization_field(rt, value, "idle"),
        .active = try utilization_field(rt, value, "active"),
    };
    assert(reading.idle == reading.idle or std.math.isNan(reading.idle));
    assert(reading.active == reading.active or std.math.isNan(reading.active));
    return reading;
}

//
// timerify(fn, options): a function named timerified with the wrapped
// function's name converted to a string, of the wrapped function's length
// as it is, both enumerable and not writable or configurable, which calls
// the function with the same this and arguments, or constructs it where the
// timerified function is constructed, records a function entry of how long
// it took with the arguments as the entry's indexed properties, and gives
// its result. Where options.histogram is given it must be a recordable
// histogram whose record is a function, and the duration in nanoseconds is
// recorded in it as well. A result with a finally method records the entry
// when that finally runs and gives what finally gives; a function that
// throws records no entry.
//
pub fn timerify_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    try call_validator(rt, "validateFunction", &.{ target, text(rt, "fn") });
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = try node_shared.state_get(rt, state, "kEmptyObject");
    }
    try validate_options_object(rt, state, options);
    const histogram = try node_shared.property(rt, options, "histogram");
    if (histogram != undefined_value) {
        const is_histogram = try node_shared.state_get(rt, state, "isHistogram");
        const recordable = conversions.to_boolean(try function.call(rt, is_histogram, undefined_value, &.{histogram}));
        if (!recordable or !object.is_callable(try node_shared.property(rt, histogram, "record"))) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.histogram",
                "RecordableHistogram",
                histogram,
            );
        }
    }
    const target_name = try node_shared.property(rt, target, "name");
    const name_text = try conversions.to_string(rt, target_name);
    const name = try string.concat(rt, text(rt, "timerified "), name_text);
    const target_length = try node_shared.property(rt, target, "length");
    const made = make_plain_function_named(rt, timerified_body, name, 0, state);
    define.slots_of(made)[1] = target;
    define.slots_of(made)[2] = histogram;
    node_shared.define_data(rt, made, "name", name, attribute.enumerable);
    node_shared.define_data(rt, made, "length", target_length, attribute.enumerable);
    assert(object.is_callable(made));
    return made;
}

//
// The body of a timerified function: constructs the wrapped function in its
// second slot where the timerified function is constructed, and otherwise
// calls it, recording the function entry and giving the result. Where the
// result holds a finally method, the entry is recorded by the bound
// completion function finally is called with, and what finally gives is
// given back. A call that throws records no entry.
//
pub fn timerified_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const target = define.slots_of(call.callee)[1];
    const histogram = define.slots_of(call.callee)[2];
    assert(object.is_callable(target));
    const start = now_milliseconds(rt);
    if (call.new_target != undefined_value) {
        const made = try function.construct(rt, target, call.arguments, target);
        try record_function_entry(rt, state, target, start, call.arguments, histogram);
        assert(value_module.is_object(made));
        return made;
    }
    const result = try function.call(rt, target, call.this, call.arguments);
    if (result != null_value) {
        if (result != undefined_value) {
            const finally_method = try node_shared.property(rt, result, "finally");
            if (object.is_callable(finally_method)) {
                const complete = try make_timerified_complete(
                    rt,
                    state,
                    target,
                    start,
                    call.arguments,
                    histogram,
                );
                const made = try function.call(
                    rt,
                    finally_method,
                    result,
                    &.{complete},
                );
                assert(made != value_module.empty_value);
                return made;
            }
        }
    }
    try record_function_entry(rt, state, target, start, call.arguments, histogram);
    assert(result != value_module.empty_value);
    return result;
}

//
// Makes the bound completion function a timerified result's finally method
// is called with, holding the recording state in its second slot, named as
// node's bound processComplete is.
//
pub fn make_timerified_complete(
    rt: *Runtime,
    state: Value,
    target: Value,
    start: f64,
    arguments: []const Value,
    histogram: Value,
) Thrown!Value {
    assert(object.is_callable(target));
    const held = node_shared.make_state(rt);
    set_field(rt, held, "target", target);
    set_field(rt, held, "start", number_value(start));
    const held_arguments = node_shared.make_array(rt);
    for (arguments) |item| {
        _ = try node_shared.array_push(rt, held_arguments, item);
    }
    set_field(rt, held, "arguments", held_arguments);
    set_field(rt, held, "histogram", histogram);
    const made = define.create_function(
        rt,
        timerified_settled_body,
        text(rt, "bound processComplete"),
        0,
    );
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = held;
    assert(object.is_callable(made));
    return made;
}

//
// The bound completion function of a timerified call: records the function
// entry from the state in its second slot and returns undefined, leaving
// the result's own settlement as it was.
//
pub fn timerified_settled_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = define.slots_of(call.callee)[1];
    assert(value_module.is_object(held));
    const target = try field(rt, held, "target");
    const start = try number_field(rt, held, "start");
    const histogram = try field(rt, held, "histogram");
    const held_arguments = try field(rt, held, "arguments");
    const count = try node_shared.array_length(rt, held_arguments);
    var arguments: [64]Value = undefined;
    var index: u64 = 0;
    while (index < count and index < arguments.len) : (index += 1) {
        arguments[index] = try node_shared.array_at(rt, held_arguments, index);
    }
    try record_function_entry(
        rt,
        state,
        target,
        start,
        arguments[0..@intCast(index)],
        histogram,
    );
    assert(value_module.is_object(held));
    return undefined_value;
}

//
// Records a function entry for a timerified call: a PerformanceNodeEntry
// named with the function's name, starting at `start`, lasting until now,
// holding the call's arguments as its detail and as indexed properties, and
// records the duration in nanoseconds in the histogram where one was given.
//
pub fn record_function_entry(
    rt: *Runtime,
    state: Value,
    target: Value,
    start: f64,
    arguments: []const Value,
    histogram: Value,
) Thrown!void {
    assert(object.is_callable(target));
    // processComplete(name, start, args, histogram).
    const duration = now_milliseconds(rt) - start;
    if (histogram != undefined_value) {
        const nanoseconds = @ceil(duration * 1e6);
        _ = try node_shared.call_method(rt, histogram, "record", &.{number_value(nanoseconds)});
    }
    const name = try node_shared.property(rt, target, "name");
    const detail = node_shared.make_array(rt);
    for (arguments) |item| {
        _ = try node_shared.array_push(rt, detail, item);
    }
    const held = make_entry_state(rt, name, "function", start, duration, detail);
    const entry = try create_entry(rt, state, "PerformanceNodeEntry", held);
    for (arguments, 0..) |item, index| {
        try object.set_property(rt, entry, object.index_key(@intCast(index)), item);
    }
    try add_entry(rt, state, entry);
    assert(duration >= 0);
}

//
// Makes a function as a function declaration makes one, constructible with a
// prototype object, named with the string value `name`, holding the shared
// state in its first slot. timerify uses it, where the name is built from the
// wrapped function's name and may hold any characters.
//
pub fn make_plain_function_named(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: Value,
    length: u32,
    state: Value,
) Value {
    assert(value_module.is_string(name));
    assert(value_module.is_object(state));
    const made = function.create_native_function(
        rt,
        define.native_code(body),
        name,
        length,
        .{ .constructor = true },
    );
    const prototype = object.create_plain_object(rt);
    object.define_property_with_attributes(
        rt,
        made,
        runtime_state.name_value(rt, .prototype),
        prototype,
        attribute.writable,
    );
    object.define_builtin_property(
        rt,
        prototype,
        runtime_state.name_value(rt, .constructor),
        made,
    );
    define.slots_of(made)[0] = state;
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Makes the module functions and keeps each in the shared state under its
// export name: monitorEventLoopDelay of internal/perf/event_loop_delay.js,
// eventLoopUtilization and timerify, the same values the Performance
// prototype holds, as node's are, and createHistogram,
// createSlidingWindowHistogram and importHistogram, node:internal/histogram's
// own, as perf_hooks.js takes them from it.
//
pub fn create_module_functions(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const performance_class = try node_shared.state_get(rt, state, "Performance");
    const prototype = try prototype_of(rt, performance_class);
    const utilization = try node_shared.property(rt, prototype, "eventLoopUtilization");
    node_shared.state_set(rt, state, "eventLoopUtilization", utilization);
    const timerify = try node_shared.property(rt, prototype, "timerify");
    node_shared.state_set(rt, state, "timerify", timerify);
    node_shared.state_set(rt, state, "kEnabled", try make_symbol(rt, "kEnabled"));
    const eld = try create_eld_class(rt, state);
    node_shared.state_set(rt, state, "ELDHistogram", eld);
    const monitor = node_shared.make_plain_function(
        rt,
        monitor_event_loop_delay_body,
        "monitorEventLoopDelay",
        0,
        state,
    );
    node_shared.state_set(rt, state, "monitorEventLoopDelay", monitor);
    assert(object.is_callable(monitor));
}

//
// class ELDHistogram extends Histogram of internal/perf/event_loop_delay.js:
// enable, disable and [SymbolDispose], none enumerable.
//
pub fn create_eld_class(rt: *Runtime, state: Value) Thrown!Value {
    const histogram = try node_shared.state_get(rt, state, "Histogram");
    const parent_prototype = try node_shared.property(rt, histogram, "prototype");
    const prototype = object.create_object(rt, parent_prototype);
    const constructor = node_shared.create_class(rt, eld_constructor, "ELDHistogram", 0, prototype, histogram, state);
    node_shared.define_kept_method(rt, prototype, "enable", eld_enable_body, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "disable", eld_disable_body, 0, state, false, @src());
    const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
    const dispose = define.create_function(rt, eld_dispose_body, define.key_of(rt, "[Symbol.dispose]"), 0);
    define.slots_of(dispose)[0] = state;
    object.define_property_with_attributes(rt, prototype, dispose_key, dispose, attribute.writable | attribute.configurable);
    return constructor;
}

//
// constructor(skipThrowSymbol = undefined) of ELDHistogram: its check, then
// `super(skipThrowSymbol)`.
//
pub fn eld_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ELDHistogram");
    const state = node_shared.state_of(call);
    const skip = argument(call, 0);
    if (skip != try node_shared.state_get(rt, state, "kSkipThrow")) {
        return node_errors.throw_code(rt, "ERR_ILLEGAL_CONSTRUCTOR", &.{});
    }
    const histogram = try node_shared.state_get(rt, state, "Histogram");
    return function.construct(rt, histogram, &.{skip}, call.new_target);
}

//
// `this[kEnabled]` of an ELDHistogram, after the check that it is one.
//
fn eld_enabled(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const key = try node_shared.state_get(rt, state, "kEnabled");
    if (value_module.is_nullish(this)) {
        return errors.throw_property_of_nullish(rt, this, key, "read");
    }
    const enabled = try object.get_property(rt, try conversions.to_object(rt, this), key);
    if (enabled == undefined_value) {
        return node_errors.throw_code(rt, "ERR_INVALID_THIS", &.{text(rt, "ELDHistogram")});
    }
    return enabled;
}

//
// enable(): starts the handle and gives true, or false where it was enabled.
//
pub fn eld_enable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const enabled = try eld_enabled(rt, state, call.this);
    if (conversions.to_boolean(enabled)) return boolean_value(false);
    _ = try object.set(rt, call.this, try node_shared.state_get(rt, state, "kEnabled"), boolean_value(true), call.this);
    const handle = try object.get_property(rt, call.this, try node_shared.state_get(rt, state, "kHandle"));
    _ = try node_shared.call_method(rt, try conversions.to_object(rt, handle), "start", &.{});
    return boolean_value(true);
}

//
// disable(): stops the handle and gives true, or false where it was not enabled.
//
pub fn eld_disable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const enabled = try eld_enabled(rt, state, call.this);
    if (!conversions.to_boolean(enabled)) return boolean_value(false);
    _ = try object.set(rt, call.this, try node_shared.state_get(rt, state, "kEnabled"), boolean_value(false), call.this);
    const handle = try object.get_property(rt, call.this, try node_shared.state_get(rt, state, "kHandle"));
    _ = try node_shared.call_method(rt, try conversions.to_object(rt, handle), "stop", &.{});
    return boolean_value(true);
}

//
// [SymbolDispose](): `this.disable();`.
//
pub fn eld_dispose_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try node_shared.call_method(rt, try conversions.to_object(rt, call.this), "disable", &.{});
    return undefined_value;
}

//
// `const { name = fallback } = options;`.
//
fn option_or(rt: *Runtime, options: Value, name: []const u8, fallback: Value) Thrown!Value {
    const given = try object.get_property(rt, try conversions.to_object(rt, options), define.key_of(rt, name));
    return if (given == undefined_value) fallback else given;
}

//
// Calls the validator `name` of node:internal/validators with `arguments`.
//
fn call_validator(rt: *Runtime, name: []const u8, arguments: []const Value) Thrown!void {
    const validator = try node_shared.state_get(rt, node_errors.module_state(rt), name);
    _ = try function.call(rt, validator, undefined_value, arguments);
}

//
// BigInt(value) of a validated lowest or highest option.
//
fn to_bigint(rt: *Runtime, value: Value) Value {
    if (value_module.is_bigint(value)) return value;
    return bigint.from_integer(rt, @intFromFloat(value_module.to_number_unchecked(value)));
}

//
// monitorEventLoopDelay(options = kEmptyObject) of
// internal/perf/event_loop_delay.js.
//
pub fn monitor_event_loop_delay_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = try node_shared.state_get(rt, state, "kEmptyObject");
    }
    try call_validator(rt, "validateObject", &.{ options, text(rt, "options") });
    const sample_per_iteration = try option_or(rt, options, "samplePerIteration", boolean_value(false));
    const resolution = try option_or(rt, options, "resolution", number_value(10));
    try call_validator(rt, "validateBoolean", &.{ sample_per_iteration, text(rt, "options.samplePerIteration") });
    try call_validator(rt, "validateInteger", &.{ resolution, text(rt, "options.resolution"), number_value(1) });
    const per_iteration = sample_per_iteration == value_module.true_value;
    const lowest = try option_or(rt, options, "lowest", number_value(if (per_iteration) 1 else 1000));
    const highest = try option_or(rt, options, "highest", try node_shared.state_get(rt, state, "kMaxInt64"));
    const figures = try option_or(rt, options, "figures", number_value(3));
    const validate_histogram_options = try node_shared.state_get(rt, state, "validateHistogramOptions");
    _ = try function.call(rt, validate_histogram_options, undefined_value, &.{ lowest, highest, figures });
    // Throws if the native histogram cannot be created with these options.
    const histogram = try node_shared.state_get(rt, state, "Histogram");
    const histogram_state = define.slots_of(histogram)[0];
    const handle = try node_histogram.create_eld_histogram(
        rt,
        histogram_state,
        @intFromFloat(value_module.to_number_unchecked(resolution)),
        per_iteration,
        to_bigint(rt, lowest),
        to_bigint(rt, highest),
        @intFromFloat(value_module.to_number_unchecked(figures)),
    );
    const eld = try node_shared.state_get(rt, state, "ELDHistogram");
    const made = try function.construct(rt, eld, &.{try node_shared.state_get(rt, state, "kSkipThrow")}, eld);
    // markTransferMode(histogram, true, false) is not translated yet, as
    // node-histogram.zig explains.
    _ = try object.set(rt, made, try node_shared.state_get(rt, state, "kEnabled"), boolean_value(false), made);
    _ = try object.set(rt, made, try node_shared.state_get(rt, state, "kHandle"), handle, made);
    return made;
}

//
// Makes the constants object of perf_hooks.constants: a plain object holding
// each constant not writable and not configurable, the garbage collection
// constants enumerable and the rest not, in node's order.
//
pub fn create_constants(rt: *Runtime) Value {
    const made = object.create_plain_object(rt);
    assert(value_module.is_object(made));
    for (constants_table) |constant| {
        var attributes: u64 = 0;
        if (constant.enumerable) {
            attributes |= attribute.enumerable;
        }
        node_shared.define_data(rt, made, constant.name, number_value(constant.value), attributes);
    }
    assert(value_module.is_object(made));
    return made;
}

test {
    _ = @import("node-perf-hooks.test.zig");
    // hdr-histogram.zig was this file's histogram store before node-histogram.zig
    // took HdrHistogram_c; nothing else imports it, so this keeps its tests in
    // the unit suite until it is removed.
    _ = @import("../hdr-histogram.zig");
}
