const std = @import("std");
const elements = @import("typed-array-elements.zig");

const ElementType = elements.ElementType;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

test "element_size gives table 71 sizes" {
    try expectEqual(@as(u64, 1), elements.element_size(.uint8_clamped));
    try expectEqual(@as(u64, 2), elements.element_size(.float16));
    try expectEqual(@as(u64, 4), elements.element_size(.uint32));
    try expectEqual(@as(u64, 8), elements.element_size(.big_uint64));
}

test "is_bigint_type marks only the 64-bit BigInt types" {
    try expect(elements.is_bigint_type(.big_int64));
    try expect(elements.is_bigint_type(.big_uint64));
    try expect(!elements.is_bigint_type(.float64));
}

test "constructor_name names every type" {
    const expected = [_][]const u8{
        "Int8Array",    "Uint8Array",   "Uint8ClampedArray", "Int16Array",
        "Uint16Array",  "Int32Array",   "Uint32Array",       "Float16Array",
        "Float32Array", "Float64Array", "BigInt64Array",     "BigUint64Array",
    };
    for (expected, 0..) |name, index| {
        const element_type: ElementType = @enumFromInt(index);
        try expectEqualStrings(name, elements.constructor_name(element_type));
    }
}

test "modular_integer truncates and wraps" {
    try expectEqual(@as(u64, 0), elements.modular_integer(std.math.nan(f64)));
    try expectEqual(@as(u64, 0), elements.modular_integer(std.math.inf(f64)));
    try expectEqual(@as(u64, 3), elements.modular_integer(3.9));
    try expectEqual(@as(u64, 0xFFFF_FFFF_FFFF_FFFD), elements.modular_integer(-3.9));
    try expectEqual(@as(u64, 0), elements.modular_integer(18446744073709551616.0));
}

test "uint8_clamp clamps and rounds ties to even" {
    try expectEqual(@as(u8, 0), elements.uint8_clamp(std.math.nan(f64)));
    try expectEqual(@as(u8, 0), elements.uint8_clamp(-5));
    try expectEqual(@as(u8, 255), elements.uint8_clamp(300));
    try expectEqual(@as(u8, 2), elements.uint8_clamp(2.5));
    try expectEqual(@as(u8, 4), elements.uint8_clamp(3.5));
    try expectEqual(@as(u8, 3), elements.uint8_clamp(2.6));
    try expectEqual(@as(u8, 2), elements.uint8_clamp(2.4));
}

test "number_to_bits and bits_to_number round-trip each Number type" {
    try expectEqual(@as(f64, -1), elements.bits_to_number(.int8, elements.number_to_bits(.int8, 255)));
    try expectEqual(@as(f64, 255), elements.bits_to_number(.uint8, elements.number_to_bits(.uint8, -1)));
    try expectEqual(@as(f64, 255), elements.bits_to_number(.uint8_clamped, elements.number_to_bits(.uint8_clamped, 999)));
    try expectEqual(@as(f64, -2), elements.bits_to_number(.int16, elements.number_to_bits(.int16, 65534)));
    try expectEqual(@as(f64, 65535), elements.bits_to_number(.uint16, elements.number_to_bits(.uint16, -1)));
    try expectEqual(@as(f64, -1), elements.bits_to_number(.int32, elements.number_to_bits(.int32, 4294967295)));
    try expectEqual(@as(f64, 4294967295), elements.bits_to_number(.uint32, elements.number_to_bits(.uint32, -1)));
    try expectEqual(@as(f64, 1.099609375), elements.bits_to_number(.float16, elements.number_to_bits(.float16, 1.1)));
    try expectEqual(@as(f64, 65504), elements.bits_to_number(.float16, elements.number_to_bits(.float16, 65504)));
    try expect(std.math.isInf(elements.bits_to_number(.float16, elements.number_to_bits(.float16, 65520))));
    try expectEqual(@as(f64, 1.100000023841858), elements.bits_to_number(.float32, elements.number_to_bits(.float32, 1.1)));
    try expectEqual(@as(f64, 1.1), elements.bits_to_number(.float64, elements.number_to_bits(.float64, 1.1)));
}

test "store_bits and load_bits honour byte order" {
    var bytes = [_]u8{0} ** 8;
    elements.store_bits(.uint32, &bytes, 0x01020304, true);
    try expectEqual([_]u8{ 4, 3, 2, 1, 0, 0, 0, 0 }, bytes);
    try expectEqual(@as(u64, 0x01020304), elements.load_bits(.uint32, &bytes, true));
    elements.store_bits(.uint32, &bytes, 0x01020304, false);
    try expectEqual([_]u8{ 1, 2, 3, 4, 0, 0, 0, 0 }, bytes);
    try expectEqual(@as(u64, 0x01020304), elements.load_bits(.uint32, &bytes, false));
}

test "bits_to_int64 sign-extends" {
    try expectEqual(@as(i64, -1), elements.bits_to_int64(0xFFFF_FFFF_FFFF_FFFF));
}
