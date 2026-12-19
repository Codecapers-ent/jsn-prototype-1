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
// for the structured clone of a mark or measure detail. Entry, observer and
// histogram state lives in WeakMaps only this file reaches, through the shared
// state in its functions' slots. A histogram counts its values in the bucket
// counts node-histogram.zig, node:internal/histogram, keeps in its store, so
// its readings are node's readings of those buckets. node-modules.zig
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
const hdr = @import("../hdr-histogram.zig");
const inspect_module = @import("../inspect.zig");
const node_histogram = @import("node-histogram.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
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
// Gathers the values the module's dependencies give and makes the shared
// state from them with init_module_state.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const dependencies = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "ERR_INVALID_ARG_VALUE",
        "ERR_MISSING_ARGS", "ERR_INVALID_THIS", "ERR_ILLEGAL_CONSTRUCTOR",
    };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 0, name);
        assert(value_module.is_object(constructor));
        node_shared.state_set(rt, dependencies, name, constructor);
    }
    const event_target = try node_modules.dependency_export(rt, index, 1, "EventTarget");
    node_shared.state_set(rt, dependencies, "EventTarget", event_target);
    const event = try node_modules.dependency_export(rt, index, 1, "Event");
    node_shared.state_set(rt, dependencies, "Event", event);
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
        "performanceState", "histogramsState",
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
        .{ "recordableSymbol", "kRecordable" },
        .{ "enabledSymbol", "kEnabled" },
        .{ "handleSymbol", "kHandle" },
        .{ "slidingHandleSymbol", "kSlidingWindowHandle" },
        .{ "cloneSymbol", "messaging_clone_symbol" },
        .{ "deserializeSymbol", "messaging_deserialize_symbol" },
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
        "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "ERR_INVALID_ARG_VALUE",
        "ERR_MISSING_ARGS", "ERR_INVALID_THIS", "ERR_ILLEGAL_CONSTRUCTOR",
        "EventTarget", "Event", "DOMException", "structuredClone",
    };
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
    return node_shared.instance_state(rt, state, map_name, this, type_name);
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
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ text(rt, name), text(rt, expected), value },
    );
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
    const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ text(rt, name), text(rt, range), value },
    );
}

//
// Throws the ERR_MISSING_ARGS error for the argument `name`, as node throws it
// when a required argument is left out.
//
pub fn throw_missing_args(rt: *Runtime, state: Value, name: []const u8) Thrown {
    assert(name.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
    assert(value_module.is_object(constructor));
    return node_shared.throw_node_error(rt, constructor, &.{text(rt, name)});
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
    try create_histogram_classes(rt, state);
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
    const constructor = try node_shared.state_get(rt, state, "ERR_ILLEGAL_CONSTRUCTOR");
    assert(value_module.is_object(constructor));
    return node_shared.throw_node_error(rt, constructor, &.{});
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
            return node_shared.throw_invalid_this(rt, state, class_name);
        }
        return resource_field(rt, held, name);
    }
    if (std.mem.eql(u8, name, "detail")) {
        if (!string.equals_latin1(rt, kind, "mark")) {
            if (!string.equals_latin1(rt, kind, "measure")) {
                if (!string.equals_latin1(rt, kind, "function")) {
                    return node_shared.throw_invalid_this(rt, state, class_name);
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
            return node_shared.throw_invalid_this(rt, state, class_name);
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
                return node_shared.throw_invalid_this(rt, state, class_name);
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
    if (node_shared.has_object_type(options)) {
        if (!object.is_array(options)) {
            return;
        }
    }
    return throw_invalid_arg_type(rt, state, "options", "object", options);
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
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ text(rt, "name"), name },
    );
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
        const message = try join_text_number(rt, number, " is not a valid timestamp");
        return throw_coded(rt, "TypeError", "ERR_PERFORMANCE_INVALID_TIMESTAMP", message);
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
// performance.measure(name, startOrOptions, endMark): makes a
// PerformanceMeasure, tells the observers, adds it to the entry buffer, and
// returns it. A missing name throws ERR_MISSING_ARGS and a name that is not
// a string throws ERR_INVALID_ARG_TYPE. With a string second argument it
// measures from that mark to the end mark, a timestamp where the end mark is
// a number and a mark name converted to a string otherwise, or to now where
// no end mark is given. With an object second argument it reads the options,
// where an end mark given as well throws
// ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS. With neither it measures from the
// time origin to now. A mark name that has not been set throws the
// SyntaxError DOMException node throws.
//
pub fn performance_measure(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    if (call.arguments.len == 0) {
        return throw_missing_args(rt, state, "name");
    }
    const name = argument(call, 0);
    if (!value_module.is_string(name)) {
        return throw_invalid_arg_type(rt, state, "name", "string", name);
    }
    const second = argument(call, 1);
    var start_time: f64 = 0;
    var end_time = now_milliseconds(rt);
    var detail = null_value;
    if (value_module.is_string(second)) {
        start_time = try mark_time(rt, state, second);
        const third = argument(call, 2);
        if (third != undefined_value) {
            if (value_module.is_number(third)) {
                end_time = try validate_timestamp(rt, state, "endMark", third);
            } else {
                end_time = try mark_time(rt, state, third);
            }
        }
    } else if (node_shared.has_object_type(second)) {
        if (argument(call, 2) != undefined_value) {
            const message = text(rt, "endMark must not be specified");
            return throw_coded(
                rt,
                "TypeError",
                "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS",
                message,
            );
        }
        const options = try measure_options(rt, state, second);
        start_time = options.start;
        end_time = options.end;
        detail = options.detail;
    }
    const duration = end_time - start_time;
    const held = make_entry_state(rt, name, "measure", start_time, duration, detail);
    const made = try create_entry(rt, state, "PerformanceMeasure", held);
    try add_entry(rt, state, made);
    assert(value_module.is_object(made));
    return made;
}

//
// The start, end and detail a measure options object gives, worked out by
// measure_options.
//
pub const MeasureOptions = struct {
    //
    // The start time in milliseconds.
    //
    start: f64,

    //
    // The end time in milliseconds.
    //
    end: f64,

    //
    // The cloned detail, or null where none is given.
    //
    detail: Value,
};

//
// Reads a measure options object as node destructures it: start, end,
// duration and detail, in that order. Giving all three of start, end and
// duration throws ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS before any value
// is converted. A start, end or duration number is a timestamp and any
// other value names a mark, converted to a string, except a duration given
// alone, which node does not convert at all and measures from the time
// origin to now. The detail is structured-cloned after the times are
// converted, with null where it is null or undefined.
//
pub fn measure_options(rt: *Runtime, state: Value, options: Value) Thrown!MeasureOptions {
    assert(value_module.is_object(options));
    const given_start = try node_shared.property(rt, options, "start");
    const given_end = try node_shared.property(rt, options, "end");
    const given_duration = try node_shared.property(rt, options, "duration");
    const given_detail = try node_shared.property(rt, options, "detail");
    if (given_start != undefined_value) {
        if (given_end != undefined_value) {
            if (given_duration != undefined_value) {
                const message = text(
                    rt,
                    "Must not have options.start, options.end, and options.duration specified",
                );
                return throw_coded(
                    rt,
                    "TypeError",
                    "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS",
                    message,
                );
            }
        }
    }
    var start: ?f64 = null;
    if (given_start != undefined_value) {
        start = try measure_time_value(rt, state, "start", given_start);
    }
    var end: ?f64 = null;
    if (given_end != undefined_value) {
        end = try measure_time_value(rt, state, "end", given_end);
    }
    var duration: ?f64 = null;
    if (given_duration != undefined_value) {
        if (given_start != undefined_value) {
            duration = try measure_time_value(rt, state, "duration", given_duration);
        } else if (given_end != undefined_value) {
            duration = try measure_time_value(rt, state, "duration", given_duration);
        }
    }
    var detail = null_value;
    if (given_detail != null_value) {
        if (given_detail != undefined_value) {
            detail = try clone_detail(rt, state, given_detail);
        }
    }
    const resolved = resolve_measure_times(start, end, duration, now_milliseconds(rt));
    assert(resolved.detail == undefined_value);
    return .{
        .start = resolved.start,
        .end = resolved.end,
        .detail = detail,
    };
}

//
// Resolves the start and end of a measure from the values its options gave,
// each of which may be missing, and the current time: start and end as
// given, a missing end as the start plus the duration or now, a missing
// start as the end less the duration or the time origin, and a duration
// alone, which measure_options does not pass here, as the time origin to
// now. The detail field of the result is undefined; measure_options fills
// it.
//
pub fn resolve_measure_times(
    start: ?f64,
    end: ?f64,
    duration: ?f64,
    now: f64,
) MeasureOptions {
    assert(now >= 0);
    var resolved_start: f64 = 0;
    var resolved_end = now;
    if (start) |given| {
        resolved_start = given;
        if (end) |given_end| {
            resolved_end = given_end;
        } else if (duration) |given_duration| {
            resolved_end = given + given_duration;
        }
    } else if (end) |given_end| {
        resolved_end = given_end;
        if (duration) |given_duration| {
            resolved_start = given_end - given_duration;
        }
    }
    assert(resolved_start == resolved_start or std.math.isNan(resolved_start));
    return .{
        .start = resolved_start,
        .end = resolved_end,
        .detail = undefined_value,
    };
}

//
// Returns the time a measure option value names: a timestamp where the value
// is a number, checked as validate_timestamp checks it, and the registered
// time of the mark it names, converted to a string, otherwise.
//
pub fn measure_time_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!f64 {
    assert(name.len > 0);
    if (value_module.is_number(value)) {
        return validate_timestamp(rt, state, name, value);
    }
    assert(value != value_module.empty_value);
    return mark_time(rt, state, value);
}

//
// Returns the registered time of the mark named `name`, converted to a
// string as node converts it, from the mark timings registry the
// PerformanceMark constructor fills and clearMarks clears, with a milestone
// name read from the runtime milestone the event loop records where it has
// one, or throws the SyntaxError DOMException node throws where no such
// mark has been set.
//
pub fn mark_time(rt: *Runtime, state: Value, name: Value) Thrown!f64 {
    assert(value_module.is_object(state));
    const name_text = try conversions.to_string(rt, name);
    const mark_timings = try node_shared.state_get(rt, state, "markTimings");
    const milestone_names = [_][]const u8{
        "environment", "bootstrapComplete", "loopStart", "loopExit",
    };
    const milestone_readings = [_]u64{
        rt.milestones.environment,
        rt.milestones.bootstrap_complete,
        rt.milestones.loop_start,
        rt.milestones.loop_exit,
    };
    for (milestone_names, milestone_readings) |milestone_name, reading| {
        if (reading != 0) {
            if (string.equals_latin1(rt, name_text, milestone_name)) {
                const at = milestone_milliseconds(rt, reading);
                const pair = &.{ name_text, number_value(at) };
                _ = try node_shared.call_map(rt, mark_timings, "set", pair);
            }
        }
    }
    const has = try node_shared.call_map(rt, mark_timings, "has", &.{name_text});
    if (!conversions.to_boolean(has)) {
        const prefix = text(rt, "The \"");
        const middle = try string.concat(rt, prefix, name_text);
        const suffix = text(rt, "\" performance mark has not been set");
        const message = try string.concat(rt, middle, suffix);
        return throw_dom_exception(rt, state, "SyntaxError", message);
    }
    const value = try node_shared.call_map(rt, mark_timings, "get", &.{name_text});
    assert(value_module.is_number(value));
    return value_module.to_number_unchecked(value);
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
        const limit = try node_shared.state_get(rt, state, "resourceBufferSize");
        const count = try count_entries_of_type(rt, state, "resource");
        if (@as(f64, @floatFromInt(count)) >= value_module.to_number_unchecked(limit)) {
            const secondary = try node_shared.state_get(rt, state, "secondaryResourceBuffer");
            _ = try node_shared.array_push(rt, secondary, entry);
            try schedule_buffer_full(rt, state);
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
            const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
            return node_shared.throw_node_error(
                rt,
                constructor,
                &.{ text(rt, "options.entryTypes"), text(rt, "options.type") },
            );
        }
    }
    if (entry_types != null_value) {
        if (entry_types != undefined_value) {
            if (entry_type != null_value) {
                if (entry_type != undefined_value) {
                    const constructor = try node_shared.state_get(
                        rt,
                        state,
                        "ERR_INVALID_ARG_VALUE",
                    );
                    const reason = text(
                        rt,
                        "options.entryTypes can not set with options.type together",
                    );
                    return node_shared.throw_node_error(
                        rt,
                        constructor,
                        &.{ text(rt, "options.entryTypes"), entry_types, reason },
                    );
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
// Delivers the resourcetimingbufferfull event as node processes its
// secondary resource buffer: dispatches an Event of that type on the
// performance object, which runs its listeners, the handler among them
// where one is set, then copies the secondary entries into the entry
// buffer while it has room, and repeats until the buffer is full, when the
// secondary buffer is dropped. The secondary entries are copied again on
// each pass, as node's are, so clearing entries or enlarging the buffer
// before the delivery fills the buffer with copies of them.
//
pub fn deliver_buffer_full_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const performance = try node_shared.state_get(rt, state, "performance");
    const held = try held_state(rt, state, "performanceState", performance, "Performance");
    set_field(rt, held, "bufferFullScheduled", boolean_value(false));
    const secondary = try node_shared.state_get(rt, state, "secondaryResourceBuffer");
    while (true) {
        const event_constructor = try node_shared.state_get(rt, state, "Event");
        const event = try function.construct(
            rt,
            event_constructor,
            &.{text(rt, "resourcetimingbufferfull")},
            event_constructor,
        );
        _ = try node_shared.call_method(rt, performance, "dispatchEvent", &.{event});
        const limit = try node_shared.state_get(rt, state, "resourceBufferSize");
        const limit_number = value_module.to_number_unchecked(limit);
        var count = try count_entries_of_type(rt, state, "resource");
        if (@as(f64, @floatFromInt(count)) >= limit_number) {
            _ = try node_shared.call_method(
                rt,
                secondary,
                "splice",
                &.{ number_value(0), number_value(std.math.inf(f64)) },
            );
            break;
        }
        const buffer = try node_shared.state_get(rt, state, "entryBuffer");
        const waiting = try node_shared.array_length(rt, secondary);
        var index: u64 = 0;
        while (index < waiting) : (index += 1) {
            if (@as(f64, @floatFromInt(count)) >= limit_number) {
                break;
            }
            const entry = try node_shared.array_at(rt, secondary, index);
            _ = try node_shared.array_push(rt, buffer, entry);
            count += 1;
        }
        assert(count > 0);
    }
    assert(value_module.is_object(performance));
    return undefined_value;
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
        const message = text(
            rt,
            "cache must be an empty string or 'local'\n" ++
                "This is caused by either a bug in Node.js or incorrect usage of Node.js " ++
                "internals.\n" ++
                "Please open an issue with this stack trace at " ++
                "https://github.com/nodejs/node/issues\n",
        );
        return throw_coded(rt, "Error", "ERR_INTERNAL_ASSERTION", message);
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
    if (!object.is_callable(target)) {
        return throw_invalid_arg_type(rt, state, "fn", "function", target);
    }
    var histogram = null_value;
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try validate_options_object(rt, state, options);
    const given = try node_shared.property(rt, options, "histogram");
    if (given != undefined_value) {
        try validate_histogram(rt, state, given, "options.histogram");
        const record = try node_shared.property(rt, given, "record");
        if (!object.is_callable(record)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.histogram",
                "RecordableHistogram",
                given,
            );
        }
        histogram = given;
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
    const duration = now_milliseconds(rt) - start;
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
    if (histogram != null_value) {
        const nanoseconds = duration * 1_000_000.0;
        try record_histogram_value(rt, state, histogram, hdr.to_int64(@max(nanoseconds, 0)));
    }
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
// Makes the histogram classes and keeps each in the shared state: Histogram
// with the readings and statistics, RecordableHistogram extending it with
// record, recordDelta, recordCorrected, add and subtract, ELDHistogram
// extending it with enable and disable, and SlidingWindowHistogram with
// record, snapshot and reset. None is a global or an export; the module
// functions make the instances.
//
pub fn create_histogram_classes(rt: *Runtime, state: Value) Thrown!void {
    node_histogram.note_platform(rt);
    assert(value_module.is_object(state));
    const histogram = create_histogram_class(rt, state);
    node_shared.state_set(rt, state, "Histogram", histogram);
    const recordable = create_recordable_class(rt, state, histogram);
    node_shared.state_set(rt, state, "RecordableHistogram", recordable);
    const eld = create_eld_class(rt, state, histogram);
    node_shared.state_set(rt, state, "ELDHistogram", eld);
    const sliding = create_sliding_class(rt, state);
    node_shared.state_set(rt, state, "SlidingWindowHistogram", sliding);
    assert(value_module.is_object(histogram));
}

//
// Records the class name in the third slot of every method and getter on a
// histogram prototype, so a body serving several classes checks the brand
// of the class whose prototype holds it, as node's methods check theirs.
//
pub fn tag_histogram_members(rt: *Runtime, prototype: Value, class_name: []const u8) void {
    assert(value_module.is_object(prototype));
    assert(class_name.len > 0);
    const object_constructor = node_shared.read_global(rt, "Object") catch unreachable;
    const names = node_shared.call_method(
        rt,
        object_constructor,
        "getOwnPropertyNames",
        &.{prototype},
    ) catch unreachable;
    const count = node_shared.array_length(rt, names) catch unreachable;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const name = node_shared.array_at(rt, names, index) catch unreachable;
        const descriptor = node_shared.call_method(
            rt,
            object_constructor,
            "getOwnPropertyDescriptor",
            &.{ prototype, name },
        ) catch unreachable;
        const value = node_shared.property(rt, descriptor, "value") catch unreachable;
        if (object.is_callable(value)) {
            define.slots_of(value)[2] = text(rt, class_name);
        }
        const getter = node_shared.property(rt, descriptor, "get") catch unreachable;
        if (object.is_callable(getter)) {
            define.slots_of(getter)[2] = text(rt, class_name);
        }
    }
    assert(index == count);
}

//
// Makes the Histogram class: its getters and methods on its prototype in
// node's order, not enumerable, with the inspect method. Its constructor is
// illegal; snapshot and the module functions make the instances.
//
pub fn create_histogram_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const constructor = create_illegal_class(rt, state, "Histogram", 0, object_prototype, 0);
    const prototype = prototype_of(rt, constructor) catch unreachable;
    const getters = [_][]const u8{ "count", "countBigInt" };
    for (getters) |name| {
        _ = define_accessor(rt, prototype, name, histogram_getter_body, null, state, false);
    }
    const first_methods = [_][]const u8{ "ccdf", "cdf", "countAt" };
    for (first_methods) |name| {
        _ = define_method_named(rt, prototype, name, histogram_method_body, 1, state, false);
    }
    const middle_getters = [_][]const u8{ "min", "minBigInt", "max", "maxBigInt", "mean" };
    for (middle_getters) |name| {
        _ = define_accessor(rt, prototype, name, histogram_getter_body, null, state, false);
    }
    _ = define_method_named(rt, prototype, "meanCI", histogram_method_body, 0, state, false);
    const exceeds_getters = [_][]const u8{ "exceeds", "exceedsBigInt" };
    for (exceeds_getters) |name| {
        _ = define_accessor(rt, prototype, name, histogram_getter_body, null, state, false);
    }
    _ = define_method_named(rt, prototype, "export", histogram_method_body, 0, state, false);
    const ewma_getters = [_][]const u8{ "ewmaMean", "ewmaStddev", "ewmaErrorRate" };
    for (ewma_getters) |name| {
        _ = define_accessor(rt, prototype, name, histogram_getter_body, null, state, false);
    }
    const stat_methods = [_][]const u8{
        "burnRate", "ksTest", "welchTest", "mannWhitneyTest", "cohensD", "cliffsD",
    };
    for (stat_methods) |name| {
        _ = define_method_named(rt, prototype, name, histogram_method_body, 1, state, false);
    }
    _ = define_accessor(rt, prototype, "kurtosis", histogram_getter_body, null, state, false);
    _ = define_method_named(
        rt,
        prototype,
        "linearBuckets",
        histogram_method_body,
        1,
        state,
        false,
    );
    _ = define_method_named(rt, prototype, "logBuckets", histogram_method_body, 2, state, false);
    _ = define_accessor(rt, prototype, "skewness", histogram_getter_body, null, state, false);
    _ = define_accessor(rt, prototype, "stddev", histogram_getter_body, null, state, false);
    const percentile_methods = [_][]const u8{
        "percentile", "percentileBigInt", "percentileCI",
    };
    for (percentile_methods) |name| {
        _ = define_method_named(rt, prototype, name, histogram_method_body, 1, state, false);
    }
    const percentile_getters = [_][]const u8{ "percentiles", "percentilesBigInt" };
    for (percentile_getters) |name| {
        _ = define_accessor(rt, prototype, name, histogram_getter_body, null, state, false);
    }
    _ = define_method_named(
        rt,
        prototype,
        "percentilesAt",
        histogram_method_body,
        1,
        state,
        false,
    );
    const last_methods = [_][]const u8{ "qrde", "reset" };
    for (last_methods) |name| {
        _ = define_method_named(rt, prototype, name, histogram_method_body, 0, state, false);
    }
    _ = define_accessor(rt, prototype, "resetCount", histogram_getter_body, null, state, false);
    const snapshot_methods = [_][]const u8{ "snapshot", "diff", "toJSON" };
    const snapshot_lengths = [_]u32{ 0, 1, 0 };
    for (snapshot_methods, snapshot_lengths) |name, length| {
        _ = define_method_named(rt, prototype, name, histogram_method_body, length, state, false);
    }
    define_inspect_method(rt, prototype, state, histogram_inspect_body) catch unreachable;
    define_symbol_method(
        rt,
        state,
        prototype,
        "cloneSymbol",
        "messaging_clone_symbol",
        histogram_clone_body,
        0,
    ) catch unreachable;
    define_symbol_method(
        rt,
        state,
        prototype,
        "deserializeSymbol",
        "messaging_deserialize_symbol",
        histogram_deserialize_body,
        1,
    ) catch unreachable;
    tag_histogram_members(rt, prototype, "Histogram");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the RecordableHistogram class, extending Histogram, with record,
// recordDelta, recordCorrected, subtract and add on its prototype in node's
// order.
//
pub fn create_recordable_class(rt: *Runtime, state: Value, histogram: Value) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(histogram));
    const histogram_prototype = prototype_of(rt, histogram) catch unreachable;
    const constructor = create_illegal_class(
        rt,
        state,
        "RecordableHistogram",
        0,
        histogram_prototype,
        histogram,
    );
    const prototype = prototype_of(rt, constructor) catch unreachable;
    const methods = [_][]const u8{
        "record", "recordDelta", "recordCorrected", "subtract", "add",
    };
    const lengths = [_]u32{ 1, 0, 2, 1, 1 };
    for (methods, lengths) |name, length| {
        _ = define_method_named(rt, prototype, name, histogram_method_body, length, state, false);
    }
    define_symbol_method(
        rt,
        state,
        prototype,
        "cloneSymbol",
        "messaging_clone_symbol",
        histogram_clone_body,
        0,
    ) catch unreachable;
    define_symbol_method(
        rt,
        state,
        prototype,
        "deserializeSymbol",
        "messaging_deserialize_symbol",
        histogram_deserialize_body,
        1,
    ) catch unreachable;
    tag_histogram_members(rt, prototype, "RecordableHistogram");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the ELDHistogram class, extending Histogram, with enable and disable
// on its prototype, as monitorEventLoopDelay gives it.
//
pub fn create_eld_class(rt: *Runtime, state: Value, histogram: Value) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(histogram));
    const histogram_prototype = prototype_of(rt, histogram) catch unreachable;
    const constructor = create_illegal_class(
        rt,
        state,
        "ELDHistogram",
        0,
        histogram_prototype,
        histogram,
    );
    const prototype = prototype_of(rt, constructor) catch unreachable;
    const methods = [_][]const u8{ "enable", "disable" };
    for (methods) |name| {
        _ = define_method_named(rt, prototype, name, histogram_method_body, 0, state, false);
    }
    const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
    const dispose = define.create_function(
        rt,
        eld_dispose_body,
        define.symbol_function_name(rt, dispose_key, ""),
        0,
    );
    define.slots_of(dispose)[0] = state;
    define.slots_of(dispose)[1] = text(rt, "dispose");
    define.slots_of(dispose)[2] = text(rt, "ELDHistogram");
    object.define_property_with_attributes(
        rt,
        prototype,
        dispose_key,
        dispose,
        attribute.writable | attribute.configurable,
    );
    tag_histogram_members(rt, prototype, "ELDHistogram");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the SlidingWindowHistogram class, with record, snapshot and reset on
// its prototype, as createSlidingWindowHistogram gives it. It does not extend
// Histogram; its snapshot is a Histogram of the values in the window.
//
pub fn create_sliding_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const constructor = create_illegal_class(
        rt,
        state,
        "SlidingWindowHistogram",
        0,
        object_prototype,
        0,
    );
    const prototype = prototype_of(rt, constructor) catch unreachable;
    const methods = [_][]const u8{ "record", "snapshot", "reset" };
    const lengths = [_]u32{ 1, 0, 0 };
    for (methods, lengths) |name, length| {
        _ = define_method_named(rt, prototype, name, histogram_method_body, length, state, false);
    }
    tag_histogram_members(rt, prototype, "SlidingWindowHistogram");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the held state of a histogram: the bucket counts of
// node-histogram.zig's store, in an ArrayBuffer the held state keeps, with
// the lowest and highest values it records without counting them as
// exceeding, the figures of precision, the half-life and threshold of its
// exponentially weighted readings, and the kind of histogram it is. A
// sliding window histogram also holds its chunks of recorded values, which
// its snapshot counts into a histogram store. Options the bucket layout
// rejects throw the ERR_INVALID_ARG_VALUE node's native histogram throws.
//
pub fn make_histogram_state(
    rt: *Runtime,
    kind: []const u8,
    lowest: i64,
    highest: i64,
    figures: i32,
    half_life: f64,
    threshold: i64,
) Thrown!Value {
    assert(kind.len > 0);
    assert(lowest >= 1);
    const header = hdr.calculate_bucket_config(lowest, highest, figures) orelse {
        const message = text(rt, "Invalid histogram options");
        return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_VALUE", message);
    };
    const counts_bytes: u64 = @as(u64, @intCast(header.counts_len)) * @sizeOf(i64);
    const size: u64 = @sizeOf(node_histogram.Store) + counts_bytes;
    const buffer = try typed_array_buffer.create_buffer(rt, null_value, size, size, 0);
    const bytes = typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer));
    const store: *node_histogram.Store = @ptrCast(@alignCast(bytes.ptr));
    var ewma_alpha: f64 = 0;
    if (half_life > 0) {
        ewma_alpha = 1.0 - node_histogram.exp_rounded(-@log(@as(f64, 2.0)) / half_life);
    }
    store.* = .{
        .exceeds = 0,
        .prev = 0,
        .reset_count = 0,
        .ewma_alpha = ewma_alpha,
        .threshold = threshold,
        .ewma_mean = 0,
        .ewma_variance = 0,
        .ewma_error_rate = 0,
        .ewma_initialized = 0,
        .header = header,
    };
    const held = node_shared.make_state(rt);
    set_field(rt, held, "kind", text(rt, kind));
    set_field(rt, held, "storeBuffer", buffer);
    set_field(rt, held, "chunkData", node_shared.make_array(rt));
    set_field(rt, held, "chunkStart", number_value(now_milliseconds(rt)));
    set_field(rt, held, "lowest", number_value(@floatFromInt(lowest)));
    set_field(rt, held, "highest", number_value(@floatFromInt(highest)));
    set_field(rt, held, "figures", number_value(@floatFromInt(figures)));
    set_field(rt, held, "enabled", boolean_value(false));
    set_field(rt, held, "timer", null_value);
    set_field(rt, held, "resolution", number_value(10));
    set_field(rt, held, "lastTick", number_value(0));
    set_field(rt, held, "samplePerIteration", boolean_value(false));
    set_field(rt, held, "chunks", number_value(0));
    set_field(rt, held, "chunkDuration", number_value(0));
    set_field(rt, held, "recordsPerChunk", number_value(0));
    assert(value_module.is_object(held));
    return held;
}

//
// Returns the bucket-count store a histogram's held state keeps, the store
// node-histogram.zig records into and reads its readings from.
//
pub fn histogram_store(rt: *Runtime, held: Value) Thrown!*node_histogram.Store {
    assert(value_module.is_object(held));
    const buffer = try field(rt, held, "storeBuffer");
    assert(value_module.is_object(buffer));
    const bytes = typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer));
    assert(bytes.len >= @sizeOf(node_histogram.Store));
    return @ptrCast(@alignCast(bytes.ptr));
}

