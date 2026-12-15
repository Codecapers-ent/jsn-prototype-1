//
// Exact decimal numbers for Intl.NumberFormat and Intl.PluralRules (ECMA-402 15.5). A number to
// format is an Intl mathematical value: a Number as its shortest decimal digits (as V8 takes it),
// a BigInt, or a string read exactly, with as many digits as it has. This file holds that value
// and the rounding the specification's ToRawPrecision and ToRawFixed do on it, with every
// rounding mode and rounding increment. It works on digit text and knows nothing of the runtime.
//

const std = @import("std");
const number_format = @import("../number-format.zig");

const Allocator = std.mem.Allocator;

//
// An Intl mathematical value: NaN, an infinity, or a finite value that is 0.d1d2..dn times ten to
// `exponent`, with no leading or trailing zero digit. Zero has no digits. Negative zero is a zero
// with `negative` set.
//
pub const Decimal = struct {
    kind: Kind = .finite,
    negative: bool = false,
    digits: []u8 = &.{},
    exponent: i64 = 0,

    pub const Kind = enum { finite, nan, infinity };

    pub fn deinit(decimal: *Decimal, gpa: Allocator) void {
        gpa.free(decimal.digits);
        decimal.digits = &.{};
    }

    pub fn is_zero(decimal: *const Decimal) bool {
        return decimal.kind == .finite and decimal.digits.len == 0;
    }

    //
    // The power of ten of the first digit: floor(log10(|value|)). Zero gives 0.
    //
    pub fn magnitude(decimal: *const Decimal) i64 {
        if (decimal.digits.len == 0) return 0;
        return decimal.exponent - 1;
    }

    //
    // Whether the value is a whole number.
    //
    pub fn is_integer(decimal: *const Decimal) bool {
        return decimal.kind == .finite and @as(i64, @intCast(decimal.digits.len)) <= decimal.exponent;
    }

    //
    // The digit at a power of ten: 0 outside the digits.
    //
    pub fn digit_at(decimal: *const Decimal, power: i64) u8 {
        const index = decimal.exponent - 1 - power;
        if (index < 0 or index >= decimal.digits.len) return 0;
        return decimal.digits[@intCast(index)] - '0';
    }

    pub fn clone(decimal: *const Decimal, gpa: Allocator) Allocator.Error!Decimal {
        var copy = decimal.*;
        copy.digits = try gpa.dupe(u8, decimal.digits);
        return copy;
    }

    //
    // Compares two finite values.
    //
    pub fn order(left: *const Decimal, right: *const Decimal) std.math.Order {
        const left_sign: i2 = if (left.digits.len == 0) 0 else if (left.negative) -1 else 1;
        const right_sign: i2 = if (right.digits.len == 0) 0 else if (right.negative) -1 else 1;
        if (left_sign != right_sign) return std.math.order(left_sign, right_sign);
        if (left_sign == 0) return .eq;
        const absolute = order_absolute(left, right);
        return if (left_sign < 0) absolute.invert() else absolute;
    }
};

fn order_absolute(left: *const Decimal, right: *const Decimal) std.math.Order {
    if (left.exponent != right.exponent) return std.math.order(left.exponent, right.exponent);
    const length = @max(left.digits.len, right.digits.len);
    for (0..length) |index| {
        const a: u8 = if (index < left.digits.len) left.digits[index] else '0';
        const b: u8 = if (index < right.digits.len) right.digits[index] else '0';
        if (a != b) return std.math.order(a, b);
    }
    return .eq;
}

//
// Makes a finite value from digits with the decimal point after `integer_count` of them,
// dropping leading and trailing zeros. The digits are copied.
//
pub fn from_digits(gpa: Allocator, negative: bool, digits: []const u8, integer_count: i64) Allocator.Error!Decimal {
    var start: usize = 0;
    while (start < digits.len and digits[start] == '0') start += 1;
    var end = digits.len;
    while (end > start and digits[end - 1] == '0') end -= 1;
    if (start == end) return .{ .negative = negative };
    return .{
        .negative = negative,
        .digits = try gpa.dupe(u8, digits[start..end]),
        .exponent = integer_count - @as(i64, @intCast(start)),
    };
}

//
// A Number as its shortest decimal digits.
//
pub fn from_number(gpa: Allocator, number: f64) Allocator.Error!Decimal {
    if (std.math.isNan(number)) return .{ .kind = .nan };
    const negative = std.math.signbit(number);
    if (std.math.isInf(number)) return .{ .kind = .infinity, .negative = negative };
    if (number == 0) return .{ .negative = negative };
    const shortest = number_format.shortest_digits(@abs(number));
    return from_digits(gpa, negative, shortest.digits[0..shortest.count], shortest.exponent);
}

