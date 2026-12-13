//
// Tests bigint.zig.
//

const std = @import("std");
const bigint = @import("bigint.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Checks a BigInt's decimal digits.
//
fn expect_digits(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_bigint(value));
    try test_runtime.expect_text(rt, .{ .value = bigint.to_string(rt, value, 10) }, expected);
}

//
// Parses a decimal BigInt from text that must be valid.
//
fn big(rt: *Runtime, text: []const u8) Value {
    return bigint.from_text(rt, text).?;
}

//
// Checks that a result threw a RangeError and clears it.
//
fn expect_range_error(rt: *Runtime, result: runtime_state.Thrown!Value) !void {
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, result), "RangeError");
}

test "from_integer, is_zero, negate and to_number" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const zero = bigint.from_integer(rt, 0);
    try testing.expect(bigint.is_zero(zero));
    try expect_digits(rt, zero, "0");
    try expect_digits(rt, bigint.negate(rt, zero), "0");
    const minus = bigint.from_integer(rt, -42);
    try testing.expect(!bigint.is_zero(minus));
    try expect_digits(rt, minus, "-42");
    try expect_digits(rt, bigint.negate(rt, minus), "42");
    try testing.expectEqual(@as(f64, -42), bigint.to_number(minus));
    try expect_digits(rt, bigint.from_integer(rt, std.math.minInt(i64)), "-9223372036854775808");
    // 2^53 + 1 rounds to even.
    try testing.expectEqual(@as(f64, 9007199254740992), bigint.to_number(big(rt, "9007199254740993")));
}

test "compare and compare_with_number" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const five = bigint.from_integer(rt, 5);
    const six = bigint.from_integer(rt, 6);
    try testing.expectEqual(std.math.Order.lt, bigint.compare(five, six));
    try testing.expectEqual(std.math.Order.gt, bigint.compare(six, five));
    try testing.expectEqual(std.math.Order.eq, bigint.compare(five, bigint.from_integer(rt, 5)));

    try testing.expectEqual(@as(?std.math.Order, null), bigint.compare_with_number(five, std.math.nan(f64)));
    try testing.expectEqual(@as(?std.math.Order, .lt), bigint.compare_with_number(five, std.math.inf(f64)));
    try testing.expectEqual(@as(?std.math.Order, .gt), bigint.compare_with_number(five, -std.math.inf(f64)));
    try testing.expectEqual(@as(?std.math.Order, .eq), bigint.compare_with_number(five, 5));
    try testing.expectEqual(@as(?std.math.Order, .lt), bigint.compare_with_number(five, 5.5));
    try testing.expectEqual(@as(?std.math.Order, .gt), bigint.compare_with_number(five, 4.5));
    try testing.expectEqual(@as(?std.math.Order, .lt), bigint.compare_with_number(five, 7));
    const minus_five = bigint.from_integer(rt, -5);
    // -5n < -4.5 (floor is -5, equal integer part, fraction left over).
    try testing.expectEqual(@as(?std.math.Order, .lt), bigint.compare_with_number(minus_five, -4.5));
    try testing.expectEqual(@as(?std.math.Order, .gt), bigint.compare_with_number(minus_five, -5.5));
}

test "from_number makes integral numbers, large ones too" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    try expect_digits(rt, bigint.from_number(rt, 0), "0");
    try expect_digits(rt, bigint.from_number(rt, -12), "-12");
    try expect_digits(rt, bigint.from_number(rt, 1e21), "1000000000000000000000");
}

test "to_string in every interesting radix" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const value = big(rt, "255");
    try test_runtime.expect_text(rt, .{ .value = bigint.to_string(rt, value, 16) }, "ff");
    try test_runtime.expect_text(rt, .{ .value = bigint.to_string(rt, value, 2) }, "11111111");
    try test_runtime.expect_text(rt, .{ .value = bigint.to_string(rt, value, 36) }, "73");
    try test_runtime.expect_text(rt, .{ .value = bigint.to_string(rt, value, 32) }, "7v");
    const minus = big(rt, "-1024");
    try test_runtime.expect_text(rt, .{ .value = bigint.to_string(rt, minus, 32) }, "-100");
    const zero = bigint.from_integer(rt, 0);
    try test_runtime.expect_text(rt, .{ .value = bigint.to_string(rt, zero, 32) }, "0");
    // 2^64 has digits that span two limbs: (2n**64n).toString(32) is "g000000000000".
    const two_64 = big(rt, "18446744073709551616");
    try test_runtime.expect_text(rt, .{ .value = bigint.to_string(rt, two_64, 32) }, "g000000000000");
}

