//
// Implements the type conversions of ECMA-262 section 7.1 and the sameness tests of 7.2:
// ToPrimitive (with Symbol.toPrimitive, then valueOf and toString), ToBoolean, ToNumber,
// ToNumeric, ToString, ToObject, ToPropertyKey, ToIntegerOrInfinity, ToInt32, ToUint32,
// ToLength, SameValue and SameValueZero. Operators, property access and built-ins all convert
// through these.
//

const std = @import("std");
const bigint = @import("bigint.zig");
const errors = @import("errors.zig");
const function = @import("function.zig");
const number_format = @import("number-format.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// The hint ToPrimitive passes on.
//
pub const PrimitiveHint = enum {
    default,
    number,
    string,
};

//
// ToPrimitive: returns a primitive as it is and converts an object by its Symbol.toPrimitive
// method, or else by valueOf and toString in the order the hint gives.
//
pub fn to_primitive(rt: *Runtime, input: Value, hint: PrimitiveHint) Thrown!Value {
    if (!value_module.is_object(input)) {
        return input;
    }
    try object.enter_native(rt);
    defer object.leave_native(rt);

    const exotic = try get_method(rt, input, runtime_state.well_known_symbol(rt, .to_primitive));
    if (exotic != value_module.undefined_value) {
        const hint_name: runtime_state.Name = switch (hint) {
            .default => .default,
            .number => .number,
            .string => .string,
        };
        const result = try function.call(rt, exotic, input, &.{runtime_state.name_value(rt, hint_name)});
        if (value_module.is_object(result)) {
            return errors.throw_type_error(rt, "Cannot convert object to primitive value");
        }
        return result;
    }
    var order = [2]runtime_state.Name{ .valueOf, .toString };
    if (hint == .string) {
        order = .{ .toString, .valueOf };
    }
    for (order) |name| {
        const method = try object.get_named(rt, input, name);
        if (object.is_callable(method)) {
            const result = try function.call(rt, method, input, &.{});
            if (!value_module.is_object(result)) {
                return result;
            }
        }
    }
    return errors.throw_type_error(rt, "Cannot convert object to primitive value");
}

//
// GetMethod: the function at a key of a value, undefined when absent, a TypeError when not
// callable.
//
pub fn get_method(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    const method = try get_value_property(rt, target, key);
    if (value_module.is_nullish(method)) {
        return value_module.undefined_value;
    }
    if (!object.is_callable(method)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_value(rt, &message, method);
        errors.append_text(rt, &message, " is not a function");
        return errors.throw_built(rt, .type_error, &message);
    }
    return method;
}

//
// GetV: a property of any value, looked up on its object or its primitive's prototype, with the
// value itself as the receiver. Throws for undefined and null.
//
pub fn get_value_property(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    if (value_module.is_object(target)) {
        return object.get(rt, target, key, target);
    }
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "read");
    }
    if (value_module.is_string(target)) {
        if (key == runtime_state.name_value(rt, .length)) {
            return value_module.from_number(@floatFromInt(string.length_of(target)));
        }
        if (object.index_of_key(key)) |index| {
            if (index < string.length_of(target)) {
                return string.substring(rt, target, index, index + 1);
            }
        }
    }
    const prototype = prototype_of_primitive(rt, target);
    return object.get(rt, prototype, key, target);
}

//
// Returns the prototype of a primitive's wrapper: String.prototype for a string, and so on.
//
//
// The prototypes come from the primitive and Symbol areas without keeping them: a program keeps
// them through jsn_keep_program_lookups in exports.zig unless every module is plain console
// output (linker.zig's program_lookups_symbol), which looks no property up on a primitive, or
// through anything else that keeps those areas, such as a global's name. Where the area is left
// out, the test version of the runtime stops the program, so a run of the tests shows the lookup
// the check missed, and any other build gives Object.prototype, the rest of the chain.
//
pub fn prototype_of_primitive(rt: *Runtime, primitive: Value) Value {
    assert(!value_module.is_object(primitive));
    assert(!value_module.is_nullish(primitive));
    const which: runtime_state.Intrinsic = if (value_module.is_number(primitive))
        .number_prototype
    else if (value_module.is_string(primitive))
        .string_prototype
    else if (value_module.is_symbol(primitive))
        .symbol_prototype
    else if (value_module.is_bigint(primitive))
        .bigint_prototype
    else
        .boolean_prototype;
    const prototype = runtime_state.intrinsic_if_present(rt, which);
    if (value_module.is_object(prototype)) return prototype;
    if (@import("builtins/define.zig").check_left_out) {
        const message = "jsn left out the prototype of a primitive, which the program looked a property up on: tree shaking missed a reference to it.\n";
        _ = @import("platform.zig").write_bytes(&rt.platform, .standard_error, message);
        @import("platform.zig").exit_process(&rt.platform, 70);
    }
    return runtime_state.intrinsic(rt, .object_prototype);
}

