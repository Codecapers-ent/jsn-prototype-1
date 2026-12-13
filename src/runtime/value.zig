//
// Defines the NaN-boxed JavaScript value every runtime function and compiled function passes: a
// u64 that is either an f64 number or a tag in bits 63..48 with a 48-bit payload. The tags and
// the special payloads are fixed by the runtime ABI, so compiled code tests and builds values
// with plain 64-bit compares and loads.
//

const std = @import("std");

const assert = std.debug.assert;

//
// A NaN-boxed JavaScript value.
//
pub const Value = u64;

//
// The tag of the special values in bits 63..48: undefined, null, booleans, the empty marker and
// the exception marker.
//
pub const tag_special: u64 = 0xFFFA;

//
// The tag of a string, whose payload points at a string cell.
//
pub const tag_string: u64 = 0xFFFB;

//
// The tag of a symbol, whose payload points at a symbol cell.
//
pub const tag_symbol: u64 = 0xFFFC;

//
// The tag of a BigInt, whose payload points at a BigInt cell.
//
pub const tag_bigint: u64 = 0xFFFD;

//
// The tag of an object of any class, whose payload points at its cell.
//
pub const tag_object: u64 = 0xFFFE;

//
// The bits of the payload, the low 48 bits, which hold a pointer on every supported processor.
//
pub const payload_mask: u64 = 0x0000_FFFF_FFFF_FFFF;

//
// The smallest u64 that is not a number: every value below it is an f64, because every NaN is
// stored as canonical_nan and every tagged value starts at the special tag.
//
pub const first_tagged: u64 = tag_special << 48;

//
// The one NaN a value holds, so no NaN bit pattern collides with a tag.
//
pub const canonical_nan: u64 = 0x7FF8_0000_0000_0000;

//
// The value undefined.
//
pub const undefined_value: Value = 0xFFFA_0000_0000_0000;

//
// The value null.
//
pub const null_value: Value = 0xFFFA_0000_0000_0001;

//
// The value false.
//
pub const false_value: Value = 0xFFFA_0000_0000_0002;

//
// The value true.
//
pub const true_value: Value = 0xFFFA_0000_0000_0003;

//
// The empty marker: an uninitialized binding, an array hole or the end of an iteration.
//
pub const empty_value: Value = 0xFFFA_0000_0000_0004;

//
// The exception marker a throwing function returns, with the thrown value pending in the
// runtime.
//
pub const exception_value: Value = 0xFFFA_0000_0000_0005;

comptime {
    assert(undefined_value == tag_special << 48);
    assert(exception_value == (tag_special << 48) | 5);
    assert(canonical_nan < first_tagged);
    assert((tag_object << 48) & payload_mask == 0);
}

//
// Returns the tag in bits 63..48 of a value that is not a number.
//
pub fn tag_of(value: Value) u64 {
    assert(!is_number(value));
    const tag = value >> 48;
    assert(tag >= tag_special);
    return tag;
}

//
// Returns whether a value is a number.
//
pub fn is_number(value: Value) bool {
    return value < first_tagged;
}

//
// Returns whether a value is a string.
//
pub fn is_string(value: Value) bool {
    return value >> 48 == tag_string;
}

//
// Returns whether a value is a symbol.
//
pub fn is_symbol(value: Value) bool {
    return value >> 48 == tag_symbol;
}

//
// Returns whether a value is a BigInt.
//
pub fn is_bigint(value: Value) bool {
    return value >> 48 == tag_bigint;
}

//
// Returns whether a value is an object of any class.
//
pub fn is_object(value: Value) bool {
    return value >> 48 == tag_object;
}

//
// Returns whether a value is undefined or null, the two values that ToObject rejects.
//
pub fn is_nullish(value: Value) bool {
    return value == undefined_value or value == null_value;
}

//
// Returns whether a value is true or false.
//
pub fn is_boolean(value: Value) bool {
    return value == true_value or value == false_value;
}

//
// Returns whether a value holds a pointer to a heap cell: a string, symbol, BigInt or object.
//
pub fn is_heap_value(value: Value) bool {
    const tag = value >> 48;
    if (tag < tag_string) {
        return false;
    }
    return tag <= tag_object;
}

//
// Boxes an f64, turning every NaN into the canonical NaN.
//
pub fn from_number(number: f64) Value {
    if (std.math.isNan(number)) {
        return canonical_nan;
    }
    const bits: u64 = @bitCast(number);
    assert(bits < first_tagged);
    return bits;
}

//
// Unboxes the f64 of a number value.
//
pub fn to_number_unchecked(value: Value) f64 {
    assert(is_number(value));
    return @bitCast(value);
}

//
// Boxes a Zig boolean.
//
pub fn from_boolean(condition: bool) Value {
    if (condition) {
        return true_value;
    }
    return false_value;
}

//
// Boxes a pointer with a tag.
//
pub fn from_pointer(tag: u64, address: u64) Value {
    assert(tag >= tag_string);
    assert(tag <= tag_object);
    assert(address & ~payload_mask == 0);
    assert(address != 0);
    return (tag << 48) | address;
}

//
// Returns the pointer payload of a string, symbol, BigInt or object value.
//
pub fn pointer_of(value: Value) u64 {
    assert(is_heap_value(value));
    const address = value & payload_mask;
    assert(address != 0);
    return address;
}

test {
    _ = @import("value.test.zig");
}
