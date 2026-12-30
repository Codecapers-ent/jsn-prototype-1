//
// The element types of typed arrays and DataView (ECMA-262 2025 table 71): each type's size and
// the conversion of a Number to its raw bytes and back (NumericToRawBytes, RawBytesToNumeric) with
// either byte order. BigInt64 and BigUint64 store the 64-bit pattern the caller computed with
// BigInt::asIntN / asUintN.
//

const std = @import("std");
const runtime_state = @import("runtime-state.zig");

const assert = std.debug.assert;

//
// One element type, in the order of table 71 with Float16 placed beside Float32.
//
pub const ElementType = enum(u8) {
    int8,
    uint8,
    uint8_clamped,
    int16,
    uint16,
    int32,
    uint32,
    float16,
    float32,
    float64,
    big_int64,
    big_uint64,
};

//
// Returns the element size in bytes of `element_type`.
//
pub fn element_size(element_type: ElementType) u64 {
    switch (element_type) {
        .int8, .uint8, .uint8_clamped => return 1,
        .int16, .uint16, .float16 => return 2,
        .int32, .uint32, .float32 => return 4,
        .float64, .big_int64, .big_uint64 => return 8,
    }
}

//
// Returns whether `element_type` holds BigInts (its content type is BigInt).
//
pub fn is_bigint_type(element_type: ElementType) bool {
    return element_type == .big_int64 or element_type == .big_uint64;
}

//
// Returns the constructor name of `element_type`, such as "Float16Array". The names are labels
// (runtime_state.label): they name a constructor in output, an error message or a definition, never
// a global that runtime code looks up, so printing a typed array keeps no built-in area
// (docs/tree-shaking.md).
//
pub fn constructor_name(element_type: ElementType) []const u8 {
    switch (element_type) {
        .int8 => return runtime_state.label("Int8Array"),
        .uint8 => return runtime_state.label("Uint8Array"),
        .uint8_clamped => return runtime_state.label("Uint8ClampedArray"),
        .int16 => return runtime_state.label("Int16Array"),
        .uint16 => return runtime_state.label("Uint16Array"),
        .int32 => return runtime_state.label("Int32Array"),
        .uint32 => return runtime_state.label("Uint32Array"),
        .float16 => return runtime_state.label("Float16Array"),
        .float32 => return runtime_state.label("Float32Array"),
        .float64 => return runtime_state.label("Float64Array"),
        .big_int64 => return runtime_state.label("BigInt64Array"),
        .big_uint64 => return runtime_state.label("BigUint64Array"),
    }
}

//
// Returns ToIntN's bit pattern of `number` modulo 2^64: NaN and infinities give 0, other values
// are truncated toward zero and reduced modulo 2^64 (callers keep the low bits they need).
//
pub fn modular_integer(number: f64) u64 {
    if (!std.math.isFinite(number)) {
        return 0;
    }
    const truncated = @trunc(number);
    const reduced = @rem(truncated, 18446744073709551616.0);
    if (reduced < 0) {
        const magnitude: u64 = @intFromFloat(-reduced);
        return 0 -% magnitude;
    }
    return @intFromFloat(reduced);
}

//
// Returns ToUint8Clamp(number): NaN and values at or below 0 give 0, values at or above 255 give
// 255, others round to the nearest integer with ties to even.
//
pub fn uint8_clamp(number: f64) u8 {
    if (std.math.isNan(number) or number <= 0) {
        return 0;
    }
    if (number >= 255) {
        return 255;
    }
    const floor = @floor(number);
    const half = floor + 0.5;
    var result = floor;
    if (half < number) {
        result = floor + 1;
    } else if (half == number and @mod(floor, 2) != 0) {
        result = floor + 1;
    }
    return @intFromFloat(result);
}

//
// Returns the bits of `number` stored as `element_type` (a Number type), in the low bytes of the
// result: integer types wrap modulo 2^bits, Uint8Clamped clamps, float types round to nearest even.
//
pub fn number_to_bits(element_type: ElementType, number: f64) u64 {
    assert(!is_bigint_type(element_type));
    switch (element_type) {
        .int8, .uint8 => return modular_integer(number) & 0xFF,
        .uint8_clamped => return uint8_clamp(number),
        .int16, .uint16 => return modular_integer(number) & 0xFFFF,
        .int32, .uint32 => return modular_integer(number) & 0xFFFF_FFFF,
        .float16 => {
            const half: f16 = @floatCast(number);
            return @as(u16, @bitCast(half));
        },
        .float32 => {
            const single: f32 = @floatCast(number);
            return @as(u32, @bitCast(single));
        },
        .float64 => return @bitCast(number),
        .big_int64, .big_uint64 => unreachable,
    }
}

//
// Returns the Number that the low bytes `bits` of `element_type` (a Number type) hold.
//
pub fn bits_to_number(element_type: ElementType, bits: u64) f64 {
    assert(!is_bigint_type(element_type));
    switch (element_type) {
        .int8 => return @floatFromInt(@as(i8, @bitCast(@as(u8, @truncate(bits))))),
        .uint8, .uint8_clamped => return @floatFromInt(@as(u8, @truncate(bits))),
        .int16 => return @floatFromInt(@as(i16, @bitCast(@as(u16, @truncate(bits))))),
        .uint16 => return @floatFromInt(@as(u16, @truncate(bits))),
        .int32 => return @floatFromInt(@as(i32, @bitCast(@as(u32, @truncate(bits))))),
        .uint32 => return @floatFromInt(@as(u32, @truncate(bits))),
        .float16 => {
            const half: f16 = @bitCast(@as(u16, @truncate(bits)));
            return @floatCast(half);
        },
        .float32 => {
            const single: f32 = @bitCast(@as(u32, @truncate(bits)));
            return @floatCast(single);
        },
        .float64 => return @bitCast(bits),
        .big_int64, .big_uint64 => unreachable,
    }
}

//
// Writes the low `element_size(element_type)` bytes of `bits` to `bytes`, little-endian when
// `little_endian`, else big-endian.
//
pub fn store_bits(element_type: ElementType, bytes: []u8, bits: u64, little_endian: bool) void {
    const size = element_size(element_type);
    assert(bytes.len >= size);
    var index: u64 = 0;
    while (index < size) : (index += 1) {
        const byte: u8 = @truncate(bits >> @intCast(8 * index));
        if (little_endian) {
            bytes[index] = byte;
        } else {
            bytes[size - 1 - index] = byte;
        }
    }
}

//
// Returns the `element_size(element_type)` bytes at `bytes` read as an unsigned integer in the
// given byte order.
//
pub fn load_bits(element_type: ElementType, bytes: []const u8, little_endian: bool) u64 {
    const size = element_size(element_type);
    assert(bytes.len >= size);
    var bits: u64 = 0;
    var index: u64 = 0;
    while (index < size) : (index += 1) {
        var byte: u64 = bytes[index];
        if (!little_endian) {
            byte = bytes[size - 1 - index];
        }
        bits |= byte << @intCast(8 * index);
    }
    return bits;
}

//
// Returns the 64-bit BigInt64 value that the 64 `bits` hold, sign-extended.
//
pub fn bits_to_int64(bits: u64) i64 {
    return @bitCast(bits);
}

test {
    _ = @import("typed-array-elements.test.zig");
}
