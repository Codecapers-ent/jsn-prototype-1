//
// Implements node:internal/histogram in Zig: the Histogram and RecordableHistogram classes,
// createHistogram and isHistogram, translated from node v26.15.0's lib/internal/histogram.js,
// with the native histogram it wraps translated from src/histogram.cc and histogram-inl.h.
// hdr-histogram.zig is the HdrHistogram_c library the native histogram counts with.
//
// A histogram keeps its native state under its own kHandle symbol, as node's does, but the
// handle is an empty object, not one with methods: under a private name, which no program can
// reach, it holds an ArrayBuffer with a Store and the counts after it. node:perf_hooks gives
// createHistogram as a module.
//
// Not translated yet, as docs/scope.md lists: meanCI, export, burnRate, ksTest, welchTest,
// mannWhitneyTest, cohensD, cliffsD, linearBuckets, logBuckets, percentileCI,
// percentilesAt, qrde, snapshot and diff, createSlidingWindowHistogram, importHistogram,
// and cloning or transferring a histogram. node-modules.zig evaluates the module by calling
// evaluate_histogram here. docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const builtin = @import("builtin");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const hdr = @import("../hdr-histogram.zig");
const node_crypto = @import("node-crypto.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const node_util = @import("node-util.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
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
// The names node:internal/histogram exports.
//
pub const export_names = [_][]const u8{
    "Histogram",
    "RecordableHistogram",
    "createHistogram",
    "isHistogram",
};

//
// The error constructors and validators the module reads from node:internal/errors.
//
const error_names = [_][]const u8{
    "ERR_ILLEGAL_CONSTRUCTOR",
    "ERR_INVALID_ARG_TYPE",
    "ERR_INVALID_THIS",
    "ERR_OUT_OF_RANGE",
    "inspect",
    "validateInteger",
    "validateNumber",
    "validateObject",
};

//
// Number.MAX_SAFE_INTEGER, the default highest value and the largest number a histogram
// option or a recorded number may be.
//
const max_safe_integer: f64 = 9007199254740991;

//
// The native histogram's state besides its counts, node's Histogram class: the values it
// could not record, the time of the last recordDelta, how often it was reset, the moving
// averages and the hdr_histogram fields. The counts follow it in the handle's bytes.
//
pub const Store = extern struct {
    exceeds: i64,
    prev: u64,
    reset_count: u64,
    ewma_alpha: f64,
    threshold: i64,
    ewma_mean: f64,
    ewma_variance: f64,
    ewma_error_rate: f64,
    ewma_initialized: u64,
    header: hdr.Header,
};

//
// Fills node:internal/histogram's exports. Its one dependency is node:internal/errors.
//
pub fn evaluate_histogram(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    try create_histogram_classes(rt, state);
    for (export_names) |name| {
        try node_modules.set_export(rt, index, name, try node_shared.state_get(rt, state, name));
    }
}

//
// Makes the module's symbols, classes and functions into `state`, which already holds the
// error constructors and validators the module reads.
//
pub fn create_histogram_classes(rt: *Runtime, state: Value) Thrown!void {
    note_platform(rt);
    node_shared.state_set(rt, state, "kHandle", symbol.create_symbol(rt, node_shared.text_value(rt, "kHandle")));
    node_shared.state_set(rt, state, "kRecordable", symbol.create_symbol(rt, node_shared.text_value(rt, "kRecordable")));
    node_shared.state_set(rt, state, "kStore", symbol.create_private_name(rt, node_shared.text_value(rt, "#store")));
    const inspect_key = try node_url.inspect_custom_key(rt);
    const histogram_class = create_histogram_class(rt, state, inspect_key);
    node_shared.state_set(rt, state, "Histogram", histogram_class);
    const recordable_class = try create_recordable_class(rt, state, histogram_class);
    node_shared.state_set(rt, state, "RecordableHistogram", recordable_class);
    node_shared.state_set(rt, state, "createHistogram", node_shared.make_plain_function(rt, create_histogram, "createHistogram", 0, state));
    node_shared.state_set(rt, state, "isHistogram", node_shared.make_plain_function(rt, is_histogram_function, "isHistogram", 1, state));
}

//
// Makes the Histogram class: an illegal constructor with the util.inspect.custom method and
// the getters and methods in node's order, none enumerable.
//
pub fn create_histogram_class(rt: *Runtime, state: Value, inspect_key: Value) Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(rt, construct_histogram, "Histogram", 0, prototype, 0, state);
    const inspect_function = define.create_function(rt, histogram_inspect, define.key_of(rt, "[nodejs.util.inspect.custom]"), 2);
    define.slots_of(inspect_function)[0] = state;
    object.define_property_with_attributes(rt, prototype, inspect_key, inspect_function, attribute.writable | attribute.configurable);
    node_shared.define_accessor_on(rt, prototype, "count", count_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "countBigInt", count_big_int_getter, null, state, false);
    _ = node_shared.define_method_on(rt, prototype, "ccdf", ccdf_method, 1, state, false);
    _ = node_shared.define_method_on(rt, prototype, "cdf", cdf_method, 1, state, false);
    _ = node_shared.define_method_on(rt, prototype, "countAt", count_at_method, 1, state, false);
    node_shared.define_accessor_on(rt, prototype, "min", min_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "minBigInt", min_big_int_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "max", max_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "maxBigInt", max_big_int_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "mean", mean_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "exceeds", exceeds_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "exceedsBigInt", exceeds_big_int_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "ewmaMean", ewma_mean_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "ewmaStddev", ewma_stddev_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "ewmaErrorRate", ewma_error_rate_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "kurtosis", kurtosis_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "skewness", skewness_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "stddev", stddev_getter, null, state, false);
    _ = node_shared.define_method_on(rt, prototype, "percentile", percentile_method, 1, state, false);
    _ = node_shared.define_method_on(rt, prototype, "percentileBigInt", percentile_big_int_method, 1, state, false);
    node_shared.define_accessor_on(rt, prototype, "percentiles", percentiles_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "percentilesBigInt", percentiles_big_int_getter, null, state, false);
    _ = node_shared.define_method_on(rt, prototype, "reset", reset_method, 0, state, false);
    node_shared.define_accessor_on(rt, prototype, "resetCount", reset_count_getter, null, state, false);
    _ = node_shared.define_method_on(rt, prototype, "toJSON", histogram_to_json, 0, state, false);
    return constructor;
}