//
// Copies the whole store of `held`, bucket counts, exceeding and reset
// counts and exponentially weighted readings, into the store of `made_held`,
// which was made with the same lowest, highest and figures, as a snapshot
// of a histogram holds them.
//
pub fn copy_histogram_store(rt: *Runtime, held: Value, made_held: Value) Thrown!void {
    assert(value_module.is_object(held));
    assert(value_module.is_object(made_held));
    const buffer = try field(rt, held, "storeBuffer");
    const made_buffer = try field(rt, made_held, "storeBuffer");
    const bytes = typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer));
    const made_bytes = typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(made_buffer));
    assert(bytes.len == made_bytes.len);
    @memcpy(made_bytes, bytes);
    assert(made_bytes.len == bytes.len);
}

//
// Makes a histogram instance of the class `class_name` names, holding `held`
// as its state. A recordable histogram holds its constructor as an enumerable
// own property, as node's does.
//
pub fn create_histogram_instance(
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
    if (std.mem.eql(u8, class_name, "RecordableHistogram")) {
        node_shared.define_data(
            rt,
            instance,
            "constructor",
            constructor,
            attribute.default_data,
        );
        try define_symbol_data(
            rt,
            state,
            instance,
            "recordableSymbol",
            boolean_value(true),
        );
    }
    if (std.mem.eql(u8, class_name, "ELDHistogram")) {
        try define_symbol_data(rt, state, instance, "enabledSymbol", boolean_value(false));
    }
    if (std.mem.eql(u8, class_name, "SlidingWindowHistogram")) {
        const handle = object.create_plain_object(rt);
        try define_symbol_data(rt, state, instance, "slidingHandleSymbol", handle);
    } else {
        const handle = object.create_plain_object(rt);
        try define_symbol_data(rt, state, instance, "handleSymbol", handle);
    }
    assert(value_module.is_object(instance));
    return register_state(rt, state, "histogramsState", instance, held);
}

