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

const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

test "the global functions through the runtime: parse, test, code and throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const call = test_runtime.call;
    const text = test_runtime.text;
    const num = test_runtime.number;
    const undef = value_module.undefined_value;
    const symbol = test_runtime.lookup(rt, "Symbol.iterator");

    try test_runtime.expect_number(call(rt, "parseInt", undef, &.{ text(rt, " 0x1f"), undef }), 31);
    try test_runtime.expect_number(call(rt, "parseInt", undef, &.{ text(rt, "11"), num(2) }), 3);
    try test_runtime.expect_thrown(rt, call(rt, "parseInt", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "parseInt", undef, &.{ text(rt, "1"), symbol }), "TypeError");
    try test_runtime.expect_number(call(rt, "parseFloat", undef, &.{text(rt, "2.5e1x")}), 25);
    try test_runtime.expect_number(call(rt, "parseFloat", undef, &.{text(rt, "1234567890123456789012345678901234567890")}), 1234567890123456789012345678901234567890.0);
    try test_runtime.expect_thrown(rt, call(rt, "parseFloat", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_value(call(rt, "isNaN", undef, &.{text(rt, "x")}), value_module.true_value);
    try test_runtime.expect_value(call(rt, "isNaN", undef, &.{num(1)}), value_module.false_value);
    try test_runtime.expect_thrown(rt, call(rt, "isNaN", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_value(call(rt, "isFinite", undef, &.{num(1)}), value_module.true_value);
    try test_runtime.expect_value(call(rt, "isFinite", undef, &.{num(std.math.inf(f64))}), value_module.false_value);
    try test_runtime.expect_thrown(rt, call(rt, "isFinite", undef, &.{symbol}), "TypeError");

    try test_runtime.expect_text(rt, call(rt, "encodeURI", undef, &.{text(rt, "a b/?#")}), "a%20b/?#");
    try test_runtime.expect_text(rt, call(rt, "encodeURIComponent", undef, &.{text(rt, "a b/?#")}), "a%20b%2F%3F%23");
    const lone = string.string_from_utf16(rt, &[_]u16{ 'a', 0xDC00 });
    try test_runtime.expect_thrown(rt, call(rt, "encodeURI", undef, &.{lone}), "URIError");
    try test_runtime.expect_thrown(rt, call(rt, "encodeURIComponent", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_text(rt, call(rt, "decodeURI", undef, &.{text(rt, "a%20b%2F")}), "a b%2F");
    try test_runtime.expect_text(rt, call(rt, "decodeURIComponent", undef, &.{text(rt, "a%20b%2F")}), "a b/");
    try test_runtime.expect_thrown(rt, call(rt, "decodeURIComponent", undef, &.{text(rt, "%E0%A4%A")}), "URIError");
    try test_runtime.expect_thrown(rt, call(rt, "decodeURI", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_text(rt, call(rt, "escape", undef, &.{text(rt, "a b+")}), "a%20b+");
    try test_runtime.expect_thrown(rt, call(rt, "escape", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_text(rt, call(rt, "unescape", undef, &.{text(rt, "a%20b%u0041")}), "a bA");
    try test_runtime.expect_thrown(rt, call(rt, "unescape", undef, &.{symbol}), "TypeError");
}

test "decode_units keeps or rejects every kind of escape" {
    const gpa = testing.allocator;
    var out: std.ArrayList(u16) = .empty;
    defer out.deinit(gpa);
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%"), "", &out));
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%zz"), "", &out));
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%80"), "", &out));
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%F8%80%80%80"), "", &out));
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%C3%41"), "", &out));
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%C3"), "", &out));
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%ED%A0%80"), "", &out));
    try testing.expect(!try global_functions.decode_units(gpa, utf16("%F4%90%80%80"), "", &out));
    out.clearRetainingCapacity();
    try testing.expect(try global_functions.decode_units(gpa, utf16("%41%3B%e2%82%ac"), ";", &out));
    try testing.expectEqualSlices(u16, utf16("A%3B\u{20ac}"), out.items);
    try testing.expectEqual(@as(?u8, null), global_functions.hex_digit('g'));
    try testing.expectEqual(@as(?u8, 10), global_functions.hex_digit('a'));
    try testing.expectEqual(@as(?u8, 11), global_functions.hex_digit('B'));
    try testing.expectEqual(@as(?u16, null), global_functions.four_hex(utf16("12g4")));
    try testing.expectEqual(@as(?u16, 0xabcd), global_functions.four_hex(utf16("abcd")));
    try testing.expect(global_functions.is_uri_unreserved('~'));
    try testing.expect(!global_functions.is_uri_unreserved(' '));
    try testing.expectEqual(@as(usize, 2), global_functions.skip_white_space(&[_]u16{ 0xFEFF, 0x2028, 'a' }));
}

test "parse_int_units and parse_float_units edge cases" {
    const gpa = testing.allocator;
    try testing.expect(std.math.isNan(global_functions.parse_int_units(gpa, utf16(""), 0)));
    try testing.expect(std.math.isNan(global_functions.parse_int_units(gpa, utf16("0x"), 0)));
    try testing.expectEqual(@as(f64, 7), global_functions.parse_int_units(gpa, utf16("+7"), 0));
    try testing.expectEqual(@as(f64, 0x1234567890000000), global_functions.parse_int_units(gpa, utf16("1234567890000000"), 16));
    try testing.expectEqual(@as(f64, 1e30), global_functions.parse_int_units(gpa, utf16("1000000000000000000000000000000"), 10));
    try testing.expectEqual(std.math.inf(f64), global_functions.parse_float_units(gpa, utf16("+Infinity")));
    try testing.expectEqual(@as(f64, 5), global_functions.parse_float_units(gpa, utf16("5e+")));
    try testing.expectEqual(@as(f64, 0.05), global_functions.parse_float_units(gpa, utf16("5e-2")));
    try testing.expect(std.math.isNan(global_functions.parse_float_units(gpa, utf16(""))));
    try testing.expect(std.math.isNan(global_functions.parse_float_units(gpa, utf16("-"))));
    try testing.expectEqual(@as(f64, 1.5), global_functions.parse_float_long(gpa, utf16("1.5")));
}

test "parse_float_units reads a literal longer than its stack buffer; hex_digit refuses non-ASCII" {
    const gpa = testing.allocator;
    var long: [600]u16 = undefined;
    @memset(&long, '0');
    long[0] = '1';
    try testing.expectEqual(@as(f64, 1e299), global_functions.parse_float_units(gpa, long[0..300]));
    try testing.expectEqual(std.math.inf(f64), global_functions.parse_float_units(gpa, &long));
    try testing.expectEqual(@as(?u8, null), global_functions.hex_digit(0x100));
}
