//
// Tests for operators.zig.
//

const std = @import("std");
const bigint = @import("bigint.zig");
const operators = @import("operators.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const Outcome = test_runtime.Outcome;

const num = test_runtime.number;
const undef = value_module.undefined_value;
const null_v = value_module.null_value;
const true_v = value_module.true_value;
const false_v = value_module.false_value;

//
// Turns a boolean result into an Outcome so throws can be checked with the harness.
//
fn bool_of(rt: *Runtime, result: Thrown!bool) Outcome {
    return test_runtime.outcome_of(rt, if (result) |b| value_module.from_boolean(b) else |e| e);
}

fn big(rt: *Runtime, n: i64) Value {
    return bigint.from_integer(rt, n);
}

fn expect_big(outcome: Outcome, rt: *Runtime, n: i64) !void {
    switch (outcome) {
        .value => |v| {
            try testing.expect(value_module.is_bigint(v));
            try testing.expect(bigint.compare(v, big(rt, n)) == .eq);
        },
        .thrown => return error.TestUnexpectedThrow,
    }
}

fn plain_object(rt: *Runtime) !Value {
    return switch (test_runtime.construct(rt, "Object", &.{})) {
        .value => |v| v,
        .thrown => error.TestUnexpectedThrow,
    };
}

fn null_proto_object(rt: *Runtime) !Value {
    return test_runtime.call_value(rt, "Object.create", undef, &.{null_v});
}

fn number_object(rt: *Runtime, n: f64) !Value {
    return switch (test_runtime.construct(rt, "Number", &.{num(n)})) {
        .value => |v| v,
        .thrown => error.TestUnexpectedThrow,
    };
}

fn symbol_value(rt: *Runtime) !Value {
    return test_runtime.call_value(rt, "Symbol", undef, &.{test_runtime.text(rt, "s")});
}

fn expect_bool(outcome: Outcome, expected: bool) !void {
    try test_runtime.expect_value(outcome, value_module.from_boolean(expected));
}

test "type_of names every kind of value" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const cases = [_]struct { v: Value, name: []const u8 }{
        .{ .v = num(1), .name = "number" },
        .{ .v = test_runtime.text(rt, "x"), .name = "string" },
        .{ .v = try symbol_value(rt), .name = "symbol" },
        .{ .v = big(rt, 3), .name = "bigint" },
        .{ .v = try plain_object(rt), .name = "object" },
        .{ .v = test_runtime.lookup(rt, "Array"), .name = "function" },
        .{ .v = true_v, .name = "boolean" },
        .{ .v = undef, .name = "undefined" },
        .{ .v = null_v, .name = "object" },
    };
    for (cases) |case| {
        try testing.expect(string.equals_latin1(rt, operators.type_of(rt, case.v), case.name));
    }
}

test "add handles numbers, strings, objects, bigints and mixes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.add(rt, num(1), num(2))), 3);
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, operators.add(rt, test_runtime.text(rt, "a"), num(1))), "a1");
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, operators.add(rt, true_v, test_runtime.text(rt, "b"))), "trueb");
    try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.add(rt, try number_object(rt, 4), true_v)), 5);
    try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.add(rt, null_v, undef)), std.math.nan(f64));
    try expect_big(test_runtime.outcome_of(rt, operators.add(rt, big(rt, 2), big(rt, 5))), rt, 7);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.add(rt, big(rt, 2), num(5))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.add(rt, try null_proto_object(rt), num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.add(rt, num(1), try null_proto_object(rt))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.add(rt, try symbol_value(rt), test_runtime.text(rt, "a"))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.add(rt, test_runtime.text(rt, "a"), try symbol_value(rt))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.add(rt, try symbol_value(rt), num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.add(rt, num(1), try symbol_value(rt))), "TypeError");
}

