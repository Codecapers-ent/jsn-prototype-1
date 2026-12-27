//
// Tests for node-histogram.zig: node:internal/histogram's classes and functions over the native
// histogram, HdrHistogram_c, against the values node v26.15.0 gives for the same records, with
// node:internal/errors' own coded errors.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_histogram = @import("node-histogram.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

//
// Makes node:internal/errors' state and the module's, and returns the module's.
//
fn make_module(rt: *Runtime) !Value {
    rt.node_errors_state = try node_errors.create_errors(rt);
    return node_histogram.create_module(rt);
}

//
// Calls createHistogram with `options`.
//
fn create(rt: *Runtime, state: Value, options: Value) test_runtime.Outcome {
    const create_function = node_shared.state_get(rt, state, "createHistogram") catch unreachable;
    return test_runtime.outcome_of(rt, function.call(rt, create_function, undefined_value, &.{options}));
}

//
// The value of an outcome, failing the test where it threw.
//
fn value_of(outcome: test_runtime.Outcome) !Value {
    return switch (outcome) {
        .value => |value| value,
        .thrown => error.TestUnexpectedThrow,
    };
}

//
// Calls method `name` of `target` with `arguments`.
//
fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) test_runtime.Outcome {
    const method = node_shared.property(rt, target, name) catch unreachable;
    return test_runtime.outcome_of(rt, function.call(rt, method, target, arguments));
}

//
// Expects `outcome` to have thrown an error with code `code` and, when given, message
// `message`.
//
fn expect_code(rt: *Runtime, outcome: test_runtime.Outcome, code: []const u8, message: ?[]const u8) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const given = try node_shared.property(rt, thrown, "code");
            if (!string.equals_latin1(rt, given, code)) {
                std.debug.print("expected code {s}\n", .{code});
                return error.TestUnexpectedCode;
            }
            if (message) |expected| {
                const words = try node_shared.property(rt, thrown, "message");
                if (!string.equals_latin1(rt, words, expected)) {
                    std.debug.print("expected message {s}\n", .{expected});
                    return error.TestUnexpectedMessage;
                }
            }
        },
    }
}

//
// Reads property `name` of `target` as a number.
//
fn number_field(rt: *Runtime, target: Value, name: []const u8) !f64 {
    const given = try node_shared.property(rt, target, name);
    try testing.expect(value_module.is_number(given));
    return value_module.to_number_unchecked(given);
}

//
// Calls a method and reads its result as a number.
//
fn number_call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !f64 {
    const given = try value_of(call_method(rt, target, name, arguments));
    try testing.expect(value_module.is_number(given));
    return value_module.to_number_unchecked(given);
}

//
// Records `value` in `histogram`.
//
fn record(rt: *Runtime, histogram: Value, value: Value) !void {
    _ = try value_of(call_method(rt, histogram, "record", &.{value}));
}

//
// Makes an options object from pairs of names and values.
//
fn options_of(rt: *Runtime, pairs: []const struct { []const u8, Value }) !Value {
    const options = object.create_plain_object(rt);
    for (pairs) |pair| {
        try node_shared.set_property(rt, options, pair[0], pair[1]);
    }
    return options;
}

//
// The int64 a bigint holds.
//
fn bigint_value(value: Value) !i64 {
    try testing.expect(value_module.is_bigint(value));
    return bigint.const_of(value).toInt(i64);
}

//
// Expects the own property names of `target` to be `names`, in order.
//
fn expect_own_names(rt: *Runtime, target: Value, names: []const []const u8) !void {
    const object_constructor = try node_shared.property(rt, runtime_state.intrinsic(rt, .object_prototype), "constructor");
    const list = try node_shared.call_method(rt, object_constructor, "getOwnPropertyNames", &.{target});
    const joined = try node_shared.call_method(rt, list, "join", &.{text(rt, ",")});
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    for (names, 0..) |name, index| {
        if (index > 0) try expected.append(testing.allocator, ',');
        try expected.appendSlice(testing.allocator, name);
    }
    if (!string.equals_latin1(rt, joined, expected.items)) {
        std.debug.print("expected names {s}\n", .{expected.items});
        return error.TestUnexpectedNames;
    }
}

//
// The histogram of the probe: i * 7 + (i % 13) * 1000 for i from 1 to 1000, and 123456789n.
//
fn probe_histogram(rt: *Runtime, state: Value) !Value {
    const histogram = try value_of(create(rt, state, undefined_value));
    var i: f64 = 1;
    while (i <= 1000) : (i += 1) {
        try record(rt, histogram, number(i * 7 + @mod(i, 13) * 1000));
    }
    try record(rt, histogram, bigint.from_integer(rt, 123456789));
    return histogram;
}

