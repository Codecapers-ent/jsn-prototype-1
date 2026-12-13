//
// Tests value.zig.
//

const std = @import("std");
const value = @import("value.zig");

const testing = std.testing;

test "is_number accepts every f64 below the first tag and rejects tagged values" {
    try testing.expect(value.is_number(value.from_number(0)));
    try testing.expect(value.is_number(value.from_number(-1.5)));
    try testing.expect(value.is_number(value.from_number(std.math.inf(f64))));
    try testing.expect(value.is_number(value.from_number(-std.math.inf(f64))));
    try testing.expect(value.is_number(value.canonical_nan));
    try testing.expect(!value.is_number(value.undefined_value));
    try testing.expect(!value.is_number(value.first_tagged));
    try testing.expect(value.is_number(value.first_tagged - 1));
}

test "from_number canonicalizes every NaN and keeps the sign of zero" {
    try testing.expectEqual(value.canonical_nan, value.from_number(std.math.nan(f64)));
    const negative_nan: f64 = @bitCast(@as(u64, 0xFFF8_0000_0000_0001));
    try testing.expectEqual(value.canonical_nan, value.from_number(negative_nan));
    try testing.expectEqual(@as(u64, 0x8000_0000_0000_0000), value.from_number(-0.0));
    try testing.expectEqual(@as(u64, 0), value.from_number(0.0));
}

test "to_number_unchecked reverses from_number" {
    try testing.expectEqual(@as(f64, 42.25), value.to_number_unchecked(value.from_number(42.25)));
    try testing.expectEqual(@as(f64, -7), value.to_number_unchecked(value.from_number(-7)));
    try testing.expect(std.math.isNan(value.to_number_unchecked(value.canonical_nan)));
}

test "tag_of returns the tag of special and heap values" {
    try testing.expectEqual(value.tag_special, value.tag_of(value.undefined_value));
    try testing.expectEqual(value.tag_special, value.tag_of(value.exception_value));
    try testing.expectEqual(value.tag_string, value.tag_of(value.from_pointer(value.tag_string, 0x1000)));
    try testing.expectEqual(value.tag_object, value.tag_of(value.from_pointer(value.tag_object, 0x1000)));
}

test "the kind predicates match only their own tag" {
    const string = value.from_pointer(value.tag_string, 0x10);
    const symbol = value.from_pointer(value.tag_symbol, 0x10);
    const bigint = value.from_pointer(value.tag_bigint, 0x10);
    const object = value.from_pointer(value.tag_object, 0x10);
    try testing.expect(value.is_string(string));
    try testing.expect(!value.is_string(symbol));
    try testing.expect(value.is_symbol(symbol));
    try testing.expect(!value.is_symbol(bigint));
    try testing.expect(value.is_bigint(bigint));
    try testing.expect(!value.is_bigint(object));
    try testing.expect(value.is_object(object));
    try testing.expect(!value.is_object(string));
    try testing.expect(!value.is_object(value.from_number(1)));
}

test "is_nullish and is_boolean match exactly their two values" {
    try testing.expect(value.is_nullish(value.undefined_value));
    try testing.expect(value.is_nullish(value.null_value));
    try testing.expect(!value.is_nullish(value.false_value));
    try testing.expect(!value.is_nullish(value.from_number(0)));
    try testing.expect(value.is_boolean(value.true_value));
    try testing.expect(value.is_boolean(value.false_value));
    try testing.expect(!value.is_boolean(value.null_value));
    try testing.expect(!value.is_boolean(value.empty_value));
}

test "is_heap_value is true for the four pointer tags only" {
    try testing.expect(!value.is_heap_value(value.from_number(3)));
    try testing.expect(!value.is_heap_value(value.undefined_value));
    try testing.expect(!value.is_heap_value(value.exception_value));
    try testing.expect(value.is_heap_value(value.from_pointer(value.tag_string, 8)));
    try testing.expect(value.is_heap_value(value.from_pointer(value.tag_symbol, 8)));
    try testing.expect(value.is_heap_value(value.from_pointer(value.tag_bigint, 8)));
    try testing.expect(value.is_heap_value(value.from_pointer(value.tag_object, 8)));
    try testing.expect(!value.is_heap_value(0xFFFF_0000_0000_0008));
}

test "from_boolean boxes both booleans" {
    try testing.expectEqual(value.true_value, value.from_boolean(true));
    try testing.expectEqual(value.false_value, value.from_boolean(false));
}

test "from_pointer and pointer_of round-trip a 48-bit address" {
    const address: u64 = 0x0000_7FFF_1234_5678;
    const boxed = value.from_pointer(value.tag_bigint, address);
    try testing.expectEqual(@as(u64, 0xFFFD_7FFF_1234_5678), boxed);
    try testing.expectEqual(address, value.pointer_of(boxed));
}
