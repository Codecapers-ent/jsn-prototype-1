//
// The parts of node's lib/internal/webidl.js (v26.15.0) that jsn's built-in modules call:
// codedTypeError, makeException, type, toString, converters.DOMString,
// sequenceElementContext, createSequenceConverter and createInterfaceConverter, each
// translated from node's JavaScript in its order and with its messages. undici keeps its own webidl, which
// node-webidl.zig translates; this file is node's.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const function = @import("../function.zig");
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;

//
// The ConversionOptions node's converters take: the prefix and context of the message and
// the error code, each optional, as `options.prefix`, `options.context` and `options.code`
// read them. A null field is one the options leave out.
//
pub const ConversionOptions = struct {
    //
    // options.prefix, put before the message with ": " when given.
    //
    prefix: ?[]const u8 = null,

    //
    // options.context, the name of what was converted, "Value" when left out.
    //
    context: ?[]const u8 = null,

    //
    // options.code, the error's code, ERR_INVALID_ARG_TYPE when left out.
    //
    code: ?[]const u8 = null,

    //
    // options.enforceRange, [EnforceRange] for an integer conversion.
    //
    enforce_range: bool = false,

    //
    // options.clamp, [Clamp] for an integer conversion.
    //
    clamp: bool = false,
};

//
// codedTypeError(message, code): a TypeError with `message` and an own `code` property
// set with setOwnProperty, writable, enumerable and configurable.
//
pub fn coded_type_error(rt: *Runtime, message: Value, code: []const u8) Thrown!Value {
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    const made = try @import("../function.zig").construct(rt, type_error, &.{message}, type_error);
    object.define_property_with_attributes(rt, made, define.key_of(rt, "code"), node_shared.text_value(rt, code), attribute.default_data);
    return made;
}

//
// makeException(message, options): the coded TypeError a converter throws, its message
// `${prefix}${context}${message}`, where prefix is options.prefix and ": " when given and
// context is options.context, or "Value", and a space, or nothing when context is empty.
//
pub fn make_exception(rt: *Runtime, message: []const u8, options: ConversionOptions) Thrown!Value {
    var text: errors.MessageText = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    if (options.prefix) |prefix| {
        if (prefix.len > 0) {
            errors.append_text(rt, &text, prefix);
            errors.append_text(rt, &text, ": ");
        }
    }
    const context = options.context orelse "Value";
    if (context.len > 0) {
        errors.append_text(rt, &text, context);
        errors.append_text(rt, &text, " ");
    }
    errors.append_text(rt, &text, message);
    const joined = string.string_from_latin1(rt, text.items);
    const code = if (options.code) |given| (if (given.len > 0) given else "ERR_INVALID_ARG_TYPE") else "ERR_INVALID_ARG_TYPE";
    return coded_type_error(rt, joined, code);
}

//
// toString(V, options): throws makeException for a Symbol, as ECMA-262's ToString does,
// and otherwise String(V), which for every other value is ToString(V).
//
pub fn to_string(rt: *Runtime, value: Value, options: ConversionOptions) Thrown!Value {
    if (value_module.is_symbol(value)) {
        const made = try make_exception(rt, "is a Symbol and cannot be converted to a string.", options);
        return runtime_state.throw_value(rt, made);
    }
    return conversions.to_string(rt, value);
}

//
// toNumber(V, options): makeException for a BigInt or a Symbol, otherwise +V.
//
pub fn to_number(rt: *Runtime, value: Value, options: ConversionOptions) Thrown!f64 {
    if (value_module.is_bigint(value)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "is a BigInt and cannot be converted to a number.", options));
    }
    if (value_module.is_symbol(value)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "is a Symbol and cannot be converted to a number.", options));
    }
    return conversions.to_number(rt, value);
}

//
// integerPart(n): MathTrunc(n), +0 rather than -0.
//
pub fn integer_part(n: f64) f64 {
    const integer = @trunc(n);
    return if (integer == 0) 0 else integer;
}

//
// evenRound(x): the nearest integer, the even one on ties, +0 rather than -0.
//
pub fn even_round(x: f64) f64 {
    const i = integer_part(x);
    const remainder = @abs(@rem(x, 1));
    const sign: f64 = if (x > 0) 1 else if (x < 0) -1 else 0;
    if (remainder == 0.5) {
        return if (@rem(i, 2) == 0) i else i + sign;
    }
    const r = if (remainder < 0.5) i else i + sign;
    return if (r == 0) 0 else r;
}

