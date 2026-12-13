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

const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

test "toFixed, toExponential and toPrecision through the runtime" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const call = test_runtime.call;
    const n = test_runtime.number;
    const undef = value_module.undefined_value;
    const inf = std.math.inf(f64);
    const symbol = test_runtime.lookup(rt, "Symbol.iterator");
    const wrapper = test_runtime.construct(rt, "Number", &.{n(1.25)}).value;

    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toFixed", n(1.005), &.{n(2)}), "1.00");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toFixed", wrapper, &.{n(1)}), "1.3");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toFixed", n(-inf), &.{}), "-Infinity");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toFixed", n(1e21), &.{n(2)}), "1e+21");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toFixed", n(1), &.{n(101)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toFixed", n(1), &.{n(-1)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toFixed", n(1), &.{symbol}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toFixed", test_runtime.text(rt, "1"), &.{}), "TypeError");

    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toExponential", n(123.456), &.{n(2)}), "1.23e+2");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toExponential", n(123.456), &.{undef}), "1.23456e+2");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toExponential", n(0), &.{n(2)}), "0.00e+0");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toExponential", n(inf), &.{n(1000)}), "Infinity");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toExponential", n(1), &.{n(101)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toExponential", n(1), &.{symbol}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toExponential", undef, &.{}), "TypeError");

    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toPrecision", n(123.456), &.{}), "123.456");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toPrecision", n(123.456), &.{n(4)}), "123.5");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toPrecision", n(0.000001234), &.{n(2)}), "0.0000012");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toPrecision", n(1e-7), &.{n(2)}), "1.0e-7");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toPrecision", n(-inf), &.{n(0)}), "-Infinity");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toPrecision", n(1), &.{n(0)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toPrecision", n(1), &.{symbol}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toPrecision", undef, &.{}), "TypeError");
}

test "format helpers: negative, zero and long values" {
    try expect_fixed("-1.50", -1.5, 2);
    try expect_fixed("0.001", 0.001, 3);
    try expect_exponential("-1.5e+0", -1.5, null);
    try expect_exponential("0e+0", 0, null);
    try expect_exponential("1.0000e+21", 1e21, 5);
    try expect_exponential("1e-6", 9.9e-7, 1);
    try expect_precision("-1.50", -1.5, 3);
    try expect_precision("0.00", 0, 3);
    try expect_precision("1.0e+21", 1e21, 2);
    try expect_precision("1e+2", 99.9, 1);
}

fn expect_locale(expected: []const u8, number: f64) !void {
    const text = try number_methods.format_locale(testing.allocator, number);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

test "format_locale writes node's en-US form" {
    try expect_locale("0", 0);
    try expect_locale("-0", -0.0);
    try expect_locale("999", 999);
    try expect_locale("1,000", 1000);
    try expect_locale("-1,234,567", -1234567);
    try expect_locale("1,234.568", 1234.5678);
    try expect_locale("0.3", 0.1 + 0.2);
    try expect_locale("2.001", 2.0005);
    try expect_locale("-0.25", -0.25);
    try expect_locale("1,000,000,000,000,000,000,000", 1e21);
    try expect_locale("9,007,199,254,740,991", 9007199254740991);
    try expect_locale("NaN", std.math.nan(f64));
    try expect_locale("\u{221E}", std.math.inf(f64));
    try expect_locale("-\u{221E}", -std.math.inf(f64));
}

test "group_digits writes the fraction after the point" {
    const text = try number_methods.group_digits(testing.allocator, false, "1234", "5");
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("1,234.5", text);
}

test "format_precision and format_exponential correct a low exponent estimate" {
    try expect_precision("10", 9.96, 2);
    try expect_precision("1e+3", 999.9, 1);
    try expect_exponential("1.0e-3", 0.00099999, 2);
    try expect_exponential("1e+23", 1e23, 1);
    try expect_precision("1.000e+23", 9.9999e22, 4);
}
