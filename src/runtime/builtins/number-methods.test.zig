//
// Tests number-methods.zig: the exact digits of toFixed, toExponential and toPrecision.
//

const std = @import("std");
const number_methods = @import("number-methods.zig");

const testing = std.testing;

fn expect_fixed(expected: []const u8, number: f64, fraction: u32) !void {
    const text = try number_methods.format_fixed(testing.allocator, number, fraction);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

fn expect_exponential(expected: []const u8, number: f64, count: ?u32) !void {
    const text = try number_methods.format_exponential(testing.allocator, number, count);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

fn expect_precision(expected: []const u8, number: f64, precision: u32) !void {
    const text = try number_methods.format_precision(testing.allocator, number, precision);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

test "format_fixed rounds the exact value, ties up" {
    try expect_fixed("1.00", 1.005, 2);
    try expect_fixed("3", 2.5, 0);
    try expect_fixed("-3", -2.5, 0);
    try expect_fixed("0.000", 0, 3);
    try expect_fixed("-0.00", -0.0001, 2);
    try expect_fixed("0.10", 0.1, 2);
    try expect_fixed("123.456000", 123.456, 6);
    try expect_fixed("1000000000000000128", 1e18 + 128, 0);
    try expect_fixed("0.1000000000000000055511151231257827021181583404541015625", 0.1, 55);
}

test "format_exponential writes shortest or counted digits" {
    try expect_exponential("1.2345e+4", 12345, null);
    try expect_exponential("1.23e+4", 12345, 3);
    try expect_exponential("1.235e+4", 12345, 4);
    try expect_exponential("0e+0", 0, null);
    try expect_exponential("0.00e+0", 0, 3);
    try expect_exponential("-5e-7", -5e-7, null);
    try expect_exponential("1.0e+1", 9.99, 2);
    try expect_exponential("5e-324", 5e-324, null);
}

test "format_precision picks fixed or exponential notation" {
    try expect_precision("123", 123.456, 3);
    try expect_precision("1.2e+2", 123.456, 2);
    try expect_precision("123.46", 123.456, 5);
    try expect_precision("0.00012", 0.000123, 2);
    try expect_precision("1.2e-7", 0.000000123, 2);
    try expect_precision("0.000", 0, 4);
    try expect_precision("-0.99", -0.99, 2);
    try expect_precision("-1.0", -0.999, 2);
    try expect_precision("1.0e+21", 1e21, 2);
}

test "significant_digits corrects the exponent estimate" {
    const result = try number_methods.significant_digits(testing.allocator, 9.995, 3);
    defer testing.allocator.free(result.digits);
    try testing.expectEqualStrings("999", result.digits);
    try testing.expectEqual(@as(i32, 0), result.exponent);
}
