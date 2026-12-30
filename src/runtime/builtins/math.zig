//
// The Math object of ECMA-262 2025 clause 21.3: its value properties, [Symbol.toStringTag] and
// every function. The transcendental functions come from Zig's std.math and the float builtins,
// which compile in a freestanding image; Math.random runs xorshift128+ over the runtime's state,
// which the realm seeds from the platform's random source.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;

//
// A Math value property: its name and number.
//
pub const Constant = struct {
    name: []const u8,
    number: f64,
};

//
// The value properties of the Math object (21.3.1), in clause order.
//
pub const constants = [_]Constant{
    .{ .name = "E", .number = 2.718281828459045 },
    .{ .name = "LN10", .number = 2.302585092994046 },
    .{ .name = "LN2", .number = 0.6931471805599453 },
    .{ .name = "LOG10E", .number = 0.4342944819032518 },
    .{ .name = "LOG2E", .number = 1.4426950408889634 },
    .{ .name = "PI", .number = 3.141592653589793 },
    .{ .name = "SQRT1_2", .number = 0.7071067811865476 },
    .{ .name = "SQRT2", .number = 1.4142135623730951 },
};

//
// A function of one number: the operation a one-argument Math function applies after ToNumber.
//
pub const UnaryOperation = fn (x: f64) f64;

//
// Installs the Math object on the global object.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const math = object.create_object(rt, object_prototype);
    // Unrolled, so each constant is a value of its own that the linker keeps only when it is
    // named, with its name kept apart from the runtime's strings.
    inline for (constants) |constant| {
        define.member_value(rt, math, constant.name, value_module.from_number(constant.number), 0, @src());
    }
    define.define_string_tag(rt, math, "Math");
    define.method(rt, math, "abs", unary(abs), 1, @src());
    define.method(rt, math, "acos", unary(acos), 1, @src());
    define.method(rt, math, "acosh", unary(acosh), 1, @src());
    define.method(rt, math, "asin", unary(asin), 1, @src());
    define.method(rt, math, "asinh", unary(asinh), 1, @src());
    define.method(rt, math, "atan", unary(atan), 1, @src());
    define.method(rt, math, "atanh", unary(atanh), 1, @src());
    define.method(rt, math, "atan2", math_atan2, 2, @src());
    define.method(rt, math, "cbrt", unary(cbrt), 1, @src());
    define.method(rt, math, "ceil", unary(ceil), 1, @src());
    define.method(rt, math, "clz32", math_clz32, 1, @src());
    define.method(rt, math, "cos", unary(cos), 1, @src());
    define.method(rt, math, "cosh", unary(cosh), 1, @src());
    define.method(rt, math, "exp", unary(exp), 1, @src());
    define.method(rt, math, "expm1", unary(expm1), 1, @src());
    define.method(rt, math, "floor", unary(floor), 1, @src());
    define.method(rt, math, "fround", unary(fround), 1, @src());
    define.method(rt, math, "f16round", unary(f16round), 1, @src());
    define.method(rt, math, "hypot", math_hypot, 2, @src());
    define.method(rt, math, "imul", math_imul, 2, @src());
    define.method(rt, math, "log", unary(log), 1, @src());
    define.method(rt, math, "log1p", unary(log1p), 1, @src());
    define.method(rt, math, "log10", unary(log10), 1, @src());
    define.method(rt, math, "log2", unary(log2), 1, @src());
    define.method(rt, math, "max", math_max, 2, @src());
    define.method(rt, math, "min", math_min, 2, @src());
    define.method(rt, math, "pow", math_pow, 2, @src());
    define.method(rt, math, "random", math_random, 0, @src());
    define.method(rt, math, "round", unary(round), 1, @src());
    define.method(rt, math, "sign", unary(sign), 1, @src());
    define.method(rt, math, "sin", unary(sin), 1, @src());
    define.method(rt, math, "sinh", unary(sinh), 1, @src());
    define.method(rt, math, "sqrt", unary(sqrt), 1, @src());
    define.method(rt, math, "tan", unary(tan), 1, @src());
    define.method(rt, math, "tanh", unary(tanh), 1, @src());
    define.method(rt, math, "trunc", unary(trunc), 1, @src());
    const global = runtime_state.intrinsic(rt, .global_object);
    define.named_value(rt, global, "Math", math, attribute.writable | attribute.configurable);
}