//
// Makes the RecordableHistogram class, extending Histogram: an illegal constructor with the
// record, recordDelta, recordCorrected, subtract and add methods, none enumerable.
//
pub fn create_recordable_class(rt: *Runtime, state: Value, histogram_class: Value) Thrown!Value {
    const parent_prototype = try node_shared.property(rt, histogram_class, "prototype");
    const prototype = object.create_object(rt, parent_prototype);
    const constructor = node_shared.create_class(rt, construct_recordable, "RecordableHistogram", 0, prototype, histogram_class, state);
    _ = node_shared.define_method_on(rt, prototype, "record", record_method, 1, state, false);
    _ = node_shared.define_method_on(rt, prototype, "recordDelta", record_delta_method, 0, state, false);
    _ = node_shared.define_method_on(rt, prototype, "recordCorrected", record_corrected_method, 2, state, false);
    _ = node_shared.define_method_on(rt, prototype, "subtract", subtract_method, 1, state, false);
    _ = node_shared.define_method_on(rt, prototype, "add", add_method, 1, state, false);
    return constructor;
}

//
// The Histogram constructor: always an illegal constructor for a program, which cannot pass
// node's private kSkipThrow symbol.
//
pub fn construct_histogram(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Histogram");
    return throw_error(rt, node_shared.state_of(call), "ERR_ILLEGAL_CONSTRUCTOR", &.{});
}

//
// The RecordableHistogram constructor: an illegal constructor too, as createHistogram makes
// the histograms.
//
pub fn construct_recordable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "RecordableHistogram");
    return throw_error(rt, node_shared.state_of(call), "ERR_ILLEGAL_CONSTRUCTOR", &.{});
}

//
// Throws node's error from `name` in node:internal/errors with `arguments`.
//
pub fn throw_error(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, name);
    return node_shared.throw_node_error(rt, constructor, arguments);
}

//
// Calls the validator `name` from node:internal/errors with `value`, its argument name and
// any further arguments.
//
pub fn validate(rt: *Runtime, state: Value, name: []const u8, value: Value, label: []const u8, rest: []const Value) Thrown!void {
    const validator = try node_shared.state_get(rt, state, name);
    var arguments: [4]Value = undefined;
    arguments[0] = value;
    arguments[1] = node_shared.text_value(rt, label);
    assert(rest.len <= 2);
    for (rest, 0..) |item, position| {
        arguments[2 + position] = item;
    }
    _ = try function.call(rt, validator, undefined_value, arguments[0 .. 2 + rest.len]);
}

//
// Throws ERR_OUT_OF_RANGE for the argument `label` with the range `range` and the value
// received.
//
pub fn throw_out_of_range(rt: *Runtime, state: Value, label: []const u8, range: []const u8, received: Value) Thrown {
    return throw_error(rt, state, "ERR_OUT_OF_RANGE", &.{
        node_shared.text_value(rt, label),
        node_shared.text_value(rt, range),
        received,
    });
}