test "numeric covers every number operator" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const Op = operators.NumericOperator;
    const cases = [_]struct { op: Op, a: f64, b: f64, r: f64 }{
        .{ .op = .subtract, .a = 5, .b = 3, .r = 2 },
        .{ .op = .multiply, .a = 5, .b = 3, .r = 15 },
        .{ .op = .divide, .a = 6, .b = 3, .r = 2 },
        .{ .op = .remainder, .a = 7, .b = 3, .r = 1 },
        .{ .op = .exponent, .a = 2, .b = 10, .r = 1024 },
        .{ .op = .shift_left, .a = 1, .b = 33, .r = 2 },
        .{ .op = .shift_left, .a = 1, .b = 31, .r = -2147483648 },
        .{ .op = .shift_right, .a = -8, .b = 1, .r = -4 },
        .{ .op = .shift_right_unsigned, .a = -1, .b = 0, .r = 4294967295 },
        .{ .op = .shift_right_unsigned, .a = -8, .b = 1, .r = 2147483644 },
        .{ .op = .bitwise_and, .a = 6, .b = 3, .r = 2 },
        .{ .op = .bitwise_or, .a = 6, .b = 3, .r = 7 },
        .{ .op = .bitwise_xor, .a = 6, .b = 3, .r = 5 },
    };
    for (cases) |case| {
        try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.numeric(rt, case.op, num(case.a), num(case.b))), case.r);
    }
    // Conversions: strings and booleans.
    try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.numeric(rt, .subtract, test_runtime.text(rt, "10"), true_v)), 9);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.numeric(rt, .multiply, big(rt, 1), num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.numeric(rt, .multiply, try symbol_value(rt), num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.numeric(rt, .multiply, num(1), try symbol_value(rt))), "TypeError");
}

test "number_remainder and number_exponent follow the spec edge cases" {
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    try testing.expect(std.math.isNan(operators.number_remainder(nan, 1)));
    try testing.expect(std.math.isNan(operators.number_remainder(1, nan)));
    try testing.expect(std.math.isNan(operators.number_remainder(inf, 1)));
    try testing.expect(std.math.isNan(operators.number_remainder(1, 0)));
    try testing.expectEqual(@as(f64, 5), operators.number_remainder(5, inf));
    const neg_zero = operators.number_remainder(-0.0, 3);
    try testing.expect(neg_zero == 0 and std.math.signbit(neg_zero));
    try testing.expectEqual(@as(f64, -1), operators.number_remainder(-7, 3));
    try testing.expectEqual(@as(f64, 1.5), operators.number_remainder(5.5, 2));

    try testing.expect(std.math.isNan(operators.number_exponent(2, nan)));
    try testing.expectEqual(@as(f64, 1), operators.number_exponent(nan, 0));
    try testing.expectEqual(@as(f64, 1), operators.number_exponent(nan, -0.0));
    try testing.expect(std.math.isNan(operators.number_exponent(1, inf)));
    try testing.expect(std.math.isNan(operators.number_exponent(-1, -inf)));
    try testing.expectEqual(inf, operators.number_exponent(2, inf));
    try testing.expectEqual(@as(f64, 0.25), operators.number_exponent(2, -2));
}

test "bigint_operation covers every operator" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const Op = operators.NumericOperator;
    const cases = [_]struct { op: Op, a: i64, b: i64, r: i64 }{
        .{ .op = .subtract, .a = 5, .b = 3, .r = 2 },
        .{ .op = .multiply, .a = 5, .b = 3, .r = 15 },
        .{ .op = .divide, .a = 7, .b = 2, .r = 3 },
        .{ .op = .divide, .a = -7, .b = 2, .r = -3 },
        .{ .op = .remainder, .a = -7, .b = 2, .r = -1 },
        .{ .op = .exponent, .a = 2, .b = 10, .r = 1024 },
        .{ .op = .shift_left, .a = 1, .b = 40, .r = 1 << 40 },
        .{ .op = .shift_right, .a = -9, .b = 1, .r = -5 },
        .{ .op = .bitwise_and, .a = 6, .b = 3, .r = 2 },
        .{ .op = .bitwise_or, .a = 6, .b = 3, .r = 7 },
        .{ .op = .bitwise_xor, .a = 6, .b = 3, .r = 5 },
    };
    for (cases) |case| {
        try expect_big(test_runtime.outcome_of(rt, operators.numeric(rt, case.op, big(rt, case.a), big(rt, case.b))), rt, case.r);
    }
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.numeric(rt, .shift_right_unsigned, big(rt, 1), big(rt, 1))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.numeric(rt, .divide, big(rt, 1), big(rt, 0))), "RangeError");
}