test "the classes and handles hold node's members in node's order" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const histogram_class = try node_shared.state_get(rt, state, "Histogram");
    try expect_own_names(rt, try node_shared.property(rt, histogram_class, "prototype"), &.{
        "constructor", "count", "countBigInt", "ccdf", "cdf", "countAt", "min", "minBigInt", "max", "maxBigInt", "mean", "meanCI", "exceeds", "exceedsBigInt", "export", "ewmaMean", "ewmaStddev", "ewmaErrorRate", "burnRate", "ksTest", "welchTest", "mannWhitneyTest", "cohensD", "cliffsD", "kurtosis", "linearBuckets", "logBuckets", "skewness", "stddev", "percentile", "percentileBigInt", "percentileCI", "percentiles", "percentilesBigInt", "percentilesAt", "qrde", "reset", "resetCount", "snapshot", "diff", "toJSON",
    });
    const recordable_class = try node_shared.state_get(rt, state, "RecordableHistogram");
    try expect_own_names(rt, try node_shared.property(rt, recordable_class, "prototype"), &.{ "constructor", "record", "recordDelta", "recordCorrected", "subtract", "add" });
    const histogram = try value_of(create(rt, state, undefined_value));
    const handle = try object.get_property(rt, histogram, try node_shared.state_get(rt, state, "kHandle"));
    try expect_own_names(rt, handle, &.{ "record", "recordDelta", "count", "exceeds", "min", "max", "mean", "stddev", "percentile", "skewness", "kurtosis", "cdf", "countAt", "ewmaMean", "ewmaStddev", "ewmaErrorRate", "reset" });
    const prototype = try object.get_prototype_of(rt, handle);
    try expect_own_names(rt, prototype, &.{ "add", "subtract", "recordCorrected", "countBigInt", "exceedsBigInt", "minBigInt", "maxBigInt", "percentileBigInt", "percentiles", "percentilesBigInt", "ksTest", "percentilesAt", "linearBuckets", "logBuckets", "meanCI", "welchTest", "mannWhitneyTest", "cohensD", "cliffsD", "percentileCI", "qrde", "export", "snapshot", "diff", "resetCount", "constructor" });
    const constructor = try node_shared.property(rt, histogram, "constructor");
    try testing.expect(constructor == recordable_class);
    const sliding_class = try node_shared.state_get(rt, state, "SlidingWindowHistogram");
    try expect_own_names(rt, try node_shared.property(rt, sliding_class, "prototype"), &.{ "constructor", "record", "snapshot", "reset" });
}

test "a default histogram gives node's statistics for its records" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    //
    // These are node's x86_64 digits, which fuse no multiply and add, on every
    // platform; the aarch64 test below checks the fused digits.
    //
    node_histogram.fuses_multiply_add = false;
    defer node_histogram.note_platform(rt);
    const histogram = try value_of(create(rt, state, undefined_value));
    try testing.expectEqual(@as(f64, 0), try number_field(rt, histogram, "count"));
    try testing.expectEqual(@as(f64, 9223372036854775808.0), try number_field(rt, histogram, "min"));
    try testing.expect(std.math.isNan(try number_field(rt, histogram, "mean")));
    try testing.expectEqual(@as(f64, 0), try number_field(rt, histogram, "skewness"));
    const empty_percentiles = try node_shared.property(rt, histogram, "percentiles");
    try testing.expectEqual(@as(f64, 1), try number_field(rt, empty_percentiles, "size"));
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), try bigint_value(try node_shared.property(rt, histogram, "minBigInt")));

    for ([_]f64{ 1, 2, 3, 1000, 2047, 2048, 2049, 123456, 1e12 }) |item| {
        try record(rt, histogram, number(item));
    }
    try testing.expectEqual(@as(f64, 9), try number_field(rt, histogram, "count"));
    try testing.expectEqual(@as(f64, 1), try number_field(rt, histogram, "min"));
    try testing.expectEqual(@as(f64, 1000190509055), try number_field(rt, histogram, "max"));
    try testing.expectEqual(@as(f64, 111102467137.66667), try number_field(rt, histogram, "mean"));
    try testing.expectEqual(@as(f64, 314245185490.53955), try number_field(rt, histogram, "stddev"));
    try testing.expectEqual(@as(f64, 2.4748737341528457), try number_field(rt, histogram, "skewness"));
    try testing.expectEqual(@as(f64, 4.124999999999801), try number_field(rt, histogram, "kurtosis"));
    try testing.expectEqual(@as(f64, 0), try number_field(rt, histogram, "ewmaMean"));
    try testing.expectEqual(@as(f64, 2), try number_call(rt, histogram, "countAt", &.{number(2049)}));
    try testing.expectEqual(@as(f64, 0.7777777777777778), try number_call(rt, histogram, "cdf", &.{number(2048)}));
    try testing.expectEqual(1 - @as(f64, 0.7777777777777778), try number_call(rt, histogram, "ccdf", &.{number(2048)}));
    try testing.expectEqual(@as(f64, 2047), try number_call(rt, histogram, "percentile", &.{number(50)}));
    try testing.expectEqual(@as(i64, 2047), try bigint_value(try value_of(call_method(rt, histogram, "percentileBigInt", &.{number(50)}))));

    const json = try value_of(call_method(rt, histogram, "toJSON", &.{}));
    try testing.expectEqual(@as(f64, 9), try number_field(rt, json, "count"));
    const percentiles = try node_shared.property(rt, json, "percentiles");
    try testing.expectEqual(@as(f64, 2047), try number_field(rt, percentiles, "50"));
    try testing.expectEqual(@as(f64, 123456), try number_field(rt, percentiles, "87.5"));
    try testing.expectEqual(@as(f64, 999653638144), try number_field(rt, percentiles, "100"));

    _ = try value_of(call_method(rt, histogram, "reset", &.{}));
    try testing.expectEqual(@as(f64, 0), try number_field(rt, histogram, "count"));
    try testing.expectEqual(@as(f64, 1), try number_field(rt, histogram, "resetCount"));
}