//
// Returns the native body of a one-argument Math function: ToNumber(x), then the operation.
//
pub fn unary(comptime operation: UnaryOperation) define.NativeBody {
    const Body = struct {
        //
        // Runs the operation on the first argument.
        //
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const x = try conversions.to_number(rt, argument(call, 0));
            return value_module.from_number(operation(x));
        }
    };
    return Body.body;
}

//
// Math.abs.
//
pub fn abs(x: f64) f64 {
    return @abs(x);
}

//
// Math.acos.
//
pub fn acos(x: f64) f64 {
    return std.math.acos(x);
}

//
// Math.acosh.
//
pub fn acosh(x: f64) f64 {
    if (x < 1) {
        return std.math.nan(f64);
    }
    return std.math.acosh(x);
}

//
// Math.asin.
//
pub fn asin(x: f64) f64 {
    return std.math.asin(x);
}

//
// Math.asinh.
//
pub fn asinh(x: f64) f64 {
    return std.math.asinh(x);
}

//
// Math.atan.
//
pub fn atan(x: f64) f64 {
    return std.math.atan(x);
}

//
// Math.atanh.
//
pub fn atanh(x: f64) f64 {
    if (x > 1 or x < -1) {
        return std.math.nan(f64);
    }
    return std.math.atanh(x);
}

//
// Math.cbrt.
//
pub fn cbrt(x: f64) f64 {
    return std.math.cbrt(x);
}

//
// Math.ceil.
//
pub fn ceil(x: f64) f64 {
    return @ceil(x);
}

//
// Math.cos.
//
pub fn cos(x: f64) f64 {
    return @cos(x);
}

//
// Math.cosh, as fdlibm computes it (V8's algorithm), since std.math.cosh differs from it in the
// last bit for some arguments, such as 1.
//
pub fn cosh(x: f64) f64 {
    const magnitude = @abs(x);
    const high: u32 = @truncate(@as(u64, @bitCast(magnitude)) >> 32);
    if (high >= 0x7ff00000) {
        return x * x;
    }
    if (high < 0x3fd62e43) {
        const t = std.math.expm1(magnitude);
        const w = 1 + t;
        if (high < 0x3c800000) {
            return w;
        }
        return 1 + (t * t) / (w + w);
    }
    if (high < 0x40360000) {
        const t = exp(magnitude);
        return 0.5 * t + 0.5 / t;
    }
    if (high < 0x40862e42) {
        return 0.5 * exp(magnitude);
    }
    if (magnitude <= 7.10475860073943977113e+02) {
        const w = exp(0.5 * magnitude);
        const t = 0.5 * w;
        return t * w;
    }
    return std.math.inf(f64);
}

//
// Math.exp, as fdlibm computes it with V8's exact result for 1, since Zig's exp differs from it
// in the last bit for some arguments, such as 1.
//
pub fn exp(x: f64) f64 {
    const ln2_high = [2]f64{ 6.93147180369123816490e-01, -6.93147180369123816490e-01 };
    const ln2_low = [2]f64{ 1.90821492927058770002e-10, -1.90821492927058770002e-10 };
    const halves = [2]f64{ 0.5, -0.5 };
    const bits: u64 = @bitCast(x);
    const negative: usize = @intCast(bits >> 63);
    const high: u32 = @as(u32, @truncate(bits >> 32)) & 0x7fffffff;
    if (high >= 0x40862e42) {
        if (std.math.isNan(x)) {
            return x;
        }
        if (x > 7.09782712893383973096e+02) {
            return std.math.inf(f64);
        }
        if (x < -7.45133219101941108420e+02) {
            return 0;
        }
    }
    var reduced = x;
    var high_part: f64 = 0;
    var low_part: f64 = 0;
    var k: i32 = 0;
    if (high > 0x3fd62e42) {
        if (high < 0x3ff0a2b2) {
            if (x == 1) {
                return std.math.e;
            }
            high_part = x - ln2_high[negative];
            low_part = ln2_low[negative];
            k = 1 - 2 * @as(i32, @intCast(negative));
        } else {
            k = @intFromFloat(1.44269504088896338700e+00 * x + halves[negative]);
            const t: f64 = @floatFromInt(k);
            high_part = x - t * ln2_high[0];
            low_part = t * ln2_low[0];
        }
        reduced = high_part - low_part;
    } else if (high < 0x3e300000) {
        return 1 + x;
    }
    const t = reduced * reduced;
    const c = reduced - t * (1.66666666666666019037e-01 + t * (-2.77777777770155933842e-03 +
        t * (6.61375632143793436117e-05 + t * (-1.65339022054652515390e-06 +
        t * 4.13813679705723846039e-08))));
    if (k == 0) {
        return 1 - ((reduced * c) / (c - 2) - reduced);
    }
    const y = 1 - ((low_part - (reduced * c) / (2 - c)) - high_part);
    if (k >= -1021) {
        if (k == 1024) {
            return y * 2 * 0x1p1023;
        }
        return y * power_of_two(k);
    }
    return y * power_of_two(k + 1000) * 0x1p-1000;
}

