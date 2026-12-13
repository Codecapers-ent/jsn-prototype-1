//
// Built-in area: number-methods. Number.prototype.toFixed, toExponential and toPrecision, with the
// exact decimal digits ECMA-262 asks for, and Number.parseInt and Number.parseFloat, the same
// function objects as the globals. primitive.zig keeps the constructor, its constants and
// predicates, toString(radix) and valueOf.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const global_functions = @import("global-functions.zig");
const number_format = @import("../number-format.zig");
const primitive = @import("primitive.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const big = std.math.big.int;
const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// Installs this area's built-ins on the realm.
//
pub fn install(rt: *Runtime) void {
    const prototype = runtime_state.intrinsic(rt, .number_prototype);
    const constructor = runtime_state.intrinsic(rt, .number_constructor);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(constructor));
    _ = define.define_method(rt, prototype, "toFixed", number_to_fixed, 1);
    _ = define.define_method(rt, prototype, "toExponential", number_to_exponential, 1);
    _ = define.define_method(rt, prototype, "toPrecision", number_to_precision, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", number_to_locale_string, 0);
    _ = define.define_method(rt, constructor, "parseFloat", global_functions.parse_float, 1);
    _ = define.define_method(rt, constructor, "parseInt", global_functions.parse_int, 2);
}

//
// Returns the number `this` is or wraps, or throws the TypeError of `method`.
//
pub fn this_number(rt: *Runtime, call: *const NativeCall, method: []const u8) Thrown!f64 {
    const value = primitive.this_primitive(call.this, .number_wrapper) orelse {
        return primitive.throw_incompatible(rt, method, "Number");
    };
    return value_module.to_number_unchecked(value);
}

//
// Returns round(number * 10^scale) for a finite, non-negative number, ties rounding up, as an
// exact big integer the caller deinits.
//
pub fn round_scaled(gpa: Allocator, number: f64, scale: i32) Allocator.Error!big.Managed {
    assert(number >= 0);
    assert(std.math.isFinite(number));
    const bits: u64 = @bitCast(number);
    const exponent_bits: u64 = (bits >> 52) & 0x7ff;
    var mantissa: u64 = bits & ((@as(u64, 1) << 52) - 1);
    var binary_exponent: i32 = -1074;
    if (exponent_bits != 0) {
        mantissa |= @as(u64, 1) << 52;
        binary_exponent = @as(i32, @intCast(exponent_bits)) - 1075;
    }
    var numerator = try big.Managed.initSet(gpa, mantissa);
    defer numerator.deinit();
    var denominator = try big.Managed.initSet(gpa, 1);
    defer denominator.deinit();
    var power = try big.Managed.initSet(gpa, 10);
    defer power.deinit();
    if (binary_exponent >= 0) {
        try numerator.shiftLeft(&numerator, @intCast(binary_exponent));
    } else {
        try denominator.shiftLeft(&denominator, @intCast(-binary_exponent));
    }
    try power.pow(&power, @intCast(@abs(scale)));
    if (scale >= 0) {
        try numerator.mul(&numerator, &power);
    } else {
        try denominator.mul(&denominator, &power);
    }
    // round half up: floor((2 * numerator + denominator) / (2 * denominator))
    try numerator.shiftLeft(&numerator, 1);
    try numerator.add(&numerator, &denominator);
    try denominator.shiftLeft(&denominator, 1);
    var quotient = try big.Managed.init(gpa);
    errdefer quotient.deinit();
    var remainder = try big.Managed.init(gpa);
    defer remainder.deinit();
    try quotient.divFloor(&remainder, &numerator, &denominator);
    return quotient;
}

//
// Returns the decimal digits of round(number * 10^scale), allocated with `gpa`.
//
pub fn scaled_digits(gpa: Allocator, number: f64, scale: i32) Allocator.Error![]u8 {
    var rounded = try round_scaled(gpa, number, scale);
    defer rounded.deinit();
    return rounded.toString(gpa, 10, .lower) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidBase => unreachable,
    };
}

//
// The `count` significant digits of a finite, positive number and the decimal exponent of the
// first one: the number is about d1.d2..dcount times ten to the exponent.
//
pub const Significant = struct {
    digits: []u8,
    exponent: i32,
};

//
// Returns the integer n of exactly `count` digits and the exponent e for which
// n * 10^(e - count + 1) is closest to `number`, the larger n on a tie.
//
pub fn significant_digits(gpa: Allocator, number: f64, count: u32) Allocator.Error!Significant {
    assert(number > 0);
    assert(count >= 1);
    var exponent: i32 = number_format.shortest_digits(number).exponent - 1;
    while (true) {
        const digits = try scaled_digits(gpa, number, @as(i32, @intCast(count)) - 1 - exponent);
        if (digits.len > count) {
            gpa.free(digits);
            exponent += 1;
            continue;
        }
        if (digits.len < count) {
            gpa.free(digits);
            exponent -= 1;
            continue;
        }
        return .{ .digits = digits, .exponent = exponent };
    }
}