test "negate, bitwise_not and step_numeric" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.negate(rt, test_runtime.text(rt, "3"))), -3);
    try expect_big(test_runtime.outcome_of(rt, operators.negate(rt, big(rt, 3))), rt, -3);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.negate(rt, try symbol_value(rt))), "TypeError");
    try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.bitwise_not(rt, num(5))), -6);
    try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.bitwise_not(rt, num(4294967295))), -1 + 1);
    try expect_big(test_runtime.outcome_of(rt, operators.bitwise_not(rt, big(rt, 5))), rt, -6);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.bitwise_not(rt, try symbol_value(rt))), "TypeError");
    try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.step_numeric(rt, num(1), 1)), 2);
    try test_runtime.expect_number(test_runtime.outcome_of(rt, operators.step_numeric(rt, null_v, -1)), -1);
    try expect_big(test_runtime.outcome_of(rt, operators.step_numeric(rt, big(rt, 1), -1)), rt, 0);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, operators.step_numeric(rt, try symbol_value(rt), 1)), "TypeError");
}

test "strictly_equal" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expect(operators.strictly_equal(rt, num(0), num(-0.0)));
    try testing.expect(!operators.strictly_equal(rt, num(std.math.nan(f64)), num(std.math.nan(f64))));
    try testing.expect(operators.strictly_equal(rt, true_v, true_v));
    try testing.expect(operators.strictly_equal(rt, test_runtime.text(rt, "abc"), test_runtime.text(rt, "abc")));
    try testing.expect(!operators.strictly_equal(rt, test_runtime.text(rt, "abc"), test_runtime.text(rt, "abd")));
    try testing.expect(operators.strictly_equal(rt, big(rt, 7), big(rt, 7)));
    try testing.expect(!operators.strictly_equal(rt, big(rt, 7), big(rt, 8)));
    try testing.expect(!operators.strictly_equal(rt, num(1), true_v));
    try testing.expect(!operators.strictly_equal(rt, try plain_object(rt), try plain_object(rt)));
}

test "string_to_bigint trims white space and rejects non-ASCII" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const parsed = operators.string_to_bigint(rt, test_runtime.text(rt, "  \t42\n ")).?;
    try testing.expect(bigint.compare(parsed, big(rt, 42)) == .eq);
    try testing.expect(operators.string_to_bigint(rt, test_runtime.text(rt, "4\xe92")) == null);
    try testing.expect(operators.string_to_bigint(rt, test_runtime.text(rt, "1.5")) == null);
    const empty = operators.string_to_bigint(rt, test_runtime.text(rt, "   ")).?;
    try testing.expect(bigint.compare(empty, big(rt, 0)) == .eq);
}