//
// Returns 2 to the power k for a normal exponent k.
//
pub fn power_of_two(k: i32) f64 {
    assert(k >= -1022 and k <= 1023);
    const biased: u64 = @intCast(k + 1023);
    return @bitCast(biased << 52);
}

//
// Math.expm1.
//
pub fn expm1(x: f64) f64 {
    return std.math.expm1(x);
}

//
// Math.floor.
//
pub fn floor(x: f64) f64 {
    return @floor(x);
}

//
// Math.fround: the nearest single-precision value, rounding ties to even.
//
pub fn fround(x: f64) f64 {
    const single: f32 = @floatCast(x);
    return single;
}

//
// Math.f16round: the nearest half-precision value, rounding ties to even.
//
pub fn f16round(x: f64) f64 {
    const half: f16 = @floatCast(x);
    return half;
}

//
// Math.log.
//
pub fn log(x: f64) f64 {
    return @log(x);
}

//
// Math.log1p.
//
pub fn log1p(x: f64) f64 {
    return std.math.log1p(x);
}

//
// Math.log10.
//
pub fn log10(x: f64) f64 {
    return @log10(x);
}

//
// Math.log2.
//
pub fn log2(x: f64) f64 {
    return @log2(x);
}

//
// Math.round: the integer closest to x, ties toward +Infinity; -0 for x in [-0.5, -0].
//
pub fn round(x: f64) f64 {
    if (!std.math.isFinite(x) or x == 0) {
        return x;
    }
    if (x > 0 and x < 0.5) {
        return 0;
    }
    if (x < 0 and x >= -0.5) {
        return -0.0;
    }
    var result = @floor(x);
    if (x - result >= 0.5) {
        result += 1;
    }
    return result;
}

//
// Math.sign: -1, 1, or x itself for NaN and the zeros.
//
pub fn sign(x: f64) f64 {
    if (x > 0) {
        return 1;
    }
    if (x < 0) {
        return -1;
    }
    return x;
}

//
// Math.sin.
//
pub fn sin(x: f64) f64 {
    return @sin(x);
}

//
// Math.sinh.
//
pub fn sinh(x: f64) f64 {
    return std.math.sinh(x);
}

//
// Math.sqrt.
//
pub fn sqrt(x: f64) f64 {
    return @sqrt(x);
}

//
// Math.tan.
//
pub fn tan(x: f64) f64 {
    return @tan(x);
}

//
// Math.tanh.
//
pub fn tanh(x: f64) f64 {
    return std.math.tanh(x);
}

//
// Math.trunc.
//
pub fn trunc(x: f64) f64 {
    return @trunc(x);
}

//
// Math.atan2(y, x).
//
pub fn math_atan2(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const y = try conversions.to_number(rt, argument(call, 0));
    const x = try conversions.to_number(rt, argument(call, 1));
    return value_module.from_number(std.math.atan2(y, x));
}

//
// Math.clz32(x): the leading zero bits of ToUint32(x).
//
pub fn math_clz32(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const n = try conversions.to_uint32(rt, argument(call, 0));
    return value_module.from_number(@floatFromInt(@clz(n)));
}

//
// Math.imul(a, b): the product of ToUint32(a) and ToUint32(b) modulo 2^32, as a signed 32-bit
// integer.
//
pub fn math_imul(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const a = try conversions.to_uint32(rt, argument(call, 0));
    const b = try conversions.to_uint32(rt, argument(call, 1));
    const product: i32 = @bitCast(a *% b);
    return value_module.from_number(@floatFromInt(product));
}