//
// Reads the property under the symbol `key` names in the state from `value`, as
// `value[key]` does.
//
pub fn get_field(rt: *Runtime, state: Value, value: Value, key: []const u8) Thrown!Value {
    const field_key = try node_shared.state_get(rt, state, key);
    if (value_module.is_nullish(value)) {
        return errors.throw_property_of_nullish(rt, value, field_key, "read");
    }
    const target = try conversions.to_object(rt, value);
    return object.get_property(rt, target, field_key);
}

//
// Returns whether `value` has a handle, isHistogram's `object?.[kHandle] !== undefined`.
//
pub fn is_histogram(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    if (value_module.is_nullish(value)) {
        return false;
    }
    return try get_field(rt, state, value, "kHandle") != undefined_value;
}

//
// isHistogram: whether its argument is a histogram.
//
pub fn is_histogram_function(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_boolean(try is_histogram(rt, node_shared.state_of(call), argument(call, 0)));
}

//
// Returns the store of the histogram `this` is, after Histogram's check that it is one.
//
pub fn this_store(rt: *Runtime, call: *const NativeCall) Thrown!*Store {
    const state = node_shared.state_of(call);
    if (!try is_histogram(rt, state, call.this)) {
        return node_shared.throw_invalid_this(rt, state, "Histogram");
    }
    return store_of_handle(rt, state, try get_field(rt, state, call.this, "kHandle"), "Histogram");
}

//
// Returns the store a handle holds, or throws ERR_INVALID_THIS for `type_name` when it is
// not a handle.
//
pub fn store_of_handle(rt: *Runtime, state: Value, handle: Value, type_name: []const u8) Thrown!*Store {
    if (!value_module.is_object(handle)) {
        return node_shared.throw_invalid_this(rt, state, type_name);
    }
    const buffer = try object.get_property(rt, handle, try node_shared.state_get(rt, state, "kStore"));
    if (!value_module.is_object(buffer) or object_layout.class_of(buffer) != .array_buffer) {
        return node_shared.throw_invalid_this(rt, state, type_name);
    }
    const bytes = typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer));
    if (bytes.len < @sizeOf(Store)) {
        return node_shared.throw_invalid_this(rt, state, type_name);
    }
    return @ptrCast(@alignCast(bytes.ptr));
}

//
// Returns the hdr_histogram a store holds: its header and the counts that follow it.
//
pub fn view_of(store: *Store) hdr.View {
    const bytes: [*]u8 = @ptrCast(store);
    const counts: [*]i64 = @ptrCast(@alignCast(bytes + @sizeOf(Store)));
    const length: usize = @intCast(store.header.counts_len);
    return .{ .header = &store.header, .counts = counts[0..length] };
}

//
// Makes a handle for a native histogram with the given options, Histogram::Create, throwing
// the native ERR_INVALID_ARG_VALUE when hdr_init rejects them.
//
pub fn create_handle(rt: *Runtime, state: Value, lowest: i64, highest: i64, figures: i32, half_life: f64, threshold: i64) Thrown!Value {
    const header = hdr.calculate_bucket_config(lowest, highest, figures) orelse {
        return node_crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid histogram options");
    };
    const counts_bytes: u64 = @as(u64, @intCast(header.counts_len)) * @sizeOf(i64);
    const size: u64 = @sizeOf(Store) + counts_bytes;
    const buffer = try typed_array_buffer.create_buffer(rt, null_value, size, size, 0);
    const bytes = typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer));
    const store: *Store = @ptrCast(@alignCast(bytes.ptr));
    store.* = .{
        .exceeds = 0,
        .prev = 0,
        .reset_count = 0,
        // alpha = 1 - 2^(-1/halfLife). With halfLife <= 0, EWMA is disabled.
        .ewma_alpha = if (half_life > 0) 1.0 - exp_rounded(-@log(@as(f64, 2.0)) / half_life) else 0,
        .threshold = threshold,
        .ewma_mean = 0,
        .ewma_variance = 0,
        .ewma_error_rate = 0,
        .ewma_initialized = 0,
        .header = header,
    };
    const handle = object.create_object(rt, null_value);
    try object.create_data_property_or_throw(rt, handle, try node_shared.state_get(rt, state, "kStore"), buffer);
    return handle;
}