//
// Throws ERR_INVALID_ARG_TYPE unless `value` is a histogram of the kind the
// argument `name` must hold: a recordable histogram where `name` names an
// option or another histogram to add, and any histogram otherwise. The
// expected text names the class, as node's errors do.
//
pub fn validate_histogram(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!void {
    assert(name.len > 0);
    const held = histogram_state_of(rt, state, value);
    if (held == null_value) {
        return throw_invalid_arg_type(rt, state, name, "RecordableHistogram", value);
    }
    const kind = try field(rt, held, "kind");
    if (!string.equals_latin1(rt, kind, "recordable")) {
        return throw_invalid_arg_type(rt, state, name, "RecordableHistogram", value);
    }
    assert(value_module.is_object(held));
}

//
// Returns the held state of a histogram value, or null where the value is not
// a histogram this module made.
//
pub fn histogram_state_of(rt: *Runtime, state: Value, value: Value) Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(value)) {
        return null_value;
    }
    const map = node_shared.state_get(rt, state, "histogramsState") catch unreachable;
    const held = node_shared.call_weak_map(rt, map, "get", &.{value}) catch unreachable;
    if (held == undefined_value) {
        return null_value;
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Returns the held state of `this` as a histogram, throwing ERR_INVALID_THIS
// for Histogram where `this` is not one of the histograms the Histogram
// methods serve: a recordable, event loop delay or snapshot histogram, not
// a sliding window one.
//
pub fn this_histogram(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const held = histogram_state_of(rt, state, this);
    if (held == null_value) {
        return node_shared.throw_invalid_this(rt, state, "Histogram");
    }
    const kind = try field(rt, held, "kind");
    if (string.equals_latin1(rt, kind, "sliding")) {
        return node_shared.throw_invalid_this(rt, state, "Histogram");
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Returns the held state of `this` as a histogram of the kind the class
// `class_name` names, throwing ERR_INVALID_THIS for that class where `this`
// is not one, as node's recordable, event loop delay and sliding window
// methods check their brands.
//
pub fn this_histogram_kind(
    rt: *Runtime,
    state: Value,
    this: Value,
    class_name: []const u8,
) Thrown!Value {
    assert(class_name.len > 0);
    const held = histogram_state_of(rt, state, this);
    if (held == null_value) {
        return node_shared.throw_invalid_this(rt, state, class_name);
    }
    const kind = try field(rt, held, "kind");
    var wanted: []const u8 = "recordable";
    if (std.mem.eql(u8, class_name, "ELDHistogram")) {
        wanted = "eld";
    }
    if (std.mem.eql(u8, class_name, "SlidingWindowHistogram")) {
        wanted = "sliding";
    }
    if (!string.equals_latin1(rt, kind, wanted)) {
        return node_shared.throw_invalid_this(rt, state, class_name);
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Returns whether a value is a histogram the Histogram methods serve, as
// node's isHistogram gives: a recordable, event loop delay or snapshot
// histogram, not a sliding window one or another value.
//
pub fn is_histogram(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(state));
    const held = histogram_state_of(rt, state, value);
    if (held == null_value) {
        return false;
    }
    const kind = try field(rt, held, "kind");
    const sliding = string.equals_latin1(rt, kind, "sliding");
    assert(value_module.is_object(held));
    return !sliding;
}

//
// Returns a number argument checked as node's validateNumber checks it:
// ERR_INVALID_ARG_TYPE where it is not a number.
//
pub fn validate_number(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!f64 {
    assert(name.len > 0);
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, name, "number", value);
    }
    const number = value_module.to_number_unchecked(value);
    assert(number == number or std.math.isNan(number));
    return number;
}

//
// Returns an integer argument checked as node's validateInteger checks it:
// ERR_INVALID_ARG_TYPE where it is not a number, ERR_OUT_OF_RANGE for an
// integer where it is not one, and ERR_OUT_OF_RANGE for the range `range`
// names where it is outside the least and greatest values given.
//
pub fn validate_integer(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    least: f64,
    greatest: f64,
    range: []const u8,
) Thrown!f64 {
    assert(name.len > 0);
    assert(range.len > 0);
    const number = try validate_number(rt, state, value, name);
    if (number != @floor(number)) {
        return throw_out_of_range(rt, state, name, "an integer", value);
    }
    if (!std.math.isFinite(number)) {
        return throw_out_of_range(rt, state, name, "an integer", value);
    }
    if (number < least) {
        return throw_out_of_range(rt, state, name, range, value);
    }
    if (number > greatest) {
        return throw_out_of_range(rt, state, name, range, value);
    }
    assert(number >= least);
    return number;
}

//
// Returns the values a histogram holds, as an array of numbers from
// smallest to largest: each recorded bucket gives its middle value, the
// median equivalent value node's statistics take a bucket's values as, as
// many times as the bucket's count. A sliding window histogram gives the
// values its chunks hold, oldest first. The statistics that read values by
// index, such as the confidence intervals and the two-sample tests, read
// this array, as node's read its buckets.
//
pub fn histogram_values(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const values = node_shared.make_array(rt);
    const kind = try field(rt, held, "kind");
    if (string.equals_latin1(rt, kind, "sliding")) {
        const chunk_data = try field(rt, held, "chunkData");
        const chunk_count = try node_shared.array_length(rt, chunk_data);
        var chunk_index: u64 = 0;
        while (chunk_index < chunk_count) : (chunk_index += 1) {
            const chunk = try node_shared.array_at(rt, chunk_data, chunk_index);
            const count = try node_shared.array_length(rt, chunk);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const item = try node_shared.array_at(rt, chunk, index);
                _ = try node_shared.array_push(rt, values, number_value(bigint.to_number(item)));
            }
        }
        assert(chunk_index == chunk_count);
        return values;
    }
    const store = try histogram_store(rt, held);
    const view = node_histogram.view_of(store);
    var iter = hdr.Iter.init_recorded(view);
    while (iter.next()) {
        const middle = hdr.median_equivalent_value(view.header, iter.value);
        var copies: i64 = 0;
        while (copies < iter.count) : (copies += 1) {
            _ = try node_shared.array_push(rt, values, number_value(@floatFromInt(middle)));
        }
    }
    assert(value_module.is_object(values));
    return values;
}

//
// Returns a copy of a histogram's values sorted from smallest to largest, for
// the readings that order the values, such as the percentiles and the
// smallest and largest values.
//
pub fn sorted_histogram_values(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const values = try histogram_values(rt, held);
    const copy = try node_shared.array_copy(rt, values);
    const count = try node_shared.array_length(rt, copy);
    var index: u64 = 1;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, copy, index);
        const number = value_module.to_number_unchecked(item);
        var at = index;
        while (at > 0) {
            const before = try node_shared.array_at(rt, copy, at - 1);
            if (value_module.to_number_unchecked(before) <= number) {
                break;
            }
            try node_shared.array_set(rt, copy, at, before);
            at -= 1;
        }
        try node_shared.array_set(rt, copy, at, item);
    }
    assert(try node_shared.array_length(rt, copy) == count);
    return copy;
}

//
// The statistics of a histogram's values, worked out by histogram_stats: how
// many values there are, their smallest, largest and mean values, and the
// population standard deviation, skewness and kurtosis. An empty histogram
// has the smallest value node gives, a mean and standard deviation of NaN,
// and skewness and kurtosis of zero.
//
pub const HistogramStats = struct {
    //
    // How many values the histogram holds.
    //
    count: f64,

    //
    // The smallest value, or the value node gives for an empty histogram.
    //
    min: f64,

    //
    // The largest value, or zero for an empty histogram.
    //
    max: f64,

    //
    // The mean value, or NaN for an empty histogram.
    //
    mean: f64,

    //
    // The population standard deviation, or NaN for an empty histogram.
    //
    stddev: f64,

    //
    // The skewness of the values, or zero where it is not defined.
    //
    skewness: f64,

    //
    // The excess kurtosis of the values, or zero where it is not defined.
    //
    kurtosis: f64,
};

//
// Works out the statistics of a histogram from its bucket counts, as
// node's histogram gives them: the count, the lowest and highest values of
// the buckets recorded into, and the mean, standard deviation, skewness
// and kurtosis of the buckets' middle values. Skewness is zero for fewer
// than three values and kurtosis zero for fewer than four, as node's are.
//
pub fn histogram_stats(rt: *Runtime, held: Value) Thrown!HistogramStats {
    assert(value_module.is_object(held));
    const store = try histogram_store(rt, held);
    const view = node_histogram.view_of(store);
    var stats = HistogramStats{
        .count = @floatFromInt(store.header.total_count),
        .min = @floatFromInt(hdr.min(view)),
        .max = @floatFromInt(hdr.max(view)),
        .mean = hdr.mean(view),
        .stddev = hdr.stddev(view),
        .skewness = 0,
        .kurtosis = 0,
    };
    if (store.header.total_count >= 3) {
        const result = node_histogram.moments(store, 3);
        if (result.variance != 0) {
            stats.skewness = result.moment / (result.variance * @sqrt(result.variance));
        }
    }
    if (store.header.total_count >= 4) {
        const result = node_histogram.moments(store, 4);
        if (result.variance != 0) {
            stats.kurtosis = result.moment / (result.variance * result.variance) - 3.0;
        }
    }
    assert(stats.count >= 0);
    assert(stats.max >= 0);
    return stats;
}

//
// Returns the value at percentile `percentile` of a sorted array of values,
// as node's histogram gives it: the value the percentile count reaches, with
// percentile zero giving the smallest value and an empty histogram giving
// zero.
//
pub fn percentile_of_sorted(sorted: []const f64, percentile: f64) f64 {
    assert(percentile >= 0);
    assert(percentile <= 100);
    if (sorted.len == 0) {
        return 0;
    }
    if (percentile == 0) {
        return sorted[0];
    }
    const count: f64 = @floatFromInt(sorted.len);
    var index = @ceil(percentile / 100.0 * count) - 1;
    if (index < 0) {
        index = 0;
    }
    if (index >= count) {
        index = count - 1;
    }
    const at: usize = @intFromFloat(index);
    assert(at < sorted.len);
    return sorted[at];
}

//
// Returns the sorted values of a histogram as a slice of numbers in memory
// the caller frees with the runtime's system allocator, for the statistics
// that read the values by index.
//
pub fn sorted_values_slice(rt: *Runtime, held: Value) Thrown![]f64 {
    assert(value_module.is_object(held));
    const sorted = try sorted_histogram_values(rt, held);
    const count = try node_shared.array_length(rt, sorted);
    const gpa = runtime_state.system_allocator(rt);
    const made = gpa.alloc(f64, @intCast(count)) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, sorted, index);
        made[@intCast(index)] = value_module.to_number_unchecked(item);
    }
    assert(made.len == count);
    return made;
}

//
// Frees a slice sorted_values_slice made.
//
pub fn free_values_slice(rt: *Runtime, values: []f64) void {
    assert(values.len <= 0xffff_ffff);
    const gpa = runtime_state.system_allocator(rt);
    gpa.free(values);
    assert(values.len <= 0xffff_ffff);
}

//
// A getter of a histogram reading, named in its second slot: count, min, max,
// mean, exceeds, stddev, skewness, kurtosis and resetCount as numbers, the
// BigInt forms as bigints of the same readings, the percentiles as a Map, and
// the exponentially weighted readings the store keeps. Each read gives the
// reading node's histogram gives for its bucket counts.
//
pub fn histogram_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = slot_name(rt, call);
    assert(name.len > 0);
    const held = try this_histogram(rt, state, call.this);
    const store = try histogram_store(rt, held);
    const view = node_histogram.view_of(store);
    if (std.mem.eql(u8, name, "count")) {
        return number_value(@floatFromInt(store.header.total_count));
    }
    if (std.mem.eql(u8, name, "countBigInt")) {
        return bigint.from_integer(rt, store.header.total_count);
    }
    if (std.mem.eql(u8, name, "min")) {
        return number_value(@floatFromInt(hdr.min(view)));
    }
    if (std.mem.eql(u8, name, "minBigInt")) {
        return bigint.from_integer(rt, hdr.min(view));
    }
    if (std.mem.eql(u8, name, "max")) {
        return number_value(@floatFromInt(hdr.max(view)));
    }
    if (std.mem.eql(u8, name, "maxBigInt")) {
        return bigint.from_integer(rt, hdr.max(view));
    }
    if (std.mem.eql(u8, name, "mean")) {
        return number_value(hdr.mean(view));
    }
    if (std.mem.eql(u8, name, "stddev")) {
        return number_value(hdr.stddev(view));
    }
    if (std.mem.eql(u8, name, "skewness") or std.mem.eql(u8, name, "kurtosis")) {
        const stats = try histogram_stats(rt, held);
        if (std.mem.eql(u8, name, "skewness")) {
            return number_value(stats.skewness);
        }
        return number_value(stats.kurtosis);
    }
    if (std.mem.eql(u8, name, "exceeds")) {
        return number_value(@floatFromInt(store.exceeds));
    }
    if (std.mem.eql(u8, name, "exceedsBigInt")) {
        return bigint.from_integer(rt, store.exceeds);
    }
    if (std.mem.eql(u8, name, "resetCount")) {
        return number_value(@floatFromInt(store.reset_count));
    }
    if (std.mem.eql(u8, name, "percentiles")) {
        return percentiles_map(rt, state, held, false);
    }
    if (std.mem.eql(u8, name, "percentilesBigInt")) {
        return percentiles_map(rt, state, held, true);
    }
    if (std.mem.eql(u8, name, "ewmaMean")) {
        var value: f64 = 0;
        if (store.ewma_initialized != 0) {
            value = store.ewma_mean;
        }
        return number_value(value);
    }
    if (std.mem.eql(u8, name, "ewmaStddev")) {
        var value: f64 = 0;
        if (store.ewma_initialized != 0) {
            value = @sqrt(store.ewma_variance);
        }
        return number_value(value);
    }
    if (std.mem.eql(u8, name, "ewmaErrorRate")) {
        var value: f64 = 0;
        if (store.ewma_initialized != 0) {
            value = store.ewma_error_rate;
        }
        return number_value(value);
    }
    return errors.throw_type_error(rt, "The histogram reading has no implementation.");
}