//
// pow2(exponent): 2 to the power of exponent.
//
pub fn pow2(exponent: u7) f64 {
    return std.math.pow(f64, 2, @floatFromInt(exponent));
}

//
// modulo(x, y): mathematical modulo for a positive y, +0 rather than -0.
//
pub fn modulo(x: f64, y: f64) f64 {
    const r = @rem(x, y);
    if (r == 0) {
        return 0;
    }
    return if (r > 0) r else r + y;
}

//
// The 64-bit wrap of convertToInt: BigInt(x) modulo 2^64, less 2^64 when signed and at or
// above 2^63, then Number() of it, which rounds to the nearest value with an even
// significand. x is a finite integer, so it is its significand shifted left by its exponent,
// and the bits at or above 2^64 drop out.
//
pub fn wrap_64(x: f64, signed: bool) f64 {
    const magnitude = @abs(x);
    const bits: u64 = @bitCast(magnitude);
    const exponent_bits: i32 = @intCast((bits >> 52) & 0x7ff);
    var significand: u128 = bits & ((@as(u64, 1) << 52) - 1);
    if (exponent_bits != 0) {
        significand |= @as(u128, 1) << 52;
    }
    const shift = exponent_bits - 1075;
    var low: u64 = 0;
    if (shift >= 64) {
        low = 0;
    } else if (shift >= 0) {
        low = @truncate(significand << @intCast(shift));
    } else if (shift > -128) {
        low = @truncate(significand >> @intCast(-shift));
    }
    if (x < 0) {
        low = 0 -% low;
    }
    if (signed and low >= (@as(u64, 1) << 63)) {
        const as_signed: i64 = @bitCast(low);
        return @floatFromInt(as_signed);
    }
    return @floatFromInt(low);
}

//
// convertToInt(V, bitLength, signedness, options): Web IDL's ConvertToInt as node writes it,
// with the in-range Number shortcut, [EnforceRange], [Clamp] and the wrap into the range.
//
pub fn convert_to_int(rt: *Runtime, value: Value, bit_length: u7, signed: bool, options: ConversionOptions) Thrown!f64 {
    var upper: f64 = 0;
    var lower: f64 = 0;
    if (bit_length == 64) {
        upper = 9007199254740991;
        lower = if (signed) -9007199254740991 else 0;
    } else if (!signed) {
        lower = 0;
        upper = pow2(bit_length) - 1;
    } else {
        lower = -pow2(bit_length - 1);
        upper = pow2(bit_length - 1) - 1;
    }
    var x: f64 = 0;
    if (value_module.is_number(value)) {
        const v = value_module.to_number_unchecked(value);
        if (v >= lower and v <= upper) {
            const integer = @trunc(v);
            if (integer == v) {
                return if (v == 0) 0 else v;
            }
            if (options.clamp) {
                return even_round(v);
            }
            return if (integer == 0) 0 else integer;
        }
        if (options.enforce_range) {
            if (!std.math.isFinite(v)) {
                return runtime_state.throw_value(rt, try make_exception(rt, "is not a finite number.", options));
            }
            const integer = integer_part(v);
            if (integer < lower or integer > upper) {
                return throw_out_of_range(rt, lower, upper, options);
            }
            return integer;
        }
        if (options.clamp and !std.math.isNan(v)) {
            if (v <= lower) {
                return if (lower == 0) 0 else lower;
            }
            if (v >= upper) {
                return if (upper == 0) 0 else upper;
            }
        }
        x = v;
    } else {
        x = try to_number(rt, value, options);
    }
    if (x == 0) {
        x = 0;
    }
    if (options.enforce_range) {
        if (!std.math.isFinite(x)) {
            return runtime_state.throw_value(rt, try make_exception(rt, "is not a finite number.", options));
        }
        x = integer_part(x);
        if (x < lower or x > upper) {
            return throw_out_of_range(rt, lower, upper, options);
        }
        return x;
    }
    if (options.clamp and !std.math.isNan(x)) {
        x = @min(@max(x, lower), upper);
        return even_round(x);
    }
    if (!std.math.isFinite(x) or x == 0) {
        return 0;
    }
    x = integer_part(x);
    if (x >= lower and x <= upper) {
        return x;
    }
    if (bit_length == 64) {
        return wrap_64(x, signed);
    }
    const two_to_the_bit_length = pow2(bit_length);
    x = modulo(x, two_to_the_bit_length);
    if (signed and x >= pow2(bit_length - 1)) {
        return x - two_to_the_bit_length;
    }
    return x;
}