//
// Returns e to the power `y`, rounded once to the nearest double as the C library's exp
// nearly always is: Zig's @exp is off by a unit in the last place for about one value in
// thirty, which would change the moving averages node prints. It works in 128-bit floats:
// `y` less the nearest multiple of ln 2, then the Taylor series, then the power of two back.
//
pub fn exp_rounded(y: f64) f64 {
    if (std.math.isNan(y)) {
        return y;
    }
    if (y < -800) {
        return 0;
    }
    if (y > 800) {
        return std.math.inf(f64);
    }
    const ln2: f128 = 0.693147180559945309417232121458176568075500134360255254120680009;
    const wide: f128 = y;
    const k = @round(wide / ln2);
    const r = wide - k * ln2;
    var term: f128 = 1;
    var sum: f128 = 1;
    var n: f128 = 1;
    while (n < 40) : (n += 1) {
        term = term * r / n;
        sum += term;
    }
    return @floatCast(std.math.ldexp(sum, @as(i32, @intFromFloat(k))));
}

//
// Whether the native histogram node runs here rounds a multiply and the add after it
// once: node's aarch64 builds, GCC's for Linux and clang's for macOS, compile with
// floating-point contraction, which turns each a * b + c of the statistics and moving
// averages into one fused multiply-add, so the last digits differ from the x86_64
// builds, which round twice. note_platform sets it when a histogram module is made.
//
pub var fuses_multiply_add: bool = false;

//
// Notes whether this platform's node fuses a multiply and an add, for multiply_add.
//
pub fn note_platform(rt: *Runtime) void {
    fuses_multiply_add = builtin.cpu.arch == .aarch64 and rt.platform.os != .windows;
}

//
// Returns a * b + c as node's native histogram works it out on this platform: rounded
// once where its build fuses the two, and twice where it does not.
//
pub fn multiply_add(a: f64, b: f64, c: f64) f64 {
    if (fuses_multiply_add) {
        return @mulAdd(f64, a, b, c);
    }
    return a * b + c;
}

//
// Folds a recorded value into the moving averages, Histogram::UpdateEwma.
//
pub fn update_ewma(store: *Store, value: f64) void {
    if (store.ewma_alpha <= 0) {
        return;
    }
    const threshold: f64 = @floatFromInt(store.threshold);
    if (store.ewma_initialized == 0) {
        store.ewma_mean = value;
        store.ewma_variance = 0;
        store.ewma_initialized = 1;
        if (store.threshold > 0) {
            store.ewma_error_rate = if (value > threshold) 1.0 else 0.0;
        }
        return;
    }
    const alpha = store.ewma_alpha;
    const diff = value - store.ewma_mean;
    store.ewma_mean = multiply_add(alpha, diff, store.ewma_mean);
    store.ewma_variance = (1.0 - alpha) * multiply_add(alpha * diff, diff, store.ewma_variance);
    if (store.threshold > 0) {
        const exceeded: f64 = if (value > threshold) 1.0 else 0.0;
        store.ewma_error_rate = multiply_add(alpha, exceeded - store.ewma_error_rate, store.ewma_error_rate);
    }
}

//
// Records `value`, Histogram::Record: a value out of range counts as an exceed.
//
pub fn record_value(store: *Store, value: i64) void {
    if (!hdr.record_value(view_of(store), value)) {
        store.exceeds += 1;
        return;
    }
    update_ewma(store, @floatFromInt(value));
}

//
// Converts a JavaScript number to int64_t as the native code's static_cast does, saturating
// at the ends and taking NaN as 0.
//
pub fn number_to_int64(number: f64) i64 {
    return hdr.to_int64(number);
}

//
// Returns a bigint's value as an int64_t, BigInt::Int64Value, or null when it does not fit.
//
pub fn bigint_to_int64(value: Value) ?i64 {
    return bigint.const_of(value).toInt(i64) catch null;
}

//
// Returns a number or bigint argument the native code takes as an int64_t, or throws the
// native ERR_OUT_OF_RANGE with `message` when it is a bigint that does not fit or the value
// is below `minimum`.
//
pub fn native_int64(rt: *Runtime, given: Value, minimum: i64, message: []const u8) Thrown!i64 {
    const value: ?i64 = if (value_module.is_bigint(given))
        bigint_to_int64(given)
    else
        number_to_int64(value_module.to_number_unchecked(given));
    if (value == null or value.? < minimum) {
        return node_crypto.throw_coded_error(rt, "RangeError", "ERR_OUT_OF_RANGE", message);
    }
    return value.?;
}