//
// Makes the percentiles Map of a histogram, walking its buckets as node's
// percentiles iterator walks them: percentile zero, then fifty,
// seventy-five, and each next halfway to one hundred, then one hundred. An
// empty histogram holds only one hundred mapped to zero. The values are
// bigints where `bigint_values` is set.
//
pub fn percentiles_map(
    rt: *Runtime,
    state: Value,
    held: Value,
    bigint_values: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    const store = try histogram_store(rt, held);
    const made = try node_shared.make_map(rt);
    var iter = hdr.Iter.init_percentiles(node_histogram.view_of(store), 1);
    while (iter.next()) {
        var shown = number_value(@floatFromInt(iter.value));
        if (bigint_values) {
            shown = bigint.from_integer(rt, iter.value);
        }
        const pair = &.{ number_value(iter.percentile), shown };
        _ = try node_shared.call_map(rt, made, "set", pair);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// A method of a histogram, named in its second slot: the recordable methods,
// the event loop delay enable and disable, the sliding window methods, and
// the Histogram readings and statistics. Each method checks its arguments as
// node checks them and throws node's errors.
//
pub fn histogram_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = slot_name(rt, call);
    assert(name.len > 0);
    if (std.mem.eql(u8, name, "toJSON")) {
        return histogram_to_json(rt, state, call.this);
    }
    const class_value = define.slots_of(call.callee)[2];
    var class_name: []const u8 = "Histogram";
    if (value_module.is_string(class_value)) {
        class_name = name_bytes(rt, class_value);
    }
    var held = undefined_value;
    if (std.mem.eql(u8, class_name, "Histogram")) {
        held = try this_histogram(rt, state, call.this);
    } else {
        held = try this_histogram_kind(rt, state, call.this, class_name);
    }
    if (std.mem.eql(u8, name, "record")) {
        const value = try validate_record_argument(rt, state, argument(call, 0));
        try record_histogram_value(rt, state, call.this, value);
        return undefined_value;
    }
    if (std.mem.eql(u8, name, "recordDelta")) {
        return record_delta(rt, state, call.this, held);
    }
    if (std.mem.eql(u8, name, "recordCorrected")) {
        return record_corrected(rt, state, call.this, call);
    }
    if (std.mem.eql(u8, name, "add")) {
        return add_histogram(rt, state, held, argument(call, 0), true);
    }
    if (std.mem.eql(u8, name, "subtract")) {
        return add_histogram(rt, state, held, argument(call, 0), false);
    }
    if (std.mem.eql(u8, name, "enable")) {
        return enable_eld(rt, state, call.this, held);
    }
    if (std.mem.eql(u8, name, "disable")) {
        return disable_eld(rt, state, held);
    }
    if (std.mem.eql(u8, name, "reset")) {
        return reset_histogram(rt, state, held);
    }
    if (std.mem.eql(u8, name, "snapshot")) {
        return histogram_snapshot(rt, state, held);
    }
    if (std.mem.eql(u8, name, "percentile")) {
        const percentile = try validate_percentile(rt, state, argument(call, 0));
        const store = try histogram_store(rt, held);
        const value = hdr.value_at_percentile(node_histogram.view_of(store), percentile);
        return number_value(@floatFromInt(value));
    }
    if (std.mem.eql(u8, name, "percentileBigInt")) {
        const percentile = try validate_percentile(rt, state, argument(call, 0));
        const store = try histogram_store(rt, held);
        const value = hdr.value_at_percentile(node_histogram.view_of(store), percentile);
        return bigint.from_integer(rt, value);
    }
    if (std.mem.eql(u8, name, "percentilesAt")) {
        return percentiles_at(rt, state, held, argument(call, 0));
    }
    if (std.mem.eql(u8, name, "cdf")) {
        return histogram_cdf(rt, state, held, argument(call, 0), false);
    }
    if (std.mem.eql(u8, name, "ccdf")) {
        return histogram_cdf(rt, state, held, argument(call, 0), true);
    }
    if (std.mem.eql(u8, name, "countAt")) {
        return histogram_count_at(rt, state, held, argument(call, 0));
    }
    if (std.mem.eql(u8, name, "meanCI")) {
        return histogram_mean_ci(rt, state, held, argument(call, 0));
    }
    if (std.mem.eql(u8, name, "percentileCI")) {
        return histogram_percentile_ci(rt, state, held, call);
    }
    if (std.mem.eql(u8, name, "burnRate")) {
        return histogram_burn_rate(rt, state, held, argument(call, 0));
    }
    if (std.mem.eql(u8, name, "linearBuckets")) {
        return histogram_linear_buckets(rt, state, held, argument(call, 0));
    }
    if (std.mem.eql(u8, name, "logBuckets")) {
        return histogram_log_buckets(rt, state, held, call);
    }
    if (std.mem.eql(u8, name, "export")) {
        return histogram_export(rt, held);
    }
    if (std.mem.eql(u8, name, "qrde")) {
        return histogram_qrde(rt, state, held, argument(call, 0));
    }
    if (std.mem.eql(u8, name, "diff")) {
        return histogram_diff(rt, state, held, argument(call, 0));
    }
    const compare_names = [_][]const u8{
        "ksTest", "welchTest", "mannWhitneyTest", "cohensD", "cliffsD",
    };
    for (compare_names) |compare_name| {
        if (std.mem.eql(u8, name, compare_name)) {
            return histogram_compare(rt, state, held, call, compare_name);
        }
    }
    return errors.throw_type_error(rt, "The histogram method has no implementation.");
}

//
// Returns the value a record call gives for argument `name`, checked as node
// checks it: a number, an integer, and from zero to the largest safe
// integer, throwing ERR_INVALID_ARG_TYPE or ERR_OUT_OF_RANGE where it is
// not.
//
pub fn validate_record_value(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!i64 {
    assert(name.len > 0);
    const range = ">= 0 && <= 9007199254740991";
    const number = try validate_integer(rt, state, value, name, 0, 9007199254740991.0, range);
    assert(number >= 0);
    return @intFromFloat(number);
}

//
// Returns the value a record call gives, checked as node checks it: a
// bigint from zero to the largest signed 64-bit integer, where a negative
// or too large bigint throws the RangeError node throws, and otherwise a
// number checked as validate_record_value checks it under the name val.
//
pub fn validate_record_argument(rt: *Runtime, state: Value, value: Value) Thrown!i64 {
    assert(value_module.is_object(state));
    if (value_module.is_bigint(value)) {
        return bigint_record_value(rt, value);
    }
    return validate_record_value(rt, state, value, "val");
}

//
// Returns a bigint record value as a signed 64-bit integer, throwing the
// RangeError with code ERR_OUT_OF_RANGE node throws where it is below zero
// or above the largest value a histogram records.
//
pub fn bigint_record_value(rt: *Runtime, value: Value) Thrown!i64 {
    assert(value_module.is_bigint(value));
    const integer = node_histogram.bigint_to_int64(value);
    if (integer == null) {
        const message = text(rt, "value is out of range");
        return throw_coded(rt, "RangeError", "ERR_OUT_OF_RANGE", message);
    }
    if (integer.? < 0) {
        const message = text(rt, "value is out of range");
        return throw_coded(rt, "RangeError", "ERR_OUT_OF_RANGE", message);
    }
    assert(integer.? >= 0);
    return integer.?;
}

//
// Records a value in a histogram's bucket counts, as node's histogram
// records it: a value above the highest the histogram records counts as
// exceeding and is not kept, and the exponentially weighted readings fold
// in a kept value. A sliding window histogram keeps the value in its
// current chunk instead, moving to a new chunk where the current one is
// full or its time has passed and dropping the oldest chunk beyond the
// chunk count, as node's window does; a value above its highest counts as
// exceeding there too.
//
pub fn record_histogram_value(
    rt: *Runtime,
    state: Value,
    instance: Value,
    value: i64,
) Thrown!void {
    assert(value >= 0);
    assert(value_module.is_object(instance));
    const held = histogram_state_of(rt, state, instance);
    assert(value_module.is_object(held));
    const kind = try field(rt, held, "kind");
    if (string.equals_latin1(rt, kind, "sliding")) {
        const store = try histogram_store(rt, held);
        if (value > store.header.highest_trackable_value) {
            store.exceeds += 1;
            return;
        }
        try record_sliding_value(rt, held, value);
        return;
    }
    const store = try histogram_store(rt, held);
    node_histogram.record_value(store, value);
    assert(store.header.total_count >= 0);
}

//
// Records a value in a sliding window histogram's current chunk, as a
// bigint so a value above the largest safe integer keeps its exact value
// for the snapshot.
//
pub fn record_sliding_value(rt: *Runtime, held: Value, value: i64) Thrown!void {
    assert(value >= 0);
    try rotate_sliding_chunks(rt, held, false);
    const chunk_data = try field(rt, held, "chunkData");
    const chunk_count = try node_shared.array_length(rt, chunk_data);
    var current = node_shared.make_array(rt);
    if (chunk_count == 0) {
        _ = try node_shared.array_push(rt, chunk_data, current);
    } else {
        current = try node_shared.array_at(rt, chunk_data, chunk_count - 1);
    }
    _ = try node_shared.array_push(rt, current, bigint.from_integer(rt, value));
    assert(value_module.is_object(current));
}

//
// Moves a sliding window histogram to a new chunk where its current chunk
// holds the records a chunk holds, or where the chunk duration has passed
// since the current chunk began, dropping the oldest chunks beyond the
// chunk count. Where `for_snapshot` is set, the time rotation alone is
// applied, as a snapshot reads the window at its time.
//
pub fn rotate_sliding_chunks(rt: *Runtime, held: Value, for_snapshot: bool) Thrown!void {
    assert(value_module.is_object(held));
    const chunks = try number_field(rt, held, "chunks");
    const chunk_duration = try number_field(rt, held, "chunkDuration");
    const records_per_chunk = try number_field(rt, held, "recordsPerChunk");
    const chunk_data = try field(rt, held, "chunkData");
    if (chunk_duration > 0) {
        const started = try number_field(rt, held, "chunkStart");
        const elapsed = now_milliseconds(rt) - started;
        if (elapsed >= chunk_duration) {
            var periods = @floor(elapsed / chunk_duration);
            if (periods > chunks) {
                periods = chunks;
            }
            var step: f64 = 0;
            while (step < periods) : (step += 1) {
                _ = try node_shared.array_push(rt, chunk_data, node_shared.make_array(rt));
            }
            set_field(
                rt,
                held,
                "chunkStart",
                number_value(started + periods * chunk_duration),
            );
            try trim_chunk_data(rt, held);
        }
        return;
    }
    if (for_snapshot) {
        return;
    }
    if (records_per_chunk <= 0) {
        return;
    }
    const chunk_count = try node_shared.array_length(rt, chunk_data);
    if (chunk_count == 0) {
        return;
    }
    const current = try node_shared.array_at(rt, chunk_data, chunk_count - 1);
    const current_count = try node_shared.array_length(rt, current);
    if (@as(f64, @floatFromInt(current_count)) >= records_per_chunk) {
        _ = try node_shared.array_push(rt, chunk_data, node_shared.make_array(rt));
        try trim_chunk_data(rt, held);
    }
    assert(chunks >= 1);
}

//
// Drops the oldest chunks of a sliding window histogram beyond its chunk
// count.
//
pub fn trim_chunk_data(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    const chunks = try number_field(rt, held, "chunks");
    const chunk_data = try field(rt, held, "chunkData");
    const count = try node_shared.array_length(rt, chunk_data);
    if (@as(f64, @floatFromInt(count)) <= chunks) {
        return;
    }
    const drop = count - @as(u64, @intFromFloat(chunks));
    var index: u64 = 0;
    while (index + drop < count) : (index += 1) {
        const moved = try node_shared.array_at(rt, chunk_data, index + drop);
        try node_shared.array_set(rt, chunk_data, index, moved);
    }
    const kept = count - drop;
    try node_shared.set_property(rt, chunk_data, "length", number_value(@floatFromInt(kept)));
    assert(kept < count);
}

//
// Applies the time rotation of a sliding window histogram before its
// snapshot reads the window. Other histograms keep every value.
//
pub fn trim_sliding_window(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    const kind = try field(rt, held, "kind");
    if (!string.equals_latin1(rt, kind, "sliding")) {
        return;
    }
    try rotate_sliding_chunks(rt, held, true);
    assert(value_module.is_object(held));
}

//
// recordDelta(): records the nanoseconds since recordDelta last read the
// clock and returns undefined. The first call after the histogram was made
// or reset only reads the clock and records no value, as node's does.
//
pub fn record_delta(rt: *Runtime, state: Value, instance: Value, held: Value) Thrown!Value {
    assert(value_module.is_object(instance));
    const store = try histogram_store(rt, held);
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    if (store.prev > 0) {
        assert(now >= store.prev);
        const delta: i64 = @intCast(now - store.prev);
        try record_histogram_value(rt, state, instance, delta);
    }
    store.prev = now;
    assert(store.prev == now);
    return undefined_value;
}

//
// recordCorrected(value, expectedInterval): records the value, and the
// values the expected interval would have given below it, as node's
// corrected recording does for a stalled interval, and returns undefined. A
// bigint value takes a bigint interval and a number value a number
// interval, each checked as node checks them, the interval from one. A
// value above the highest the histogram records counts as exceeding, as
// node's corrected recording counts it.
//
pub fn record_corrected(
    rt: *Runtime,
    state: Value,
    instance: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(instance));
    const given_value = argument(call, 0);
    const given_interval = argument(call, 1);
    var value: i64 = 0;
    var interval: i64 = 0;
    if (value_module.is_bigint(given_value)) {
        value = try bigint_record_value(rt, given_value);
        if (!value_module.is_bigint(given_interval)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "expectedInterval",
                "bigint",
                given_interval,
            );
        }
        const given = node_histogram.bigint_to_int64(given_interval);
        if (given == null or given.? < 1) {
            const message = text(rt, "expected_interval is out of range");
            return throw_coded(rt, "RangeError", "ERR_OUT_OF_RANGE", message);
        }
        interval = given.?;
    } else {
        value = try validate_record_value(rt, state, given_value, "val");
        const range = ">= 1 && <= 9007199254740991";
        const number = try validate_integer(
            rt,
            state,
            given_interval,
            "expectedInterval",
            1,
            9007199254740991.0,
            range,
        );
        interval = @intFromFloat(number);
    }
    const held = histogram_state_of(rt, state, instance);
    const store = try histogram_store(rt, held);
    if (!hdr.record_corrected_value(node_histogram.view_of(store), value, interval)) {
        store.exceeds += 1;
    } else {
        node_histogram.update_ewma(store, @floatFromInt(value));
    }
    assert(interval >= 1);
    return undefined_value;
}

//
// add(other) and subtract(other): adds the other recordable histogram's
// bucket counts and exceeding count to this one's, or takes its bucket
// counts from this one's, stopping each bucket at zero and counting a
// reset, as node's do. The other value is read for its recordable handle
// first, so null and undefined throw the property TypeError node throws,
// and a value that is not a recordable histogram throws
// ERR_INVALID_ARG_TYPE. Returns undefined.
//
pub fn add_histogram(
    rt: *Runtime,
    state: Value,
    held: Value,
    other: Value,
    adding: bool,
) Thrown!Value {
    assert(value_module.is_object(held));
    try validate_recordable_other(rt, state, other);
    const other_held = histogram_state_of(rt, state, other);
    const store = try histogram_store(rt, held);
    const other_store = try histogram_store(rt, other_held);
    if (adding) {
        store.exceeds += other_store.exceeds;
        if (other_store.prev > store.prev) {
            store.prev = other_store.prev;
        }
        _ = hdr.add(node_histogram.view_of(store), node_histogram.view_of(other_store));
    } else {
        const view = node_histogram.view_of(store);
        const from = node_histogram.view_of(other_store);
        const length = @min(view.counts.len, from.counts.len);
        for (0..length) |position| {
            view.counts[position] = @max(view.counts[position] - from.counts[position], 0);
        }
        hdr.reset_internal_counters(view);
        store.reset_count += 1;
        if (store.exceeds > other_store.exceeds) {
            store.exceeds -= other_store.exceeds;
        } else {
            store.exceeds = 0;
        }
    }
    assert(store.header.total_count >= 0);
    return undefined_value;
}

//
// Throws where `other` is not a recordable histogram, reading its
// Symbol(kRecordable) property first as node reads it, so null and
// undefined throw the property TypeError and another value throws
// ERR_INVALID_ARG_TYPE naming other.
//
pub fn validate_recordable_other(rt: *Runtime, state: Value, other: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (other == null_value) {
        const message = "Cannot read properties of null (reading 'Symbol(kRecordable)')";
        return errors.throw_type_error(rt, message);
    }
    if (other == undefined_value) {
        const message = "Cannot read properties of undefined (reading 'Symbol(kRecordable)')";
        return errors.throw_type_error(rt, message);
    }
    try validate_histogram(rt, state, other, "other");
    assert(other != value_module.empty_value);
}

//
// reset(): empties the histogram's bucket counts, clears its exceeding
// count and exponentially weighted readings and counts the reset, returning
// undefined, as node's does. A sliding window histogram drops its chunks.
// An event loop delay histogram keeps running where it was enabled.
//
pub fn reset_histogram(rt: *Runtime, state: Value, held: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(held));
    const store = try histogram_store(rt, held);
    hdr.reset(node_histogram.view_of(store));
    store.reset_count += 1;
    store.exceeds = 0;
    store.prev = 0;
    store.ewma_mean = 0;
    store.ewma_variance = 0;
    store.ewma_error_rate = 0;
    store.ewma_initialized = 0;
    set_field(rt, held, "chunkData", node_shared.make_array(rt));
    set_field(rt, held, "chunkStart", number_value(now_milliseconds(rt)));
    assert(store.header.total_count == 0);
    return undefined_value;
}

//
// snapshot(): a Histogram holding the bucket counts, exceeding and reset
// counts and exponentially weighted readings this histogram holds now,
// which later recording does not change. A sliding window snapshot counts
// the values in its window into a histogram with the window's settings and
// its exceeding count.
//
pub fn histogram_snapshot(rt: *Runtime, state: Value, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    try trim_sliding_window(rt, held);
    const store = try histogram_store(rt, held);
    const made_held = try make_histogram_state(
        rt,
        "snapshot",
        store.header.lowest_discernible_value,
        store.header.highest_trackable_value,
        store.header.significant_figures,
        0,
        0,
    );
    const kind = try field(rt, held, "kind");
    if (string.equals_latin1(rt, kind, "sliding")) {
        const made_store = try histogram_store(rt, made_held);
        const chunk_data = try field(rt, held, "chunkData");
        const chunk_count = try node_shared.array_length(rt, chunk_data);
        var chunk_index: u64 = 0;
        while (chunk_index < chunk_count) : (chunk_index += 1) {
            const chunk = try node_shared.array_at(rt, chunk_data, chunk_index);
            const count = try node_shared.array_length(rt, chunk);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const item = try node_shared.array_at(rt, chunk, index);
                const value = node_histogram.bigint_to_int64(item).?;
                node_histogram.record_value(made_store, value);
            }
        }
        made_store.exceeds = store.exceeds;
        made_store.reset_count = store.reset_count;
    } else {
        try copy_histogram_store(rt, held, made_held);
    }
    const made = try create_histogram_instance(rt, state, "Histogram", made_held);
    assert(value_module.is_object(made));
    return made;
}

//
// diff(other): a Histogram of the bucket counts this histogram holds
// beyond the other histogram's, throwing ERR_INVALID_ARG_TYPE where the
// other value is not a histogram and ERR_INVALID_ARG_VALUE where a bucket
// of the other holds more than this one's, without changing this
// histogram, as node's diff does.
//
pub fn histogram_diff(rt: *Runtime, state: Value, held: Value, other: Value) Thrown!Value {
    assert(value_module.is_object(held));
    if (!try is_histogram(rt, state, other)) {
        return throw_invalid_arg_type(rt, state, "other", "Histogram", other);
    }
    const other_held = histogram_state_of(rt, state, other);
    const store = try histogram_store(rt, held);
    const other_store = try histogram_store(rt, other_held);
    const view = node_histogram.view_of(store);
    const from = node_histogram.view_of(other_store);
    const length = @min(view.counts.len, from.counts.len);
    for (0..length) |position| {
        if (from.counts[position] > view.counts[position]) {
            const message = text(rt, "other contains values that are not in the histogram");
            return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_VALUE", message);
        }
    }
    if (from.counts.len > view.counts.len) {
        for (view.counts.len..from.counts.len) |position| {
            if (from.counts[position] > 0) {
                const message = text(rt, "other contains values that are not in the histogram");
                return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_VALUE", message);
            }
        }
    }
    const snapshot = try histogram_snapshot(rt, state, held);
    const snapshot_held = histogram_state_of(rt, state, snapshot);
    const snapshot_store = try histogram_store(rt, snapshot_held);
    const snapshot_view = node_histogram.view_of(snapshot_store);
    for (0..length) |position| {
        snapshot_view.counts[position] -= from.counts[position];
    }
    hdr.reset_internal_counters(snapshot_view);
    snapshot_store.exceeds = 0;
    snapshot_store.ewma_mean = 0;
    snapshot_store.ewma_variance = 0;
    snapshot_store.ewma_error_rate = 0;
    snapshot_store.ewma_initialized = 0;
    assert(value_module.is_object(snapshot));
    return snapshot;
}