test "the probe's histogram gives node's readings and analyses" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    //
    // These are node's x86_64 digits, which fuse no multiply and add, on every
    // platform; the aarch64 test below checks the fused digits.
    //
    node_histogram.fuses_multiply_add = false;
    defer node_histogram.note_platform(rt);
    const h = try probe_histogram(rt, state);
    try testing.expectEqual(@as(f64, 1001), try number_field(rt, h, "count"));
    try testing.expectEqual(@as(f64, 91), try number_field(rt, h, "min"));
    try testing.expectEqual(@as(f64, 123469823), try number_field(rt, h, "max"));
    try testing.expectEqual(@as(f64, 132814.2087912088), try number_field(rt, h, "mean"));
    try testing.expectEqual(@as(f64, 3899224.8256613975), try number_field(rt, h, "stddev"));
    try testing.expectEqual(@as(f64, 9511), try number_call(rt, h, "percentile", &.{number(50)}));
    try testing.expectEqual(@as(i64, 19007), try bigint_value(try value_of(call_method(rt, h, "percentileBigInt", &.{number(99.9)}))));
    try testing.expectEqual(@as(f64, 0.16383616383616384), try number_call(rt, h, "cdf", &.{number(5000)}));
    try testing.expectEqual(@as(f64, 0), try number_call(rt, h, "countAt", &.{number(7007)}));
    try testing.expectEqual(@as(f64, 31.591096995201937), try number_field(rt, h, "skewness"));
    try testing.expectEqual(@as(f64, 995.9986086346561), try number_field(rt, h, "kurtosis"));
    const mean_ci = try value_of(call_method(rt, h, "meanCI", &.{}));
    try testing.expectEqual(@as(f64, 132814.2087912088), try number_field(rt, mean_ci, "mean"));
    try testing.expectEqual(@as(f64, -109150.66850902198), try number_field(rt, mean_ci, "lower"));
    try testing.expectEqual(@as(f64, 374779.0860914396), try number_field(rt, mean_ci, "upper"));
    const mean_ci_90 = try value_of(call_method(rt, h, "meanCI", &.{try options_of(rt, &.{.{ "confidence", number(0.9) }})}));
    try testing.expectEqual(@as(f64, -70191.40446237984), try number_field(rt, mean_ci_90, "lower"));
    try testing.expectEqual(@as(f64, 335819.8220447975), try number_field(rt, mean_ci_90, "upper"));
    const percentile_ci = try value_of(call_method(rt, h, "percentileCI", &.{number(90)}));
    try testing.expectEqual(@as(f64, 15263), try number_field(rt, percentile_ci, "value"));
    try testing.expectEqual(@as(f64, 14887), try number_field(rt, percentile_ci, "lower"));
    try testing.expectEqual(@as(f64, 15719), try number_field(rt, percentile_ci, "upper"));
    const percentile_ci_99 = try value_of(call_method(rt, h, "percentileCI", &.{ number(99), try options_of(rt, &.{.{ "confidence", number(0.99) }}) }));
    try testing.expectEqual(@as(f64, 18191), try number_field(rt, percentile_ci_99, "value"));
    try testing.expectEqual(@as(f64, 17727), try number_field(rt, percentile_ci_99, "lower"));
    try testing.expectEqual(@as(f64, 18911), try number_field(rt, percentile_ci_99, "upper"));
    const percentile_ci_50 = try value_of(call_method(rt, h, "percentileCI", &.{ number(50), try options_of(rt, &.{.{ "confidence", number(0.8) }}) }));
    try testing.expectEqual(@as(f64, 9239), try number_field(rt, percentile_ci_50, "lower"));
    try testing.expectEqual(@as(f64, 9783), try number_field(rt, percentile_ci_50, "upper"));
    const list = node_shared.make_array(rt);
    for ([_]f64{ 99, 50, 75.5 }) |item| _ = try node_shared.array_push(rt, list, number(item));
    const at = try value_of(call_method(rt, h, "percentilesAt", &.{list}));
    try testing.expectEqual(@as(f64, 9511), try number_call(rt, at, "get", &.{number(50)}));
    try testing.expectEqual(@as(f64, 12871), try number_call(rt, at, "get", &.{number(75.5)}));
    try testing.expectEqual(@as(f64, 18191), try number_call(rt, at, "get", &.{number(99)}));
    const linear = try value_of(call_method(rt, h, "linearBuckets", &.{number(2000)}));
    try testing.expectEqual(@as(f64, 7028), try number_field(rt, linear, "size"));
    try testing.expectEqual(@as(f64, 154), try number_call(rt, linear, "get", &.{number(8000)}));
    try testing.expectEqual(@as(f64, 0), try number_call(rt, linear, "get", &.{number(33984)}));
    const log = try value_of(call_method(rt, h, "logBuckets", &.{ number(100), number(2) }));
    try testing.expectEqual(@as(f64, 22), try number_field(rt, log, "size"));
    try testing.expectEqual(@as(f64, 490), try number_call(rt, log, "get", &.{number(12800)}));
    try testing.expectEqual(@as(f64, 1), try number_call(rt, log, "get", &.{number(209715200)}));

    const g = try value_of(create(rt, state, try options_of(rt, &.{ .{ "halfLife", number(10) }, .{ "threshold", number(5000) } })));
    var i: f64 = 1;
    while (i <= 500) : (i += 1) try record(rt, g, number(i * 11 + @mod(i, 7) * 900));
    try testing.expectEqual(@as(f64, 7927.062724941239), try number_field(rt, g, "ewmaMean"));
    try testing.expectEqual(@as(f64, 1756.0746309552499), try number_field(rt, g, "ewmaStddev"));
    try testing.expectEqual(@as(f64, 0.9952364582293625), try number_field(rt, g, "ewmaErrorRate"));
    try testing.expectEqual(@as(f64, 99.52364582293616), try number_call(rt, g, "burnRate", &.{number(0.99)}));
    try testing.expectEqual(@as(f64, 0.4654605394605395), try number_call(rt, h, "ksTest", &.{g}));
    const welch = try value_of(call_method(rt, h, "welchTest", &.{g}));
    try testing.expectEqual(@as(f64, 1.0329207863342056), try number_field(rt, welch, "tStatistic"));
    try testing.expectEqual(@as(f64, 1000.0015132180639), try number_field(rt, welch, "degreesOfFreedom"));
    try testing.expectEqual(@as(f64, 0.30189070596346146), try number_field(rt, welch, "pValue"));
    const interval = try node_shared.property(rt, welch, "confidenceInterval");
    try testing.expectEqual(@as(f64, -114601.32960181977), try number_field(rt, interval, "lower"));
    try testing.expectEqual(@as(f64, 369328.60718423733), try number_field(rt, interval, "upper"));
    const mann_whitney = try value_of(call_method(rt, h, "mannWhitneyTest", &.{g}));
    try testing.expectEqual(@as(f64, 390981), try number_field(rt, mann_whitney, "uStatistic"));
    try testing.expectEqual(@as(f64, 17.780480622634894), try number_field(rt, mann_whitney, "zScore"));
    try testing.expectEqual(@as(f64, 1.0011805365685939e-70), try number_field(rt, mann_whitney, "pValue"));
    try testing.expectEqual(@as(f64, 0.03997154344128328), try number_call(rt, h, "cohensD", &.{g}));
    try testing.expectEqual(@as(f64, 0.5623616383616383), try number_call(rt, h, "cliffsD", &.{g}));
    const g_ci = try value_of(call_method(rt, g, "meanCI", &.{try options_of(rt, &.{.{ "confidence", number(0.99) }})}));
    try testing.expectEqual(@as(f64, 5450.57), try number_field(rt, g_ci, "mean"));
    try testing.expectEqual(@as(f64, 5173.241038392869), try number_field(rt, g_ci, "lower"));
    try testing.expectEqual(@as(f64, 5727.89896160713), try number_field(rt, g_ci, "upper"));
}