//
// Reads argument 0 as ToIntegerOrInfinity, 0 when it is undefined.
//
pub fn digits_argument(rt: *Runtime, call: *const NativeCall) Thrown!f64 {
    return conversions.to_integer_or_infinity(rt, argument(call, 0));
}

//
// Number.prototype.toFixed(fractionDigits).
//
pub fn number_to_fixed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number = try this_number(rt, call, "Number.prototype.toFixed");
    const fraction = try digits_argument(rt, call);
    if (!std.math.isFinite(fraction) or fraction < 0 or fraction > 100) {
        return errors.throw_range_error(rt, "toFixed() digits argument must be between 0 and 100");
    }
    if (!std.math.isFinite(number)) {
        return number_format.number_to_string(rt, number);
    }
    if (@abs(number) >= 1e21) {
        return number_format.number_to_string(rt, number);
    }
    const gpa = runtime_state.system_allocator(rt);
    const text = format_fixed(gpa, number, @intFromFloat(fraction)) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(text);

    return string.string_from_latin1(rt, text);
}

//
// Writes a finite number below 10^21 in magnitude with `fraction` digits after the point.
//
pub fn format_fixed(gpa: Allocator, number: f64, fraction: u32) Allocator.Error![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    if (number < 0) {
        try output.append(gpa, '-');
    }
    const digits = try scaled_digits(gpa, @abs(number), @intCast(fraction));
    defer gpa.free(digits);

    if (fraction == 0) {
        try output.appendSlice(gpa, digits);
        return output.toOwnedSlice(gpa);
    }
    if (digits.len <= fraction) {
        try output.appendSlice(gpa, "0.");
        try output.appendNTimes(gpa, '0', fraction - digits.len);
        try output.appendSlice(gpa, digits);
        return output.toOwnedSlice(gpa);
    }
    const point = digits.len - fraction;
    try output.appendSlice(gpa, digits[0..point]);
    try output.append(gpa, '.');
    try output.appendSlice(gpa, digits[point..]);
    return output.toOwnedSlice(gpa);
}

//
// Number.prototype.toLocaleString([locales [, options]]). Without ECMA-402 the format is
// implementation-defined; jsn writes node's en-US form for every locale and ignores the options:
// integer digits grouped in threes with ",", at most three fraction digits (ties up), "∞", "NaN".
//
pub fn number_to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number = try this_number(rt, call, "Number.prototype.toLocaleString");
    const gpa = runtime_state.system_allocator(rt);
    const text = format_locale(gpa, number) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(text);

    return string.string_from_wtf8(rt, text);
}

//
// Writes `number` in the en-US locale form as UTF-8 (see number_to_locale_string).
//
pub fn format_locale(gpa: Allocator, number: f64) Allocator.Error![]u8 {
    if (std.math.isNan(number)) {
        return gpa.dupe(u8, "NaN");
    }
    if (std.math.isInf(number)) {
        return gpa.dupe(u8, if (number < 0) "-\u{221E}" else "\u{221E}");
    }
    const fixed = try format_fixed(gpa, @abs(number), 3);
    defer gpa.free(fixed);

    const point = std.mem.indexOfScalar(u8, fixed, '.').?;
    var fraction = fixed[point + 1 ..];
    while (fraction.len > 0 and fraction[fraction.len - 1] == '0') {
        fraction = fraction[0 .. fraction.len - 1];
    }
    const negative = std.math.signbit(number);
    return group_digits(gpa, negative, fixed[0..point], fraction);
}

//
// Writes an optional "-", `integer` grouped in threes with ",", and "." `fraction` when it is not
// empty.
//
pub fn group_digits(gpa: Allocator, negative: bool, integer: []const u8, fraction: []const u8) Allocator.Error![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    if (negative) {
        try output.append(gpa, '-');
    }
    for (integer, 0..) |digit, index| {
        if (index > 0 and (integer.len - index) % 3 == 0) {
            try output.append(gpa, ',');
        }
        try output.append(gpa, digit);
    }
    if (fraction.len > 0) {
        try output.append(gpa, '.');
        try output.appendSlice(gpa, fraction);
    }
    return output.toOwnedSlice(gpa);
}