//
// Returns the percentile a percentile call gives, checked as node checks it:
// a number, and above zero and at most one hundred, throwing
// ERR_INVALID_ARG_TYPE or ERR_OUT_OF_RANGE where it is not.
//
pub fn validate_percentile(rt: *Runtime, state: Value, value: Value) Thrown!f64 {
    assert(value_module.is_object(state));
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, "percentile", "number", value);
    }
    const number = value_module.to_number_unchecked(value);
    if (!(number > 0)) {
        return throw_out_of_range(rt, state, "percentile", "> 0 && <= 100", value);
    }
    if (number > 100) {
        return throw_out_of_range(rt, state, "percentile", "> 0 && <= 100", value);
    }
    assert(number > 0);
    assert(number <= 100);
    return number;
}

//
// percentilesAt(percentiles): a Map of each percentile in the array to the
// value at it, keyed in ascending percentile order. The argument must be an
// array, and each percentile is checked in index order before the Map is
// made, as node checks them.
//
pub fn percentiles_at(
    rt: *Runtime,
    state: Value,
    held: Value,
    percentiles: Value,
) Thrown!Value {
    assert(value_module.is_object(held));
    if (!object.is_array(percentiles)) {
        return throw_invalid_arg_type(rt, state, "percentiles", "Array", percentiles);
    }
    const count = try node_shared.array_length(rt, percentiles);
    const checked = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, percentiles, index);
        var name_buffer: [32]u8 = undefined;
        const name = std.fmt.bufPrint(
            &name_buffer,
            "percentiles[{d}]",
            .{index},
        ) catch unreachable;
        if (!value_module.is_number(item)) {
            return throw_invalid_arg_type(rt, state, name, "number", item);
        }
        const number = value_module.to_number_unchecked(item);
        if (!(number > 0)) {
            return throw_out_of_range(rt, state, name, "> 0 && <= 100", item);
        }
        if (number > 100) {
            return throw_out_of_range(rt, state, name, "> 0 && <= 100", item);
        }
        _ = try node_shared.array_push(rt, checked, item);
    }
    const sorted_percentiles = try sorted_number_array(rt, checked);
    const store = try histogram_store(rt, held);
    const view = node_histogram.view_of(store);
    const made = try node_shared.make_map(rt);
    index = 0;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, sorted_percentiles, index);
        const percentile = value_module.to_number_unchecked(item);
        const value = hdr.value_at_percentile(view, percentile);
        const pair = &.{ item, number_value(@floatFromInt(value)) };
        _ = try node_shared.call_map(rt, made, "set", pair);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a copy of an array of numbers sorted from smallest to largest.
//
pub fn sorted_number_array(rt: *Runtime, list: Value) Thrown!Value {
    assert(value_module.is_object(list));
    const copy = try node_shared.array_copy(rt, list);
    const count = try node_shared.array_length(rt, copy);
    var index: u64 = 1;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, copy, index);
        const number = value_module.to_number_unchecked(item);
        var at = index;
        while (at > 0) {
            const before = try node_shared.array_at(rt, copy, at - 1);
            if (value_module.to_number_unchecked(before) <= number) {
                break;
            }
            try node_shared.array_set(rt, copy, at, before);
            at -= 1;
        }
        try node_shared.array_set(rt, copy, at, item);
    }
    assert(try node_shared.array_length(rt, copy) == count);
    return copy;
}

//
// cdf(value) and ccdf(value): the fraction of the histogram's values in
// buckets at or below the value, or above it for ccdf, as node's histogram
// counts its buckets. The value must be a number, taken as the integer the
// native histogram takes it as.
//
pub fn histogram_cdf(
    rt: *Runtime,
    state: Value,
    held: Value,
    value: Value,
    complementary: bool,
) Thrown!Value {
    assert(value_module.is_object(held));
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, "value", "number", value);
    }
    const number = value_module.to_number_unchecked(value);
    const store = try histogram_store(rt, held);
    var fraction = node_histogram.cdf_of(store, hdr.to_int64(number));
    if (complementary) {
        fraction = 1 - fraction;
    }
    assert(fraction >= 0);
    assert(fraction <= 1);
    return number_value(fraction);
}

//
// countAt(value): how many of the histogram's values fall in the bucket of
// the value, as node's histogram counts it. The value must be a number,
// taken as the integer the native histogram takes it as.
//
pub fn histogram_count_at(
    rt: *Runtime,
    state: Value,
    held: Value,
    value: Value,
) Thrown!Value {
    assert(value_module.is_object(held));
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, "value", "number", value);
    }
    const number = value_module.to_number_unchecked(value);
    const store = try histogram_store(rt, held);
    const found = hdr.count_at_value(node_histogram.view_of(store), hdr.to_int64(number));
    assert(found >= 0);
    return number_value(@floatFromInt(found));
}

//
// meanCI(options): an object with no prototype of the mean and the lower and
// upper ends of its confidence interval at the confidence options.confidence
// gives, ninety-five percent by default, from the sample standard deviation
// and the t value of the count, as node's gives it. The options and the
// confidence are checked as node checks them.
//
pub fn histogram_mean_ci(
    rt: *Runtime,
    state: Value,
    held: Value,
    given_options: Value,
) Thrown!Value {
    assert(value_module.is_object(held));
    const confidence = try confidence_option(rt, state, given_options);
    const stats = try histogram_stats(rt, held);
    var half_width = std.math.nan(f64);
    if (stats.count > 1) {
        const sample_variance = stats.stddev * stats.stddev * stats.count / (stats.count - 1);
        const standard_error = @sqrt(sample_variance / stats.count);
        half_width = t_value_confidence(stats.count - 1, confidence) * standard_error;
    }
    const made = object.create_object(rt, null_value);
    node_shared.define_data(rt, made, "mean", number_value(stats.mean), attribute.default_data);
    node_shared.define_data(
        rt,
        made,
        "lower",
        number_value(stats.mean - half_width),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "upper",
        number_value(stats.mean + half_width),
        attribute.default_data,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the confidence an options argument gives, ninety-five percent by
// default, checking the options and the confidence as node checks them: an
// options object, a number confidence, and above zero and below one.
//
pub fn confidence_option(rt: *Runtime, state: Value, given_options: Value) Thrown!f64 {
    assert(value_module.is_object(state));
    var options = given_options;
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try validate_options_object(rt, state, options);
    const given = try node_shared.property(rt, options, "confidence");
    if (given == undefined_value) {
        return 0.95;
    }
    const confidence = try validate_number(rt, state, given, "options.confidence");
    if (!(confidence > 0)) {
        return throw_out_of_range(rt, state, "options.confidence", "> 0 && < 1", given);
    }
    if (confidence >= 1) {
        return throw_out_of_range(rt, state, "options.confidence", "> 0 && < 1", given);
    }
    assert(confidence > 0);
    assert(confidence < 1);
    return confidence;
}

//
// Returns the two-sided t value for the degrees of freedom and confidence
// given, from the t distribution as node computes it: the quantile at
// (1 + confidence) / 2 of the distribution with those degrees of freedom.
//
pub fn t_value_confidence(degrees: f64, confidence: f64) f64 {
    assert(degrees >= 1);
    assert(confidence > 0);
    assert(confidence < 1);
    const value = t_quantile((1 + confidence) / 2, degrees);
    assert(value > 0);
    return value;
}

//
// Returns the two-sided ninety-five percent t value for the degrees of
// freedom given, from the t distribution.
//
pub fn t_value(degrees: f64) f64 {
    assert(degrees >= 1);
    const value = t_quantile(0.975, degrees);
    assert(value > 0);
    return value;
}

//
// Returns the quantile of the t distribution with `degrees` degrees of
// freedom at `probability`, above one half, by bisection on t_cdf between
// zero and a bound doubled until it passes the probability.
//
pub fn t_quantile(probability: f64, degrees: f64) f64 {
    assert(probability > 0.5);
    assert(probability < 1);
    assert(degrees >= 1);
    var low: f64 = 0;
    var high: f64 = 1;
    while (t_cdf(high, degrees) < probability) {
        low = high;
        high *= 2;
        assert(high < 1e15);
    }
    var step: u64 = 0;
    while (step < 200) : (step += 1) {
        const middle = (low + high) / 2;
        if (t_cdf(middle, degrees) < probability) {
            low = middle;
        } else {
            high = middle;
        }
    }
    const value = (low + high) / 2;
    assert(value >= 0);
    return value;
}

//
// Returns the cumulative probability of the t distribution with `degrees`
// degrees of freedom at `value`, which is not below zero, through the
// regularized incomplete beta function of degrees / (degrees + value^2).
//
pub fn t_cdf(value: f64, degrees: f64) f64 {
    assert(value >= 0);
    assert(degrees >= 1);
    const x = degrees / (degrees + value * value);
    const beta = incomplete_beta(x, degrees / 2, 0.5);
    const probability = 1 - beta / 2;
    assert(probability >= 0.5);
    assert(probability <= 1);
    return probability;
}

//
// Returns the regularized incomplete beta function at `x` for the parameters
// `a` and `b`, by the continued fraction of incomplete_beta_fraction on the
// side of x where it converges quickly, as the standard evaluation does.
//
pub fn incomplete_beta(x: f64, a: f64, b: f64) f64 {
    assert(x >= 0);
    assert(x <= 1);
    assert(a > 0);
    assert(b > 0);
    if (x == 0) {
        return 0;
    }
    if (x == 1) {
        return 1;
    }
    const front = @exp(log_gamma(a + b) - log_gamma(a) - log_gamma(b) +
        a * @log(x) + b * @log(1 - x));
    var value: f64 = undefined;
    if (x < (a + 1) / (a + b + 2)) {
        value = front * incomplete_beta_fraction(x, a, b) / a;
    } else {
        value = 1 - front * incomplete_beta_fraction(1 - x, b, a) / b;
    }
    assert(value >= -0.001);
    assert(value <= 1.001);
    return value;
}

//
// Returns the continued fraction the incomplete beta evaluation multiplies
// by, by the modified Lentz method to a relative change below 3e-14.
//
pub fn incomplete_beta_fraction(x: f64, a: f64, b: f64) f64 {
    assert(x > 0);
    assert(x < 1);
    assert(a > 0);
    assert(b > 0);
    const tiny = 1e-300;
    var c: f64 = 1;
    var d = 1 - (a + b) * x / (a + 1);
    if (@abs(d) < tiny) {
        d = tiny;
    }
    d = 1 / d;
    var fraction = d;
    var step: f64 = 1;
    while (step <= 500) : (step += 1) {
        const even = step * (b - step) * x / ((a + 2 * step - 1) * (a + 2 * step));
        d = 1 + even * d;
        if (@abs(d) < tiny) {
            d = tiny;
        }
        c = 1 + even / c;
        if (@abs(c) < tiny) {
            c = tiny;
        }
        d = 1 / d;
        fraction *= d * c;
        const odd = -(a + step) * (a + b + step) * x /
            ((a + 2 * step) * (a + 2 * step + 1));
        d = 1 + odd * d;
        if (@abs(d) < tiny) {
            d = tiny;
        }
        c = 1 + odd / c;
        if (@abs(c) < tiny) {
            c = tiny;
        }
        d = 1 / d;
        const change = d * c;
        fraction *= change;
        if (@abs(change - 1) < 3e-14) {
            break;
        }
    }
    assert(fraction == fraction);
    return fraction;
}

//
// Node's continued fraction of the regularized incomplete beta function, by Lentz's
// modified method with its limits: values below 1e-30 lifted to it, at most 200 steps,
// and a step within 3e-12 of one ending it.
//
pub fn beta_continued_fraction(a: f64, b: f64, x: f64) f64 {
    const tiny = 1e-30;
    const qab = a + b;
    const qap = a + 1;
    const qam = a - 1;
    var c: f64 = 1;
    var d = 1 - qab * x / qap;
    if (@abs(d) < tiny) {
        d = tiny;
    }
    d = 1 / d;
    var h = d;
    var m: f64 = 1;
    while (m <= 200) : (m += 1) {
        const m2 = 2 * m;
        var aa = m * (b - m) * x / ((qam + m2) * (a + m2));
        d = 1 + aa * d;
        if (@abs(d) < tiny) {
            d = tiny;
        }
        c = 1 + aa / c;
        if (@abs(c) < tiny) {
            c = tiny;
        }
        d = 1 / d;
        h *= d * c;
        aa = -(a + m) * (qab + m) * x / ((a + m2) * (qap + m2));
        d = 1 + aa * d;
        if (@abs(d) < tiny) {
            d = tiny;
        }
        c = 1 + aa / c;
        if (@abs(c) < tiny) {
            c = tiny;
        }
        d = 1 / d;
        const change = d * c;
        h *= change;
        if (@abs(change - 1) <= 3e-12) {
            break;
        }
    }
    return h;
}

//
// Node's regularized incomplete beta function I_x(a, b) for shapes it works out
// exactly: the front factor from the log gamma function and the continued fraction on
// the side of the symmetry point (a + 1) / (a + b + 2) where it converges.
//
pub fn regularized_incomplete_beta(a: f64, b: f64, x: f64) f64 {
    if (x <= 0) {
        return 0;
    }
    if (x >= 1) {
        return 1;
    }
    const sum = a + b;
    const log_normalization = std.math.lgamma(f64, sum) - std.math.lgamma(f64, a) -
        std.math.lgamma(f64, b);
    const front = @exp(log_normalization + a * @log(x) + b * @log(1 - x));
    if (x < (a + 1) / (sum + 2)) {
        return front * beta_continued_fraction(a, b, x) / a;
    }
    return 1 - front * beta_continued_fraction(b, a, 1 - x) / b;
}

//
// Node's binomial distribution function P(X <= k) for X ~ Binomial(n, p), through
// I_{1-p}(n - k, k + 1).
//
pub fn binomial_cdf(k: i64, n: i64, p: f64) f64 {
    if (k < 0) {
        return 0;
    }
    if (k >= n) {
        return 1;
    }
    return regularized_incomplete_beta(@floatFromInt(n - k), @floatFromInt(k + 1), 1 - p);
}

//
// Node's Student's t distribution function P(T <= t) for `degrees` degrees of freedom,
// through I_x(1/2, df/2) where t squared is below df and I_x(df/2, 1/2) elsewhere.
//
pub fn student_t_cdf(t: f64, degrees: f64) f64 {
    const squared = t * t;
    const denominator = degrees + squared;
    if (squared < degrees) {
        const ibeta = regularized_incomplete_beta(0.5, degrees / 2, squared / denominator);
        if (t >= 0) {
            return 0.5 + 0.5 * ibeta;
        }
        return 0.5 - 0.5 * ibeta;
    }
    const ibeta = regularized_incomplete_beta(degrees / 2, 0.5, degrees / denominator);
    if (t >= 0) {
        return 1 - 0.5 * ibeta;
    }
    return 0.5 * ibeta;
}

//
// Node's positive t quantile for an upper-tail probability `p`: a bound doubled from one
// until the lower tail at its negative falls to p, then 100 bisection steps.
//
pub fn student_t_upper_quantile(p: f64, degrees: f64) f64 {
    var low: f64 = 0;
    var high: f64 = 1;
    while (student_t_cdf(-high, degrees) > p) {
        high *= 2;
    }
    var step: u32 = 0;
    while (step < 100) : (step += 1) {
        const middle = (low + high) / 2;
        if (student_t_cdf(-middle, degrees) > p) {
            low = middle;
        } else {
            high = middle;
        }
    }
    return (low + high) / 2;
}

//
// Returns the natural logarithm of the gamma function at `value`, above
// zero, by the Lanczos approximation with the reflection formula below one
// half.
//
pub fn log_gamma(value: f64) f64 {
    assert(value > 0);
    const coefficients = [_]f64{
        0.99999999999980993, 676.5203681218851, -1259.1392167224028,
        771.32342877765313, -176.61502916214059, 12.507343278686905,
        -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7,
    };
    if (value < 0.5) {
        const reflected = @log(std.math.pi) - @log(@sin(std.math.pi * value)) -
            log_gamma(1 - value);
        assert(reflected == reflected);
        return reflected;
    }
    const shifted = value - 1;
    var sum = coefficients[0];
    var index: usize = 1;
    while (index < coefficients.len) : (index += 1) {
        sum += coefficients[index] / (shifted + @as(f64, @floatFromInt(index)));
    }
    const t = shifted + 7.5;
    const result = 0.5 * @log(2 * std.math.pi) + (shifted + 0.5) * @log(t) - t + @log(sum);
    assert(result == result);
    return result;
}

//
// percentileCI(percentile, options): an object with no prototype of the
// value at the percentile and the lower and upper values of its confidence
// interval at the confidence options.confidence gives, taken from the order
// statistics around the percentile count. The percentile is checked before
// the options, as node checks them.
//
pub fn histogram_percentile_ci(
    rt: *Runtime,
    state: Value,
    held: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(held));
    const percentile = try validate_percentile(rt, state, argument(call, 0));
    const confidence = try confidence_option(rt, state, argument(call, 1));
    const store = try histogram_store(rt, held);
    const view = node_histogram.view_of(store);
    const at: f64 = @floatFromInt(hdr.value_at_percentile(view, percentile));
    var lower = at;
    var upper = at;
    const n = store.header.total_count;
    if (n >= 2) {
        // Node's order statistics: the lower rank is the largest j whose binomial
        // probability of fewer than j values below the percentile is at most alpha / 2,
        // and the upper rank the smallest k whose is at least 1 - alpha / 2, each found
        // by binary search over [0, n].
        const p = percentile / 100.0;
        const alpha = 1 - confidence;
        var low: i64 = 0;
        var high: i64 = n;
        while (low < high) {
            const middle = low + @divTrunc(high - low + 1, 2);
            if (binomial_cdf(middle - 1, n, p) <= alpha / 2) {
                low = middle;
            } else {
                high = middle - 1;
            }
        }
        const count: f64 = @floatFromInt(n);
        const lower_percentile = @as(f64, @floatFromInt(low)) / count * 100.0;
        low = 0;
        high = n;
        while (low < high) {
            const middle = low + @divTrunc(high - low, 2);
            if (binomial_cdf(middle - 1, n, p) >= 1 - alpha / 2) {
                high = middle;
            } else {
                low = middle + 1;
            }
        }
        const upper_percentile = @as(f64, @floatFromInt(low)) / count * 100.0;
        lower = @floatFromInt(hdr.value_at_percentile(view, lower_percentile));
        upper = @floatFromInt(hdr.value_at_percentile(view, upper_percentile));
    }
    const made = object.create_object(rt, null_value);
    node_shared.define_data(rt, made, "value", number_value(at), attribute.default_data);
    node_shared.define_data(rt, made, "lower", number_value(lower), attribute.default_data);
    node_shared.define_data(rt, made, "upper", number_value(upper), attribute.default_data);
    assert(lower <= upper);
    return made;
}

//
// burnRate(sloTarget): the exponentially weighted error rate over the
// error budget the service level objective target leaves, 1 - sloTarget,
// which must be above zero and below one, as node's gives it. A histogram
// with no weighted error rate gives zero.
//
pub fn histogram_burn_rate(
    rt: *Runtime,
    state: Value,
    held: Value,
    value: Value,
) Thrown!Value {
    assert(value_module.is_object(held));
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, "sloTarget", "number", value);
    }
    const number = value_module.to_number_unchecked(value);
    if (!(number > 0)) {
        return throw_out_of_range(rt, state, "sloTarget", "> 0 && < 1", value);
    }
    if (number >= 1) {
        return throw_out_of_range(rt, state, "sloTarget", "> 0 && < 1", value);
    }
    const store = try histogram_store(rt, held);
    var error_rate: f64 = 0;
    if (store.ewma_initialized != 0) {
        error_rate = store.ewma_error_rate;
    }
    assert(number > 0);
    assert(number < 1);
    return number_value(error_rate / (1 - number));
}

