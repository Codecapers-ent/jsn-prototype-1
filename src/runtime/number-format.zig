//
// Converts between numbers and strings as ECMA-262 says: Number::toString with the shortest
// digits that read back as the same number (Ryu, from std.fmt.float), in any radix from 2 to 36
// (V8's DoubleToRadixCString), and StringToNumber with the whole StringNumericLiteral grammar:
// white space around, Infinity, decimal literals with fraction and exponent, and 0x, 0o and 0b
// integers.
//

const std = @import("std");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// The longest text a number formats to in radix 10: a sign, "0.", five zeros and seventeen
// digits, with room to spare.
//
pub const decimal_buffer_length: u32 = 32;

//
// The digits of every radix up to 36.
//
pub const radix_digits = "0123456789abcdefghijklmnopqrstuvwxyz";

//
// The shortest decimal digits of a finite, positive number: digits d1..dk with the number equal
// to 0.d1..dk times ten to the exponent.
//
pub const ShortestDigits = struct {
    digits: [17]u8,
    count: u32,
    exponent: i32,
};

//
// Returns the shortest digits of a finite, positive number.
//
pub fn shortest_digits(number: f64) ShortestDigits {
    assert(number > 0);
    assert(std.math.isFinite(number));
    var buffer: [std.fmt.float.min_buffer_size]u8 = undefined;
    const text = std.fmt.float.render(&buffer, number, .{ .mode = .scientific }) catch unreachable;
    var result: ShortestDigits = .{
        .digits = @splat('0'),
        .count = 0,
        .exponent = 0,
    };
    var position: usize = 0;
    while (position < text.len and text[position] != 'e') : (position += 1) {
        if (text[position] == '.') {
            continue;
        }
        result.digits[result.count] = text[position];
        result.count += 1;
    }
    assert(position < text.len);
    const exponent = std.fmt.parseInt(i32, text[position + 1 ..], 10) catch unreachable;
    result.exponent = exponent + 1;
    while (result.count > 1 and result.digits[result.count - 1] == '0') {
        result.count -= 1;
    }
    return result;
}

//
// Writes Number::toString(number) in radix 10 into `buffer` and returns the text.
//
pub fn format_number(buffer: *[decimal_buffer_length]u8, number: f64) []const u8 {
    if (std.math.isNan(number)) {
        return "NaN";
    }
    if (number == 0) {
        return "0";
    }
    if (std.math.isInf(number)) {
        if (number < 0) {
            return "-Infinity";
        }
        return "Infinity";
    }
    var length: usize = 0;
    var magnitude = number;
    if (number < 0) {
        buffer[0] = '-';
        length = 1;
        magnitude = -number;
    }
    const shortest = shortest_digits(magnitude);
    const digits = shortest.digits[0..shortest.count];
    const count: i32 = @intCast(shortest.count);
    const exponent = shortest.exponent;
    if (count <= exponent and exponent <= 21) {
        @memcpy(buffer[length..][0..digits.len], digits);
        length += digits.len;
        const zeros: usize = @intCast(exponent - count);
        @memset(buffer[length..][0..zeros], '0');
        return buffer[0 .. length + zeros];
    }
    if (0 < exponent and exponent <= 21) {
        const whole: usize = @intCast(exponent);
        @memcpy(buffer[length..][0..whole], digits[0..whole]);
        length += whole;
        buffer[length] = '.';
        length += 1;
        @memcpy(buffer[length..][0 .. digits.len - whole], digits[whole..]);
        return buffer[0 .. length + digits.len - whole];
    }
    if (-6 < exponent and exponent <= 0) {
        buffer[length] = '0';
        buffer[length + 1] = '.';
        length += 2;
        const zeros: usize = @intCast(-exponent);
        @memset(buffer[length..][0..zeros], '0');
        length += zeros;
        @memcpy(buffer[length..][0..digits.len], digits);
        return buffer[0 .. length + digits.len];
    }
    buffer[length] = digits[0];
    length += 1;
    if (digits.len > 1) {
        buffer[length] = '.';
        length += 1;
        @memcpy(buffer[length..][0 .. digits.len - 1], digits[1..]);
        length += digits.len - 1;
    }
    buffer[length] = 'e';
    length += 1;
    var power = exponent - 1;
    if (power < 0) {
        buffer[length] = '-';
        power = -power;
    } else {
        buffer[length] = '+';
    }
    length += 1;
    const power_text = std.fmt.bufPrint(buffer[length..], "{d}", .{power}) catch unreachable;
    return buffer[0 .. length + power_text.len];
}

//
// Returns Number::toString(number) as a string value.
//
pub fn number_to_string(rt: *Runtime, number: f64) Value {
    var buffer: [decimal_buffer_length]u8 = undefined;
    return string.string_from_latin1(rt, format_number(&buffer, number));
}