test "loosely_equal follows IsLooselyEqual" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const t = test_runtime.text;
    const obj = try plain_object(rt);
    const sym = try symbol_value(rt);
    const Case = struct { a: Value, b: Value, r: bool };
    const cases = [_]Case{
        .{ .a = num(1), .b = num(1), .r = true },
        .{ .a = null_v, .b = undef, .r = true },
        .{ .a = undef, .b = null_v, .r = true },
        .{ .a = null_v, .b = num(0), .r = false },
        .{ .a = num(1), .b = t(rt, "1"), .r = true },
        .{ .a = t(rt, " 2 "), .b = num(2), .r = true },
        .{ .a = big(rt, 3), .b = t(rt, "3"), .r = true },
        .{ .a = big(rt, 3), .b = t(rt, "x"), .r = false },
        .{ .a = t(rt, "4"), .b = big(rt, 4), .r = true },
        .{ .a = t(rt, "4.5"), .b = big(rt, 4), .r = false },
        .{ .a = true_v, .b = num(1), .r = true },
        .{ .a = num(0), .b = false_v, .r = true },
        .{ .a = t(rt, "[object Object]"), .b = obj, .r = true },
        .{ .a = obj, .b = t(rt, "[object Object]"), .r = true },
        .{ .a = obj, .b = obj, .r = true },
        .{ .a = obj, .b = null_v, .r = false },
        .{ .a = undef, .b = obj, .r = false },
        .{ .a = big(rt, 5), .b = num(5), .r = true },
        .{ .a = big(rt, 5), .b = num(5.5), .r = false },
        .{ .a = big(rt, 5), .b = num(std.math.nan(f64)), .r = false },
        .{ .a = num(5), .b = big(rt, 5), .r = true },
        .{ .a = num(6), .b = big(rt, 5), .r = false },
        .{ .a = sym, .b = sym, .r = true },
        .{ .a = sym, .b = t(rt, "s"), .r = false },
        .{ .a = true_v, .b = t(rt, "1"), .r = true },
        .{ .a = try number_object(rt, 2), .b = big(rt, 2), .r = true },
    };
    for (cases, 0..) |case, index| {
        const result = try operators.loosely_equal(rt, case.a, case.b);
        if (result != case.r) {
            std.debug.print("loosely_equal case {d} gave {}\n", .{ index, result });
        }
        try testing.expectEqual(case.r, result);
    }
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.loosely_equal(rt, try null_proto_object(rt), num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.loosely_equal(rt, num(1), try null_proto_object(rt))), "TypeError");
    try testing.expect(operators.__is_same_type(null_v, null_v));
    try testing.expect(!operators.__is_same_type(null_v, undef));
    try testing.expect(!operators.__is_primitive_operand(true_v));
}

test "less_than and compare" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const t = test_runtime.text;
    const nan = num(std.math.nan(f64));
    // Number fast path for every relation.
    try testing.expect(try operators.compare(rt, .less, num(1), num(2)));
    try testing.expect(try operators.compare(rt, .less_equal, num(2), num(2)));
    try testing.expect(try operators.compare(rt, .greater, num(3), num(2)));
    try testing.expect(try operators.compare(rt, .greater_equal, num(2), num(2)));
    // Slow paths.
    try testing.expect(try operators.compare(rt, .less, t(rt, "a"), t(rt, "b")));
    try testing.expect(!try operators.compare(rt, .greater, t(rt, "a"), t(rt, "b")));
    try testing.expect(try operators.compare(rt, .less_equal, t(rt, "a"), t(rt, "a")));
    try testing.expect(!try operators.compare(rt, .greater_equal, t(rt, "a"), t(rt, "b")));
    try testing.expect(!try operators.compare(rt, .less, nan, true_v));
    try testing.expect(!try operators.compare(rt, .less_equal, true_v, nan));
    try testing.expect(!try operators.compare(rt, .greater_equal, true_v, nan));
    try testing.expect(!try operators.compare(rt, .greater, true_v, nan));
    try testing.expect(try operators.compare(rt, .less, big(rt, 1), t(rt, "2")));
    try testing.expectEqual(@as(?bool, null), try operators.less_than(rt, big(rt, 1), t(rt, "z"), true));
    try testing.expect(try operators.compare(rt, .less, t(rt, "1"), big(rt, 2)));
    try testing.expectEqual(@as(?bool, null), try operators.less_than(rt, t(rt, "z"), big(rt, 1), true));
    try testing.expect(try operators.compare(rt, .less, big(rt, 1), big(rt, 2)));
    try testing.expect(try operators.compare(rt, .less, big(rt, 1), num(1.5)));
    try testing.expectEqual(@as(?bool, null), try operators.less_than(rt, big(rt, 1), nan, true));
    try testing.expect(try operators.compare(rt, .less, num(0.5), big(rt, 1)));
    try testing.expectEqual(@as(?bool, null), try operators.less_than(rt, nan, big(rt, 1), true));
    try testing.expect(try operators.compare(rt, .greater, try number_object(rt, 3), num(2)));
    // Throws from ToPrimitive and ToNumeric, in both evaluation orders.
    const bad = try null_proto_object(rt);
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.compare(rt, .less, bad, num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.compare(rt, .less, num(1), bad)), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.compare(rt, .greater, bad, num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.compare(rt, .greater, num(1), bad)), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.compare(rt, .less_equal, num(1), bad)), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.compare(rt, .greater_equal, num(1), bad)), "TypeError");
    const sym = try symbol_value(rt);
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.compare(rt, .less, sym, num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.compare(rt, .less, num(1), sym)), "TypeError");
}