test "snapshot, diff, export and importHistogram follow node" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const h = try probe_histogram(rt, state);
    const snapshot = try value_of(call_method(rt, h, "snapshot", &.{}));
    try record(rt, h, number(42));
    try testing.expectEqual(@as(f64, 1001), try number_field(rt, snapshot, "count"));
    try testing.expectEqual(@as(f64, 1002), try number_field(rt, h, "count"));
    try testing.expect(try node_shared.property(rt, snapshot, "record") == undefined_value);
    const diff = try value_of(call_method(rt, h, "diff", &.{snapshot}));
    try testing.expectEqual(@as(f64, 1), try number_field(rt, diff, "count"));
    try testing.expectEqual(@as(f64, 42), try number_field(rt, diff, "min"));
    const exported = try value_of(call_method(rt, h, "export", &.{}));
    try testing.expectEqual(@as(f64, 1842), try number_field(rt, exported, "length"));
    const import_function = try node_shared.state_get(rt, state, "importHistogram");
    const imported = try value_of(test_runtime.outcome_of(rt, function.call(rt, import_function, undefined_value, &.{exported})));
    try testing.expectEqual(@as(f64, 1002), try number_field(rt, imported, "count"));
    try testing.expectEqual(@as(f64, 42), try number_field(rt, imported, "min"));
    try testing.expectEqual(@as(f64, 123469823), try number_field(rt, imported, "max"));
    try testing.expectEqual(@as(f64, 132681.70159680638), try number_field(rt, imported, "mean"));
    try testing.expectEqual(@as(f64, 9503), try number_call(rt, imported, "percentile", &.{number(50)}));
    // The first bytes node writes: map(11), version 2, lowest 1, highest 2^53 - 1, figures 3.
    const expected_start = [_]u8{ 0xab, 0x00, 0x02, 0x01, 0x01, 0x02, 0x1b, 0x00, 0x1f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x03, 0x03 };
    for (expected_start, 0..) |byte, index| {
        const given = try object.get_property(rt, exported, object.key_from_number(rt, @floatFromInt(index)));
        try testing.expectEqual(@as(f64, @floatFromInt(byte)), value_module.to_number_unchecked(given));
    }
    const g = try value_of(create(rt, state, try options_of(rt, &.{ .{ "halfLife", number(10) }, .{ "threshold", number(5000) } })));
    var i: f64 = 1;
    while (i <= 500) : (i += 1) try record(rt, g, number(i * 11 + @mod(i, 7) * 900));
    const g_exported = try value_of(call_method(rt, g, "export", &.{}));
    try testing.expectEqual(@as(f64, 1127), try number_field(rt, g_exported, "length"));
    const g_imported = try value_of(test_runtime.outcome_of(rt, function.call(rt, import_function, undefined_value, &.{g_exported})));
    try testing.expectEqual(@as(f64, 500), try number_field(rt, g_imported, "count"));
    try testing.expectEqual(try number_field(rt, g, "ewmaMean"), try number_field(rt, g_imported, "ewmaMean"));
    const bad = try node_histogram.to_uint8_array(rt, &.{ 1, 2, 3 });
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, import_function, undefined_value, &.{bad})), "ERR_INVALID_ARG_VALUE", "Invalid histogram export data");
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, import_function, undefined_value, &.{text(rt, "x")})), "ERR_INVALID_ARG_TYPE", "The \"data\" argument must be an instance of Uint8Array. Received type string ('x')");

    const d = try value_of(create(rt, state, undefined_value));
    try record(rt, d, number(5));
    const d_snapshot = try value_of(call_method(rt, d, "snapshot", &.{}));
    try record(rt, d, number(7));
    _ = try value_of(call_method(rt, d, "reset", &.{}));
    try expect_code(rt, call_method(rt, d, "diff", &.{d_snapshot}), "ERR_INVALID_STATE", "Values were removed from the histogram after other was taken");
    const two_figures = try value_of(create(rt, state, try options_of(rt, &.{.{ "figures", number(2) }})));
    try expect_code(rt, call_method(rt, h, "diff", &.{two_figures}), "ERR_INVALID_ARG_VALUE", "other must have the same configuration as the histogram");
    const nine = try value_of(create(rt, state, undefined_value));
    try record(rt, nine, number(9));
    const empty = try value_of(create(rt, state, undefined_value));
    try expect_code(rt, call_method(rt, empty, "diff", &.{nine}), "ERR_INVALID_ARG_VALUE", "other contains values that are not in the histogram");
}