//
// Returns Number::toString(number, radix) for a radix from 2 to 36, with the digits V8 writes:
// the fraction is written until it is shorter than half the distance to the next number.
//
pub fn number_to_string_radix(rt: *Runtime, number: f64, radix: u32) Value {
    assert(radix >= 2);
    assert(radix <= 36);
    if (radix == 10 or std.math.isNan(number) or std.math.isInf(number) or number == 0) {
        return number_to_string(rt, number);
    }
    var buffer: [2200]u8 = undefined;
    const text = format_number_radix(&buffer, number, radix);
    return string.string_from_latin1(rt, text);
}

//
// Writes a finite, non-zero number in a radix into `buffer` and returns the text.
//
pub fn format_number_radix(buffer: *[2200]u8, number: f64, radix: u32) []const u8 {
    assert(number != 0);
    const middle = buffer.len / 2;
    var integer_cursor: usize = middle;
    var fraction_cursor: usize = middle;
    const negative = number < 0;
    const value = @abs(number);
    var integer = @floor(value);
    var fraction = value - integer;
    const base: f64 = @floatFromInt(radix);
    var delta = 0.5 * (std.math.nextAfter(f64, value, std.math.inf(f64)) - value);
    delta = @max(std.math.nextAfter(f64, 0.0, 1.0), delta);
    if (fraction >= delta) {
        buffer[fraction_cursor] = '.';
        fraction_cursor += 1;
        while (true) {
            fraction *= base;
            delta *= base;
            const digit: u32 = @intFromFloat(fraction);
            buffer[fraction_cursor] = radix_digits[digit];
            fraction_cursor += 1;
            fraction -= @floatFromInt(digit);
            if (fraction > 0.5 or (fraction == 0.5 and digit & 1 != 0)) {
                if (fraction + delta > 1) {
                    __format_number_radix_round_up(buffer, middle, &fraction_cursor, &integer, radix);
                    break;
                }
            }
            if (fraction < delta) {
                break;
            }
        }
    }
    while (binary_exponent_of(integer / base) > 0) {
        integer /= base;
        integer_cursor -= 1;
        buffer[integer_cursor] = '0';
    }
    while (true) {
        const remainder = @mod(integer, base);
        integer_cursor -= 1;
        buffer[integer_cursor] = radix_digits[@intFromFloat(remainder)];
        integer = (integer - remainder) / base;
        if (integer <= 0) {
            break;
        }
    }
    if (negative) {
        integer_cursor -= 1;
        buffer[integer_cursor] = '-';
    }
    return buffer[integer_cursor..fraction_cursor];
}

//
// Rounds the fraction digits written so far up by one in the last place, carrying into the
// integer part when every fraction digit was the radix's largest.
//
pub fn __format_number_radix_round_up(buffer: *[2200]u8, middle: usize, fraction_cursor: *usize, integer: *f64, radix: u32) void {
    while (true) {
        fraction_cursor.* -= 1;
        if (fraction_cursor.* == middle) {
            integer.* += 1;
            return;
        }
        const character = buffer[fraction_cursor.*];
        var digit: u32 = character - '0';
        if (character > '9') {
            digit = character - 'a' + 10;
        }
        if (digit + 1 < radix) {
            buffer[fraction_cursor.*] = radix_digits[digit + 1];
            fraction_cursor.* += 1;
            return;
        }
    }
}

//
// Returns the exponent e of a non-negative number written as a 53-bit integer times 2^e, as
// V8's Double::Exponent does: positive exactly when the number is at least 2^53.
//
pub fn binary_exponent_of(number: f64) i32 {
    const bits: u64 = @bitCast(number);
    const biased: i32 = @intCast((bits >> 52) & 0x7FF);
    if (biased == 0) {
        return -1074;
    }
    return biased - 1075;
}

//
// Returns whether a code unit is white space or a line terminator, which StringToNumber and
// String.prototype.trim remove.
//
pub fn is_white_space(unit: u16) bool {
    switch (unit) {
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF => {
            return true;
        },
        else => {
            return unit >= 0x2000 and unit <= 0x200A;
        },
    }
}

//
// StringToNumber: the number a string value reads as, or NaN.
//
pub fn string_to_number(rt: *Runtime, text: Value) f64 {
    const units = string.units_of(rt, text);
    var start: usize = 0;
    var end: usize = string.units_length(units);
    while (start < end and is_white_space(string.unit_at(units, start))) {
        start += 1;
    }
    while (end > start and is_white_space(string.unit_at(units, end - 1))) {
        end -= 1;
    }
    if (start == end) {
        return 0;
    }
    var ascii: [512]u8 = undefined;
    if (end - start > ascii.len) {
        return __string_to_number_long(rt, units, start, end);
    }
    for (start..end) |index| {
        const unit = string.unit_at(units, index);
        if (unit >= 0x80) {
            return std.math.nan(f64);
        }
        ascii[index - start] = @intCast(unit);
    }
    return parse_numeric_literal(ascii[0 .. end - start]);
}

