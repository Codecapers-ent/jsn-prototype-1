//
// Tests of math.zig.
//

const std = @import("std");
const math = @import("math.zig");

const testing = std.testing;
const inf = std.math.inf(f64);
const nan = std.math.nan(f64);

//
// Checks that two numbers are the same Number value: equal bits for zeros, both NaN for NaN.
//
pub fn expect_same(expected: f64, actual: f64) !void {
    if (std.math.isNan(expected)) {
        try testing.expect(std.math.isNan(actual));
        return;
    }
    try testing.expectEqual(@as(u64, @bitCast(expected)), @as(u64, @bitCast(actual)));
}

test "constants hold the values of clause 21.3.1" {
    try expect_same(std.math.pi, math.constants[5].number);
    try expect_same(std.math.e, math.constants[0].number);
    try expect_same(std.math.ln2, math.constants[2].number);
    try expect_same(std.math.ln10, math.constants[1].number);
    try expect_same(std.math.log2e, math.constants[4].number);
    try expect_same(std.math.log10e, math.constants[3].number);
    try expect_same(std.math.sqrt2, math.constants[7].number);
    try expect_same(std.math.sqrt1_2, math.constants[6].number);
}

test "round rounds ties up and keeps the sign of zero" {
    try expect_same(3, math.round(2.5));
    try expect_same(-2, math.round(-2.5));
    try expect_same(2, math.round(2.4));
    try expect_same(-0.0, math.round(-0.4));
    try expect_same(0, math.round(0.49999999999999994));
    try expect_same(-0.0, math.round(-0.0));
    try expect_same(inf, math.round(inf));
    try expect_same(nan, math.round(nan));
    try expect_same(4503599627370497, math.round(4503599627370497));
    try expect_same(-3, math.round(-2.6));
}

test "sign gives -1, 1 or the argument" {
    try expect_same(-1, math.sign(-3));
    try expect_same(1, math.sign(7));
    try expect_same(-0.0, math.sign(-0.0));
    try expect_same(0, math.sign(0));
    try expect_same(nan, math.sign(nan));
}

test "max_of and min_of order the zeros and propagate NaN" {
    try expect_same(0, math.max_of(-0.0, 0));
    try expect_same(-0.0, math.max_of(-0.0, -0.0));
    try expect_same(-0.0, math.min_of(0, -0.0));
    try expect_same(0, math.min_of(0, 0));
    try expect_same(nan, math.max_of(1, nan));
    try expect_same(nan, math.min_of(nan, 1));
    try expect_same(5, math.max_of(1, 5));
    try expect_same(5, math.max_of(5, 1));
    try expect_same(-5, math.min_of(1, -5));
    try expect_same(-5, math.min_of(-5, 1));
}

test "exponentiate follows Number::exponentiate" {
    try expect_same(1024, math.exponentiate(2, 10));
    try expect_same(2, math.exponentiate(4, 0.5));
    try expect_same(nan, math.exponentiate(-8, 1.0 / 3.0));
    try expect_same(nan, math.exponentiate(1, nan));
    try expect_same(1, math.exponentiate(nan, 0));
    try expect_same(1, math.exponentiate(nan, -0.0));
    try expect_same(nan, math.exponentiate(nan, 1));
    try expect_same(nan, math.exponentiate(1, inf));
    try expect_same(nan, math.exponentiate(-1, -inf));
    try expect_same(inf, math.exponentiate(2, inf));
}

test "hypot scales, compensates and orders Infinity before NaN" {
    try expect_same(5, math.hypot(&.{ 3, 4 }));
    try expect_same(13, math.hypot(&.{ 5, 12 }));
    try expect_same(3.741657386773941, math.hypot(&.{ 1, 2, 3 }));
    try expect_same(0, math.hypot(&.{}));
    try expect_same(0, math.hypot(&.{ 0, 0 }));
    try expect_same(3, math.hypot(&.{3}));
    try expect_same(inf, math.hypot(&.{ 1, inf, nan }));
    try expect_same(inf, math.hypot(&.{ nan, inf }));
    try expect_same(nan, math.hypot(&.{ 1, nan }));
}

test "the exact functions give exact results" {
    try expect_same(5.5, math.abs(-5.5));
    try expect_same(0, math.abs(-0.0));
    try expect_same(-2, math.floor(-1.5));
    try expect_same(-1, math.ceil(-1.5));
    try expect_same(-0.0, math.ceil(-0.5));
    try expect_same(-1, math.trunc(-1.5));
    try expect_same(12, math.sqrt(144));
    try expect_same(nan, math.sqrt(-1));
    try expect_same(-0.0, math.sqrt(-0.0));
    try expect_same(-3, math.cbrt(-27));
    try expect_same(10, math.cbrt(1000));
    try expect_same(5.5, math.fround(5.5));
    try expect_same(5.050000190734863, math.fround(5.05));
    try expect_same(inf, math.fround(0x1p128));
    try expect_same(1.3369140625, math.f16round(1.337));
    try expect_same(inf, math.f16round(65520));
    try expect_same(65504, math.f16round(65519));
    try expect_same(0, math.fround(1e-50));
    try expect_same(1, math.exp(0));
    try expect_same(0, math.log(1));
    try expect_same(-inf, math.log(0));
    try expect_same(nan, math.log(-1));
    try expect_same(10, math.log2(1024));
    try expect_same(3, math.log10(1000));
}