//
// The util.inspect.custom method: the histogram itself below depth 0, otherwise "Histogram"
// and its statistics inspected one level down.
//
pub fn histogram_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const depth = argument(call, 0);
    const options = argument(call, 1);
    if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
        return call.this;
    }
    const opts = object.create_plain_object(rt);
    try node_util.copy_data_properties(rt, opts, options);
    const given_depth = try node_shared.property(rt, try conversions.to_object(rt, options), "depth");
    var next_depth = null_value;
    if (!value_module.is_nullish(given_depth)) {
        next_depth = value_module.from_number(try conversions.to_number(rt, given_depth) - 1);
    }
    try object.create_data_property_or_throw(rt, opts, define.key_of(rt, "depth"), next_depth);
    const shown_names = [_][]const u8{ "min", "max", "mean", "exceeds", "stddev", "skewness", "kurtosis", "count", "percentiles" };
    const summary = object.create_plain_object(rt);
    for (shown_names) |name| {
        try node_shared.set_property(rt, summary, name, try node_shared.property(rt, try conversions.to_object(rt, call.this), name));
    }
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const shown = try function.call(rt, inspect, undefined_value, &.{ summary, opts });
    return string.concat(rt, node_shared.text_value(rt, "Histogram "), shown);
}

pub fn count_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(@floatFromInt(store.header.total_count));
}

pub fn count_big_int_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return bigint.from_integer(rt, store.header.total_count);
}

//
// Validates the number argument of cdf, ccdf and countAt and returns it as the native code
// takes it.
//
pub fn value_argument(rt: *Runtime, call: *const NativeCall) Thrown!i64 {
    const given = argument(call, 0);
    try validate(rt, node_shared.state_of(call), "validateNumber", given, "value", &.{});
    return number_to_int64(value_module.to_number_unchecked(given));
}

//
// The share of recorded values at or below `value`, Histogram::Cdf: the cumulative count
// of the first bucket that reaches it.
//
pub fn cdf_of(store: *Store, value: i64) f64 {
    const total = store.header.total_count;
    if (total == 0) {
        return 0.0;
    }
    var iter = hdr.Iter.init(view_of(store));
    while (iter.next()) {
        if (iter.highest_equivalent_value >= value) {
            return @as(f64, @floatFromInt(iter.cumulative_count)) / @as(f64, @floatFromInt(total));
        }
        if (iter.cumulative_count >= total) {
            break;
        }
    }
    return 1.0;
}

pub fn ccdf_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    const value = try value_argument(rt, call);
    return value_module.from_number(1 - cdf_of(store, value));
}

pub fn cdf_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    const value = try value_argument(rt, call);
    return value_module.from_number(cdf_of(store, value));
}

pub fn count_at_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    const value = try value_argument(rt, call);
    return value_module.from_number(@floatFromInt(hdr.count_at_value(view_of(store), value)));
}

pub fn min_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(@floatFromInt(hdr.min(view_of(store))));
}

pub fn min_big_int_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return bigint.from_integer(rt, hdr.min(view_of(store)));
}

pub fn max_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(@floatFromInt(hdr.max(view_of(store))));
}

pub fn max_big_int_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return bigint.from_integer(rt, hdr.max(view_of(store)));
}

pub fn mean_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(hdr.mean(view_of(store)));
}

pub fn exceeds_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(@floatFromInt(store.exceeds));
}

pub fn exceeds_big_int_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return bigint.from_integer(rt, store.exceeds);
}

pub fn ewma_mean_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(if (store.ewma_initialized != 0) store.ewma_mean else 0);
}

pub fn ewma_stddev_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(if (store.ewma_initialized != 0) @sqrt(store.ewma_variance) else 0);
}

pub fn ewma_error_rate_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(if (store.ewma_initialized != 0) store.ewma_error_rate else 0);
}

//
// The second and the `power`th central moments of the recorded values, each taken as the
// middle of its bucket, divided by the count, as Skewness and Kurtosis sum them.
//
pub fn moments(store: *Store, power: u32) struct { variance: f64, moment: f64 } {
    const h = view_of(store);
    const mean = hdr.mean(h);
    var m2: f64 = 0;
    var mp: f64 = 0;
    var iter = hdr.Iter.init_recorded(h);
    while (iter.next()) {
        const dev = @as(f64, @floatFromInt(hdr.median_equivalent_value(h.header, iter.value))) - mean;
        const d2 = dev * dev;
        const count: f64 = @floatFromInt(iter.count);
        m2 = multiply_add(count, d2, m2);
        mp = multiply_add(count * d2, if (power == 3) dev else d2, mp);
    }
    const n: f64 = @floatFromInt(store.header.total_count);
    return .{ .variance = m2 / n, .moment = mp / n };
}

//
// The excess kurtosis, Histogram::Kurtosis: 0 for fewer than four values or no spread.
//
pub fn kurtosis_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    if (store.header.total_count < 4) {
        return value_module.from_number(0);
    }
    const result = moments(store, 4);
    if (result.variance == 0.0) {
        return value_module.from_number(0);
    }
    return value_module.from_number(result.moment / (result.variance * result.variance) - 3.0);
}

