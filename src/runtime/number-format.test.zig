//
// Tests number-format.zig.
//

const std = @import("std");
const number_format = @import("number-format.zig");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;

const imports_none: [1]u64 = .{0};

//
// Makes a runtime on the host for one test.
//
pub fn create_test_runtime(platform: *platform_module.Platform) *Runtime {
    platform_module.init_platform(platform, .linux, &imports_none);
    return realm.create_runtime(platform, @frameAddress());
}

//
// Checks that format_number writes `expected` for `number`.
//
pub fn expect_format(expected: []const u8, number: f64) !void {
    var buffer: [number_format.decimal_buffer_length]u8 = undefined;
    try testing.expectEqualStrings(expected, number_format.format_number(&buffer, number));
}

//
// Checks that format_number_radix writes `expected` for `number` in `radix`.
//
pub fn expect_radix(expected: []const u8, number: f64, radix: u32) !void {
    var buffer: [2200]u8 = undefined;
    try testing.expectEqualStrings(expected, number_format.format_number_radix(&buffer, number, radix));
}

test "shortest_digits returns the fewest digits and the decimal exponent" {
    const one = number_format.shortest_digits(1);
    try testing.expectEqual(@as(u32, 1), one.count);
    try testing.expectEqual(@as(u8, '1'), one.digits[0]);
    try testing.expectEqual(@as(i32, 1), one.exponent);
    const tenth = number_format.shortest_digits(0.1);
    try testing.expectEqual(@as(u32, 1), tenth.count);
    try testing.expectEqual(@as(i32, 0), tenth.exponent);
    const many = number_format.shortest_digits(123.456);
    try testing.expectEqualStrings("123456", many.digits[0..many.count]);
    try testing.expectEqual(@as(i32, 3), many.exponent);
}

test "format_number writes Number::toString for every shape" {
    try expect_format("NaN", std.math.nan(f64));
    try expect_format("Infinity", std.math.inf(f64));
    try expect_format("-Infinity", -std.math.inf(f64));
    try expect_format("0", 0);
    try expect_format("0", -0.0);
    try expect_format("1", 1);
    try expect_format("-42", -42);
    try expect_format("123.456", 123.456);
    try expect_format("0.1", 0.1);
    try expect_format("0.000001", 0.000001);
    try expect_format("1e-7", 1e-7);
    try expect_format("1.5e-7", 1.5e-7);
    try expect_format("100000000000000000000", 1e20);
    try expect_format("1e+21", 1e21);
    try expect_format("1.2345e+21", 1.2345e21);
    try expect_format("1.7976931348623157e+308", std.math.floatMax(f64));
    try expect_format("5e-324", 5e-324);
    try expect_format("-1.5e-7", -1.5e-7);
    var tenth: f64 = 0.1;
    _ = &tenth;
    try expect_format("0.30000000000000004", tenth + 0.2);
}

test "number_to_string returns a string value" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expect(string.equals_latin1(rt, number_format.number_to_string(rt, 2.5), "2.5"));
}

test "number_to_string_radix writes integers and fractions in the radix" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expect(string.equals_latin1(rt, number_format.number_to_string_radix(rt, 255, 16), "ff"));
    try testing.expect(string.equals_latin1(rt, number_format.number_to_string_radix(rt, 255, 10), "255"));
    try testing.expect(string.equals_latin1(rt, number_format.number_to_string_radix(rt, 0, 2), "0"));
    try testing.expect(string.equals_latin1(rt, number_format.number_to_string_radix(rt, std.math.nan(f64), 2), "NaN"));
    try testing.expect(string.equals_latin1(rt, number_format.number_to_string_radix(rt, -std.math.inf(f64), 2), "-Infinity"));
}

test "format_number_radix matches V8" {
    try expect_radix("ff", 255, 16);
    try expect_radix("-ff", -255, 16);
    try expect_radix("1010", 10, 2);
    try expect_radix("0.1", 0.5, 2);
    try expect_radix("0.8", 0.5, 16);
    try expect_radix("z", 35, 36);
    try expect_radix("10", 36, 36);
    try expect_radix("0.4ccccccccccccc", 0.3, 16);
    try expect_radix("0.1999999999999a", 0.1, 16);
    try expect_radix("3.243f6a8885a3", 3.141592653589793, 16);
    try expect_radix("1000000000000000000000000000000000000000000000000000000000000000000", 0x1p66, 2);
    try expect_radix("0.0022002200220022002200220022002201", 0.1, 3);
    try expect_radix("0.2", 2.0 / 3.0, 3);
    try expect_radix("0.4620462046204620461", 0.7, 7);
    try expect_radix("0.11111111111111111111111111111111111111111111111111111", 0.9999999999999999, 2);
    try expect_radix("0.zn1fu8n1fub", 0.99, 36);
    try expect_radix("3f.gez4w97ry", 123.456, 36);
    try expect_radix("-0.0222222222222222222222222", -0.1, 5);
    try expect_radix("5v1j4f4ds7c000", 1e21, 36);
    try expect_radix("0.1111111111111111111111111111111112", 0.5, 3);
}

