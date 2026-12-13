//
// Tests global-functions.zig: the parsing and URI coding helpers that need no runtime.
//

const std = @import("std");
const global_functions = @import("global-functions.zig");

const testing = std.testing;
const utf16 = std.unicode.utf8ToUtf16LeStringLiteral;

test "parse_int_units reads prefixes, radixes and signs" {
    const gpa = testing.allocator;
    try testing.expectEqual(@as(f64, 42), global_functions.parse_int_units(gpa, utf16("  42px"), 0));
    try testing.expectEqual(@as(f64, 255), global_functions.parse_int_units(gpa, utf16("0xff"), 0));
    try testing.expectEqual(@as(f64, 255), global_functions.parse_int_units(gpa, utf16("0xff"), 16));
    try testing.expectEqual(@as(f64, 0), global_functions.parse_int_units(gpa, utf16("0xff"), 10));
    try testing.expectEqual(@as(f64, -5), global_functions.parse_int_units(gpa, utf16("-101"), 2));
    try testing.expectEqual(@as(f64, 35), global_functions.parse_int_units(gpa, utf16("z"), 36));
    try testing.expectEqual(@as(f64, 1e21), global_functions.parse_int_units(gpa, utf16("1000000000000000000000"), 0));
    try testing.expect(std.math.isNan(global_functions.parse_int_units(gpa, utf16("abc"), 0)));
    try testing.expect(std.math.isNan(global_functions.parse_int_units(gpa, utf16("1"), 37)));
    try testing.expect(std.math.signbit(global_functions.parse_int_units(gpa, utf16("-0"), 0)));
}

test "parse_float_units reads the longest decimal prefix" {
    const gpa = testing.allocator;
    try testing.expectEqual(@as(f64, 3.14), global_functions.parse_float_units(gpa, utf16(" 3.14abc")));
    try testing.expectEqual(@as(f64, 1e3), global_functions.parse_float_units(gpa, utf16("1e3e")));
    try testing.expectEqual(@as(f64, 1), global_functions.parse_float_units(gpa, utf16("1e")));
    try testing.expectEqual(@as(f64, 0.5), global_functions.parse_float_units(gpa, utf16(".5")));
    try testing.expectEqual(-std.math.inf(f64), global_functions.parse_float_units(gpa, utf16("-Infinityx")));
    try testing.expect(std.math.isNan(global_functions.parse_float_units(gpa, utf16("."))));
}

test "encode_units and decode_units round-trip" {
    const gpa = testing.allocator;
    var encoded: std.ArrayList(u8) = .empty;
    defer encoded.deinit(gpa);
    try testing.expect(try global_functions.encode_units(gpa, utf16("a b/\u{e9}\u{1f600}"), "/", &encoded));
    try testing.expectEqualStrings("a%20b/%C3%A9%F0%9F%98%80", encoded.items);
    var decoded: std.ArrayList(u16) = .empty;
    defer decoded.deinit(gpa);
    try testing.expect(try global_functions.decode_units(gpa, utf16("a%20b%2F%C3%A9%F0%9F%98%80"), "/", &decoded));
    try testing.expectEqualSlices(u16, utf16("a b%2F\u{e9}\u{1f600}"), decoded.items);
    var lone: std.ArrayList(u8) = .empty;
    defer lone.deinit(gpa);
    try testing.expect(!try global_functions.encode_units(gpa, &[_]u16{0xD800}, "", &lone));
    var bad: std.ArrayList(u16) = .empty;
    defer bad.deinit(gpa);
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%E0%A4%A"), "", &bad));
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%C0%80"), "", &bad));
}

test "escape_units and unescape_units" {
    const gpa = testing.allocator;
    var escaped: std.ArrayList(u8) = .empty;
    defer escaped.deinit(gpa);
    try global_functions.escape_units(gpa, utf16("a b@\u{e9}\u{263a}"), &escaped);
    try testing.expectEqualStrings("a%20b@%E9%u263A", escaped.items);
    var unescaped: std.ArrayList(u16) = .empty;
    defer unescaped.deinit(gpa);
    try global_functions.unescape_units(gpa, utf16("a%20b%u263A%zz%u12"), &unescaped);
    try testing.expectEqualSlices(u16, utf16("a b\u{263a}%zz%u12"), unescaped.items);
}