test "a histogram's range, half-life and threshold give its exceeds and moving averages" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const options = try options_of(rt, &.{ .{ "highest", number(100) }, .{ "halfLife", number(2) }, .{ "threshold", number(10) } });
    const histogram = try value_of(create(rt, state, options));
    try record(rt, histogram, number(5));
    try record(rt, histogram, number(50));
    try record(rt, histogram, number(101));
    try record(rt, histogram, bigint.from_integer(rt, 200));
    try testing.expectEqual(@as(f64, 2), try number_field(rt, histogram, "count"));
    try testing.expectEqual(@as(f64, 2), try number_field(rt, histogram, "exceeds"));
    try testing.expectEqual(@as(f64, 27.5), try number_field(rt, histogram, "mean"));
    try testing.expectEqual(@as(f64, 22.5), try number_field(rt, histogram, "stddev"));
    try testing.expectEqual(@as(f64, 18.18019484660536), try number_field(rt, histogram, "ewmaMean"));
    try testing.expectEqual(@as(f64, 20.47904372530023), try number_field(rt, histogram, "ewmaStddev"));
    try testing.expectEqual(@as(f64, 0.2928932188134524), try number_field(rt, histogram, "ewmaErrorRate"));
    try testing.expectEqual(@as(i64, 2), try bigint_value(try node_shared.property(rt, histogram, "exceedsBigInt")));
}