test "binary_exponent_of returns the unbiased exponent of the last mantissa bit" {
    try testing.expectEqual(@as(i32, -52), number_format.binary_exponent_of(1));
    try testing.expectEqual(@as(i32, -51), number_format.binary_exponent_of(2));
    try testing.expectEqual(@as(i32, -1074), number_format.binary_exponent_of(5e-324));
    try testing.expectEqual(@as(i32, -1074), number_format.binary_exponent_of(0));
}

test "is_white_space accepts WhiteSpace and LineTerminator units" {
    const accepted = [_]u16{ 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF };
    for (accepted) |unit| {
        try testing.expect(number_format.is_white_space(unit));
    }
    const rejected = [_]u16{ 'a', 0x08, 0x1FFF, 0x200B, 0x180E, 0xFFFE };
    for (rejected) |unit| {
        try testing.expect(!number_format.is_white_space(unit));
    }
}

test "string_to_number follows StringToNumber" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expectEqual(@as(f64, 0), number_format.string_to_number(rt, string.string_from_latin1(rt, "")));
    try testing.expectEqual(@as(f64, 0), number_format.string_to_number(rt, string.string_from_latin1(rt, " \t\n")));
    try testing.expectEqual(@as(f64, 12.5), number_format.string_to_number(rt, string.string_from_latin1(rt, "  12.5 ")));
    try testing.expectEqual(@as(f64, 255), number_format.string_to_number(rt, string.string_from_latin1(rt, "0xff")));
    const wide = [_]u16{ 0x3000, '7', 0xFEFF };
    try testing.expectEqual(@as(f64, 7), number_format.string_to_number(rt, string.string_from_utf16(rt, &wide)));
    const non_ascii = [_]u16{ '1', 0x0661 };
    try testing.expect(std.math.isNan(number_format.string_to_number(rt, string.string_from_utf16(rt, &non_ascii))));
    try testing.expect(std.math.isNan(number_format.string_to_number(rt, string.string_from_latin1(rt, "1\xE9"))));
    const long_digits: [600]u8 = @splat('1');
    const long = number_format.string_to_number(rt, string.string_from_latin1(rt, &long_digits));
    try testing.expectEqual(@as(f64, 1.1111111111111112e599), long);
    var long_bad: [600]u8 = @splat('1');
    long_bad[599] = 0xE9;
    try testing.expect(std.math.isNan(number_format.string_to_number(rt, string.string_from_latin1(rt, &long_bad))));
}

test "parse_numeric_literal reads prefixes, signs and Infinity" {
    try testing.expectEqual(@as(f64, 16), number_format.parse_numeric_literal("0x10"));
    try testing.expectEqual(@as(f64, 16), number_format.parse_numeric_literal("0X10"));
    try testing.expectEqual(@as(f64, 8), number_format.parse_numeric_literal("0o10"));
    try testing.expectEqual(@as(f64, 8), number_format.parse_numeric_literal("0O10"));
    try testing.expectEqual(@as(f64, 2), number_format.parse_numeric_literal("0b10"));
    try testing.expectEqual(@as(f64, 2), number_format.parse_numeric_literal("0B10"));
    try testing.expectEqual(@as(f64, 10), number_format.parse_numeric_literal("010"));
    try testing.expect(std.math.isNan(number_format.parse_numeric_literal("0x")));
    try testing.expect(std.math.isNan(number_format.parse_numeric_literal("-0x10")));
    try testing.expectEqual(std.math.inf(f64), number_format.parse_numeric_literal("Infinity"));
    try testing.expectEqual(std.math.inf(f64), number_format.parse_numeric_literal("+Infinity"));
    try testing.expectEqual(-std.math.inf(f64), number_format.parse_numeric_literal("-Infinity"));
    try testing.expectEqual(@as(f64, -1.5), number_format.parse_numeric_literal("-1.5"));
    try testing.expectEqual(@as(f64, 0.5), number_format.parse_numeric_literal("+.5"));
    try testing.expect(std.math.isNan(number_format.parse_numeric_literal("infinity")));
    try testing.expect(std.math.isNan(number_format.parse_numeric_literal("1_000")));
    try testing.expectEqual(@as(f64, 1e400 * 0 + std.math.inf(f64)), number_format.parse_numeric_literal("1e400"));
}