//
// The skewness, Histogram::Skewness: 0 for fewer than three values or no spread.
//
pub fn skewness_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    if (store.header.total_count < 3) {
        return value_module.from_number(0);
    }
    const result = moments(store, 3);
    if (result.variance == 0.0) {
        return value_module.from_number(0);
    }
    return value_module.from_number(result.moment / (result.variance * @sqrt(result.variance)));
}

pub fn stddev_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(hdr.stddev(view_of(store)));
}

//
// Returns the value at the percentile argument after its checks, as percentile and
// percentileBigInt read it.
//
pub fn value_at_percentile_argument(rt: *Runtime, call: *const NativeCall) Thrown!i64 {
    const store = try this_store(rt, call);
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    try validate(rt, state, "validateNumber", given, "percentile", &.{});
    const percentile = value_module.to_number_unchecked(given);
    if (std.math.isNan(percentile) or percentile <= 0 or percentile > 100) {
        return throw_out_of_range(rt, state, "percentile", "> 0 && <= 100", given);
    }
    return hdr.value_at_percentile(view_of(store), percentile);
}

pub fn percentile_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_number(@floatFromInt(try value_at_percentile_argument(rt, call)));
}

pub fn percentile_big_int_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return bigint.from_integer(rt, try value_at_percentile_argument(rt, call));
}

//
// Returns a Map from each percentile Histogram::Percentiles walks to its value, as a number
// or, with `big`, a bigint.
//
pub fn percentiles_map(rt: *Runtime, call: *const NativeCall, big: bool) Thrown!Value {
    const store = try this_store(rt, call);
    const map = try node_shared.make_map(rt);
    var iter = hdr.Iter.init_percentiles(view_of(store), 1);
    while (iter.next()) {
        const key = value_module.from_number(iter.percentile);
        const value = if (big) bigint.from_integer(rt, iter.value) else value_module.from_number(@floatFromInt(iter.value));
        _ = try node_shared.call_map(rt, map, "set", &.{ key, value });
    }
    return map;
}

pub fn percentiles_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return percentiles_map(rt, call, false);
}

pub fn percentiles_big_int_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return percentiles_map(rt, call, true);
}

//
// reset: empties the histogram, Histogram::Reset, and counts the reset.
//
pub fn reset_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    hdr.reset(view_of(store));
    store.reset_count += 1;
    store.exceeds = 0;
    store.prev = 0;
    store.ewma_mean = 0;
    store.ewma_variance = 0;
    store.ewma_error_rate = 0;
    store.ewma_initialized = 0;
    return undefined_value;
}

pub fn reset_count_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try this_store(rt, call);
    return value_module.from_number(@floatFromInt(store.reset_count));
}

//
// toJSON: the histogram's statistics read through its own getters, with the percentiles as
// an object.
//
pub fn histogram_to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const names = [_][]const u8{ "count", "min", "max", "mean", "exceeds", "stddev", "skewness", "kurtosis", "ewmaMean", "ewmaStddev", "ewmaErrorRate" };
    const target = try conversions.to_object(rt, call.this);
    const json = object.create_plain_object(rt);
    for (names) |name| {
        try object.create_data_property_or_throw(rt, json, define.key_of(rt, name), try node_shared.property(rt, target, name));
    }
    const map = try node_shared.property(rt, target, "percentiles");
    const percentiles = object.create_plain_object(rt);
    const copy = node_shared.make_plain_function(rt, copy_entry, "copyEntry", 2, node_shared.state_of(call));
    define.slots_of(copy)[1] = percentiles;
    // MapPrototypeEntries throws for a value that is no Map; forEach then copies the entries.
    const map_prototype = runtime_state.intrinsic(rt, .map_prototype);
    const entries = try object.get_property(rt, map_prototype, define.key_of(rt, "entries"));
    _ = try function.call(rt, entries, map, &.{});
    const for_each = try object.get_property(rt, map_prototype, define.key_of(rt, "forEach"));
    _ = try function.call(rt, for_each, map, &.{copy});
    try object.create_data_property_or_throw(rt, json, define.key_of(rt, "percentiles"), percentiles);
    return json;
}

//
// The forEach callback toJSON copies the percentiles with: puts the entry on the object in
// its second slot under its key, as ObjectFromEntries does.
//
pub fn copy_entry(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = define.slots_of(call.callee)[1];
    const key = try conversions.to_property_key(rt, argument(call, 1));
    try object.create_data_property_or_throw(rt, target, key, argument(call, 0));
    return undefined_value;
}