//
// ToBoolean.
//
pub fn to_boolean(value: Value) bool {
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        return number != 0 and !std.math.isNan(number);
    }
    if (value_module.is_string(value)) {
        return string.length_of(value) != 0;
    }
    if (value_module.is_bigint(value)) {
        return !bigint.is_zero(value);
    }
    if (value_module.is_object(value)) {
        return true;
    }
    if (value_module.is_symbol(value)) {
        return true;
    }
    return value == value_module.true_value;
}

//
// ToNumber.
//
pub fn to_number(rt: *Runtime, value: Value) Thrown!f64 {
    if (value_module.is_number(value)) {
        return value_module.to_number_unchecked(value);
    }
    return __to_number_slow(rt, value);
}

//
// ToNumber of a value that is not a number.
//
pub fn __to_number_slow(rt: *Runtime, value: Value) Thrown!f64 {
    if (value_module.is_string(value)) {
        return number_format.string_to_number(rt, value);
    }
    if (value_module.is_symbol(value)) {
        return errors.throw_type_error(rt, "Cannot convert a Symbol value to a number");
    }
    if (value_module.is_bigint(value)) {
        return errors.throw_type_error(rt, "Cannot convert a BigInt value to a number");
    }
    if (value_module.is_object(value)) {
        const primitive = try to_primitive(rt, value, .number);
        return to_number(rt, primitive);
    }
    switch (value) {
        value_module.undefined_value => {
            return std.math.nan(f64);
        },
        value_module.null_value, value_module.false_value => {
            return 0;
        },
        value_module.true_value => {
            return 1;
        },
        else => {
            unreachable;
        },
    }
}

//
// ToNumeric: a number or a BigInt.
//
pub fn to_numeric(rt: *Runtime, value: Value) Thrown!Value {
    if (value_module.is_number(value)) {
        return value;
    }
    if (value_module.is_bigint(value)) {
        return value;
    }
    const primitive = try to_primitive(rt, value, .number);
    if (value_module.is_bigint(primitive)) {
        return primitive;
    }
    return value_module.from_number(try to_number(rt, primitive));
}

//
// ToString.
//
pub fn to_string(rt: *Runtime, value: Value) Thrown!Value {
    if (value_module.is_string(value)) {
        return value;
    }
    if (value_module.is_number(value)) {
        return number_format.number_to_string(rt, value_module.to_number_unchecked(value));
    }
    if (value_module.is_symbol(value)) {
        return errors.throw_type_error(rt, "Cannot convert a Symbol value to a string");
    }
    if (value_module.is_bigint(value)) {
        return bigint.to_string(rt, value, 10);
    }
    if (value_module.is_object(value)) {
        const primitive = try to_primitive(rt, value, .string);
        return to_string(rt, primitive);
    }
    switch (value) {
        value_module.undefined_value => {
            return runtime_state.name_value(rt, .@"undefined");
        },
        value_module.null_value => {
            return runtime_state.name_value(rt, .@"null");
        },
        value_module.true_value => {
            return runtime_state.name_value(rt, .@"true");
        },
        value_module.false_value => {
            return runtime_state.name_value(rt, .@"false");
        },
        else => {
            unreachable;
        },
    }
}

//
// ToObject: wraps a primitive, throws a TypeError for undefined and null.
//
pub fn to_object(rt: *Runtime, value: Value) Thrown!Value {
    if (value_module.is_object(value)) {
        return value;
    }
    if (value_module.is_nullish(value)) {
        return errors.throw_type_error(rt, "Cannot convert undefined or null to object");
    }
    return create_wrapper(rt, value);
}

//
// Makes the wrapper object of a primitive: a Boolean, Number, String, Symbol or BigInt object.
// A String object gets its own non-writable `length`.
//
pub fn create_wrapper(rt: *Runtime, primitive: Value) Value {
    var class: object_layout.ObjectClass = .boolean_wrapper;
    if (value_module.is_number(primitive)) {
        class = .number_wrapper;
    } else if (value_module.is_string(primitive)) {
        class = .string_wrapper;
    } else if (value_module.is_symbol(primitive)) {
        class = .symbol_wrapper;
    } else if (value_module.is_bigint(primitive)) {
        class = .bigint_wrapper;
    }
    const prototype = prototype_of_primitive(rt, primitive);
    const wrapper = object.allocate_object(rt, object_layout.WrapperObject, class, prototype);
    wrapper.primitive = primitive;
    const wrapper_value = object_layout.value_of_object(&wrapper.object);
    if (class == .string_wrapper) {
        const length = value_module.from_number(@floatFromInt(string.length_of(primitive)));
        object.define_property_with_attributes(rt, wrapper_value, runtime_state.name_value(rt, .length), length, 0);
    }
    return wrapper_value;
}