test "a fused multiply-add gives the digits node's aarch64 Linux build gives" {
    //
    // GCC fuses each a * b + c of node's statistics and moving averages on aarch64
    // Linux; with fuses_multiply_add set, the readings are node's there.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    node_histogram.fuses_multiply_add = true;
    defer node_histogram.note_platform(rt);
    const histogram = try value_of(create(rt, state, undefined_value));
    for ([_]f64{ 1, 2, 3, 1000, 2047, 2048, 2049, 123456, 1e12, 5 }) |item| {
        try record(rt, histogram, number(item));
    }
    try testing.expectEqual(@as(f64, 2.6666666666665924), try number_field(rt, histogram, "skewness"));
    try testing.expectEqual(@as(f64, 5.111111111110878), try number_field(rt, histogram, "kurtosis"));
    const options = try options_of(rt, &.{
        .{ "highest", number(100) },
        .{ "figures", number(2) },
        .{ "halfLife", number(2) },
        .{ "threshold", number(10) },
    });
    const limited = try value_of(create(rt, state, options));
    for ([_]f64{ 5, 50, 101, 200, 7, 99 }) |item| {
        try record(rt, limited, number(item));
    }
    try testing.expectEqual(@as(f64, 39.5362735541403), try number_field(rt, limited, "ewmaMean"));
    try testing.expectEqual(@as(f64, 41.141622495990866), try number_field(rt, limited, "ewmaStddev"));
}

test "add, subtract, recordCorrected and recordDelta change the counts as node's do" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const first = try value_of(create(rt, state, undefined_value));
    const second = try value_of(create(rt, state, undefined_value));
    try record(rt, first, number(10));
    try record(rt, second, number(10));
    try record(rt, second, number(20));
    _ = try value_of(call_method(rt, first, "add", &.{second}));
    try testing.expectEqual(@as(f64, 3), try number_field(rt, first, "count"));
    _ = try value_of(call_method(rt, first, "subtract", &.{second}));
    try testing.expectEqual(@as(f64, 1), try number_field(rt, first, "count"));
    try testing.expectEqual(@as(f64, 1), try number_field(rt, first, "resetCount"));
    // 10 with an expected interval of 3 also records the missed 7 and 4.
    _ = try value_of(call_method(rt, first, "recordCorrected", &.{ number(10), number(3) }));
    try testing.expectEqual(@as(f64, 4), try number_field(rt, first, "count"));
    _ = try value_of(call_method(rt, first, "recordDelta", &.{}));
    _ = try value_of(call_method(rt, first, "recordDelta", &.{}));
    try testing.expectEqual(@as(f64, 5), try number_field(rt, first, "count"));
    const corrected = try value_of(create(rt, state, undefined_value));
    _ = try value_of(call_method(rt, corrected, "recordCorrected", &.{ number(1000), number(100) }));
    try testing.expectEqual(@as(f64, 10), try number_field(rt, corrected, "count"));
    try testing.expectEqual(@as(f64, 100), try number_field(rt, corrected, "min"));
    const is_histogram = try node_shared.state_get(rt, state, "isHistogram");
    try testing.expect(try value_of(test_runtime.outcome_of(rt, function.call(rt, is_histogram, undefined_value, &.{first}))) == value_module.true_value);
    try testing.expect(try value_of(test_runtime.outcome_of(rt, function.call(rt, is_histogram, undefined_value, &.{number(1)}))) == value_module.false_value);
}

test "a sliding window histogram keeps the last chunks" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const create_sliding = try node_shared.state_get(rt, state, "createSlidingWindowHistogram");
    const options = try options_of(rt, &.{ .{ "chunks", number(3) }, .{ "recordsPerChunk", number(2) } });
    const window = try value_of(test_runtime.outcome_of(rt, function.call(rt, create_sliding, undefined_value, &.{options})));
    var i: f64 = 1;
    while (i <= 10) : (i += 1) try record(rt, window, number(i));
    const snapshot = try value_of(call_method(rt, window, "snapshot", &.{}));
    try testing.expectEqual(@as(f64, 6), try number_field(rt, snapshot, "count"));
    try testing.expectEqual(@as(f64, 5), try number_field(rt, snapshot, "min"));
    try testing.expectEqual(@as(f64, 10), try number_field(rt, snapshot, "max"));
    _ = try value_of(call_method(rt, window, "reset", &.{}));
    const empty = try value_of(call_method(rt, window, "snapshot", &.{}));
    try testing.expectEqual(@as(f64, 0), try number_field(rt, empty, "count"));
    const timed = try options_of(rt, &.{ .{ "chunks", number(2) }, .{ "chunkDuration", number(1000) } });
    const timed_window = try value_of(test_runtime.outcome_of(rt, function.call(rt, create_sliding, undefined_value, &.{timed})));
    try record(rt, timed_window, number(3));
    const timed_snapshot = try value_of(call_method(rt, timed_window, "snapshot", &.{}));
    try testing.expectEqual(@as(f64, 1), try number_field(rt, timed_snapshot, "count"));
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, create_sliding, undefined_value, &.{try options_of(rt, &.{.{ "chunks", number(3) }})})), "ERR_INVALID_ARG_VALUE", "The argument 'options' must specify exactly one of \"chunkDuration\" or \"recordsPerChunk\". Received { chunks: 3 }");
}