//
// Number.prototype.toExponential(fractionDigits).
//
pub fn number_to_exponential(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number = try this_number(rt, call, "Number.prototype.toExponential");
    const fraction = try digits_argument(rt, call);
    if (!std.math.isFinite(number)) {
        return number_format.number_to_string(rt, number);
    }
    if (!std.math.isFinite(fraction) or fraction < 0 or fraction > 100) {
        return errors.throw_range_error(rt, "toExponential() argument must be between 0 and 100");
    }
    const gpa = runtime_state.system_allocator(rt);
    var count: ?u32 = null;
    if (argument(call, 0) != undefined_value) {
        count = @as(u32, @intFromFloat(fraction)) + 1;
    }
    const text = format_exponential(gpa, number, count) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(text);

    return string.string_from_latin1(rt, text);
}

//
// Writes a finite number as d.ddde+x with `count` significant digits, or the shortest digits
// that read back as the number when `count` is null.
//
pub fn format_exponential(gpa: Allocator, number: f64, count: ?u32) Allocator.Error![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    if (number < 0) {
        try output.append(gpa, '-');
    }
    const magnitude = @abs(number);
    var digits: []u8 = undefined;
    var exponent: i32 = 0;
    if (magnitude == 0) {
        digits = try gpa.alloc(u8, count orelse 1);
        @memset(digits, '0');
    } else if (count) |significant| {
        const result = try significant_digits(gpa, magnitude, significant);
        digits = result.digits;
        exponent = result.exponent;
    } else {
        const shortest = number_format.shortest_digits(magnitude);
        digits = try gpa.dupe(u8, shortest.digits[0..shortest.count]);
        exponent = shortest.exponent - 1;
    }
    defer gpa.free(digits);

    try append_exponential(gpa, &output, digits, exponent);
    return output.toOwnedSlice(gpa);
}

//
// Appends d[.ddd]e+x or d[.ddd]e-x.
//
pub fn append_exponential(gpa: Allocator, output: *std.ArrayList(u8), digits: []const u8, exponent: i32) Allocator.Error!void {
    assert(digits.len >= 1);
    try output.append(gpa, digits[0]);
    if (digits.len > 1) {
        try output.append(gpa, '.');
        try output.appendSlice(gpa, digits[1..]);
    }
    try output.append(gpa, 'e');
    if (exponent >= 0) {
        try output.append(gpa, '+');
    } else {
        try output.append(gpa, '-');
    }
    var buffer: [16]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{@abs(exponent)}) catch unreachable;
    try output.appendSlice(gpa, text);
}

//
// Number.prototype.toPrecision(precision).
//
pub fn number_to_precision(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number = try this_number(rt, call, "Number.prototype.toPrecision");
    if (argument(call, 0) == undefined_value) {
        return number_format.number_to_string(rt, number);
    }
    const precision = try digits_argument(rt, call);
    if (!std.math.isFinite(number)) {
        return number_format.number_to_string(rt, number);
    }
    if (!std.math.isFinite(precision) or precision < 1 or precision > 100) {
        return errors.throw_range_error(rt, "toPrecision() argument must be between 1 and 100");
    }
    const gpa = runtime_state.system_allocator(rt);
    const text = format_precision(gpa, number, @intFromFloat(precision)) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(text);

    return string.string_from_latin1(rt, text);
}

//
// Writes a finite number with `precision` significant digits, in exponential notation when
// the exponent is below -6 or at least the precision.
//
pub fn format_precision(gpa: Allocator, number: f64, precision: u32) Allocator.Error![]u8 {
    assert(precision >= 1);
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    if (number < 0) {
        try output.append(gpa, '-');
    }
    const magnitude = @abs(number);
    var digits: []u8 = undefined;
    var exponent: i32 = 0;
    if (magnitude == 0) {
        digits = try gpa.alloc(u8, precision);
        @memset(digits, '0');
    } else {
        const result = try significant_digits(gpa, magnitude, precision);
        digits = result.digits;
        exponent = result.exponent;
    }
    defer gpa.free(digits);

    const count: i32 = @intCast(precision);
    if (exponent < -6 or exponent >= count) {
        try append_exponential(gpa, &output, digits, exponent);
        return output.toOwnedSlice(gpa);
    }
    if (exponent >= 0) {
        const point: usize = @intCast(exponent + 1);
        try output.appendSlice(gpa, digits[0..point]);
        if (point < digits.len) {
            try output.append(gpa, '.');
            try output.appendSlice(gpa, digits[point..]);
        }
        return output.toOwnedSlice(gpa);
    }
    try output.appendSlice(gpa, "0.");
    try output.appendNTimes(gpa, '0', @intCast(-(exponent + 1)));
    try output.appendSlice(gpa, digits);
    return output.toOwnedSlice(gpa);
}

test {
    _ = @import("number-methods.test.zig");
}
