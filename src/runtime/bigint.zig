//
// Stores BigInts and does their arithmetic. A BigInt cell holds its sign and its magnitude as
// little-endian 64-bit limbs, the layout of std.math.big.int.Const, so every operation reads its
// operands in place and computes with std.math.big.int into scratch memory, then copies the
// normalized result into a new cell.
//

const std = @import("std");
const errors = @import("errors.zig");
const heap_module = @import("heap.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const big = std.math.big.int;
const Limb = std.math.big.Limb;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// The most limbs a BigInt has: 2^30 bits, as V8 limits BigInts, so a runaway shift or power
// throws a RangeError instead of exhausting memory.
//
pub const limb_count_max: u64 = (1 << 30) / 64;

//
// A BigInt cell: the header, the limb count and the sign, then the limbs.
//
pub const BigIntCell = extern struct {
    header: heap_module.CellHeader,

    //
    // How many limbs follow, at least 1.
    //
    limb_count: u64,

    //
    // 1 for zero and positive values, 0 for negative ones.
    //
    positive: u64,
};

//
// Returns the value of a BigInt as a std.math.big.int.Const that reads its cell in place.
//
pub fn const_of(value: Value) big.Const {
    assert(value_module.is_bigint(value));
    const cell: *const BigIntCell = @ptrFromInt(value_module.pointer_of(value));
    const limbs: [*]const Limb = @ptrFromInt(@intFromPtr(cell) + @sizeOf(BigIntCell));
    assert(cell.limb_count >= 1);
    return .{
        .limbs = limbs[0..cell.limb_count],
        .positive = cell.positive != 0,
    };
}

//
// Copies a normalized big integer into a new BigInt cell. Zero is always positive.
//
pub fn create_from_const(rt: *Runtime, number: big.Const) Value {
    assert(number.limbs.len >= 1);
    const cell_address = heap_module.allocate_cell(rt, @sizeOf(BigIntCell) + number.limbs.len * 8, .bigint);
    const cell: *BigIntCell = @ptrFromInt(cell_address);
    cell.limb_count = number.limbs.len;
    cell.positive = @intFromBool(number.positive or number.eqlZero());
    const limbs: [*]Limb = @ptrFromInt(cell_address + @sizeOf(BigIntCell));
    @memcpy(limbs[0..number.limbs.len], number.limbs);
    return value_module.from_pointer(value_module.tag_bigint, cell_address);
}

//
// Makes a BigInt of a 64-bit signed integer.
//
pub fn from_integer(rt: *Runtime, integer: i64) Value {
    var limbs: [2]Limb = undefined;
    const number = big.Mutable.init(&limbs, integer);
    return create_from_const(rt, number.toConst());
}

//
// Returns whether a BigInt is zero.
//
pub fn is_zero(value: Value) bool {
    return const_of(value).eqlZero();
}

//
// Compares two BigInts.
//
pub fn compare(left: Value, right: Value) std.math.Order {
    return const_of(left).order(const_of(right));
}

//
// Compares a BigInt with a number, or returns null when the number is NaN.
//
pub fn compare_with_number(value: Value, number: f64) ?std.math.Order {
    if (std.math.isNan(number)) {
        return null;
    }
    if (std.math.isInf(number)) {
        if (number > 0) {
            return .lt;
        }
        return .gt;
    }
    const integer_part = @floor(number);
    var limbs: [20]Limb = undefined;
    var whole = big.Mutable.init(&limbs, 0);
    _ = whole.setFloat(integer_part, .trunc);
    const order = const_of(value).order(whole.toConst());
    if (order != .eq) {
        return order;
    }
    if (integer_part == number) {
        return .eq;
    }
    return .lt;
}

//
// Returns the number nearest a BigInt, ties to even.
//
pub fn to_number(value: Value) f64 {
    const result = const_of(value).toFloat(f64, .nearest_even);
    return result[0];
}

//
// Makes the BigInt of an integral number (BigInt(number) and NumberToBigInt).
//
pub fn from_number(rt: *Runtime, number: f64) Value {
    assert(@floor(number) == number);
    assert(std.math.isFinite(number));
    var limbs: [20]Limb = undefined;
    var whole = big.Mutable.init(&limbs, 0);
    _ = whole.setFloat(number, .trunc);
    return create_from_const(rt, whole.toConst());
}

//
// Returns a BigInt's digits in a radix from 2 to 36, with a minus sign when negative.
//
pub fn to_string(rt: *Runtime, value: Value, radix: u8) Value {
    assert(radix >= 2);
    assert(radix <= 36);
    const number = const_of(value);
    if (radix == 32) {
        return __to_string_radix_32(rt, number);
    }
    const gpa = runtime_state.system_allocator(rt);
    const text = number.toStringAlloc(gpa, radix, .lower) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(text);

    return string.string_from_latin1(rt, text);
}

//
// Writes a BigInt in radix 32 by reading five bits per digit, as std.math.big.int writes radix
// 32 digits wrong when a digit spans two limbs.
//
pub fn __to_string_radix_32(rt: *Runtime, number: big.Const) Value {
    const gpa = runtime_state.system_allocator(rt);
    const bit_count = @max(number.bitCountAbs(), 1);
    const digit_count = (bit_count + 4) / 5;
    const sign: usize = @intFromBool(!number.positive and !number.eqlZero());
    const text = gpa.alloc(u8, digit_count + sign) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(text);

    if (sign == 1) {
        text[0] = '-';
    }
    for (0..digit_count) |index| {
        const bit = (digit_count - 1 - index) * 5;
        var digit: u64 = 0;
        for (0..5) |offset| {
            const position = bit + offset;
            const limb = position / 64;
            if (limb < number.limbs.len) {
                digit |= ((number.limbs[limb] >> @intCast(position % 64)) & 1) << @intCast(offset);
            }
        }
        text[sign + index] = "0123456789abcdefghijklmnopqrstuv"[digit];
    }
    return string.string_from_latin1(rt, text);
}

//
// Makes a BigInt from the source text of a BigInt literal: decimal digits, or 0x, 0o or 0b and
// digits, with numeric separators, ending in n.
//
pub fn from_literal(rt: *Runtime, text: []const u8) Value {
    assert(text.len >= 2);
    assert(text[text.len - 1] == 'n');
    var digits = text[0 .. text.len - 1];
    var radix: u8 = 10;
    if (digits.len > 2 and digits[0] == '0') {
        switch (digits[1]) {
            'x', 'X' => {
                radix = 16;
                digits = digits[2..];
            },
            'o', 'O' => {
                radix = 8;
                digits = digits[2..];
            },
            'b', 'B' => {
                radix = 2;
                digits = digits[2..];
            },
            else => {},
        }
    }
    return from_digits(rt, digits, radix, true) orelse unreachable;
}

//
// Makes a BigInt from digits in a radix, skipping numeric separators when `separators` is set.
// Returns null when a character is not a digit of the radix.
//
pub fn from_digits(rt: *Runtime, digits: []const u8, radix: u8, separators: bool) ?Value {
    const gpa = runtime_state.system_allocator(rt);
    const clean = gpa.alloc(u8, @max(digits.len, 1)) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(clean);

    var length: usize = 0;
    for (digits) |character| {
        if (separators and character == '_') {
            continue;
        }
        _ = std.fmt.charToDigit(character, radix) catch return null;
        clean[length] = character;
        length += 1;
    }
    if (length == 0) {
        clean[0] = '0';
        length = 1;
    }
    var number = big.Managed.init(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer number.deinit();

    number.setString(radix, clean[0..length]) catch |failure| switch (failure) {
        error.InvalidCharacter, error.InvalidBase => unreachable,
        error.OutOfMemory => runtime_state.fatal(rt, "Fatal: the runtime ran out of memory."),
    };
    return create_from_const(rt, number.toConst());
}

//
// StringToBigInt of trimmed ASCII text: an optionally signed decimal integer, or 0x, 0o or 0b
// digits; empty text is 0n. Returns null when the text is not one of those.
//
pub fn from_text(rt: *Runtime, text: []const u8) ?Value {
    if (text.len == 0) {
        return from_integer(rt, 0);
    }
    if (text.len > 2 and text[0] == '0') {
        switch (text[1]) {
            'x', 'X' => {
                return __from_text_prefixed(rt, text[2..], 16);
            },
            'o', 'O' => {
                return __from_text_prefixed(rt, text[2..], 8);
            },
            'b', 'B' => {
                return __from_text_prefixed(rt, text[2..], 2);
            },
            else => {},
        }
    }
    var digits = text;
    var negative = false;
    if (text[0] == '+' or text[0] == '-') {
        negative = text[0] == '-';
        digits = text[1..];
    }
    if (digits.len == 0) {
        return null;
    }
    const magnitude = from_digits(rt, digits, 10, false) orelse return null;
    if (negative) {
        return negate(rt, magnitude);
    }
    return magnitude;
}

//
// Reads the digits after a 0x, 0o or 0b prefix, which must not be empty.
//
pub fn __from_text_prefixed(rt: *Runtime, digits: []const u8, radix: u8) ?Value {
    if (digits.len == 0) {
        return null;
    }
    return from_digits(rt, digits, radix, false);
}

//
// Scratch memory for one operation's result and temporaries, in the runtime's memory.
//
pub const Scratch = struct {
    limbs: []Limb,
};

//
// Allocates scratch limbs, throwing a RangeError when the result would be larger than a BigInt
// may be.
//
pub fn allocate_scratch(rt: *Runtime, limb_count: u64) Thrown!Scratch {
    if (limb_count > limb_count_max * 2 + 16) {
        return errors.throw_range_error(rt, "Maximum BigInt size exceeded");
    }
    const gpa = runtime_state.system_allocator(rt);
    const limbs = gpa.alloc(Limb, @max(limb_count, 2)) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return .{
        .limbs = limbs,
    };
}

//
// Frees scratch limbs.
//
pub fn free_scratch(rt: *Runtime, scratch: Scratch) void {
    runtime_state.system_allocator(rt).free(scratch.limbs);
}

//
// Copies a result into a cell, throwing a RangeError when it is larger than a BigInt may be.
//
pub fn __result(rt: *Runtime, number: big.Const) Thrown!Value {
    if (number.limbs.len > limb_count_max) {
        return errors.throw_range_error(rt, "Maximum BigInt size exceeded");
    }
    return create_from_const(rt, number);
}

//
// Returns -value.
//
pub fn negate(rt: *Runtime, value: Value) Value {
    return create_from_const(rt, const_of(value).negate());
}

//
// Returns left + right.
//
pub fn add(rt: *Runtime, left: Value, right: Value) Thrown!Value {
    const a = const_of(left);
    const b = const_of(right);
    const scratch = try allocate_scratch(rt, @max(a.limbs.len, b.limbs.len) + 1);
    defer free_scratch(rt, scratch);

    var result = big.Mutable.init(scratch.limbs, 0);
    result.add(a, b);
    return __result(rt, result.toConst());
}

//
// Returns left - right.
//
pub fn subtract(rt: *Runtime, left: Value, right: Value) Thrown!Value {
    const a = const_of(left);
    const b = const_of(right);
    const scratch = try allocate_scratch(rt, @max(a.limbs.len, b.limbs.len) + 1);
    defer free_scratch(rt, scratch);

    var result = big.Mutable.init(scratch.limbs, 0);
    result.sub(a, b);
    return __result(rt, result.toConst());
}

//
// Returns left * right.
//
pub fn multiply(rt: *Runtime, left: Value, right: Value) Thrown!Value {
    const a = const_of(left);
    const b = const_of(right);
    const result_length = a.limbs.len + b.limbs.len + 1;
    const scratch = try allocate_scratch(rt, result_length + big.calcMulLimbsBufferLen(a.limbs.len, b.limbs.len, 1));
    defer free_scratch(rt, scratch);

    var result = big.Mutable.init(scratch.limbs[0..result_length], 0);
    result.mul(a, b, scratch.limbs[result_length..], null);
    return __result(rt, result.toConst());
}

//
// Returns the quotient truncated toward zero (`quotient` set) or the remainder with the sign of
// the dividend. Throws a RangeError for division by zero.
//
pub fn divide(rt: *Runtime, left: Value, right: Value, quotient: bool) Thrown!Value {
    const a = const_of(left);
    const b = const_of(right);
    if (b.eqlZero()) {
        return errors.throw_range_error(rt, "Division by zero");
    }
    const q_length = a.limbs.len + 1;
    const r_length = b.limbs.len + 1;
    const scratch = try allocate_scratch(rt, q_length + r_length + big.calcDivLimbsBufferLen(a.limbs.len, b.limbs.len));
    defer free_scratch(rt, scratch);

    var q = big.Mutable.init(scratch.limbs[0..q_length], 0);
    var r = big.Mutable.init(scratch.limbs[q_length..][0..r_length], 0);
    q.divTrunc(&r, a, b, scratch.limbs[q_length + r_length ..]);
    if (quotient) {
        return __result(rt, q.toConst());
    }
    return __result(rt, r.toConst());
}

//
// Returns base ** exponent. Throws a RangeError for a negative exponent.
//
pub fn exponent(rt: *Runtime, base: Value, power: Value) Thrown!Value {
    const a = const_of(base);
    const b = const_of(power);
    if (!b.positive and !b.eqlZero()) {
        return errors.throw_range_error(rt, "Exponent must be non-negative");
    }
    if (a.eqlZero() or a.eqlAbs(big.Const{ .limbs = &.{1}, .positive = true })) {
        if (b.eqlZero()) {
            return from_integer(rt, 1);
        }
        if (a.eqlZero()) {
            return base;
        }
        const odd = b.limbs[0] & 1 != 0;
        if (a.positive or !odd) {
            return from_integer(rt, 1);
        }
        return base;
    }
    const exponent_value = b.toInt(u32) catch {
        return errors.throw_range_error(rt, "Maximum BigInt size exceeded");
    };
    const bit_count = a.bitCountAbs();
    if (@as(u64, bit_count) * exponent_value > limb_count_max * 64) {
        return errors.throw_range_error(rt, "Maximum BigInt size exceeded");
    }
    const result_length = big.calcPowLimbsBufferLen(bit_count, exponent_value);
    const scratch = try allocate_scratch(rt, result_length * 2);
    defer free_scratch(rt, scratch);

    var result = big.Mutable.init(scratch.limbs[0..result_length], 0);
    result.pow(a, exponent_value, scratch.limbs[result_length..]);
    return __result(rt, result.toConst());
}

//
// The bitwise operations on BigInts, with two's complement semantics for negative values.
//
pub const BitwiseOperation = enum {
    @"and",
    @"or",
    xor,
};

//
// Returns left & right, left | right or left ^ right.
//
pub fn bitwise(rt: *Runtime, left: Value, right: Value, operation: BitwiseOperation) Thrown!Value {
    const a = const_of(left);
    const b = const_of(right);
    const scratch = try allocate_scratch(rt, @max(a.limbs.len, b.limbs.len) + 2);
    defer free_scratch(rt, scratch);

    var result = big.Mutable.init(scratch.limbs, 0);
    switch (operation) {
        .@"and" => {
            result.bitAnd(a, b);
        },
        .@"or" => {
            result.bitOr(a, b);
        },
        .xor => {
            result.bitXor(a, b);
        },
    }
    return __result(rt, result.toConst());
}

//
// Returns ~value: -value - 1.
//
pub fn bitwise_not(rt: *Runtime, value: Value) Thrown!Value {
    const minus_one = from_integer(rt, -1);
    return subtract(rt, minus_one, value);
}

//
// Returns left << right, or left >> right when `right_shift` is set (a right shift is a left
// shift by the negated amount). Throws a RangeError when the result would be too large.
//
pub fn shift(rt: *Runtime, left: Value, right: Value, right_shift: bool) Thrown!Value {
    const a = const_of(left);
    var b = const_of(right);
    if (right_shift) {
        b = b.negate();
    }
    const magnitude = b.abs().toInt(u64) catch {
        if (b.positive) {
            if (a.eqlZero()) {
                return left;
            }
            return errors.throw_range_error(rt, "Maximum BigInt size exceeded");
        }
        if (a.positive) {
            return from_integer(rt, 0);
        }
        return from_integer(rt, -1);
    };
    if (b.positive) {
        if (magnitude / 64 > limb_count_max) {
            if (a.eqlZero()) {
                return left;
            }
            return errors.throw_range_error(rt, "Maximum BigInt size exceeded");
        }
        const scratch = try allocate_scratch(rt, a.limbs.len + magnitude / 64 + 1);
        defer free_scratch(rt, scratch);

        var result = big.Mutable.init(scratch.limbs, 0);
        result.shiftLeft(a, magnitude);
        return __result(rt, result.toConst());
    }
    const scratch = try allocate_scratch(rt, a.limbs.len + 1);
    defer free_scratch(rt, scratch);

    var result = big.Mutable.init(scratch.limbs, 0);
    result.shiftRight(a, @intCast(@min(magnitude, (a.limbs.len + 1) * 64)));
    return __result(rt, result.toConst());
}

test {
    _ = @import("bigint.test.zig");
}