test "the transcendental functions match node's results" {
    try expect_same(0.8414709848078965, math.sin(1));
    try expect_same(0.5403023058681398, math.cos(1));
    try expect_same(1.5574077246549023, math.tan(1));
    try expect_same(0.5235987755982989, math.asin(0.5));
    try expect_same(1.0471975511965979, math.acos(0.5));
    try expect_same(0.7853981633974483, math.atan(1));
    try expect_same(1.1752011936438014, math.sinh(1));
    try expect_same(1.5430806348152437, math.cosh(1));
    try expect_same(0.46211715726000974, math.tanh(0.5));
    try expect_same(0.881373587019543, math.asinh(1));
    try expect_same(1.3169578969248166, math.acosh(2));
    try expect_same(0.5493061443340548, math.atanh(0.5));
    try expect_same(7.38905609893065, math.exp(2));
    try expect_same(0.000010000050000166668, math.expm1(1e-5));
    try expect_same(2.302585092994046, math.log(10));
    try expect_same(0.000009999950000333332, math.log1p(1e-5));
    try expect_same(1.584962500721156, math.log2(3));
    try expect_same(0.3010299956639812, math.log10(2));
    try expect_same(1.2599210498948732, math.cbrt(2));
}

test "cosh covers every range of fdlibm's algorithm" {
    try expect_same(inf, math.cosh(inf));
    try expect_same(inf, math.cosh(-inf));
    try expect_same(nan, math.cosh(nan));
    try expect_same(1, math.cosh(0));
    try expect_same(1, math.cosh(1e-300));
    try expect_same(1.0050041680558035, math.cosh(0.1));
    try expect_same(1.5430806348152437, math.cosh(-1));
    try expect_same(5.343237290762231e12, math.cosh(30));
    try expect_same(1.1169973830808557e308, math.cosh(710));
    try expect_same(inf, math.cosh(711));
}

test "exp covers every range of fdlibm's algorithm" {
    try expect_same(nan, math.exp(nan));
    try expect_same(inf, math.exp(inf));
    try expect_same(0, math.exp(-inf));
    try expect_same(inf, math.exp(710));
    try expect_same(0, math.exp(-746));
    try expect_same(2.718281828459045, math.exp(1));
    try expect_same(0.36787944117144233, math.exp(-1));
    try expect_same(1.0000000001, math.exp(1e-10));
    try expect_same(1.1051709180756477, math.exp(0.1));
    try expect_same(1.0686474581524463e13, math.exp(30));
    try expect_same(1.6549840276802644e308, math.exp(709.7));
    try expect_same(6.626246175714291e-306, math.exp(-702.7));
    try expect_same(5e-324, math.exp(-744.4));
    try expect_same(1.7976931348622732e308, math.exp(709.782712893384));
}

test "the inverse hyperbolic functions give NaN outside their domains" {
    try expect_same(nan, math.acosh(0.5));
    try expect_same(0, math.acosh(1));
    try expect_same(inf, math.atanh(1));
    try expect_same(nan, math.atanh(2));
    try expect_same(nan, math.atanh(-2));
    try expect_same(-0.0, math.asinh(-0.0));
    try expect_same(nan, math.asin(2));
    try expect_same(0, math.acos(1));
}

const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

test "the Math natives convert their arguments and throw on a Symbol" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const call = test_runtime.call;
    const n = test_runtime.number;
    const undef = value_module.undefined_value;
    const symbol = test_runtime.lookup(rt, "Symbol.iterator");

    try test_runtime.expect_number(call(rt, "Math.abs", undef, &.{test_runtime.text(rt, "-3")}), 3);
    try test_runtime.expect_thrown(rt, call(rt, "Math.abs", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_number(call(rt, "Math.atan2", undef, &.{ n(1), n(1) }), std.math.pi / 4.0);
    try test_runtime.expect_thrown(rt, call(rt, "Math.atan2", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Math.atan2", undef, &.{ n(1), symbol }), "TypeError");
    try test_runtime.expect_number(call(rt, "Math.clz32", undef, &.{n(1)}), 31);
    try test_runtime.expect_thrown(rt, call(rt, "Math.clz32", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_number(call(rt, "Math.imul", undef, &.{ n(0xffffffff), n(5) }), -5);
    try test_runtime.expect_thrown(rt, call(rt, "Math.imul", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Math.imul", undef, &.{ n(1), symbol }), "TypeError");
    try test_runtime.expect_number(call(rt, "Math.hypot", undef, &.{ n(3), n(-4) }), 5);
    try test_runtime.expect_thrown(rt, call(rt, "Math.hypot", undef, &.{ n(3), symbol }), "TypeError");
    try test_runtime.expect_number(call(rt, "Math.max", undef, &.{ n(3), n(7) }), 7);
    try test_runtime.expect_thrown(rt, call(rt, "Math.max", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_number(call(rt, "Math.min", undef, &.{ n(3), n(7) }), 3);
    try test_runtime.expect_number(call(rt, "Math.min", undef, &.{}), std.math.inf(f64));
    try test_runtime.expect_thrown(rt, call(rt, "Math.min", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_number(call(rt, "Math.pow", undef, &.{ n(2), n(10) }), 1024);
    try test_runtime.expect_thrown(rt, call(rt, "Math.pow", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Math.pow", undef, &.{ n(2), symbol }), "TypeError");
    for (0..4) |_| {
        const outcome = call(rt, "Math.random", undef, &.{});
        const r = value_module.to_number_unchecked(outcome.value);
        try testing.expect(r >= 0 and r < 1);
    }
    try expect_same(nan, math.exponentiate(nan, 2));
    try expect_same(1, math.exponentiate(nan, 0));
    try expect_same(nan, math.exponentiate(-1, inf));
}