//
// Returns the store of the recordable histogram `this` is, after RecordableHistogram's check
// that `this[kRecordable]` is set.
//
pub fn recordable_store(rt: *Runtime, call: *const NativeCall) Thrown!*Store {
    const state = node_shared.state_of(call);
    if (try get_field(rt, state, call.this, "kRecordable") == undefined_value) {
        return node_shared.throw_invalid_this(rt, state, "RecordableHistogram");
    }
    return store_of_handle(rt, state, try get_field(rt, state, call.this, "kHandle"), "RecordableHistogram");
}

//
// record: adds a number or bigint value. A number must be a safe integer of 0 or more.
//
pub fn record_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try recordable_store(rt, call);
    const given = argument(call, 0);
    if (!value_module.is_bigint(given)) {
        try validate(rt, node_shared.state_of(call), "validateInteger", given, "val", &.{value_module.from_number(0)});
    }
    const value = try native_int64(rt, given, 0, "value is out of range");
    record_value(store, value);
    return undefined_value;
}

//
// recordDelta: records the nanoseconds since the previous call, Histogram::RecordDelta; the
// first call only notes the time.
//
pub fn record_delta_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try recordable_store(rt, call);
    const time = platform_module.monotonic_nanoseconds(&rt.platform);
    if (store.prev > 0) {
        assert(time >= store.prev);
        const delta: i64 = @intCast(time - store.prev);
        record_value(store, delta);
    }
    store.prev = time;
    return undefined_value;
}

//
// recordCorrected: records a value and the values its expected interval says were missed,
// Histogram::RecordCorrected.
//
pub fn record_corrected_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try recordable_store(rt, call);
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    const interval = argument(call, 1);
    if (value_module.is_bigint(given)) {
        if (!value_module.is_bigint(interval)) {
            return throw_error(rt, state, "ERR_INVALID_ARG_TYPE", &.{
                node_shared.text_value(rt, "expectedInterval"),
                node_shared.text_value(rt, "bigint"),
                interval,
            });
        }
    } else {
        try validate(rt, state, "validateInteger", given, "val", &.{value_module.from_number(0)});
        try validate(rt, state, "validateInteger", interval, "expectedInterval", &.{value_module.from_number(1)});
    }
    const value = try native_int64(rt, given, 0, "value is out of range");
    const expected = try native_int64(rt, interval, 1, "expected_interval is out of range");
    if (!hdr.record_corrected_value(view_of(store), value, expected)) {
        store.exceeds += 1;
    } else {
        update_ewma(store, @floatFromInt(value));
    }
    return undefined_value;
}

//
// Returns the store of the recordable histogram the `other` argument of subtract and add
// is, or throws ERR_INVALID_ARG_TYPE.
//
pub fn other_store(rt: *Runtime, call: *const NativeCall) Thrown!*Store {
    const state = node_shared.state_of(call);
    const other = argument(call, 0);
    if (try get_field(rt, state, other, "kRecordable") == undefined_value) {
        return throw_error(rt, state, "ERR_INVALID_ARG_TYPE", &.{
            node_shared.text_value(rt, "other"),
            node_shared.text_value(rt, "RecordableHistogram"),
            other,
        });
    }
    return store_of_handle(rt, state, try get_field(rt, state, other, "kHandle"), "RecordableHistogram");
}

//
// subtract: takes the other histogram's counts from this one's, Histogram::Subtract,
// stopping each at zero, and counts it as a reset.
//
pub fn subtract_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try recordable_store(rt, call);
    const other = try other_store(rt, call);
    const h = view_of(store);
    const from = view_of(other);
    const length = @min(h.counts.len, from.counts.len);
    for (0..length) |position| {
        h.counts[position] = @max(h.counts[position] - from.counts[position], 0);
    }
    hdr.reset_internal_counters(h);
    store.reset_count += 1;
    store.exceeds = if (store.exceeds > other.exceeds) store.exceeds - other.exceeds else 0;
    return undefined_value;
}

//
// add: adds the other histogram's counts and exceeds to this one's, Histogram::Add.
//
pub fn add_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const store = try recordable_store(rt, call);
    const other = try other_store(rt, call);
    store.exceeds += other.exceeds;
    if (other.prev > store.prev) {
        store.prev = other.prev;
    }
    _ = hdr.add(view_of(store), view_of(other));
    return undefined_value;
}

//
// Reads a histogram option that is a number or a bigint as an int64_t, after
// validateHistogramOptions' checks.
//
pub fn option_int64(given: Value) i64 {
    if (value_module.is_bigint(given)) {
        return bigint_to_int64(given).?;
    }
    return @intFromFloat(value_module.to_number_unchecked(given));
}

