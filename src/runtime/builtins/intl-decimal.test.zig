//
// Tests for exact Intl decimal values and their rounding.
//

const std = @import("std");
const decimal = @import("intl-decimal.zig");

const testing = std.testing;
const gpa = testing.allocator;

fn text_of(value: *const decimal.Decimal, fraction_count: i64) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    if (value.negative) try output.append(gpa, '-');
    try decimal.write_integer(value, 1, &output, gpa);
    if (fraction_count > 0) {
        try output.append(gpa, '.');
        try decimal.write_fraction(value, fraction_count, &output, gpa);
    }
    return output.toOwnedSlice(gpa);
}

fn expect_fixed(number: f64, minimum: u32, maximum: u32, increment: u32, mode: decimal.RoundingMode, expected: []const u8) !void {
    var value = try decimal.from_number(gpa, number);
    defer value.deinit(gpa);
    var raw = try decimal.to_raw_fixed(gpa, &value, minimum, maximum, increment, mode);
    defer raw.deinit(gpa);
    const text = try text_of(&raw.value, raw.fraction_digits);
    defer gpa.free(text);
    try testing.expectEqualStrings(expected, text);
}

fn expect_precision(number: f64, minimum: u32, maximum: u32, mode: decimal.RoundingMode, expected: []const u8) !void {
    var value = try decimal.from_number(gpa, number);
    defer value.deinit(gpa);
    var raw = try decimal.to_raw_precision(gpa, &value, minimum, maximum, mode);
    defer raw.deinit(gpa);
    const text = try text_of(&raw.value, raw.fraction_digits);
    defer gpa.free(text);
    try testing.expectEqualStrings(expected, text);
}

test "numbers read as their shortest digits" {
    var value = try decimal.from_number(gpa, 0.1);
    defer value.deinit(gpa);
    try testing.expectEqualStrings("1", value.digits);
    try testing.expectEqual(@as(i64, 0), value.exponent);
    try testing.expectEqual(@as(i64, -1), value.magnitude());
}

test "fixed rounding follows the rounding modes" {
    try expect_fixed(1.005, 0, 2, 1, .half_expand, "1.01");
    try expect_fixed(2.5, 0, 0, 1, .half_even, "2");
    try expect_fixed(3.5, 0, 0, 1, .half_even, "4");
    try expect_fixed(-2.5, 0, 0, 1, .half_ceil, "-2");
    try expect_fixed(-2.5, 0, 0, 1, .half_floor, "-3");
    try expect_fixed(1.21, 0, 1, 1, .ceil, "1.3");
    try expect_fixed(-1.21, 0, 1, 1, .ceil, "-1.2");
    try expect_fixed(9.99, 0, 1, 1, .half_expand, "10");
    try expect_fixed(1.5, 2, 3, 1, .half_expand, "1.50");
    try expect_fixed(0.0001, 0, 3, 1, .half_expand, "0");
}

test "fixed rounding takes increments" {
    try expect_fixed(1.23, 2, 2, 5, .half_expand, "1.25");
    try expect_fixed(1.22, 2, 2, 5, .half_expand, "1.20");
    try expect_fixed(1.225, 2, 2, 5, .half_even, "1.20");
    try expect_fixed(1.375, 2, 2, 25, .half_expand, "1.50");
    try expect_fixed(0.12, 2, 2, 50, .trunc, "0.00");
}

test "precision rounding keeps significant digits" {
    try expect_precision(1234.5678, 1, 3, .half_expand, "1230");
    try expect_precision(0.00012345, 1, 2, .half_expand, "0.00012");
    try expect_precision(9.99, 1, 2, .half_expand, "10");
    try expect_precision(1, 3, 3, .half_expand, "1.00");
    try expect_precision(0, 3, 5, .half_expand, "0.00");
}

test "text reads exactly" {
    var big = try decimal.from_text(gpa, "123456789012345678901234567890.5", 1.2e29);
    defer big.deinit(gpa);
    try testing.expectEqualStrings("1234567890123456789012345678905", big.digits);
    try testing.expectEqual(@as(i64, 30), big.exponent);

    var tiny = try decimal.from_text(gpa, "1e-400", 0);
    defer tiny.deinit(gpa);
    try testing.expectEqual(@as(i64, -399), tiny.exponent);

    var hex = try decimal.from_text(gpa, "0x10", 16);
    defer hex.deinit(gpa);
    try testing.expectEqualStrings("16", hex.digits);

    // A zero with an exponent is not a radix prefix.
    var scaled_zero = try decimal.from_text(gpa, "0e5", 0);
    defer scaled_zero.deinit(gpa);
    try testing.expect(scaled_zero.kind == .finite and scaled_zero.is_zero());

    var negative_zero = try decimal.from_text(gpa, "-0", -0.0);
    defer negative_zero.deinit(gpa);
    try testing.expect(negative_zero.negative and negative_zero.is_zero());

    const infinite = try decimal.from_text(gpa, "1.8e308", std.math.inf(f64));
    try testing.expectEqual(decimal.Decimal.Kind.infinity, infinite.kind);
}

test "values compare" {
    var one = try decimal.from_number(gpa, 1);
    defer one.deinit(gpa);
    var minus_two = try decimal.from_number(gpa, -2);
    defer minus_two.deinit(gpa);
    var ten = try decimal.from_number(gpa, 10);
    defer ten.deinit(gpa);
    try testing.expectEqual(std.math.Order.gt, decimal.Decimal.order(&one, &minus_two));
    try testing.expectEqual(std.math.Order.lt, decimal.Decimal.order(&one, &ten));
    try testing.expectEqual(std.math.Order.eq, decimal.Decimal.order(&one, &one));
}