//
// A Number as the digits ICU's fast conversion keeps (DecimalQuantity::_setToDoubleFast): an
// integer below 2^53 exactly, else the value rounded to the whole number of decimal places its
// binary exponent allows. ICU rounds a Number to an increment such as 2 or 25 from these
// digits, so V8 does too.
//
pub fn from_number_approximate(gpa: Allocator, number: f64) Allocator.Error!Decimal {
    if (!std.math.isFinite(number) or number == 0) return from_number(gpa, number);
    const negative = std.math.signbit(number);
    var magnitude = @abs(number);
    const bits: u64 = @bitCast(magnitude);
    const exponent: i32 = @as(i32, @intCast((bits >> 52) & 0x7FF)) - 0x3FF;
    if ((exponent <= 52 and @floor(magnitude) == magnitude) or exponent == -1023 or exponent == 1024) {
        return from_number(gpa, number);
    }
    const fraction_length: i32 = @intFromFloat(@trunc(@as(f64, @floatFromInt(52 - exponent)) / 3.32192809488736234787031942948939017586));
    var remaining = fraction_length;
    if (remaining >= 0) {
        while (remaining >= 22) : (remaining -= 22) magnitude *= 1e22;
        magnitude *= std.math.pow(f64, 10, @floatFromInt(remaining));
    } else {
        while (remaining <= -22) : (remaining += 22) magnitude /= 1e22;
        magnitude /= std.math.pow(f64, 10, @floatFromInt(-remaining));
    }
    const rounded: u64 = @intFromFloat(@floor(magnitude + 0.5));
    if (rounded == 0) return .{ .negative = negative };
    var buffer: [24]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{rounded}) catch unreachable;
    return from_digits(gpa, negative, text, @as(i64, @intCast(text.len)) - fraction_length);
}

//
// StringToIntlMathematicalValue on text with its white space already trimmed: a decimal literal
// read exactly, a binary, octal or hexadecimal integer, "Infinity", or NaN for anything else. A
// literal whose Number is infinite reads as that infinity, as in V8. `as_number` is the text's
// ToNumber.
//
pub fn from_text(gpa: Allocator, text: []const u8, as_number: f64) Allocator.Error!Decimal {
    if (text.len == 0) return .{};
    if (std.math.isNan(as_number)) return .{ .kind = .nan };
    if (std.math.isInf(as_number)) return .{ .kind = .infinity, .negative = as_number < 0 };
    // A hex, octal or binary literal; "0e5" is a decimal with an exponent.
    if (text.len > 2 and text[0] == '0') {
        const radix: ?u8 = switch (std.ascii.toLower(text[1])) {
            'x' => 16,
            'o' => 8,
            'b' => 2,
            else => null,
        };
        if (radix) |base| return from_radix_integer(gpa, text[2..], base);
    }
    var negative = false;
    var rest = text;
    if (rest[0] == '+' or rest[0] == '-') {
        negative = rest[0] == '-';
        rest = rest[1..];
    }
    var digits: std.ArrayList(u8) = .empty;
    defer digits.deinit(gpa);
    var integer_count: i64 = 0;
    var seen_point = false;
    var index: usize = 0;
    while (index < rest.len) : (index += 1) {
        const byte = rest[index];
        if (byte == '.') {
            seen_point = true;
            continue;
        }
        if (byte == 'e' or byte == 'E') break;
        try digits.append(gpa, byte);
        if (!seen_point) integer_count += 1;
    }
    var exponent: i64 = 0;
    if (index < rest.len) {
        const exponent_text = rest[index + 1 ..];
        exponent = std.fmt.parseInt(i64, exponent_text, 10) catch |failure| switch (failure) {
            // ToNumber accepted the text, so only an exponent too long for i64 gets here, and its
            // Number is zero (an overflow would have been an infinity): the value is 0.
            error.Overflow => return .{ .negative = negative },
            error.InvalidCharacter => return .{ .kind = .nan },
        };
    }
    return from_digits(gpa, negative, digits.items, integer_count +| exponent);
}

fn from_radix_integer(gpa: Allocator, text: []const u8, radix: u8) Allocator.Error!Decimal {
    var big = try std.math.big.int.Managed.init(gpa);
    defer big.deinit();
    big.setString(radix, text) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .kind = .nan },
    };
    return from_big_integer(gpa, big.toConst(), false);
}