//
// Checks a lowest or highest option, as validateHistogramOptions does: a safe integer of 1
// or more, or a bigint from 1n to the largest int64_t.
//
pub fn validate_bound(rt: *Runtime, state: Value, given: Value, label: []const u8) Thrown!void {
    if (!value_module.is_bigint(given)) {
        return validate(rt, state, "validateInteger", given, label, &.{ value_module.from_number(1), value_module.from_number(max_safe_integer) });
    }
    const value = bigint_to_int64(given);
    if (value == null or value.? < 1) {
        return throw_out_of_range(rt, state, label, ">= 1n && <= 9223372036854775807n", given);
    }
}

//
// validateHistogramOptions: the bounds, highest at least twice lowest, and from 1 to 5
// significant figures.
//
pub fn validate_histogram_options(rt: *Runtime, state: Value, lowest: Value, highest: Value, figures: Value) Thrown!void {
    try validate_bound(rt, state, lowest, "options.lowest");
    try validate_bound(rt, state, highest, "options.highest");
    const minimum_highest: i128 = 2 * @as(i128, option_int64(lowest));
    if (@as(i128, option_int64(highest)) < minimum_highest) {
        var buffer: [80]u8 = undefined;
        const range = std.fmt.bufPrint(&buffer, ">= 2 * options.lowest ({d}n)", .{minimum_highest}) catch unreachable;
        return throw_out_of_range(rt, state, "options.highest", range, highest);
    }
    try validate(rt, state, "validateInteger", figures, "options.figures", &.{ value_module.from_number(1), value_module.from_number(5) });
}

//
// Reads option `name` from `options`, or `fallback` when it is undefined, as destructuring
// with a default does.
//
pub fn option_or(rt: *Runtime, options: Value, name: []const u8, fallback: Value) Thrown!Value {
    const given = try node_shared.property(rt, try conversions.to_object(rt, options), name);
    return if (given == undefined_value) fallback else given;
}

//
// createHistogram: a recordable histogram with the given lowest and highest values,
// significant figures, moving average half-life and error threshold, made as
// ClonedRecordableHistogram makes one: RecordableHistogram's prototype, kRecordable and
// kHandle set, and its own constructor.
//
pub fn create_histogram(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = object.create_object(rt, null_value);
    }
    try validate(rt, state, "validateObject", options, "options", &.{});
    const lowest = try option_or(rt, options, "lowest", value_module.from_number(1));
    const highest = try option_or(rt, options, "highest", value_module.from_number(max_safe_integer));
    const figures = try option_or(rt, options, "figures", value_module.from_number(3));
    const half_life = try option_or(rt, options, "halfLife", value_module.from_number(0));
    const threshold = try option_or(rt, options, "threshold", value_module.from_number(0));
    try validate_histogram_options(rt, state, lowest, highest, figures);
    try validate(rt, state, "validateNumber", half_life, "options.halfLife", &.{});
    if (value_module.to_number_unchecked(half_life) < 0) {
        return throw_out_of_range(rt, state, "options.halfLife", ">= 0", half_life);
    }
    try validate(rt, state, "validateNumber", threshold, "options.threshold", &.{});
    if (value_module.to_number_unchecked(threshold) < 0) {
        return throw_out_of_range(rt, state, "options.threshold", ">= 0", threshold);
    }
    const handle = try create_handle(
        rt,
        state,
        option_int64(lowest),
        option_int64(highest),
        @intFromFloat(value_module.to_number_unchecked(figures)),
        value_module.to_number_unchecked(half_life),
        number_to_int64(value_module.to_number_unchecked(threshold)),
    );
    return make_recordable(rt, state, handle);
}

//
// Makes a recordable histogram around `handle`, ClonedRecordableHistogram.
//
pub fn make_recordable(rt: *Runtime, state: Value, handle: Value) Thrown!Value {
    const recordable_class = try node_shared.state_get(rt, state, "RecordableHistogram");
    const prototype = try node_shared.property(rt, recordable_class, "prototype");
    const histogram = object.create_object(rt, prototype);
    try object.create_data_property_or_throw(rt, histogram, try node_shared.state_get(rt, state, "kRecordable"), value_module.true_value);
    try object.create_data_property_or_throw(rt, histogram, try node_shared.state_get(rt, state, "kHandle"), handle);
    try object.create_data_property_or_throw(rt, histogram, runtime_state.name_value(rt, .constructor), recordable_class);
    return histogram;
}

test {
    _ = @import("node-histogram.test.zig");
}