//
// StringToNumber of a trimmed string longer than the stack buffer: the text is copied into the
// runtime's memory first.
//
pub fn __string_to_number_long(rt: *Runtime, units: string.Units, start: usize, end: usize) f64 {
    const gpa = runtime_state.system_allocator(rt);
    const ascii = gpa.alloc(u8, end - start) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(ascii);

    for (start..end) |index| {
        const unit = string.unit_at(units, index);
        if (unit >= 0x80) {
            return std.math.nan(f64);
        }
        ascii[index - start] = @intCast(unit);
    }
    return parse_numeric_literal(ascii);
}

//
// Reads trimmed ASCII text as a StrNumericLiteral: returns its value, or NaN when the text is
// not one.
//
pub fn parse_numeric_literal(text: []const u8) f64 {
    assert(text.len > 0);
    if (text.len > 2 and text[0] == '0') {
        switch (text[1]) {
            'x', 'X' => {
                return parse_integer_digits(text[2..], 16);
            },
            'o', 'O' => {
                return parse_integer_digits(text[2..], 8);
            },
            'b', 'B' => {
                return parse_integer_digits(text[2..], 2);
            },
            else => {},
        }
    }
    var position: usize = 0;
    var negative = false;
    if (text[0] == '+' or text[0] == '-') {
        negative = text[0] == '-';
        position = 1;
    }
    const unsigned = text[position..];
    if (std.mem.eql(u8, unsigned, "Infinity")) {
        if (negative) {
            return -std.math.inf(f64);
        }
        return std.math.inf(f64);
    }
    if (!is_decimal_literal(unsigned)) {
        return std.math.nan(f64);
    }
    const parsed = std.fmt.parseFloat(f64, unsigned) catch {
        return std.math.nan(f64);
    };
    if (negative) {
        return -parsed;
    }
    return parsed;
}

//
// Returns whether text is a StrUnsignedDecimalLiteral: digits with an optional fraction, or a
// fraction alone, then an optional exponent.
//
pub fn is_decimal_literal(text: []const u8) bool {
    var position: usize = 0;
    var digit_count: usize = 0;
    while (position < text.len and std.ascii.isDigit(text[position])) {
        position += 1;
        digit_count += 1;
    }
    if (position < text.len and text[position] == '.') {
        position += 1;
        while (position < text.len and std.ascii.isDigit(text[position])) {
            position += 1;
            digit_count += 1;
        }
    }
    if (digit_count == 0) {
        return false;
    }
    if (position < text.len and (text[position] == 'e' or text[position] == 'E')) {
        position += 1;
        if (position < text.len and (text[position] == '+' or text[position] == '-')) {
            position += 1;
        }
        var exponent_digits: usize = 0;
        while (position < text.len and std.ascii.isDigit(text[position])) {
            position += 1;
            exponent_digits += 1;
        }
        if (exponent_digits == 0) {
            return false;
        }
    }
    return position == text.len;
}

//
// Reads the digits of a 0x, 0o or 0b literal, rounding to the nearest number with ties to even
// when it has more than 53 significant bits. Returns NaN for no digits or a digit outside the
// radix.
//
pub fn parse_integer_digits(digits: []const u8, radix: u8) f64 {
    if (digits.len == 0) {
        return std.math.nan(f64);
    }
    var value: u64 = 0;
    var overflowed = false;
    for (digits) |character| {
        const digit = std.fmt.charToDigit(character, radix) catch {
            return std.math.nan(f64);
        };
        const shifted = @mulWithOverflow(value, radix);
        const added = @addWithOverflow(shifted[0], digit);
        if (shifted[1] != 0 or added[1] != 0) {
            overflowed = true;
        }
        value = added[0];
    }
    if (!overflowed) {
        return @floatFromInt(value);
    }
    return __parse_integer_digits_wide(digits, radix);
}

//
// Reads integer digits too large for 64 bits with exact rounding, by keeping the leading bits
// and a sticky bit for the rest, so 0x and 0b literals of any length round correctly.
//
pub fn __parse_integer_digits_wide(digits: []const u8, radix: u8) f64 {
    const bits_per_digit: u6 = std.math.log2_int(u8, radix);
    var leading: u128 = 0;
    var dropped_bits: i32 = 0;
    var sticky = false;
    for (digits) |character| {
        const digit: u128 = std.fmt.charToDigit(character, radix) catch unreachable;
        leading = (leading << bits_per_digit) | digit;
        while (leading >> 64 != 0) {
            if (leading & 1 != 0) {
                sticky = true;
            }
            leading >>= 1;
            dropped_bits += 1;
        }
    }
    var top: u64 = @intCast(leading);
    const width: i32 = 64 - @as(i32, @clz(top));
    if (width > 53) {
        const extra: u6 = @intCast(width - 53);
        const remainder = top & ((@as(u64, 1) << extra) - 1);
        const half = @as(u64, 1) << (extra - 1);
        top >>= extra;
        dropped_bits += extra;
        var round_up = remainder > half;
        if (remainder == half) {
            round_up = sticky or top & 1 != 0;
        }
        if (round_up) {
            top += 1;
        }
    }
    return std.math.ldexp(@as(f64, @floatFromInt(top)), dropped_bits);
}

test {
    _ = @import("number-format.test.zig");
}