//
// Math.hypot(...args): ToNumber on every argument, each once and in order, then hypot.
//
pub fn math_hypot(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var magnitudes: std.ArrayList(f64) = .empty;
    defer magnitudes.deinit(gpa);
    for (call.arguments) |item| {
        const magnitude = @abs(try conversions.to_number(rt, item));
        magnitudes.append(gpa, magnitude) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    return value_module.from_number(hypot(magnitudes.items));
}

//
// The hypotenuse of magnitudes already through ToNumber and abs: Infinity wins over NaN, NaN
// over the rest, and the root of the sum of squares is taken with the largest magnitude scaled
// out and a compensated sum, as V8 does.
//
pub fn hypot(magnitudes: []const f64) f64 {
    var largest: f64 = 0;
    var saw_nan = false;
    for (magnitudes) |magnitude| {
        if (std.math.isInf(magnitude)) {
            return std.math.inf(f64);
        }
        if (std.math.isNan(magnitude)) {
            saw_nan = true;
        } else if (magnitude > largest) {
            largest = magnitude;
        }
    }
    if (saw_nan) {
        return std.math.nan(f64);
    }
    if (largest == 0) {
        return 0;
    }
    var sum: f64 = 0;
    var compensation: f64 = 0;
    for (magnitudes) |magnitude| {
        const scaled = magnitude / largest;
        const summand = scaled * scaled - compensation;
        const preliminary = sum + summand;
        compensation = (preliminary - sum) - summand;
        sum = preliminary;
    }
    return @sqrt(sum) * largest;
}

//
// Math.max(...args): ToNumber on every argument, NaN if any is NaN, +0 above -0.
//
pub fn math_max(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var result = -std.math.inf(f64);
    for (call.arguments) |item| {
        const number = try conversions.to_number(rt, item);
        result = max_of(result, number);
    }
    return value_module.from_number(result);
}

//
// Math.min(...args): ToNumber on every argument, NaN if any is NaN, -0 below +0.
//
pub fn math_min(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var result = std.math.inf(f64);
    for (call.arguments) |item| {
        const number = try conversions.to_number(rt, item);
        result = min_of(result, number);
    }
    return value_module.from_number(result);
}

//
// The larger of two numbers as Math.max orders them.
//
pub fn max_of(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) {
        return std.math.nan(f64);
    }
    if (a == 0 and b == 0) {
        if (std.math.signbit(a) and std.math.signbit(b)) {
            return -0.0;
        }
        return 0;
    }
    if (b > a) {
        return b;
    }
    return a;
}

//
// The smaller of two numbers as Math.min orders them.
//
pub fn min_of(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) {
        return std.math.nan(f64);
    }
    if (a == 0 and b == 0) {
        if (std.math.signbit(a) or std.math.signbit(b)) {
            return -0.0;
        }
        return 0;
    }
    if (b < a) {
        return b;
    }
    return a;
}

//
// Math.pow(base, exponent).
//
pub fn math_pow(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const base = try conversions.to_number(rt, argument(call, 0));
    const exponent = try conversions.to_number(rt, argument(call, 1));
    return value_module.from_number(exponentiate(base, exponent));
}

//
// Number::exponentiate (6.1.6.1.3): like C's pow except that a NaN exponent always gives NaN
// and a base of magnitude 1 with an infinite exponent gives NaN.
//
pub fn exponentiate(base: f64, exponent: f64) f64 {
    if (std.math.isNan(exponent)) {
        return std.math.nan(f64);
    }
    if (exponent == 0) {
        return 1;
    }
    if (std.math.isNan(base)) {
        return std.math.nan(f64);
    }
    if (@abs(base) == 1 and std.math.isInf(exponent)) {
        return std.math.nan(f64);
    }
    return std.math.pow(f64, base, exponent);
}

//
// Math.random(): a number in [0, 1) from the next 53 bits of xorshift128+.
//
pub fn math_random(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return value_module.from_number(next_random(rt));
}

//
// Advances the xorshift128+ state and returns its top 53 bits as a number in [0, 1).
//
pub fn next_random(rt: *Runtime) f64 {
    var s1 = rt.random_state[0];
    const s0 = rt.random_state[1];
    rt.random_state[0] = s0;
    s1 ^= s1 << 23;
    s1 ^= s1 >> 17;
    s1 ^= s0;
    s1 ^= s0 >> 26;
    rt.random_state[1] = s1;
    const bits = (rt.random_state[0] +% rt.random_state[1]) >> 11;
    const result = @as(f64, @floatFromInt(bits)) * 0x1.0p-53;
    assert(result >= 0 and result < 1);
    return result;
}

test {
    _ = @import("math.test.zig");
}