//
// A BigInt.
//
pub fn from_big_integer(gpa: Allocator, value: std.math.big.int.Const, negative_zero: bool) Allocator.Error!Decimal {
    const text = try value.abs().toStringAlloc(gpa, 10, .lower);
    defer gpa.free(text);
    var decimal = try from_digits(gpa, !value.positive, text, @intCast(text.len));
    if (negative_zero and decimal.digits.len == 0) decimal.negative = true;
    return decimal;
}

//
// The rounding modes of ECMA-402.
//
pub const RoundingMode = enum { ceil, floor, expand, trunc, half_ceil, half_floor, half_expand, half_trunc, half_even };

pub const rounding_mode_names = [_][]const u8{ "ceil", "floor", "expand", "trunc", "halfCeil", "halfFloor", "halfExpand", "halfTrunc", "halfEven" };

const UnsignedMode = enum { infinity, zero, half_infinity, half_zero, half_even };

fn unsigned_mode(mode: RoundingMode, negative: bool) UnsignedMode {
    return switch (mode) {
        .ceil => if (negative) .zero else .infinity,
        .floor => if (negative) .infinity else .zero,
        .expand => .infinity,
        .trunc => .zero,
        .half_ceil => if (negative) .half_zero else .half_infinity,
        .half_floor => if (negative) .half_infinity else .half_zero,
        .half_expand => .half_infinity,
        .half_trunc => .half_zero,
        .half_even => .half_even,
    };
}

//
// Rounds a finite value to a multiple of increment times ten to `power`, with a rounding mode
// applied to its sign. The increment divides 10000, as every rounding increment ECMA-402 allows
// does. Returns a new value.
//
pub fn round(gpa: Allocator, value: *const Decimal, power: i64, increment: u32, mode: RoundingMode) Allocator.Error!Decimal {
    std.debug.assert(value.kind == .finite);
    std.debug.assert(10000 % increment == 0);
    // The digits at 10^power and above, as an integer, and whether anything is left below.
    const kept_count = value.exponent - power;
    var kept: std.ArrayList(u8) = .empty;
    defer kept.deinit(gpa);
    if (kept_count > 0) {
        const count: usize = @intCast(@min(kept_count, @as(i64, @intCast(value.digits.len))));
        try kept.appendSlice(gpa, value.digits[0..count]);
        if (kept_count > value.digits.len) {
            try kept.appendNTimes(gpa, '0', @intCast(kept_count - @as(i64, @intCast(value.digits.len))));
        }
    }
    // The part below 10^power, as a fraction of it: its digits after a decimal point.
    const tail: []const u8 = if (kept_count >= value.digits.len)
        ""
    else if (kept_count >= 0)
        value.digits[@intCast(kept_count)..]
    else
        value.digits;
    const tail_leading_zeros: i64 = if (kept_count < 0) -kept_count else 0;
    // The remainder of the kept integer modulo the increment, from its last five digits.
    const last = last_digits(kept.items, 5);
    const remainder = last % increment;
    const quotient_odd = (last / increment) % 2 == 1;
    const tail_zero = tail.len == 0;
    // Where (remainder + tail) / increment lies against one half: twice it against the increment.
    const half_order: std.math.Order = blk: {
        const twice = 2 * remainder;
        if (tail_zero) break :blk std.math.order(twice, increment);
        if (twice + 2 <= increment) break :blk .lt;
        if (twice >= increment) break :blk .gt;
        // twice + 1 == increment: compare the tail with one half.
        if (tail_leading_zeros > 0) break :blk .lt;
        if (tail[0] < '5') break :blk .lt;
        if (tail[0] > '5' or tail.len > 1) break :blk .gt;
        break :blk .eq;
    };
    const exact = remainder == 0 and tail_zero;
    const up = !exact and switch (unsigned_mode(mode, value.negative)) {
        .zero => false,
        .infinity => true,
        .half_infinity => half_order != .lt,
        .half_zero => half_order == .gt,
        .half_even => half_order == .gt or (half_order == .eq and quotient_odd),
    };
    // The result is (kept - remainder), plus the increment when rounding up, times 10^power.
    try subtract_small(gpa, &kept, remainder);
    if (up) try add_small(gpa, &kept, increment);
    var result = try from_digits(gpa, value.negative, kept.items, @as(i64, @intCast(kept.items.len)) + power);
    if (result.digits.len == 0) result.negative = value.negative;
    return result;
}