test "qrde works out node's quantiles and densities" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    _ = try make_module(rt);
    //
    // These are node's x86_64 digits, which fuse no multiply and add, on every
    // platform; the aarch64 test below checks the fused digits.
    //
    node_histogram.fuses_multiply_add = false;
    defer node_histogram.note_platform(rt);
    const squares = node_histogram.Histogram.create(rt, .{}).?;
    defer squares.release(rt);
    var i: i64 = 1;
    while (i < 200) : (i += 1) _ = squares.record(rt, i * i);
    const snapshot = node_histogram.build_recorded_snapshot(rt, squares.histogram);
    defer snapshot.release(rt);
    try testing.expectEqual(@as(usize, 199), snapshot.buckets.items.len);
    var result = node_histogram.calculate_qrde(rt, snapshot, &.{ 0, 0.25, 0.5, 0.75, 1 }, .hdr);
    defer result.deinit(rt);
    try testing.expectEqualSlices(f64, &.{ 1, 2562.507543498616, 10051.786558836007, 22466.58627601256, 39600 }, result.quantiles.items);
    try testing.expectEqualSlices(f64, &.{ 0.00009759877562513025, 0.00003338105036386303, 0.000020137255992467713, 0.00001459137122510445 }, result.densities.items);
    var none = node_histogram.calculate_qrde(rt, snapshot, &.{ 0, 0.5, 1 }, .none);
    defer none.deinit(rt);
    try testing.expectEqualSlices(f64, &.{ 1, 10051.786558836007, 39600 }, none.quantiles.items);
    var all = node_histogram.calculate_qrde(rt, snapshot, &.{ 0, 1.0 / 3.0, 2.0 / 3.0, 1 }, .all);
    defer all.deinit(rt);
    try testing.expectEqualSlices(f64, &.{ 1, 4511.748151185008, 17781.353923102964, 39600 }, all.quantiles.items);
    const spread = node_histogram.Histogram.create(rt, .{}).?;
    defer spread.release(rt);
    i = 1;
    while (i < 3000) : (i += 1) _ = spread.record(rt, i * 13 + @mod(i, 17) * 50);
    const spread_snapshot = node_histogram.build_recorded_snapshot(rt, spread.histogram);
    defer spread_snapshot.release(rt);
    try testing.expectEqual(@as(usize, 1498), spread_snapshot.buckets.items.len);
    var large = node_histogram.calculate_qrde(rt, spread_snapshot, &.{ 0, 0.25, 0.5, 0.75, 1 }, .hdr);
    defer large.deinit(rt);
    try testing.expectEqualSlices(f64, &.{ 63, 10153.764462212263, 19900.798455554097, 29646.099081390243, 39696 }, large.quantiles.items);
    const single = node_histogram.Histogram.create(rt, .{}).?;
    defer single.release(rt);
    _ = single.record(rt, 5);
    const single_snapshot = node_histogram.build_recorded_snapshot(rt, single.histogram);
    defer single_snapshot.release(rt);
    var one = node_histogram.calculate_qrde(rt, single_snapshot, &.{ 0, 0.5, 1 }, .hdr);
    defer one.deinit(rt);
    try testing.expectEqualSlices(f64, &.{ 5, 5, 5 }, one.quantiles.items);
    try testing.expect(std.math.isInf(one.densities.items[0]));
}