//
// linearBuckets(stepSize): a Map of each bucket's upper end to how many
// values fall in it, the buckets stepping by stepSize from the smallest
// value's bucket, as node's gives it. The step size is checked as a record
// value above zero.
//
pub fn histogram_linear_buckets(
    rt: *Runtime,
    state: Value,
    held: Value,
    step: Value,
) Thrown!Value {
    assert(value_module.is_object(held));
    const step_size = try validate_bucket_size(rt, state, step, "stepSize");
    const sorted = try sorted_values_slice(rt, held);
    defer free_values_slice(rt, sorted);
    const made = try node_shared.make_map(rt);
    // HdrHistogram's linear iterator, which node walks, reports every step from the first
    // up to the one holding the largest value, the empty ones with a count of zero.
    var index: usize = 0;
    var bucket = step_size;
    while (index < sorted.len) {
        var count: f64 = 0;
        while (index < sorted.len and sorted[index] <= bucket) {
            count += 1;
            index += 1;
        }
        const pair = &.{ number_value(bucket), number_value(count) };
        _ = try node_shared.call_map(rt, made, "set", pair);
        bucket += step_size;
    }
    assert(value_module.is_object(made));
    return made;
}

//
// logBuckets(firstBucket, logBase): a Map of each bucket's upper end to how
// many values fall in it, the buckets growing by logBase from firstBucket,
// as node's gives it.
//
pub fn histogram_log_buckets(
    rt: *Runtime,
    state: Value,
    held: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(held));
    const first = try validate_bucket_size(rt, state, argument(call, 0), "firstBucket");
    const base_value = argument(call, 1);
    const base = try validate_number(rt, state, base_value, "base");
    if (base <= 1) {
        return throw_out_of_range(rt, state, "base", "> 1", base_value);
    }
    if (std.math.isNan(base)) {
        return node_shared.make_map(rt);
    }
    const sorted = try sorted_values_slice(rt, held);
    defer free_values_slice(rt, sorted);
    const made = try node_shared.make_map(rt);
    var bucket = first;
    var index: usize = 0;
    // As the linear buckets, every bucket from the first up to the one holding the largest
    // value is reported, the empty ones with a count of zero, as HdrHistogram's log
    // iterator gives them.
    while (index < sorted.len) {
        var count: f64 = 0;
        while (index < sorted.len) {
            if (sorted[index] > bucket) {
                break;
            }
            count += 1;
            index += 1;
        }
        const pair = &.{ number_value(bucket), number_value(count) };
        _ = try node_shared.call_map(rt, made, "set", pair);
        bucket *= base;
    }
    assert(base > 1);
    return made;
}

//
// Returns a bucket size argument, checked as node checks it: a number, an
// integer, and from one to the largest safe integer.
//
pub fn validate_bucket_size(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!f64 {
    assert(name.len > 0);
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, name, "number", value);
    }
    const range = ">= 1 && <= 9007199254740991";
    const number = try validate_integer(rt, state, value, name, 1, 9007199254740991.0, range);
    assert(number >= 1);
    return number;
}

//
// A comparison of this histogram with another, named by `name`: ksTest gives
// the largest difference between the two cumulative distributions, welchTest
// gives Welch's t test of the means, mannWhitneyTest gives the Mann-Whitney
// U test, and cohensD and cliffsD give the effect sizes. The other value
// must be a histogram, throwing ERR_INVALID_ARG_TYPE where it is not. The
// p-values come from the normal approximation.
//
pub fn histogram_compare(
    rt: *Runtime,
    state: Value,
    held: Value,
    call: *const NativeCall,
    name: []const u8,
) Thrown!Value {
    assert(name.len > 0);
    const other = argument(call, 0);
    if (!try is_histogram(rt, state, other)) {
        return throw_invalid_arg_type(rt, state, "other", "Histogram", other);
    }
    const other_held = histogram_state_of(rt, state, other);
    const mine = try sorted_values_slice(rt, held);
    defer free_values_slice(rt, mine);
    const theirs = try sorted_values_slice(rt, other_held);
    defer free_values_slice(rt, theirs);
    if (std.mem.eql(u8, name, "ksTest")) {
        return number_value(ks_statistic(mine, theirs));
    }
    if (std.mem.eql(u8, name, "cliffsD")) {
        return number_value(cliffs_delta(mine, theirs));
    }
    const my_stats = try histogram_stats(rt, held);
    const their_stats = try histogram_stats(rt, other_held);
    if (std.mem.eql(u8, name, "cohensD")) {
        return number_value(cohens_d(my_stats, their_stats));
    }
    if (std.mem.eql(u8, name, "mannWhitneyTest")) {
        return mann_whitney(rt, mine, theirs);
    }
    const confidence = try confidence_option(rt, state, argument(call, 1));
    return welch_test(rt, my_stats, their_stats, confidence);
}

//
// Returns the Kolmogorov-Smirnov statistic of two sorted value lists: the
// largest difference between their cumulative fractions.
//
pub fn ks_statistic(mine: []const f64, theirs: []const f64) f64 {
    assert(mine.len <= 0xffff_ffff);
    assert(theirs.len <= 0xffff_ffff);
    if (mine.len == 0 or theirs.len == 0) {
        return 0;
    }
    var largest: f64 = 0;
    var my_index: usize = 0;
    var their_index: usize = 0;
    while (my_index < mine.len or their_index < theirs.len) {
        var next = std.math.inf(f64);
        if (my_index < mine.len) {
            next = @min(next, mine[my_index]);
        }
        if (their_index < theirs.len) {
            next = @min(next, theirs[their_index]);
        }
        while (my_index < mine.len and mine[my_index] <= next) {
            my_index += 1;
        }
        while (their_index < theirs.len and theirs[their_index] <= next) {
            their_index += 1;
        }
        const difference = @abs(
            @as(f64, @floatFromInt(my_index)) / @as(f64, @floatFromInt(mine.len)) -
                @as(f64, @floatFromInt(their_index)) / @as(f64, @floatFromInt(theirs.len)),
        );
        if (difference > largest) {
            largest = difference;
        }
    }
    assert(largest >= 0);
    assert(largest <= 1);
    return largest;
}

//
// Returns Cliff's delta of two value lists: how much oftener a value of the
// first list is greater than a value of the second than the other way round,
// from -1 to 1.
//
pub fn cliffs_delta(mine: []const f64, theirs: []const f64) f64 {
    assert(mine.len <= 0xffff_ffff);
    assert(theirs.len <= 0xffff_ffff);
    if (mine.len == 0 or theirs.len == 0) {
        return 0;
    }
    var greater: f64 = 0;
    var less: f64 = 0;
    for (mine) |my_value| {
        for (theirs) |their_value| {
            if (my_value > their_value) {
                greater += 1;
            }
            if (my_value < their_value) {
                less += 1;
            }
        }
    }
    const pairs = @as(f64, @floatFromInt(mine.len)) * @as(f64, @floatFromInt(theirs.len));
    const delta = (greater - less) / pairs;
    assert(delta >= -1);
    assert(delta <= 1);
    return delta;
}

//
// Returns Cohen's d of two histograms' statistics: the difference of the
// means over the pooled standard deviation.
//
pub fn cohens_d(mine: HistogramStats, theirs: HistogramStats) f64 {
    assert(mine.count >= 0);
    assert(theirs.count >= 0);
    if (mine.count < 2 or theirs.count < 2) {
        return 0;
    }
    const my_variance = mine.stddev * mine.stddev * mine.count / (mine.count - 1);
    const their_variance = theirs.stddev * theirs.stddev * theirs.count / (theirs.count - 1);
    const pooled = @sqrt(
        ((mine.count - 1) * my_variance + (theirs.count - 1) * their_variance) /
            (mine.count + theirs.count - 2),
    );
    if (pooled == 0) {
        return 0;
    }
    const result = @abs(mine.mean - theirs.mean) / pooled;
    assert(result >= 0);
    return result;
}

//
// Makes the Mann-Whitney U test result of two value lists: the U statistic,
// its z score and the p-value from the normal approximation, in node's
// object fields.
//
pub fn mann_whitney(rt: *Runtime, mine: []const f64, theirs: []const f64) Thrown!Value {
    assert(mine.len <= 0xffff_ffff);
    assert(theirs.len <= 0xffff_ffff);
    var wins: f64 = 0;
    for (mine) |my_value| {
        for (theirs) |their_value| {
            if (my_value > their_value) {
                wins += 1;
            }
            if (my_value == their_value) {
                wins += 0.5;
            }
        }
    }
    const my_count: f64 = @floatFromInt(mine.len);
    const their_count: f64 = @floatFromInt(theirs.len);
    const u_statistic = wins;
    var z_score: f64 = 0;
    if (my_count > 0 and their_count > 0) {
        const mean_u = my_count * their_count / 2;
        const spread = @sqrt(my_count * their_count * (my_count + their_count + 1) / 12);
        if (spread > 0) {
            z_score = (u_statistic - mean_u) / spread;
        }
    }
    const made = object.create_object(rt, null_value);
    node_shared.define_data(
        rt,
        made,
        "uStatistic",
        number_value(u_statistic),
        attribute.default_data,
    );
    node_shared.define_data(rt, made, "zScore", number_value(z_score), attribute.default_data);
    node_shared.define_data(
        rt,
        made,
        "pValue",
        number_value(normal_p_value(z_score)),
        attribute.default_data,
    );
    assert(u_statistic >= 0);
    return made;
}

//
// Makes Welch's t test result of two histograms' statistics: the t
// statistic, the degrees of freedom, the p-value from the normal
// approximation, and the confidence interval of the difference of the means,
// in node's object fields.
//
pub fn welch_test(
    rt: *Runtime,
    mine: HistogramStats,
    theirs: HistogramStats,
    confidence: f64,
) Thrown!Value {
    assert(mine.count >= 0);
    assert(theirs.count >= 0);
    var t_statistic: f64 = 0;
    var degrees: f64 = 0;
    var difference: f64 = 0;
    var half_width: f64 = 0;
    var p_value: f64 = 1;
    if (mine.count > 1 and theirs.count > 1) {
        const my_variance = mine.stddev * mine.stddev * mine.count / (mine.count - 1);
        const their_variance = theirs.stddev * theirs.stddev * theirs.count / (theirs.count - 1);
        const my_term = my_variance / mine.count;
        const their_term = their_variance / theirs.count;
        const spread = @sqrt(my_term + their_term);
        difference = mine.mean - theirs.mean;
        if (spread > 0) {
            t_statistic = difference / spread;
            degrees = (my_term + their_term) * (my_term + their_term) /
                (my_term * my_term / (mine.count - 1) +
                    their_term * their_term / (theirs.count - 1));
            p_value = 2 * student_t_cdf(-@abs(t_statistic), degrees);
            half_width = student_t_upper_quantile((1 - confidence) / 2, degrees) * spread;
        }
    }
    const made = object.create_object(rt, null_value);
    node_shared.define_data(
        rt,
        made,
        "tStatistic",
        number_value(t_statistic),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "degreesOfFreedom",
        number_value(degrees),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "pValue",
        number_value(p_value),
        attribute.default_data,
    );
    const interval = object.create_object(rt, null_value);
    node_shared.define_data(
        rt,
        interval,
        "lower",
        number_value(difference - half_width),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        interval,
        "upper",
        number_value(difference + half_width),
        attribute.default_data,
    );
    node_shared.define_data(rt, made, "confidenceInterval", interval, attribute.default_data);
    assert(t_statistic >= 0);
    return made;
}

//
// Returns the two-sided p-value of a z score under the normal distribution,
// by the error function approximation node uses for its statistics.
//
pub fn normal_p_value(z_score: f64) f64 {
    assert(z_score == z_score or std.math.isNan(z_score));
    const x = @abs(z_score) / @sqrt(2.0);
    const t = 1.0 / (1.0 + 0.3275911 * x);
    const polynomial = t * (0.254829592 + t * (-0.284496736 +
        t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))));
    const erf = 1.0 - polynomial * @exp(-x * x);
    const result = 1.0 - erf;
    assert(result >= 0);
    assert(result <= 1);
    return result;
}