test "from_literal reads every prefix and separators" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    try expect_digits(rt, bigint.from_literal(rt, "1_000n"), "1000");
    try expect_digits(rt, bigint.from_literal(rt, "0n"), "0");
    try expect_digits(rt, bigint.from_literal(rt, "0xffn"), "255");
    try expect_digits(rt, bigint.from_literal(rt, "0XFFn"), "255");
    try expect_digits(rt, bigint.from_literal(rt, "0o17n"), "15");
    try expect_digits(rt, bigint.from_literal(rt, "0O17n"), "15");
    try expect_digits(rt, bigint.from_literal(rt, "0b1_01n"), "5");
    try expect_digits(rt, bigint.from_literal(rt, "0B11n"), "3");
    try expect_digits(rt, bigint.from_literal(rt, "07n"), "7");
}

test "from_digits and from_text accept and reject text" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    try expect_digits(rt, bigint.from_digits(rt, "", 10, false).?, "0");
    try expect_digits(rt, bigint.from_digits(rt, "__", 10, true).?, "0");
    try testing.expect(bigint.from_digits(rt, "1_0", 10, false) == null);
    try testing.expect(bigint.from_digits(rt, "19", 8, false) == null);

    try expect_digits(rt, bigint.from_text(rt, "").?, "0");
    try expect_digits(rt, bigint.from_text(rt, "0x1f").?, "31");
    try expect_digits(rt, bigint.from_text(rt, "0X1F").?, "31");
    try expect_digits(rt, bigint.from_text(rt, "0o7").?, "7");
    try expect_digits(rt, bigint.from_text(rt, "0O7").?, "7");
    try expect_digits(rt, bigint.from_text(rt, "0b10").?, "2");
    try expect_digits(rt, bigint.from_text(rt, "0B10").?, "2");
    try expect_digits(rt, bigint.from_text(rt, "007").?, "7");
    try expect_digits(rt, bigint.from_text(rt, "+12").?, "12");
    try expect_digits(rt, bigint.from_text(rt, "-12").?, "-12");
    try testing.expect(bigint.from_text(rt, "-") == null);
    try testing.expect(bigint.from_text(rt, "+") == null);
    try testing.expect(bigint.from_text(rt, "1.5") == null);
    try testing.expect(bigint.from_text(rt, "-x") == null);
    try testing.expect(bigint.from_text(rt, "-0x1") == null);
    try testing.expect(bigint.from_text(rt, "0xg") == null);
    try testing.expect(bigint.__from_text_prefixed(rt, "", 16) == null);
}

test "scratch and __result limits throw a RangeError" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    try testing.expectError(error.Thrown, bigint.allocate_scratch(rt, bigint.limb_count_max * 2 + 17));
    rt.pending_exception = value_module.undefined_value;
    const scratch = try bigint.allocate_scratch(rt, 0);
    try testing.expectEqual(@as(usize, 2), scratch.limbs.len);
    bigint.free_scratch(rt, scratch);

    const limbs = try std.testing.allocator.alloc(std.math.big.Limb, bigint.limb_count_max + 1);
    defer std.testing.allocator.free(limbs);
    @memset(limbs, 1);
    try expect_range_error(rt, bigint.__result(rt, .{ .limbs = limbs, .positive = true }));
}