test "instance_of and ordinary_has_instance" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array_ctor = test_runtime.lookup(rt, "Array");
    const map_ctor = test_runtime.lookup(rt, "Map");
    const list = try test_runtime.call_value(rt, "Array.of", array_ctor, &.{num(1)});
    try testing.expect(try operators.instance_of(rt, list, array_ctor));
    try testing.expect(try operators.instance_of(rt, list, test_runtime.lookup(rt, "Object")));
    try testing.expect(!try operators.instance_of(rt, list, map_ctor));
    try testing.expect(!try operators.instance_of(rt, num(1), array_ctor));
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.instance_of(rt, list, num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.instance_of(rt, list, try plain_object(rt))), "TypeError");
    // A getter for Symbol.hasInstance that throws.
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.instance_of(rt, list, try null_proto_object(rt))), "TypeError");

    const bound = try test_runtime.call_value(rt, "Function.prototype.bind", array_ctor, &.{undef});
    try testing.expect(try operators.ordinary_has_instance(rt, bound, list));
    try testing.expect(try operators.instance_of(rt, list, bound));
    try testing.expect(!try operators.ordinary_has_instance(rt, try plain_object(rt), list));
    try testing.expect(!try operators.ordinary_has_instance(rt, array_ctor, num(3)));
    try testing.expect(!try operators.ordinary_has_instance(rt, map_ctor, try null_proto_object(rt)));
    // A callable target without Symbol.hasInstance falls back to OrdinaryHasInstance.
    const bare = try test_runtime.call_value(rt, "Function.prototype.bind", array_ctor, &.{undef});
    _ = try test_runtime.call_value(rt, "Reflect.setPrototypeOf", undef, &.{ bare, null_v });
    try testing.expect(try operators.instance_of(rt, list, bare));
    try testing.expect(!try operators.instance_of(rt, num(1), bare));
    const max = test_runtime.lookup(rt, "Math.max");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.ordinary_has_instance(rt, max, list)), "TypeError");
}

test "has_property_operator" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const t = test_runtime.text;
    const list = try test_runtime.call_value(rt, "Array.of", test_runtime.lookup(rt, "Array"), &.{num(1)});
    try testing.expect(try operators.has_property_operator(rt, num(0), list));
    try testing.expect(try operators.has_property_operator(rt, t(rt, "length"), list));
    try testing.expect(!try operators.has_property_operator(rt, num(5), list));
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.has_property_operator(rt, t(rt, "a"), t(rt, "abc"))), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.has_property_operator(rt, try symbol_value(rt), num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.has_property_operator(rt, try null_proto_object(rt), num(1))), "TypeError");
    try test_runtime.expect_thrown(rt, bool_of(rt, operators.has_property_operator(rt, try null_proto_object(rt), list)), "TypeError");
}