//
// export(): the histogram's settings and bucket values as a Uint8Array,
// which importHistogram reads back. The bytes hold a text form this module
// writes and reads: the lowest, highest and figures, then each recorded
// bucket's middle value as many times as its count, separated by commas,
// where node's bytes hold its bucket counts in its own form, so a
// histogram exported by node is not read here and the other way round.
//
pub fn histogram_export(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const store = try histogram_store(rt, held);
    var buffer: [96]u8 = undefined;
    const header_text = std.fmt.bufPrint(
        &buffer,
        "{d},{d},{d};",
        .{
            store.header.lowest_discernible_value,
            store.header.highest_trackable_value,
            store.header.significant_figures,
        },
    ) catch unreachable;
    var full = text(rt, header_text);
    const view = node_histogram.view_of(store);
    var iter = hdr.Iter.init_recorded(view);
    var first = true;
    while (iter.next()) {
        const middle = hdr.median_equivalent_value(view.header, iter.value);
        var copies: i64 = 0;
        while (copies < iter.count) : (copies += 1) {
            if (!first) {
                full = try string.concat(rt, full, text(rt, ","));
            }
            first = false;
            var value_buffer: [32]u8 = undefined;
            const value_text = std.fmt.bufPrint(&value_buffer, "{d}", .{middle}) catch unreachable;
            full = try string.concat(rt, full, text(rt, value_text));
        }
    }
    const constructor = try node_shared.read_global(rt, "Uint8Array");
    const made = try function.construct(
        rt,
        constructor,
        &.{number_value(@floatFromInt(string.length_of(full)))},
        constructor,
    );
    const units = string.units_of(rt, full);
    var index: u64 = 0;
    while (index < string.units_length(units)) : (index += 1) {
        const unit: f64 = @floatFromInt(string.unit_at(units, @intCast(index)));
        try set_typed_array_at(rt, made, index, unit);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the text of numbers joined by commas, converting each as a
// template substitution does.
//
pub fn join_numbers_text(rt: *Runtime, numbers: []const f64) Thrown!Value {
    assert(numbers.len > 0);
    var made = text(rt, "");
    for (numbers, 0..) |number, index| {
        if (index > 0) {
            made = try string.concat(rt, made, text(rt, ","));
        }
        const number_text = try conversions.to_string(rt, number_value(number));
        made = try string.concat(rt, made, number_text);
    }
    assert(value_module.is_string(made));
    return made;
}

//
// qrde(options): a promise of the quantile representation of the histogram:
// the probabilities, the quantile at each, the density of each interval
// between them, the count as a bigint, the bucket count, the corrections
// and the dequantize form, in a null-prototype object with Float64Arrays,
// as node's gives it. The options are checked as node checks them: bins or
// probabilities, not both, the probabilities from zero to one and strictly
// increasing, the dequantize form one of none, hdr and all, and cache a
// boolean. The quantiles are read from the values by interpolation where
// node's come from its buckets, and the cache option is not kept, as jsn
// works the representation out at each call.
//
pub fn histogram_qrde(
    rt: *Runtime,
    state: Value,
    held: Value,
    given_options: Value,
) Thrown!Value {
    assert(value_module.is_object(held));
    var options = given_options;
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try validate_options_object(rt, state, options);
    const given_bins = try node_shared.property(rt, options, "bins");
    const given_probabilities = try node_shared.property(rt, options, "probabilities");
    const given_dequantize = try node_shared.property(rt, options, "dequantize");
    const given_cache = try node_shared.property(rt, options, "cache");
    if (given_bins != undefined_value) {
        if (given_probabilities != undefined_value) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            const reason = text(rt, "must specify only one of \"bins\" or \"probabilities\"");
            return node_shared.throw_node_error(
                rt,
                constructor,
                &.{ text(rt, "options"), options, reason },
            );
        }
    }
    const probabilities_list = node_shared.make_array(rt);
    if (given_probabilities != undefined_value) {
        if (!object.is_array(given_probabilities)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.probabilities",
                "Array",
                given_probabilities,
            );
        }
        const count = try node_shared.array_length(rt, given_probabilities);
        if (count < 2 or count > 1001) {
            return throw_out_of_range(
                rt,
                state,
                "options.probabilities",
                ">= 2 && <= 1001",
                given_probabilities,
            );
        }
        var previous: f64 = -1;
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const item = try node_shared.array_at(rt, given_probabilities, index);
            var name_buffer: [40]u8 = undefined;
            const name = std.fmt.bufPrint(
                &name_buffer,
                "options.probabilities[{d}]",
                .{index},
            ) catch unreachable;
            const probability = try validate_number(rt, state, item, name);
            if (!(probability >= 0)) {
                return throw_out_of_range(rt, state, name, ">= 0 && <= 1", item);
            }
            if (probability > 1) {
                return throw_out_of_range(rt, state, name, ">= 0 && <= 1", item);
            }
            if (probability <= previous) {
                const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
                const reason = text(rt, "probabilities must be strictly increasing");
                return node_shared.throw_node_error(
                    rt,
                    constructor,
                    &.{ text(rt, "options.probabilities"), given_probabilities, reason },
                );
            }
            previous = probability;
            _ = try node_shared.array_push(rt, probabilities_list, item);
        }
        const first = try node_shared.array_at(rt, probabilities_list, 0);
        const last = try node_shared.array_at(rt, probabilities_list, count - 1);
        if (value_module.to_number_unchecked(first) != 0) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            const reason = text(rt, "probabilities must start at 0 and end at 1");
            return node_shared.throw_node_error(
                rt,
                constructor,
                &.{ text(rt, "options.probabilities"), given_probabilities, reason },
            );
        }
        if (value_module.to_number_unchecked(last) != 1) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            const reason = text(rt, "probabilities must start at 0 and end at 1");
            return node_shared.throw_node_error(
                rt,
                constructor,
                &.{ text(rt, "options.probabilities"), given_probabilities, reason },
            );
        }
    } else {
        var bins: f64 = 100;
        if (given_bins != undefined_value) {
            bins = try validate_integer(
                rt,
                state,
                given_bins,
                "options.bins",
                1,
                1000,
                ">= 1 && <= 1000",
            );
        }
        const bin_count: u64 = @intFromFloat(bins);
        var index: u64 = 0;
        while (index <= bin_count) : (index += 1) {
            const probability = @as(f64, @floatFromInt(index)) / bins;
            _ = try node_shared.array_push(rt, probabilities_list, number_value(probability));
        }
    }
    var dequantize = text(rt, "hdr");
    if (given_dequantize != undefined_value) {
        var known = false;
        if (value_module.is_string(given_dequantize)) {
            const forms = [_][]const u8{ "none", "hdr", "all" };
            for (forms) |form| {
                if (string.equals_latin1(rt, given_dequantize, form)) {
                    known = true;
                }
            }
        }
        if (!known) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            const reason = text(rt, "must be one of \"none\", \"hdr\" or \"all\"");
            return node_shared.throw_node_error(
                rt,
                constructor,
                &.{ text(rt, "options.dequantize"), given_dequantize, reason },
            );
        }
        dequantize = given_dequantize;
    }
    if (given_cache != undefined_value) {
        if (!value_module.is_boolean(given_cache)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.cache",
                "boolean",
                given_cache,
            );
        }
    }
    const sorted = try sorted_values_slice(rt, held);
    defer free_values_slice(rt, sorted);
    const probability_count = try node_shared.array_length(rt, probabilities_list);
    const probabilities = try make_float64_array(rt, probability_count);
    const quantiles = try make_float64_array(rt, probability_count);
    const densities = try make_float64_array(rt, probability_count - 1);
    var index: u64 = 0;
    while (index < probability_count) : (index += 1) {
        const item = try node_shared.array_at(rt, probabilities_list, index);
        const probability = value_module.to_number_unchecked(item);
        try set_typed_array_at(rt, probabilities, index, probability);
        const quantile = interpolated_quantile(sorted, probability);
        try set_typed_array_at(rt, quantiles, index, quantile);
        if (index + 1 < probability_count) {
            const next_item = try node_shared.array_at(rt, probabilities_list, index + 1);
            const next_probability = value_module.to_number_unchecked(next_item);
            const next = interpolated_quantile(sorted, next_probability);
            var density: f64 = 0;
            if (next > quantile) {
                density = (next_probability - probability) / (next - quantile);
            }
            try set_typed_array_at(rt, densities, index, density);
        }
    }
    const made = object.create_object(rt, null_value);
    node_shared.define_data(rt, made, "probabilities", probabilities, attribute.default_data);
    node_shared.define_data(rt, made, "quantiles", quantiles, attribute.default_data);
    node_shared.define_data(rt, made, "densities", densities, attribute.default_data);
    const count: f64 = @floatFromInt(sorted.len);
    const count_value = bigint.from_number(rt, count);
    node_shared.define_data(rt, made, "count", count_value, attribute.default_data);
    node_shared.define_data(rt, made, "bucketCount", number_value(count), attribute.default_data);
    node_shared.define_data(rt, made, "corrections", number_value(0), attribute.default_data);
    node_shared.define_data(rt, made, "dequantize", dequantize, attribute.default_data);
    const promise_constructor = try node_shared.read_global(rt, "Promise");
    const resolved = try node_shared.call_method(rt, promise_constructor, "resolve", &.{made});
    assert(value_module.is_object(resolved));
    return resolved;
}

//
// Returns the quantile of sorted values at a probability from zero to one,
// interpolating between the values around it.
//
pub fn interpolated_quantile(sorted: []const f64, probability: f64) f64 {
    assert(probability >= 0);
    assert(probability <= 1);
    if (sorted.len == 0) {
        return 0;
    }
    if (sorted.len == 1) {
        return sorted[0];
    }
    const position = probability * @as(f64, @floatFromInt(sorted.len - 1));
    const below: usize = @intFromFloat(@floor(position));
    const above = @min(below + 1, sorted.len - 1);
    const fraction = position - @floor(position);
    const result = sorted[below] + fraction * (sorted[above] - sorted[below]);
    assert(result >= sorted[0]);
    return result;
}

//
// Makes a Float64Array of the given length, zero filled.
//
pub fn make_float64_array(rt: *Runtime, length: u64) Thrown!Value {
    assert(length <= 0xffff_ffff);
    const constructor = try node_shared.read_global(rt, "Float64Array");
    const made = try function.construct(
        rt,
        constructor,
        &.{number_value(@floatFromInt(length))},
        constructor,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Stores a number at an index of a typed array.
//
pub fn set_typed_array_at(rt: *Runtime, target: Value, index: u64, number: f64) Thrown!void {
    assert(value_module.is_object(target));
    assert(index <= 0xffff_ffff);
    try object.set_property(rt, target, object.index_key(@intCast(index)), number_value(number));
    const read_back = try object.get_property(rt, target, object.index_key(@intCast(index)));
    assert(value_module.is_number(read_back));
}

//
// toJSON(): an object of the histogram's readings in node's order, count,
// min, max, mean, exceeds, stddev, skewness, kurtosis, the exponentially
// weighted readings, and the percentiles as an object keyed by percentile,
// each read from the object it is called on as node reads them, with no
// check that it is a histogram.
//
pub fn histogram_to_json(rt: *Runtime, state: Value, instance: Value) Thrown!Value {
    assert(instance != value_module.empty_value);
    _ = state;
    const made = object.create_plain_object(rt);
    const fields = [_][]const u8{
        "count", "min", "max", "mean", "exceeds", "stddev", "skewness",
        "kurtosis", "ewmaMean", "ewmaStddev", "ewmaErrorRate",
    };
    for (fields) |name| {
        const value = try node_shared.property(rt, instance, name);
        node_shared.define_data(rt, made, name, value, attribute.default_data);
    }
    const percentiles = try node_shared.property(rt, instance, "percentiles");
    const object_constructor = try node_shared.read_global(rt, "Object");
    const percentile_object = try node_shared.call_method(
        rt,
        object_constructor,
        "fromEntries",
        &.{percentiles},
    );
    node_shared.define_data(rt, made, "percentiles", percentile_object, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// The messaging clone method of a histogram: an object holding the data and
// the deserialize information node gives for a structured clone, the handle
// the histogram holds and the cloned class name for its kind. jsn's
// structuredClone does not call it, so a histogram cannot be cloned with
// structuredClone in jsn, as docs/perf-hooks.md explains.
//
pub fn histogram_clone_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try this_histogram(rt, state, call.this);
    const kind = try field(rt, held, "kind");
    const data = object.create_plain_object(rt);
    const handle_symbol = try node_shared.state_get(rt, state, "handleSymbol");
    const handle = try object.get_property(rt, call.this, handle_symbol);
    node_shared.define_data(rt, data, "handle", handle, attribute.default_data);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "data", data, attribute.default_data);
    var info: []const u8 = "internal/histogram:ClonedHistogram";
    if (string.equals_latin1(rt, kind, "recordable")) {
        info = "internal/histogram:ClonedRecordableHistogram";
    }
    node_shared.define_data(
        rt,
        made,
        "deserializeInfo",
        text(rt, info),
        attribute.default_data,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// The messaging deserialize method of a histogram: reads the handle from the
// data it is given, throwing where the data is undefined, and returns
// undefined, as node's does. The histogram keeps the values it holds,
// because jsn's structuredClone does not call it.
//
pub fn histogram_deserialize_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try this_histogram(rt, state, call.this);
    const data = argument(call, 0);
    if (data == undefined_value) {
        const message = "Cannot destructure property 'handle' of 'undefined' as it is undefined.";
        return errors.throw_type_error(rt, message);
    }
    if (data == null_value) {
        const message = "Cannot destructure property 'handle' of 'null' as it is null.";
        return errors.throw_type_error(rt, message);
    }
    _ = try node_shared.property(rt, data, "handle");
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// The inspect method of a histogram: the Histogram name and an object of its
// readings inspected, as node gives it. The percentiles stay a Map, as
// node's inspect shows them.
//
pub fn histogram_inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try this_histogram(rt, state, call.this);
    const stats = try histogram_stats(rt, held);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "min", number_value(stats.min), attribute.default_data);
    node_shared.define_data(rt, made, "max", number_value(stats.max), attribute.default_data);
    node_shared.define_data(rt, made, "mean", number_value(stats.mean), attribute.default_data);
    const store = try histogram_store(rt, held);
    const exceeds = number_value(@floatFromInt(store.exceeds));
    node_shared.define_data(rt, made, "exceeds", exceeds, attribute.default_data);
    node_shared.define_data(
        rt,
        made,
        "stddev",
        number_value(stats.stddev),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "skewness",
        number_value(stats.skewness),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "kurtosis",
        number_value(stats.kurtosis),
        attribute.default_data,
    );
    node_shared.define_data(rt, made, "count", number_value(stats.count), attribute.default_data);
    const percentiles = try percentiles_map(rt, state, held, false);
    node_shared.define_data(rt, made, "percentiles", percentiles, attribute.default_data);
    assert(value_module.is_object(made));
    return format_inspect(rt, call, "Histogram", made, false);
}

//
// enable() of an event loop delay histogram: starts the interval timer that
// records the delay, unreferenced so it does not keep the program running,
// and gives true where it started and false where it was already enabled, as
// node's does.
//
pub fn enable_eld(rt: *Runtime, state: Value, instance: Value, held: Value) Thrown!Value {
    assert(value_module.is_object(instance));
    if (try boolean_field(rt, held, "enabled")) {
        return boolean_value(false);
    }
    set_field(rt, held, "enabled", boolean_value(true));
    set_field(rt, held, "lastTick", number_value(now_milliseconds(rt)));
    const tick = define.create_function(rt, eld_tick_body, text(rt, "eldTick"), 0);
    define.slots_of(tick)[0] = state;
    define.slots_of(tick)[1] = instance;
    const resolution = try number_field(rt, held, "resolution");
    const set_interval = try node_shared.state_get(rt, state, "setInterval");
    const timer = try function.call(
        rt,
        set_interval,
        undefined_value,
        &.{ tick, number_value(resolution) },
    );
    set_field(rt, held, "timer", timer);
    if (value_module.is_object(timer)) {
        const unref = try node_shared.property(rt, timer, "unref");
        if (object.is_callable(unref)) {
            _ = try function.call(rt, unref, timer, &.{});
        }
    }
    assert(object.is_callable(tick));
    return boolean_value(true);
}

//
// disable() of an event loop delay histogram: stops the interval timer and
// gives true where it stopped and false where it was not enabled.
//
pub fn disable_eld(rt: *Runtime, state: Value, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    if (!try boolean_field(rt, held, "enabled")) {
        return boolean_value(false);
    }
    set_field(rt, held, "enabled", boolean_value(false));
    const timer = try field(rt, held, "timer");
    if (timer != null_value) {
        const clear_interval = try node_shared.state_get(rt, state, "clearInterval");
        _ = try function.call(rt, clear_interval, undefined_value, &.{timer});
    }
    set_field(rt, held, "timer", null_value);
    assert(value_module.is_object(held));
    return boolean_value(true);
}

//
// The Symbol.dispose method of an event loop delay histogram: disables it
// and returns undefined, as node's does.
//
pub fn eld_dispose_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try this_histogram_kind(rt, state, call.this, "ELDHistogram");
    _ = try disable_eld(rt, state, held);
    assert(value_module.is_object(held));
    return undefined_value;
}

//
// One tick of the event loop delay monitor: records the nanoseconds the tick
// was delayed beyond the resolution, as node's monitor records the delay of
// its interval, and remembers the tick time for the next one.
//
pub fn eld_tick_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const instance = define.slots_of(call.callee)[1];
    assert(value_module.is_object(instance));
    const held = try this_histogram(rt, state, instance);
    if (!try boolean_field(rt, held, "enabled")) {
        return undefined_value;
    }
    const last = try number_field(rt, held, "lastTick");
    const resolution = try number_field(rt, held, "resolution");
    const now = now_milliseconds(rt);
    set_field(rt, held, "lastTick", number_value(now));
    const delay = @max(now - last - resolution, 0) + resolution;
    try record_histogram_value(rt, state, instance, hdr.to_int64(@floor(delay * 1_000_000.0)));
    assert(now >= last);
    return undefined_value;
}

