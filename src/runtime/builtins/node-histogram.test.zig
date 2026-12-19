//
// Tests for node-histogram.zig: createHistogram's histograms, their statistics against the
// values node v26.15.0 gives for the same records, and their errors, with fakes in place of
// node:internal/errors.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_histogram = @import("node-histogram.zig");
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
// Throws a fake error with the code `code` names in the validator's state.
//
fn fake_reject(rt: *Runtime, call: *const NativeCall) Thrown {
    const constructor = try node_shared.state_get(rt, node_shared.state_of(call), "error");
    return node_shared.throw_node_error(rt, constructor, &.{argument(call, 1)});
}

//
// A fake validateNumber: rejects a value that is not a number.
//
fn fake_validate_number(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_number(argument(call, 0))) {
        return fake_reject(rt, call);
    }
    return undefined_value;
}

//
// A fake validateInteger: rejects a value that is not an integer number within the minimum
// and maximum it is given.
//
fn fake_validate_integer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const given = argument(call, 0);
    if (!value_module.is_number(given)) {
        return fake_reject(rt, call);
    }
    const value = value_module.to_number_unchecked(given);
    const minimum = argument(call, 2);
    const maximum = argument(call, 3);
    if (value != @trunc(value) or
        (value_module.is_number(minimum) and value < value_module.to_number_unchecked(minimum)) or
        (value_module.is_number(maximum) and value > value_module.to_number_unchecked(maximum)))
    {
        return fake_reject(rt, call);
    }
    return undefined_value;
}

fn fake_accept(_: *Runtime, _: *const NativeCall) Thrown!Value {
    return undefined_value;
}

fn fake_inspect(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    return text(rt, "inspected");
}

//
// Makes a fake validator from `body` whose errors carry the code `code`.
//
fn make_validator(rt: *Runtime, comptime body: define.NativeBody, code: []const u8) Value {
    const validator_state = node_shared.make_state(rt);
    const error_state = node_shared.make_state(rt);
    node_shared.state_set(rt, error_state, "code", text(rt, code));
    node_shared.state_set(rt, validator_state, "error", node_shared.make_plain_function(rt, fake_error, code, 0, error_state));
    return node_shared.make_plain_function(rt, body, code, 2, validator_state);
}

//
// Makes the module's state with fakes for node:internal/errors, and its classes.
//
fn make_module(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const codes = [_][]const u8{ "ERR_ILLEGAL_CONSTRUCTOR", "ERR_INVALID_ARG_TYPE", "ERR_INVALID_THIS", "ERR_OUT_OF_RANGE" };
    for (codes) |code| {
        const fake_state = node_shared.make_state(rt);
        node_shared.state_set(rt, fake_state, "code", text(rt, code));
        node_shared.state_set(rt, state, code, node_shared.make_plain_function(rt, fake_error, code, 0, fake_state));
    }
    node_shared.state_set(rt, state, "validateNumber", make_validator(rt, fake_validate_number, "validateNumber"));
    node_shared.state_set(rt, state, "validateInteger", make_validator(rt, fake_validate_integer, "validateInteger"));
    node_shared.state_set(rt, state, "validateObject", node_shared.make_plain_function(rt, fake_accept, "validateObject", 2, state));
    node_shared.state_set(rt, state, "inspect", node_shared.make_plain_function(rt, fake_inspect, "inspect", 2, state));
    try node_histogram.create_histogram_classes(rt, state);
    return state;
}

//
// Calls createHistogram with `options`.
//
fn create(rt: *Runtime, state: Value, options: Value) test_runtime.Outcome {
    const create_function = node_shared.state_get(rt, state, "createHistogram") catch unreachable;
    return test_runtime.outcome_of(rt, function.call(rt, create_function, undefined_value, &.{options}));
}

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
// Expects `outcome` to have thrown an error with code `code`.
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

//
// Reads property `name` of `target` as a number.
//
fn number_field(rt: *Runtime, target: Value, name: []const u8) !f64 {
    const given = try node_shared.property(rt, target, name);
    try testing.expect(value_module.is_number(given));
    return value_module.to_number_unchecked(given);
}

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