//
// The ERR_OUT_OF_RANGE makeException of [EnforceRange]: `is outside the expected range of
// ${lowerBound} to ${upperBound}.`.
//
pub fn throw_out_of_range(rt: *Runtime, lower: f64, upper: f64, options: ConversionOptions) Thrown {
    var buffer: [96]u8 = undefined;
    const message = std.fmt.bufPrint(&buffer, "is outside the expected range of {d} to {d}.", .{ lower, upper }) catch unreachable;
    var coded = options;
    coded.code = "ERR_OUT_OF_RANGE";
    return runtime_state.throw_value(rt, try make_exception(rt, message, coded));
}

//
// converters['unsigned long'], createIntegerConverter(32).
//
pub fn unsigned_long(rt: *Runtime, value: Value, options: ConversionOptions) Thrown!f64 {
    return convert_to_int(rt, value, 32, false, options);
}

//
// converters.DOMString(V, options): toString(V, options), since the core converter has no
// [LegacyNullToEmptyString].
//
pub fn dom_string(rt: *Runtime, value: Value, options: ConversionOptions) Thrown!Value {
    return to_string(rt, value, options);
}

//
// type(V) == 'Object': whether V is an object, functions included, as ECMA-262 6.1 names it.
//
pub fn is_object_type(value: Value) bool {
    return value_module.is_object(value);
}

//
// sequenceElementContext(index, options): `${options.context ?? 'Value'}[${index}]`, written
// into `buffer`.
//
pub fn sequence_element_context(buffer: []u8, index: usize, options: ConversionOptions) []const u8 {
    return std.fmt.bufPrint(buffer, "{s}[{d}]", .{ options.context orelse "Value", index }) catch unreachable;
}

//
// The function createSequenceConverter(converter) returns, called on V: requires an object
// with a callable Symbol.iterator, steps the iterator it returns with its next method,
// requiring an object for each result, and converts each value with `convert` under the
// options with the element's context, as makeOptions and sequenceElementContext give it.
// `context` is passed to `convert` untouched, as the converter's closure.
//
pub fn sequence(
    rt: *Runtime,
    value: Value,
    options: ConversionOptions,
    context: anytype,
    comptime convert: fn (*Runtime, @TypeOf(context), Value, ConversionOptions) Thrown!Value,
) Thrown!Value {
    if (!is_object_type(value)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
    }
    const method = try object.get_property(rt, value, runtime_state.well_known_symbol(rt, .iterator));
    if (!node_shared.is_function_value(rt, method)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
    }
    const iterator = try function.call(rt, method, value, &.{});
    if (!is_object_type(iterator)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
    }
    const next_method = try node_shared.property(rt, iterator, "next");
    if (!node_shared.is_function_value(rt, next_method)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
    }
    const result = node_shared.make_array(rt);
    var index: usize = 0;
    while (true) : (index += 1) {
        const next = try function.call(rt, next_method, iterator, &.{});
        if (!is_object_type(next)) {
            return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
        }
        if (conversions.to_boolean(try node_shared.property(rt, next, "done"))) {
            break;
        }
        var buffer: [128]u8 = undefined;
        const element_options: ConversionOptions = .{
            .prefix = options.prefix,
            .context = sequence_element_context(&buffer, index, options),
            .code = options.code,
        };
        const converted = try convert(rt, context, try node_shared.property(rt, next, "value"), element_options);
        _ = try node_shared.array_push(rt, result, converted);
    }
    return result;
}

//
// The converter createInterfaceConverter(name, brandCheck) returns: V when `implements`,
// the brand check's answer, is true, and otherwise makeException(`is not of type ${name}.`).
//
pub fn interface(rt: *Runtime, value: Value, implements: bool, name: []const u8, options: ConversionOptions) Thrown!Value {
    if (implements) {
        return value;
    }
    var buffer: [128]u8 = undefined;
    const message = std.fmt.bufPrint(&buffer, "is not of type {s}.", .{name}) catch unreachable;
    return runtime_state.throw_value(rt, try make_exception(rt, message, options));
}

test {
    _ = @import("node-internal-webidl.test.zig");
}