//
// Makes the module functions and keeps each in the shared state under its
// export name: monitorEventLoopDelay, eventLoopUtilization, timerify,
// createHistogram, createSlidingWindowHistogram and importHistogram, each a
// function declaration form with node's name and length. The
// eventLoopUtilization and timerify functions are the same values the
// Performance prototype holds, as node's are.
//
pub fn create_module_functions(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const performance_class = try node_shared.state_get(rt, state, "Performance");
    const prototype = try prototype_of(rt, performance_class);
    const utilization = try node_shared.property(rt, prototype, "eventLoopUtilization");
    node_shared.state_set(rt, state, "eventLoopUtilization", utilization);
    const timerify = try node_shared.property(rt, prototype, "timerify");
    node_shared.state_set(rt, state, "timerify", timerify);
    const monitor = node_shared.make_plain_function(
        rt,
        monitor_event_loop_delay_body,
        "monitorEventLoopDelay",
        0,
        state,
    );
    node_shared.state_set(rt, state, "monitorEventLoopDelay", monitor);
    const create = node_shared.make_plain_function(
        rt,
        create_histogram_body,
        "createHistogram",
        0,
        state,
    );
    node_shared.state_set(rt, state, "createHistogram", create);
    const sliding = node_shared.make_plain_function(
        rt,
        create_sliding_histogram_body,
        "createSlidingWindowHistogram",
        1,
        state,
    );
    node_shared.state_set(rt, state, "createSlidingWindowHistogram", sliding);
    const import_function = node_shared.make_plain_function(
        rt,
        import_histogram_body,
        "importHistogram",
        1,
        state,
    );
    node_shared.state_set(rt, state, "importHistogram", import_function);
    assert(object.is_callable(monitor));
}

//
// monitorEventLoopDelay(options): an ELDHistogram recording the event loop
// delay every resolution milliseconds, ten by default, or once an iteration
// where samplePerIteration is set. The options are destructured and checked
// as node checks them: samplePerIteration a boolean, resolution an integer
// from one, and lowest, highest and figures as createHistogram checks them,
// with the lowest a thousand where the delay is by interval. jsn records
// the delay with an interval timer where node counts it in the loop, so the
// readings are its own.
//
pub fn monitor_event_loop_delay_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try validate_options_object(rt, state, options);
    const given_sample = try node_shared.property(rt, options, "samplePerIteration");
    const given_resolution = try node_shared.property(rt, options, "resolution");
    var sample_per_iteration = false;
    if (given_sample != undefined_value) {
        if (!value_module.is_boolean(given_sample)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.samplePerIteration",
                "boolean",
                given_sample,
            );
        }
        sample_per_iteration = conversions.to_boolean(given_sample);
    }
    var resolution: f64 = 10;
    if (given_resolution != undefined_value) {
        const range = ">= 1 && <= 9007199254740991";
        resolution = try validate_integer(
            rt,
            state,
            given_resolution,
            "options.resolution",
            1,
            9007199254740991.0,
            range,
        );
    }
    var lowest: i64 = 1000;
    if (sample_per_iteration) {
        lowest = 1;
    }
    const settings = try histogram_settings(
        rt,
        state,
        options,
        lowest,
        std.math.maxInt(i64),
        3,
    );
    const held = try make_histogram_state(
        rt,
        "eld",
        settings.lowest,
        settings.highest,
        settings.figures,
        0,
        0,
    );
    set_field(rt, held, "resolution", number_value(resolution));
    set_field(rt, held, "samplePerIteration", boolean_value(sample_per_iteration));
    const made = try create_histogram_instance(rt, state, "ELDHistogram", held);
    assert(resolution >= 1);
    return made;
}

//
// The lowest, highest and figures settings of a histogram, read and checked
// by histogram_settings.
//
pub const HistogramSettings = struct {
    //
    // The lowest value recorded without exceeding.
    //
    lowest: i64,

    //
    // The highest value recorded without exceeding.
    //
    highest: i64,

    //
    // The figures of precision.
    //
    figures: i32,
};

//
// Reads the lowest, highest and figures options in that order, with the
// defaults given, and checks them as node's validateHistogramOptions does.
//
pub fn histogram_settings(
    rt: *Runtime,
    state: Value,
    options: Value,
    default_lowest: i64,
    default_highest: i64,
    default_figures: i32,
) Thrown!HistogramSettings {
    assert(value_module.is_object(options));
    const given_lowest = try node_shared.property(rt, options, "lowest");
    const given_highest = try node_shared.property(rt, options, "highest");
    const given_figures = try node_shared.property(rt, options, "figures");
    return histogram_settings_values(
        rt,
        state,
        given_lowest,
        given_highest,
        given_figures,
        default_lowest,
        default_highest,
        default_figures,
    );
}

//
// createHistogram(options): a RecordableHistogram with the lowest and
// highest values it records, the figures of precision, and the half-life
// and threshold of its exponentially weighted readings, destructured and
// checked as node checks them. It counts recorded values in buckets of the
// precision figures gives, as node's histogram does.
//
pub fn create_histogram_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try validate_options_object(rt, state, options);
    const given_lowest = try node_shared.property(rt, options, "lowest");
    const given_highest = try node_shared.property(rt, options, "highest");
    const given_figures = try node_shared.property(rt, options, "figures");
    const given_half_life = try node_shared.property(rt, options, "halfLife");
    const given_threshold = try node_shared.property(rt, options, "threshold");
    const settings = try histogram_settings_values(
        rt,
        state,
        given_lowest,
        given_highest,
        given_figures,
        1,
        9007199254740991,
        3,
    );
    var half_life: f64 = 0;
    if (given_half_life != undefined_value) {
        half_life = try validate_number(rt, state, given_half_life, "options.halfLife");
        if (half_life < 0) {
            return throw_out_of_range(
                rt,
                state,
                "options.halfLife",
                ">= 0",
                given_half_life,
            );
        }
    }
    var threshold: f64 = 0;
    if (given_threshold != undefined_value) {
        threshold = try validate_number(rt, state, given_threshold, "options.threshold");
        if (threshold < 0) {
            return throw_out_of_range(
                rt,
                state,
                "options.threshold",
                ">= 0",
                given_threshold,
            );
        }
    }
    const held = try make_histogram_state(
        rt,
        "recordable",
        settings.lowest,
        settings.highest,
        settings.figures,
        half_life,
        hdr.to_int64(threshold),
    );
    const made = try create_histogram_instance(rt, state, "RecordableHistogram", held);
    assert(settings.lowest >= 1);
    return made;
}

//
// Checks the lowest, highest and figures values already read from an
// options object, as node's validateHistogramOptions checks them: each
// bound a safe integer from one or a bigint from 1n to the largest signed
// 64-bit integer, the highest at least twice the lowest, and figures an
// integer from one to five, in that order.
//
pub fn histogram_settings_values(
    rt: *Runtime,
    state: Value,
    given_lowest: Value,
    given_highest: Value,
    given_figures: Value,
    default_lowest: i64,
    default_highest: i64,
    default_figures: i32,
) Thrown!HistogramSettings {
    assert(value_module.is_object(state));
    var lowest = default_lowest;
    if (given_lowest != undefined_value) {
        lowest = try histogram_bound(rt, state, given_lowest, "options.lowest");
    }
    var highest = default_highest;
    var highest_given = number_value(@floatFromInt(default_highest));
    if (given_highest != undefined_value) {
        highest = try histogram_bound(rt, state, given_highest, "options.highest");
        highest_given = given_highest;
    }
    if (@as(i128, highest) < 2 * @as(i128, lowest)) {
        const range = try lowest_range_text(rt, lowest);
        return throw_out_of_range(rt, state, "options.highest", range, highest_given);
    }
    var figures = default_figures;
    if (given_figures != undefined_value) {
        const number = try validate_integer(
            rt,
            state,
            given_figures,
            "options.figures",
            1,
            5,
            ">= 1 && <= 5",
        );
        figures = @intFromFloat(number);
    }
    assert(lowest >= 1);
    assert(@as(i128, highest) >= 2 * @as(i128, lowest));
    return .{
        .lowest = lowest,
        .highest = highest,
        .figures = figures,
    };
}

//
// Returns a lowest or highest histogram option as a signed 64-bit integer,
// checked as node's validateHistogramOptions checks it: a safe integer
// from one, or a bigint from 1n to the largest signed 64-bit integer,
// throwing ERR_INVALID_ARG_TYPE or ERR_OUT_OF_RANGE where it is not.
//
pub fn histogram_bound(
    rt: *Runtime,
    state: Value,
    given: Value,
    name: []const u8,
) Thrown!i64 {
    assert(name.len > 0);
    if (value_module.is_bigint(given)) {
        const integer = node_histogram.bigint_to_int64(given);
        if (integer == null or integer.? < 1) {
            const range = ">= 1n && <= 9223372036854775807n";
            return throw_out_of_range(rt, state, name, range, given);
        }
        assert(integer.? >= 1);
        return integer.?;
    }
    const range = ">= 1 && <= 9007199254740991";
    const number = try validate_integer(rt, state, given, name, 1, 9007199254740991.0, range);
    assert(number >= 1);
    return @intFromFloat(number);
}

//
// Returns the text of the range a highest option must be in, naming twice
// the lowest value as a bigint, as node's error names it. The text is read
// from a string this module made, which lives in the error message the
// caller builds from it at once.
//
pub fn lowest_range_text(rt: *Runtime, lowest: i64) Thrown![]const u8 {
    assert(lowest >= 1);
    var buffer: [48]u8 = undefined;
    const twice_text = std.fmt.bufPrint(&buffer, "{d}", .{2 * @as(i128, lowest)}) catch unreachable;
    const twice = text(rt, twice_text);
    const prefix = try string.concat(rt, text(rt, ">= 2 * options.lowest ("), twice);
    const full = try string.concat(rt, prefix, text(rt, "n)"));
    assert(value_module.is_string(full));
    return latin1_bytes(rt, full);
}

//
// createSlidingWindowHistogram(options): a SlidingWindowHistogram of the
// given chunks, each of a chunkDuration in milliseconds or a
// recordsPerChunk count, exactly one of the two, with the lowest, highest
// and figures settings, destructured and checked as node checks them: the
// options object itself, chunks an integer from one to 1024, the settings,
// then the one chunk size. Its snapshot gives the values in the window.
//
pub fn create_sliding_histogram_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    try validate_options_object(rt, state, options);
    const given_chunks = try node_shared.property(rt, options, "chunks");
    const given_duration = try node_shared.property(rt, options, "chunkDuration");
    const given_records = try node_shared.property(rt, options, "recordsPerChunk");
    const given_lowest = try node_shared.property(rt, options, "lowest");
    const given_highest = try node_shared.property(rt, options, "highest");
    const given_figures = try node_shared.property(rt, options, "figures");
    const chunks = try validate_integer(
        rt,
        state,
        given_chunks,
        "options.chunks",
        1,
        1024,
        ">= 1 && <= 1024",
    );
    const settings = try histogram_settings_values(
        rt,
        state,
        given_lowest,
        given_highest,
        given_figures,
        1,
        9007199254740991,
        3,
    );
    const has_duration = given_duration != undefined_value;
    const has_records = given_records != undefined_value;
    if (has_duration == has_records) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        const reason = text(
            rt,
            "must specify exactly one of \"chunkDuration\" or \"recordsPerChunk\"",
        );
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{ text(rt, "options"), options, reason },
        );
    }
    const held = try make_histogram_state(
        rt,
        "sliding",
        settings.lowest,
        settings.highest,
        settings.figures,
        0,
        0,
    );
    set_field(rt, held, "chunks", number_value(chunks));
    if (has_duration) {
        const duration = try validate_integer(
            rt,
            state,
            given_duration,
            "options.chunkDuration",
            1,
            18446744073709.0,
            ">= 1 && <= 18446744073709",
        );
        set_field(rt, held, "chunkDuration", number_value(duration));
    } else {
        const records = try validate_integer(
            rt,
            state,
            given_records,
            "options.recordsPerChunk",
            1,
            9007199254740991.0,
            ">= 1 && <= 9007199254740991",
        );
        set_field(rt, held, "recordsPerChunk", number_value(records));
    }
    const made = try create_histogram_instance(rt, state, "SlidingWindowHistogram", held);
    assert(chunks >= 1);
    return made;
}

//
// Returns the text the bytes of an exported histogram hold, reading each
// byte as one Latin-1 character, as export wrote them.
//
pub fn decode_exported_bytes(rt: *Runtime, data: Value) Thrown!Value {
    assert(value_module.is_object(data));
    const length_value = try node_shared.property(rt, data, "byteLength");
    assert(value_module.is_number(length_value));
    const length: u64 = @intFromFloat(value_module.to_number_unchecked(length_value));
    var decoded = text(rt, "");
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const byte = try object.get_property(rt, data, object.index_key(@intCast(index)));
        assert(value_module.is_number(byte));
        const units = [_]u16{@intFromFloat(value_module.to_number_unchecked(byte))};
        const character = string.string_from_utf16(rt, &units);
        decoded = try string.concat(rt, decoded, character);
    }
    assert(value_module.is_string(decoded));
    return decoded;
}

//
// importHistogram(data): a RecordableHistogram read from the bytes export
// gave, throwing ERR_INVALID_ARG_TYPE where the data is not a Uint8Array.
//
pub fn import_histogram_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = argument(call, 0);
    if (!try is_uint8_array(rt, data)) {
        return throw_invalid_arg_type(rt, state, "data", "Uint8Array", data);
    }
    const decoded = try decode_exported_bytes(rt, data);
    const held = try parse_exported_histogram(rt, state, decoded);
    const made = try create_histogram_instance(rt, state, "RecordableHistogram", held);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns whether a value is a Uint8Array, by its prototype chain holding
// Uint8Array.prototype, which a Buffer's chain also holds and another typed
// array's does not.
//
pub fn is_uint8_array(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const constructor = try node_shared.read_global(rt, "Uint8Array");
    const uint8_prototype = try prototype_of(rt, constructor);
    var prototype = try object.get_prototype_of(rt, value);
    var steps: u64 = 0;
    while (steps < 16) : (steps += 1) {
        if (prototype == uint8_prototype) {
            return true;
        }
        if (!value_module.is_object(prototype)) {
            return false;
        }
        prototype = try object.get_prototype_of(rt, prototype);
    }
    assert(steps == 16);
    return false;
}

//
// Reads the text form export wrote, the settings and the bucket values,
// into the held state of a recordable histogram, recording each value into
// its bucket counts. Text in another form, node's own export bytes among
// them, throws the ERR_INVALID_ARG_VALUE node throws for invalid export
// data, as jsn's export form is its own.
//
pub fn parse_exported_histogram(rt: *Runtime, state: Value, decoded: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(decoded));
    const parts = try node_shared.call_method(rt, decoded, "split", &.{text(rt, ";")});
    if (try node_shared.array_length(rt, parts) != 2) {
        const message = text(rt, "Invalid histogram export data");
        return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_VALUE", message);
    }
    const settings = try node_shared.array_at(rt, parts, 0);
    const setting_parts = try node_shared.call_method(rt, settings, "split", &.{text(rt, ",")});
    if (try node_shared.array_length(rt, setting_parts) != 3) {
        const message = text(rt, "Invalid histogram export data");
        return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_VALUE", message);
    }
    const lowest = try parse_integer_text(rt, try node_shared.array_at(rt, setting_parts, 0));
    const highest = try parse_integer_text(rt, try node_shared.array_at(rt, setting_parts, 1));
    const figures = try parse_integer_text(rt, try node_shared.array_at(rt, setting_parts, 2));
    if (lowest < 1 or figures < 1 or figures > 5) {
        const message = text(rt, "Invalid histogram export data");
        return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_VALUE", message);
    }
    const held = try make_histogram_state(
        rt,
        "recordable",
        lowest,
        highest,
        @intCast(figures),
        0,
        0,
    );
    const store = try histogram_store(rt, held);
    const values_text = try node_shared.array_at(rt, parts, 1);
    if (string.length_of(values_text) > 0) {
        const value_parts = try node_shared.call_method(
            rt,
            values_text,
            "split",
            &.{text(rt, ",")},
        );
        const count = try node_shared.array_length(rt, value_parts);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const item = try node_shared.array_at(rt, value_parts, index);
            const value = try parse_integer_text(rt, item);
            if (value < 0) {
                const message = text(rt, "Invalid histogram export data");
                return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_VALUE", message);
            }
            node_histogram.record_value(store, value);
        }
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Returns the signed 64-bit integer a text value holds in decimal, or
// throws the ERR_INVALID_ARG_VALUE invalid export data throws where it
// holds no such integer.
//
pub fn parse_integer_text(rt: *Runtime, value: Value) Thrown!i64 {
    assert(value_module.is_string(value));
    const bytes = latin1_bytes(rt, value);
    const parsed = std.fmt.parseInt(i64, bytes, 10) catch {
        const message = text(rt, "Invalid histogram export data");
        return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_VALUE", message);
    };
    assert(bytes.len > 0);
    return parsed;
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
}