test "is_decimal_literal accepts StrUnsignedDecimalLiteral only" {
    try testing.expect(number_format.is_decimal_literal("1"));
    try testing.expect(number_format.is_decimal_literal("1."));
    try testing.expect(number_format.is_decimal_literal(".1"));
    try testing.expect(number_format.is_decimal_literal("1.5e10"));
    try testing.expect(number_format.is_decimal_literal("1E+3"));
    try testing.expect(number_format.is_decimal_literal("1e-3"));
    try testing.expect(!number_format.is_decimal_literal(""));
    try testing.expect(!number_format.is_decimal_literal("."));
    try testing.expect(!number_format.is_decimal_literal("e5"));
    try testing.expect(!number_format.is_decimal_literal("1e"));
    try testing.expect(!number_format.is_decimal_literal("1e+"));
    try testing.expect(!number_format.is_decimal_literal("1x"));
}

test "parse_integer_digits reads exact and rounded values" {
    try testing.expect(std.math.isNan(number_format.parse_integer_digits("", 16)));
    try testing.expect(std.math.isNan(number_format.parse_integer_digits("12", 2)));
    try testing.expectEqual(@as(f64, 0xdeadbeef), number_format.parse_integer_digits("DEADbeef", 16));
    try testing.expectEqual(@as(f64, 0x1p64), number_format.parse_integer_digits("ffffffffffffffff", 16));
    try testing.expectEqual(@as(f64, 0x1p64), number_format.parse_integer_digits("10000000000000000", 16));
    try testing.expectEqual(@as(f64, 0x1p80), number_format.parse_integer_digits("100000000000000000000", 16));
    try testing.expectEqual(@as(f64, 9007199254740992), number_format.parse_integer_digits("20000000000001", 16));
    try testing.expectEqual(@as(f64, 9007199254740996), number_format.parse_integer_digits("20000000000003", 16));
    try testing.expectEqual(@as(f64, 0x1p72), number_format.parse_integer_digits("fffffffffffffffffe", 16));
    try testing.expect(std.math.isNan(number_format.parse_integer_digits("100000000000000000000g", 16)));
}

test "parse_integer_digits rounds wide values to nearest, ties to even" {
    const cases = [_][]const u8{ "10000000000000800", "10000000000000801", "10000000000001800", "1fffffffffffffc00", "ffffffffffffffffffffffff" };
    for (cases) |digits| {
        const exact = try std.fmt.parseInt(u128, digits, 16);
        const expected: f64 = @floatFromInt(exact);
        try testing.expectEqual(expected, number_format.parse_integer_digits(digits, 16));
    }
    const binary = "1" ++ "0" ** 52 ++ "1" ++ "1" ** 11;
    const exact = try std.fmt.parseInt(u128, binary, 2);
    try testing.expectEqual(@as(f64, @floatFromInt(exact)), number_format.parse_integer_digits(binary, 2));
    try testing.expectEqual(@as(f64, 0x1p66), number_format.parse_integer_digits("1" ++ "0" ** 22, 8));
}

test "__format_number_radix_round_up carries through the largest digits into the integer" {
    var buffer: [2200]u8 = undefined;
    const middle = buffer.len / 2;
    buffer[middle] = '.';
    buffer[middle + 1] = 'f';
    buffer[middle + 2] = 'f';
    var cursor: usize = middle + 3;
    var integer: f64 = 4;
    number_format.__format_number_radix_round_up(&buffer, middle, &cursor, &integer, 16);
    try testing.expectEqual(middle, cursor);
    try testing.expectEqual(@as(f64, 5), integer);
    buffer[middle + 1] = '9';
    buffer[middle + 2] = 'f';
    cursor = middle + 3;
    number_format.__format_number_radix_round_up(&buffer, middle, &cursor, &integer, 16);
    try testing.expectEqual(middle + 2, cursor);
    try testing.expectEqual(@as(u8, 'a'), buffer[middle + 1]);
    try testing.expectEqual(@as(f64, 5), integer);
}