test "constructors, receivers, arguments and options give node's errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    for ([_][]const u8{ "Histogram", "RecordableHistogram", "SlidingWindowHistogram" }) |name| {
        const constructor = try node_shared.state_get(rt, state, name);
        try expect_code(rt, test_runtime.outcome_of(rt, function.construct(rt, constructor, &.{}, constructor)), "ERR_ILLEGAL_CONSTRUCTOR", "Illegal constructor");
    }
    const histogram = try value_of(create(rt, state, undefined_value));
    const plain = object.create_plain_object(rt);
    const reset = try node_shared.property(rt, histogram, "reset");
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, reset, plain, &.{})), "ERR_INVALID_THIS", "Value of \"this\" must be of type Histogram");
    const record_function = try node_shared.property(rt, histogram, "record");
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, record_function, plain, &.{number(1)})), "ERR_INVALID_THIS", "Value of \"this\" must be of type RecordableHistogram");
    try expect_code(rt, call_method(rt, histogram, "record", &.{number(-1)}), "ERR_OUT_OF_RANGE", "The value of \"val\" is out of range. It must be >= 0 && <= 9007199254740991. Received -1");
    try expect_code(rt, call_method(rt, histogram, "record", &.{text(rt, "1")}), "ERR_INVALID_ARG_TYPE", "The \"val\" argument must be of type number. Received type string ('1')");
    try expect_code(rt, call_method(rt, histogram, "record", &.{bigint.from_integer(rt, -1)}), "ERR_OUT_OF_RANGE", "value is out of range");
    try expect_code(rt, call_method(rt, histogram, "recordCorrected", &.{ bigint.from_integer(rt, 5), number(2) }), "ERR_INVALID_ARG_TYPE", "The \"expectedInterval\" argument must be of type bigint. Received type number (2)");
    try expect_code(rt, call_method(rt, histogram, "recordCorrected", &.{ number(1), number(0) }), "ERR_OUT_OF_RANGE", null);
    try expect_code(rt, call_method(rt, histogram, "add", &.{plain}), "ERR_INVALID_ARG_TYPE", null);
    try expect_code(rt, call_method(rt, histogram, "subtract", &.{plain}), "ERR_INVALID_ARG_TYPE", null);
    try expect_code(rt, call_method(rt, histogram, "ksTest", &.{plain}), "ERR_INVALID_ARG_TYPE", "The \"other\" argument must be an instance of Histogram. Received an instance of Object");
    const snapshot = try value_of(call_method(rt, histogram, "snapshot", &.{}));
    try expect_code(rt, call_method(rt, histogram, "add", &.{snapshot}), "ERR_INVALID_ARG_TYPE", "The \"other\" argument must be an instance of RecordableHistogram. Received an instance of Histogram");
    try expect_code(rt, call_method(rt, histogram, "percentile", &.{number(0)}), "ERR_OUT_OF_RANGE", "The value of \"percentile\" is out of range. It must be > 0 && <= 100. Received 0");
    try expect_code(rt, call_method(rt, histogram, "percentile", &.{text(rt, "50")}), "ERR_INVALID_ARG_TYPE", null);
    try expect_code(rt, call_method(rt, histogram, "cdf", &.{text(rt, "1")}), "ERR_INVALID_ARG_TYPE", null);
    const both = try options_of(rt, &.{ .{ "bins", number(3) }, .{ "probabilities", node_shared.make_array(rt) } });
    try expect_code(rt, call_method(rt, histogram, "qrde", &.{both}), "ERR_INVALID_ARG_VALUE", null);

    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "lowest", number(0) }})), "ERR_OUT_OF_RANGE", "The value of \"options.lowest\" is out of range. It must be >= 1 && <= 9007199254740991. Received 0");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "lowest", bigint.from_integer(rt, 0) }})), "ERR_OUT_OF_RANGE", "The value of \"options.lowest\" is out of range. It must be >= 1n && <= 9223372036854775807n. Received 0n");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "highest", number(1) }})), "ERR_OUT_OF_RANGE", "The value of \"options.highest\" is out of range. It must be >= 2 * options.lowest (2n). Received 1");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "figures", number(6) }})), "ERR_OUT_OF_RANGE", "The value of \"options.figures\" is out of range. It must be >= 1 && <= 5. Received 6");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "halfLife", number(-1) }})), "ERR_OUT_OF_RANGE", "The value of \"options.halfLife\" is out of range. It must be >= 0. Received -1");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "threshold", text(rt, "x") }})), "ERR_INVALID_ARG_TYPE", "The \"options.threshold\" property must be of type number. Received type string ('x')");
    try expect_code(rt, create(rt, state, number(5)), "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object. Received type number (5)");
    const huge = bigint.from_integer(rt, @as(i64, 1) << 60);
    try expect_code(rt, create(rt, state, try options_of(rt, &.{ .{ "lowest", huge }, .{ "highest", bigint.from_integer(rt, std.math.maxInt(i64)) }, .{ "figures", number(5) } })), "ERR_INVALID_ARG_VALUE", "Invalid histogram options");
}

test "the C library functions give glibc's values" {
    // The values glibc 2.39's exp, erfc and lgamma give for the same arguments.
    try testing.expectEqual(@as(f64, 0.7071067811865476), node_histogram.c_exp(-0.34657359027997264));
    try testing.expectEqual(@as(f64, 1), node_histogram.c_exp(0));
    try testing.expectEqual(@as(f64, 0), node_histogram.c_exp(-1e300));
    try testing.expect(std.math.isInf(node_histogram.c_exp(1e300)));
    try testing.expect(std.math.isNan(node_histogram.c_exp(std.math.nan(f64))));
    try testing.expectEqual(@as(f64, 1), node_histogram.c_erfc(0));
    try testing.expectEqual(@as(f64, 0.15729920705028513), node_histogram.c_erfc(1));
    try testing.expectEqual(@as(f64, 1.842700792949715), node_histogram.c_erfc(-1));
    try testing.expectEqual(@as(f64, 1.5219933628622864e-06), node_histogram.c_erfc(3.4));
    try testing.expectEqual(@as(f64, 0), node_histogram.c_lgamma(1));
    try testing.expectEqual(@as(f64, 0.57236494292470008), node_histogram.c_lgamma(0.5));
    try testing.expectEqual(@as(f64, 12.801827480081471), node_histogram.c_lgamma(10));
    try testing.expectEqual(@as(f64, 359.13420536957545), node_histogram.c_lgamma(100));
}