fn last_digits(digits: []const u8, count: usize) u32 {
    var result: u32 = 0;
    const start = digits.len -| count;
    for (digits[start..]) |digit| result = result * 10 + (digit - '0');
    return result;
}

fn subtract_small(gpa: Allocator, digits: *std.ArrayList(u8), amount: u32) Allocator.Error!void {
    _ = gpa;
    var borrow: u32 = amount;
    var index = digits.items.len;
    while (borrow > 0 and index > 0) {
        index -= 1;
        const digit: u32 = digits.items[index] - '0';
        const take = borrow % 10;
        borrow /= 10;
        if (digit >= take) {
            digits.items[index] = @intCast('0' + digit - take);
        } else {
            digits.items[index] = @intCast('0' + digit + 10 - take);
            borrow += 1;
        }
    }
}

fn add_small(gpa: Allocator, digits: *std.ArrayList(u8), amount: u32) Allocator.Error!void {
    var carry: u32 = amount;
    var index = digits.items.len;
    while (carry > 0 and index > 0) {
        index -= 1;
        const sum: u32 = digits.items[index] - '0' + carry % 10;
        carry /= 10;
        digits.items[index] = @intCast('0' + sum % 10);
        carry += sum / 10;
    }
    while (carry > 0) {
        try digits.insert(gpa, 0, @intCast('0' + carry % 10));
        carry /= 10;
    }
}

//
// What ToRawPrecision and ToRawFixed give: the rounded value, how many fraction digits to show
// (at least the value's own), and the power of ten it was rounded at.
//
pub const Raw = struct {
    value: Decimal,
    fraction_digits: i64,
    rounding_magnitude: i64,

    pub fn deinit(raw: *Raw, gpa: Allocator) void {
        raw.value.deinit(gpa);
    }
};

fn own_fraction_digits(value: *const Decimal) i64 {
    return @max(0, @as(i64, @intCast(value.digits.len)) - value.exponent);
}

//
// ToRawPrecision: rounds to at most `maximum` significant digits and shows at least `minimum`.
//
pub fn to_raw_precision(gpa: Allocator, value: *const Decimal, minimum: u32, maximum: u32, mode: RoundingMode) Allocator.Error!Raw {
    if (value.digits.len == 0) {
        return .{ .value = value.*, .fraction_digits = @as(i64, minimum) - 1, .rounding_magnitude = 1 - @as(i64, maximum) };
    }
    const power = value.exponent - maximum;
    var rounded = try round(gpa, value, power, 1, mode);
    // A carry, as 9.99 to 10.0, moves the first digit up one power.
    const rounding_magnitude = rounded.exponent - maximum;
    const shown = @max(own_fraction_digits(&rounded), @as(i64, minimum) - rounded.exponent);
    return .{ .value = rounded, .fraction_digits = @max(0, shown), .rounding_magnitude = rounding_magnitude };
}

//
// ToRawFixed: rounds to a multiple of increment times ten to the minus `maximum` and shows at
// least `minimum` fraction digits.
//
pub fn to_raw_fixed(gpa: Allocator, value: *const Decimal, minimum: u32, maximum: u32, increment: u32, mode: RoundingMode) Allocator.Error!Raw {
    const rounded = try round(gpa, value, -@as(i64, maximum), increment, mode);
    const shown = @max(own_fraction_digits(&rounded), @as(i64, minimum));
    return .{ .value = rounded, .fraction_digits = shown, .rounding_magnitude = -@as(i64, maximum) };
}

//
// Writes the integer digits of a finite value (at least `minimum_integer` of them) and
// `fraction_count` fraction digits.
//
pub fn write_integer(value: *const Decimal, minimum_integer: u32, output: *std.ArrayList(u8), gpa: Allocator) Allocator.Error!void {
    const count: i64 = @max(value.exponent, @as(i64, minimum_integer), 1);
    var power = count - 1;
    while (power >= 0) : (power -= 1) {
        try output.append(gpa, '0' + value.digit_at(power));
    }
}

pub fn write_fraction(value: *const Decimal, fraction_count: i64, output: *std.ArrayList(u8), gpa: Allocator) Allocator.Error!void {
    var power: i64 = -1;
    while (power >= -fraction_count) : (power -= 1) {
        try output.append(gpa, '0' + value.digit_at(power));
    }
}

test {
    _ = @import("intl-decimal.test.zig");
}