test "a default histogram gives node's statistics for its records" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const histogram = try value_of(create(rt, state, undefined_value));
    try testing.expectEqual(@as(f64, 0), try number_field(rt, histogram, "count"));
    try testing.expectEqual(@as(f64, 9223372036854775808.0), try number_field(rt, histogram, "min"));
    try testing.expect(std.math.isNan(try number_field(rt, histogram, "mean")));
    try testing.expectEqual(@as(f64, 0), try number_field(rt, histogram, "skewness"));
    const empty_percentiles = try node_shared.property(rt, histogram, "percentiles");
    try testing.expectEqual(@as(f64, 1), try number_field(rt, empty_percentiles, "size"));
    const minimum = try node_shared.property(rt, histogram, "minBigInt");
    try testing.expect(value_module.is_bigint(minimum));
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), node_histogram.bigint_to_int64(minimum).?);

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
    const count_at = try value_of(call_method(rt, histogram, "countAt", &.{number(2049)}));
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(count_at));
    const cdf = try value_of(call_method(rt, histogram, "cdf", &.{number(2048)}));
    try testing.expectEqual(@as(f64, 0.7777777777777778), value_module.to_number_unchecked(cdf));
    const ccdf = try value_of(call_method(rt, histogram, "ccdf", &.{number(2048)}));
    try testing.expectEqual(1 - @as(f64, 0.7777777777777778), value_module.to_number_unchecked(ccdf));
    const median = try value_of(call_method(rt, histogram, "percentile", &.{number(50)}));
    try testing.expectEqual(@as(f64, 2047), value_module.to_number_unchecked(median));
    const median_big = try value_of(call_method(rt, histogram, "percentileBigInt", &.{number(50)}));
    try testing.expectEqual(@as(i64, 2047), node_histogram.bigint_to_int64(median_big).?);

    const json = try value_of(call_method(rt, histogram, "toJSON", &.{}));
    try testing.expectEqual(@as(f64, 9), try number_field(rt, json, "count"));
    const percentiles = try node_shared.property(rt, json, "percentiles");
    try testing.expectEqual(@as(f64, 2047), try number_field(rt, percentiles, "50"));
    try testing.expectEqual(@as(f64, 123456), try number_field(rt, percentiles, "87.5"));
    try testing.expectEqual(@as(f64, 999653638144), try number_field(rt, percentiles, "100"));
    const shown = try value_of(test_runtime.outcome_of(rt, node_histogram.histogram_inspect(rt, &.{
        .callee = try node_shared.state_get(rt, state, "createHistogram"),
        .this = histogram,
        .arguments = &.{ number(2), object.create_plain_object(rt) },
        .new_target = undefined_value,
    })));
    try testing.expect(string.equals_latin1(rt, shown, "Histogram inspected"));

    _ = try value_of(call_method(rt, histogram, "reset", &.{}));
    try testing.expectEqual(@as(f64, 0), try number_field(rt, histogram, "count"));
    try testing.expectEqual(@as(f64, 1), try number_field(rt, histogram, "resetCount"));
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
    const exceeds = try node_shared.property(rt, histogram, "exceedsBigInt");
    try testing.expectEqual(@as(i64, 2), node_histogram.bigint_to_int64(exceeds).?);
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
    const is_histogram = try node_shared.state_get(rt, state, "isHistogram");
    try testing.expect(try value_of(test_runtime.outcome_of(rt, function.call(rt, is_histogram, undefined_value, &.{first}))) == value_module.true_value);
    try testing.expect(try value_of(test_runtime.outcome_of(rt, function.call(rt, is_histogram, undefined_value, &.{number(1)}))) == value_module.false_value);
}

test "constructors, receivers, arguments and options give node's errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    for ([_][]const u8{ "Histogram", "RecordableHistogram" }) |name| {
        const constructor = try node_shared.state_get(rt, state, name);
        try expect_code(rt, test_runtime.outcome_of(rt, function.construct(rt, constructor, &.{}, constructor)), "ERR_ILLEGAL_CONSTRUCTOR");
    }
    const histogram = try value_of(create(rt, state, undefined_value));
    const plain = object.create_plain_object(rt);
    const reset = try node_shared.property(rt, histogram, "reset");
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, reset, plain, &.{})), "ERR_INVALID_THIS");
    const record_function = try node_shared.property(rt, histogram, "record");
    try expect_code(rt, test_runtime.outcome_of(rt, function.call(rt, record_function, plain, &.{number(1)})), "ERR_INVALID_THIS");
    try expect_code(rt, call_method(rt, histogram, "record", &.{number(-1)}), "validateInteger");
    try expect_code(rt, call_method(rt, histogram, "record", &.{bigint.from_integer(rt, -1)}), "ERR_OUT_OF_RANGE");
    try expect_code(rt, call_method(rt, histogram, "recordCorrected", &.{ bigint.from_integer(rt, 1), number(1) }), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, call_method(rt, histogram, "recordCorrected", &.{ number(1), number(0) }), "validateInteger");
    try expect_code(rt, call_method(rt, histogram, "add", &.{plain}), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, call_method(rt, histogram, "subtract", &.{plain}), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, call_method(rt, histogram, "percentile", &.{number(0)}), "ERR_OUT_OF_RANGE");
    try expect_code(rt, call_method(rt, histogram, "percentile", &.{text(rt, "50")}), "validateNumber");
    try expect_code(rt, call_method(rt, histogram, "cdf", &.{text(rt, "1")}), "validateNumber");

    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "lowest", number(0) }})), "validateInteger");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "lowest", bigint.from_integer(rt, 0) }})), "ERR_OUT_OF_RANGE");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{ .{ "lowest", number(10) }, .{ "highest", number(15) } })), "ERR_OUT_OF_RANGE");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "figures", number(6) }})), "validateInteger");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "halfLife", number(-1) }})), "ERR_OUT_OF_RANGE");
    try expect_code(rt, create(rt, state, try options_of(rt, &.{.{ "threshold", number(-1) }})), "ERR_OUT_OF_RANGE");
    const huge = bigint.from_integer(rt, @as(i64, 1) << 60);
    try expect_code(rt, create(rt, state, try options_of(rt, &.{ .{ "lowest", huge }, .{ "highest", bigint.from_integer(rt, std.math.maxInt(i64)) }, .{ "figures", number(5) } })), "ERR_INVALID_ARG_VALUE");
}

test "exp_rounded rounds as the C library does where Zig's @exp is a unit off" {
    try testing.expectEqual(@as(f64, 0.7071067811865476), node_histogram.exp_rounded(-0.34657359027997264));
    try testing.expectEqual(@as(f64, 1), node_histogram.exp_rounded(0));
    try testing.expectEqual(@as(f64, 0), node_histogram.exp_rounded(-1e300));
    try testing.expect(std.math.isInf(node_histogram.exp_rounded(1e300)));
    try testing.expect(std.math.isNan(node_histogram.exp_rounded(std.math.nan(f64))));
}
