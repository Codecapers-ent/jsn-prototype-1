//
// Tests for console.zig.
//

const std = @import("std");
const console = @import("console.zig");

const expectEqual = std.testing.expectEqual;

test "parse_integer_prefix reads decimal and hex prefixes" {
    try expectEqual(@as(f64, 42), console.parse_integer_prefix("42abc"));
    try expectEqual(@as(f64, 16), console.parse_integer_prefix("0x10"));
    try expectEqual(@as(f64, -7), console.parse_integer_prefix("  -7.9"));
    try expectEqual(@as(f64, 1), console.parse_integer_prefix("1e+21"));
    try std.testing.expect(std.math.isNan(console.parse_integer_prefix("abc")));
    try std.testing.expect(std.math.isNan(console.parse_integer_prefix("+")));
}

test "parse_float_prefix reads the longest decimal literal" {
    try expectEqual(@as(f64, 3.25), console.parse_float_prefix("3.25"));
    try expectEqual(@as(f64, -0.5), console.parse_float_prefix(" -.5x"));
    try expectEqual(@as(f64, 5), console.parse_float_prefix("5."));
    try expectEqual(@as(f64, 1500), console.parse_float_prefix("1.5e3e"));
    try expectEqual(@as(f64, 2), console.parse_float_prefix("2e+"));
    try expectEqual(std.math.inf(f64), console.parse_float_prefix("+Infinityx"));
    try std.testing.expect(std.math.isNan(console.parse_float_prefix(".")));
    try std.testing.expect(std.math.isNan(console.parse_float_prefix("x1")));
}

test "__skip_space and __count_digits" {
    try expectEqual(@as(usize, 3), console.__skip_space(" \t\n1"));
    try expectEqual(@as(usize, 0), console.__skip_space(""));
    try expectEqual(@as(usize, 2), console.__count_digits("12a3"));
}