//
// ToPropertyKey, normalized: an interned string, a symbol, or a number for an array index.
//
pub fn to_property_key(rt: *Runtime, value: Value) Thrown!Value {
    if (value_module.is_number(value)) {
        return object.key_from_number(rt, value_module.to_number_unchecked(value));
    }
    if (value_module.is_string(value)) {
        return object.key_from_string(rt, value);
    }
    if (value_module.is_symbol(value)) {
        return value;
    }
    const primitive = try to_primitive(rt, value, .string);
    if (value_module.is_symbol(primitive)) {
        return primitive;
    }
    return object.key_from_string(rt, try to_string(rt, primitive));
}

//
// ToIntegerOrInfinity.
//
pub fn to_integer_or_infinity(rt: *Runtime, value: Value) Thrown!f64 {
    const number = try to_number(rt, value);
    return integer_or_infinity(number);
}

//
// ToIntegerOrInfinity of a number: NaN becomes 0 and the rest truncate toward zero.
//
pub fn integer_or_infinity(number: f64) f64 {
    if (std.math.isNan(number)) {
        return 0;
    }
    if (std.math.isInf(number)) {
        return number;
    }
    const truncated = @trunc(number);
    if (truncated == 0) {
        return 0;
    }
    return truncated;
}

//
// ToInt32 of a number: modulo 2^32 into the signed range.
//
pub fn number_to_int32(number: f64) i32 {
    return @bitCast(number_to_uint32(number));
}

//
// ToUint32 of a number: modulo 2^32.
//
pub fn number_to_uint32(number: f64) u32 {
    if (std.math.isNan(number) or std.math.isInf(number)) {
        return 0;
    }
    if (number >= -2147483648.0 and number < 4294967296.0) {
        const truncated: i64 = @intFromFloat(@trunc(number));
        return @truncate(@as(u64, @bitCast(truncated)));
    }
    const truncated = @trunc(number);
    const modulo = @mod(truncated, 4294967296.0);
    const whole: u64 = @intFromFloat(modulo);
    return @truncate(whole);
}

//
// ToInt32.
//
pub fn to_int32(rt: *Runtime, value: Value) Thrown!i32 {
    return number_to_int32(try to_number(rt, value));
}

//
// ToUint32.
//
pub fn to_uint32(rt: *Runtime, value: Value) Thrown!u32 {
    return number_to_uint32(try to_number(rt, value));
}

//
// ToLength: an integer from 0 to 2^53 - 1.
//
pub fn to_length(rt: *Runtime, value: Value) Thrown!f64 {
    const integer = try to_integer_or_infinity(rt, value);
    if (integer <= 0) {
        return 0;
    }
    return @min(integer, 9007199254740991.0);
}

//
// LengthOfArrayLike: ToLength of an object's length.
//
pub fn length_of_array_like(rt: *Runtime, target: Value) Thrown!f64 {
    if (object_layout.is_class(target, .array)) {
        const array_object = object_layout.layout_of(object_layout.ArrayObject, target);
        return @floatFromInt(array_object.length);
    }
    return to_length(rt, try object.get_named(rt, target, .length));
}

//
// SameValue: like === except that NaN equals NaN and +0 differs from -0.
//
pub fn same_value(rt: *Runtime, left: Value, right: Value) bool {
    if (value_module.is_number(left) and value_module.is_number(right)) {
        return left == right;
    }
    return same_value_non_number(rt, left, right);
}

//
// SameValueZero: like SameValue except that +0 equals -0.
//
pub fn same_value_zero(rt: *Runtime, left: Value, right: Value) bool {
    if (value_module.is_number(left) and value_module.is_number(right)) {
        const left_number = value_module.to_number_unchecked(left);
        const right_number = value_module.to_number_unchecked(right);
        if (std.math.isNan(left_number)) {
            return std.math.isNan(right_number);
        }
        return left_number == right_number;
    }
    return same_value_non_number(rt, left, right);
}

//
// SameValueNonNumber: strings and BigInts by content, everything else by identity.
//
pub fn same_value_non_number(rt: *Runtime, left: Value, right: Value) bool {
    if (left == right) {
        return true;
    }
    if (value_module.is_string(left) and value_module.is_string(right)) {
        return string.equals(rt, left, right);
    }
    if (value_module.is_bigint(left) and value_module.is_bigint(right)) {
        return bigint.compare(left, right) == .eq;
    }
    return false;
}

test {
    _ = @import("conversions.test.zig");
}