test "add, subtract, multiply, divide and remainder" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const a = big(rt, "123456789012345678901234567890");
    const b = big(rt, "-987654321");
    try expect_digits(rt, try bigint.add(rt, a, b), "123456789012345678900246913569");
    try expect_digits(rt, try bigint.subtract(rt, a, b), "123456789012345678902222222211");
    try expect_digits(rt, try bigint.multiply(rt, a, b), "-121932631124828532112482853211126352690");
    try expect_digits(rt, try bigint.divide(rt, a, b, true), "-124999998873437499901");
    try expect_digits(rt, try bigint.divide(rt, a, b, false), "574845669");
    try expect_digits(rt, try bigint.divide(rt, big(rt, "-7"), big(rt, "2"), true), "-3");
    try expect_digits(rt, try bigint.divide(rt, big(rt, "-7"), big(rt, "2"), false), "-1");
    try expect_range_error(rt, bigint.divide(rt, a, bigint.from_integer(rt, 0), true));
}

test "exponent covers the special bases and the limits" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const zero = bigint.from_integer(rt, 0);
    const one = bigint.from_integer(rt, 1);
    const minus_one = bigint.from_integer(rt, -1);
    const two = bigint.from_integer(rt, 2);
    const three = bigint.from_integer(rt, 3);
    try expect_range_error(rt, bigint.exponent(rt, two, minus_one));
    try expect_digits(rt, try bigint.exponent(rt, zero, zero), "1");
    try expect_digits(rt, try bigint.exponent(rt, zero, three), "0");
    try expect_digits(rt, try bigint.exponent(rt, one, three), "1");
    try expect_digits(rt, try bigint.exponent(rt, minus_one, two), "1");
    try expect_digits(rt, try bigint.exponent(rt, minus_one, three), "-1");
    try expect_digits(rt, try bigint.exponent(rt, two, big(rt, "100")), "1267650600228229401496703205376");
    try expect_digits(rt, try bigint.exponent(rt, big(rt, "-3"), three), "-27");
    try expect_range_error(rt, bigint.exponent(rt, two, big(rt, "4294967296")));
    try expect_range_error(rt, bigint.exponent(rt, two, big(rt, "2000000000")));
}

test "bitwise operations use two's complement" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const twelve = bigint.from_integer(rt, 12);
    const minus_six = bigint.from_integer(rt, -6);
    try expect_digits(rt, try bigint.bitwise(rt, twelve, minus_six, .@"and"), "8");
    try expect_digits(rt, try bigint.bitwise(rt, twelve, minus_six, .@"or"), "-2");
    try expect_digits(rt, try bigint.bitwise(rt, twelve, minus_six, .xor), "-10");
    try expect_digits(rt, try bigint.bitwise_not(rt, twelve), "-13");
    try expect_digits(rt, try bigint.bitwise_not(rt, minus_six), "5");
}

test "shift in both directions and its limits" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const zero = bigint.from_integer(rt, 0);
    const five = bigint.from_integer(rt, 5);
    const minus_five = bigint.from_integer(rt, -5);
    const two = bigint.from_integer(rt, 2);
    const minus_two = bigint.from_integer(rt, -2);
    try expect_digits(rt, try bigint.shift(rt, five, two, false), "20");
    try expect_digits(rt, try bigint.shift(rt, five, two, true), "1");
    try expect_digits(rt, try bigint.shift(rt, minus_five, bigint.from_integer(rt, 1), true), "-3");
    try expect_digits(rt, try bigint.shift(rt, five, minus_two, false), "1");
    try expect_digits(rt, try bigint.shift(rt, five, minus_two, true), "20");
    try expect_digits(rt, try bigint.shift(rt, five, big(rt, "1000"), true), "0");
    try expect_digits(rt, try bigint.shift(rt, minus_five, big(rt, "1000"), true), "-1");

    const huge = big(rt, "100000000000000000000000");
    try expect_digits(rt, try bigint.shift(rt, zero, huge, false), "0");
    try expect_range_error(rt, bigint.shift(rt, five, huge, false));
    try expect_digits(rt, try bigint.shift(rt, five, huge, true), "0");
    try expect_digits(rt, try bigint.shift(rt, minus_five, huge, true), "-1");
    const too_far = big(rt, "100000000000");
    try expect_digits(rt, try bigint.shift(rt, zero, too_far, false), "0");
    try expect_range_error(rt, bigint.shift(rt, five, too_far, false));
}

test "create_from_const keeps zero positive" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const zero = bigint.create_from_const(rt, .{ .limbs = &.{0}, .positive = false });
    try testing.expect(bigint.const_of(zero).positive);
    _ = string;
}
