//
// Built-in area: bigint-methods. BigInt.asIntN and BigInt.asUintN; primitive.zig keeps the
// constructor, toString(radix) and valueOf, and bigint.zig the arithmetic.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const number_methods = @import("number-methods.zig");
const primitive = @import("primitive.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;

//
// Installs this area's built-ins on the realm.
//
pub fn install(rt: *Runtime) void {
    const constructor = runtime_state.intrinsic(rt, .bigint_constructor);
    assert(value_module.is_object(constructor));
    _ = define.define_method(rt, constructor, "asIntN", as_int_n, 2);
    _ = define.define_method(rt, constructor, "asUintN", as_uint_n, 2);
    const prototype = runtime_state.intrinsic(rt, .bigint_prototype);
    assert(value_module.is_object(prototype));
    _ = define.define_method(rt, prototype, "toLocaleString", bigint_to_locale_string, 0);
}

//
// BigInt.prototype.toLocaleString([locales [, options]]): node's en-US form for every locale, the
// decimal digits grouped in threes with ",". The arguments are ignored (no ECMA-402).
//
pub fn bigint_to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = primitive.this_primitive(call.this, .bigint_wrapper) orelse {
        return primitive.throw_incompatible(rt, "BigInt.prototype.toLocaleString", "BigInt");
    };
    const decimal = string.flat_of(rt, bigint.to_string(rt, value, 10));
    const text = string.latin1_units_of(decimal);
    const negative = text.len > 0 and text[0] == '-';
    const gpa = runtime_state.system_allocator(rt);
    const grouped = number_methods.group_digits(gpa, negative, text[@intFromBool(negative)..], "") catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(grouped);

    return string.string_from_latin1(rt, grouped);
}

//
// BigInt.asIntN(bits, bigint).
//
pub fn as_int_n(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return as_n(rt, call, .signed);
}

//
// BigInt.asUintN(bits, bigint).
//
pub fn as_uint_n(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return as_n(rt, call, .unsigned);
}

//
// Wraps ToBigInt(argument 1) to ToIndex(argument 0) bits, two's complement when signed.
//
pub fn as_n(rt: *Runtime, call: *const NativeCall, signedness: std.builtin.Signedness) Thrown!Value {
    const bits_number = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    if (bits_number < 0 or bits_number > 9007199254740991) {
        return errors.throw_range_error(rt, "Invalid value: not (convertible to) a safe integer");
    }
    const primitive_value = try conversions.to_primitive(rt, argument(call, 1), .number);
    const value = try primitive.to_bigint(rt, primitive_value);
    const bits: u64 = @intFromFloat(bits_number);
    if (bits == 0) {
        return bigint.from_integer(rt, 0);
    }
    const number = bigint.const_of(value);
    if (bits >= number.bitCountTwosCompForSignedness(signedness) and
        (signedness == .signed or number.positive))
    {
        return value;
    }
    if (bits > bigint.limb_count_max * 64) {
        return errors.throw_range_error(rt, "Maximum BigInt size exceeded");
    }
    const gpa = runtime_state.system_allocator(rt);
    var source = number.toManaged(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer source.deinit();
    var result = std.math.big.int.Managed.init(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer result.deinit();
    result.truncate(&source, signedness, @intCast(bits)) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return bigint.create_from_const(rt, result.toConst());
}

test {
    _ = @import("bigint-methods.test.zig");
}
