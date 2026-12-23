//
// Implements the operators of ECMA-262 section 13 on values: the arithmetic, shift and bitwise
// operators for numbers and BigInts (ApplyStringOrNumericBinaryOperator), unary minus and
// bitwise not, ++ and --, typeof, the equality operators (IsLooselyEqual, IsStrictlyEqual), the
// relational operators (IsLessThan), instanceof (InstanceofOperator, OrdinaryHasInstance) and
// `in`. The runtime ABI exports in abi-operators.zig call these.
//

const std = @import("std");
const bigint = @import("bigint.zig");
const conversions = @import("conversions.zig");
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
// The numeric binary operators, which work on two numbers or two BigInts.
//
pub const NumericOperator = enum {
    subtract,
    multiply,
    divide,
    remainder,
    exponent,
    shift_left,
    shift_right,
    shift_right_unsigned,
    bitwise_and,
    bitwise_or,
    bitwise_xor,
};

//
// Returns the typeof string of a value: "undefined", "object", "boolean", "number", "string",
// "symbol", "bigint" or "function".
//
pub fn type_of(rt: *Runtime, value: Value) Value {
    var name: runtime_state.Name = .object;
    if (value_module.is_number(value)) {
        name = .number;
    } else if (value_module.is_string(value)) {
        name = .string;
    } else if (value_module.is_symbol(value)) {
        name = .symbol;
    } else if (value_module.is_bigint(value)) {
        name = .bigint;
    } else if (value_module.is_object(value)) {
        if (object.is_callable(value)) {
            name = .function;
        }
    } else if (value_module.is_boolean(value)) {
        name = .boolean;
    } else if (value == value_module.undefined_value) {
        name = .@"undefined";
    }
    return runtime_state.name_value(rt, name);
}

//
// The + operator: string concatenation when either primitive is a string, else numeric
// addition.
//
pub fn add(rt: *Runtime, left: Value, right: Value) Thrown!Value {
    if (value_module.is_number(left) and value_module.is_number(right)) {
        const sum = value_module.to_number_unchecked(left) + value_module.to_number_unchecked(right);
        return value_module.from_number(sum);
    }
    const left_primitive = try conversions.to_primitive(rt, left, .default);
    const right_primitive = try conversions.to_primitive(rt, right, .default);
    if (value_module.is_string(left_primitive) or value_module.is_string(right_primitive)) {
        const left_string = try conversions.to_string(rt, left_primitive);
        const right_string = try conversions.to_string(rt, right_primitive);
        return string.concat(rt, left_string, right_string);
    }
    const left_numeric = try conversions.to_numeric(rt, left_primitive);
    const right_numeric = try conversions.to_numeric(rt, right_primitive);
    if (value_module.is_bigint(left_numeric) != value_module.is_bigint(right_numeric)) {
        return throw_mixed_bigint(rt);
    }
    if (value_module.is_bigint(left_numeric)) {
        return bigint.add(rt, left_numeric, right_numeric);
    }
    const sum = value_module.to_number_unchecked(left_numeric) + value_module.to_number_unchecked(right_numeric);
    return value_module.from_number(sum);
}

//
// Throws V8's TypeError for an operator applied to a BigInt and a number.
//
pub fn throw_mixed_bigint(rt: *Runtime) Thrown {
    return errors.throw_type_error(rt, "Cannot mix BigInt and other types, use explicit conversions");
}

//
// A numeric binary operator: ToNumeric of both operands, then the number or BigInt operation.
//
pub fn numeric(rt: *Runtime, operator: NumericOperator, left: Value, right: Value) Thrown!Value {
    if (value_module.is_number(left) and value_module.is_number(right)) {
        const result = number_operation(
            operator,
            value_module.to_number_unchecked(left),
            value_module.to_number_unchecked(right),
        );
        return value_module.from_number(result);
    }
    const left_numeric = try conversions.to_numeric(rt, left);
    const right_numeric = try conversions.to_numeric(rt, right);
    if (value_module.is_bigint(left_numeric) != value_module.is_bigint(right_numeric)) {
        return throw_mixed_bigint(rt);
    }
    if (value_module.is_bigint(left_numeric)) {
        return bigint_operation(rt, operator, left_numeric, right_numeric);
    }
    const result = number_operation(
        operator,
        value_module.to_number_unchecked(left_numeric),
        value_module.to_number_unchecked(right_numeric),
    );
    return value_module.from_number(result);
}

//
// The Number:: operation of a numeric operator.
//
pub fn number_operation(operator: NumericOperator, left: f64, right: f64) f64 {
    switch (operator) {
        .subtract => {
            return left - right;
        },
        .multiply => {
            return left * right;
        },
        .divide => {
            return left / right;
        },
        .remainder => {
            return number_remainder(left, right);
        },
        .exponent => {
            return number_exponent(left, right);
        },
        .shift_left => {
            const shift = conversions.number_to_uint32(right) & 31;
            const shifted = conversions.number_to_uint32(left) << @intCast(shift);
            return @floatFromInt(@as(i32, @bitCast(shifted)));
        },
        .shift_right => {
            const shift = conversions.number_to_uint32(right) & 31;
            return @floatFromInt(conversions.number_to_int32(left) >> @intCast(shift));
        },
        .shift_right_unsigned => {
            const shift = conversions.number_to_uint32(right) & 31;
            return @floatFromInt(conversions.number_to_uint32(left) >> @intCast(shift));
        },
        .bitwise_and => {
            return @floatFromInt(conversions.number_to_int32(left) & conversions.number_to_int32(right));
        },
        .bitwise_or => {
            return @floatFromInt(conversions.number_to_int32(left) | conversions.number_to_int32(right));
        },
        .bitwise_xor => {
            return @floatFromInt(conversions.number_to_int32(left) ^ conversions.number_to_int32(right));
        },
    }
}

//
// Number::remainder: the remainder with the sign of the dividend, as C's fmod gives it.
//
pub fn number_remainder(left: f64, right: f64) f64 {
    if (std.math.isNan(left) or std.math.isNan(right)) {
        return std.math.nan(f64);
    }
    if (std.math.isInf(left) or right == 0) {
        return std.math.nan(f64);
    }
    if (std.math.isInf(right)) {
        return left;
    }
    if (left == 0) {
        return left;
    }
    return @rem(left, right);
}

//
// Number::exponentiate, which differs from C's pow for a NaN exponent and for a base of +1 or
// -1 with an infinite exponent (both NaN).
//
pub fn number_exponent(base: f64, power: f64) f64 {
    if (std.math.isNan(power)) {
        return std.math.nan(f64);
    }
    if (power == 0) {
        return 1;
    }
    if (std.math.isInf(power) and @abs(base) == 1) {
        return std.math.nan(f64);
    }
    return std.math.pow(f64, base, power);
}

//
// The BigInt:: operation of a numeric operator.
//
pub fn bigint_operation(rt: *Runtime, operator: NumericOperator, left: Value, right: Value) Thrown!Value {
    switch (operator) {
        .subtract => {
            return bigint.subtract(rt, left, right);
        },
        .multiply => {
            return bigint.multiply(rt, left, right);
        },
        .divide => {
            return bigint.divide(rt, left, right, true);
        },
        .remainder => {
            return bigint.divide(rt, left, right, false);
        },
        .exponent => {
            return bigint.exponent(rt, left, right);
        },
        .shift_left => {
            return bigint.shift(rt, left, right, false);
        },
        .shift_right => {
            return bigint.shift(rt, left, right, true);
        },
        .shift_right_unsigned => {
            return errors.throw_type_error(rt, "BigInts have no unsigned right shift, use >> instead");
        },
        .bitwise_and => {
            return bigint.bitwise(rt, left, right, .@"and");
        },
        .bitwise_or => {
            return bigint.bitwise(rt, left, right, .@"or");
        },
        .bitwise_xor => {
            return bigint.bitwise(rt, left, right, .xor);
        },
    }
}

//
// Unary minus.
//
pub fn negate(rt: *Runtime, value: Value) Thrown!Value {
    const operand = try conversions.to_numeric(rt, value);
    if (value_module.is_bigint(operand)) {
        return bigint.negate(rt, operand);
    }
    return value_module.from_number(-value_module.to_number_unchecked(operand));
}

//
// Unary ~.
//
pub fn bitwise_not(rt: *Runtime, value: Value) Thrown!Value {
    const operand = try conversions.to_numeric(rt, value);
    if (value_module.is_bigint(operand)) {
        return bigint.bitwise_not(rt, operand);
    }
    const inverted = ~conversions.number_to_int32(value_module.to_number_unchecked(operand));
    return value_module.from_number(@floatFromInt(inverted));
}

//
// ++ and -- on a value that is already numeric: adds 1 or -1 to a number or a BigInt.
//
pub fn step_numeric(rt: *Runtime, value: Value, delta: i64) Thrown!Value {
    assert(delta == 1 or delta == -1);
    const operand = try conversions.to_numeric(rt, value);
    if (value_module.is_bigint(operand)) {
        return bigint.add(rt, operand, bigint.from_integer(rt, delta));
    }
    const sum = value_module.to_number_unchecked(operand) + @as(f64, @floatFromInt(delta));
    return value_module.from_number(sum);
}

//
// IsStrictlyEqual.
//
pub fn strictly_equal(rt: *Runtime, left: Value, right: Value) bool {
    if (value_module.is_number(left) and value_module.is_number(right)) {
        return value_module.to_number_unchecked(left) == value_module.to_number_unchecked(right);
    }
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

//
// StringToBigInt of a string value: its trimmed text as a BigInt, or null when it is not an
// integer literal.
//
pub fn string_to_bigint(rt: *Runtime, text: Value) ?Value {
    const units = string.units_of(rt, text);
    var start: usize = 0;
    var end: usize = string.units_length(units);
    while (start < end and number_format.is_white_space(string.unit_at(units, start))) {
        start += 1;
    }
    while (end > start and number_format.is_white_space(string.unit_at(units, end - 1))) {
        end -= 1;
    }
    const gpa = runtime_state.system_allocator(rt);
    const ascii = gpa.alloc(u8, end - start) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(ascii);

    for (start..end) |index| {
        const unit = string.unit_at(units, index);
        if (unit >= 0x80) {
            return null;
        }
        ascii[index - start] = @intCast(unit);
    }
    return bigint.from_text(rt, ascii);
}

//
// IsLooselyEqual: the == operator.
//
pub fn loosely_equal(rt: *Runtime, left: Value, right: Value) Thrown!bool {
    var x = left;
    var y = right;
    var rounds: u32 = 0;
    while (rounds < 4) : (rounds += 1) {
        if (__is_same_type(x, y)) {
            return strictly_equal(rt, x, y);
        }
        if (value_module.is_nullish(x) and value_module.is_nullish(y)) {
            return true;
        }
        if (value_module.is_number(x) and value_module.is_string(y)) {
            y = value_module.from_number(number_format.string_to_number(rt, y));
            continue;
        }
        if (value_module.is_string(x) and value_module.is_number(y)) {
            x = value_module.from_number(number_format.string_to_number(rt, x));
            continue;
        }
        if (value_module.is_bigint(x) and value_module.is_string(y)) {
            y = string_to_bigint(rt, y) orelse return false;
            continue;
        }
        if (value_module.is_string(x) and value_module.is_bigint(y)) {
            x = string_to_bigint(rt, x) orelse return false;
            continue;
        }
        if (value_module.is_boolean(x)) {
            x = value_module.from_number(try conversions.to_number(rt, x));
            continue;
        }
        if (value_module.is_boolean(y)) {
            y = value_module.from_number(try conversions.to_number(rt, y));
            continue;
        }
        if (value_module.is_object(y) and __is_primitive_operand(x)) {
            y = try conversions.to_primitive(rt, y, .default);
            continue;
        }
        if (value_module.is_object(x) and __is_primitive_operand(y)) {
            x = try conversions.to_primitive(rt, x, .default);
            continue;
        }
        if (value_module.is_bigint(x) and value_module.is_number(y)) {
            const order = bigint.compare_with_number(x, value_module.to_number_unchecked(y));
            return order != null and order.? == .eq;
        }
        if (value_module.is_number(x) and value_module.is_bigint(y)) {
            const order = bigint.compare_with_number(y, value_module.to_number_unchecked(x));
            return order != null and order.? == .eq;
        }
        return false;
    }
    unreachable;
}

//
// Returns whether two values have the same language type, the first test of IsLooselyEqual.
//
pub fn __is_same_type(left: Value, right: Value) bool {
    if (value_module.is_number(left)) {
        return value_module.is_number(right);
    }
    if (value_module.is_number(right)) {
        return false;
    }
    if (value_module.is_boolean(left)) {
        return value_module.is_boolean(right);
    }
    if (left == value_module.undefined_value or left == value_module.null_value) {
        return left == right;
    }
    return value_module.tag_of(left) == value_module.tag_of(right);
}

//
// Returns whether a value is a string, number, BigInt or symbol, the primitives IsLooselyEqual
// compares an object with after ToPrimitive.
//
pub fn __is_primitive_operand(value: Value) bool {
    if (value_module.is_number(value)) {
        return true;
    }
    return value_module.is_string(value) or value_module.is_bigint(value) or value_module.is_symbol(value);
}

//
// IsLessThan(x, y, LeftFirst): true, false, or null for undefined (a NaN operand). The
// operands are converted to primitives in the order LeftFirst gives.
//
pub fn less_than(rt: *Runtime, left: Value, right: Value, left_first: bool) Thrown!?bool {
    var px: Value = undefined;
    var py: Value = undefined;
    if (left_first) {
        px = try conversions.to_primitive(rt, left, .number);
        py = try conversions.to_primitive(rt, right, .number);
    } else {
        py = try conversions.to_primitive(rt, right, .number);
        px = try conversions.to_primitive(rt, left, .number);
    }
    if (value_module.is_string(px) and value_module.is_string(py)) {
        return string.compare(rt, px, py) == .lt;
    }
    if (value_module.is_bigint(px) and value_module.is_string(py)) {
        const ny = string_to_bigint(rt, py) orelse return null;
        return bigint.compare(px, ny) == .lt;
    }
    if (value_module.is_string(px) and value_module.is_bigint(py)) {
        const nx = string_to_bigint(rt, px) orelse return null;
        return bigint.compare(nx, py) == .lt;
    }
    const nx = try conversions.to_numeric(rt, px);
    const ny = try conversions.to_numeric(rt, py);
    if (value_module.is_number(nx) and value_module.is_number(ny)) {
        const a = value_module.to_number_unchecked(nx);
        const b = value_module.to_number_unchecked(ny);
        if (std.math.isNan(a) or std.math.isNan(b)) {
            return null;
        }
        return a < b;
    }
    if (value_module.is_bigint(nx) and value_module.is_bigint(ny)) {
        return bigint.compare(nx, ny) == .lt;
    }
    if (value_module.is_bigint(nx)) {
        const order = bigint.compare_with_number(nx, value_module.to_number_unchecked(ny)) orelse return null;
        return order == .lt;
    }
    const order = bigint.compare_with_number(ny, value_module.to_number_unchecked(nx)) orelse return null;
    return order == .gt;
}

//
// The relational operators.
//
pub const Relation = enum {
    less,
    less_equal,
    greater,
    greater_equal,
};

//
// Evaluates a relational operator: <, <=, > or >=.
//
pub fn compare(rt: *Runtime, relation: Relation, left: Value, right: Value) Thrown!bool {
    if (value_module.is_number(left) and value_module.is_number(right)) {
        const a = value_module.to_number_unchecked(left);
        const b = value_module.to_number_unchecked(right);
        switch (relation) {
            .less => {
                return a < b;
            },
            .less_equal => {
                return a <= b;
            },
            .greater => {
                return a > b;
            },
            .greater_equal => {
                return a >= b;
            },
        }
    }
    switch (relation) {
        .less => {
            return (try less_than(rt, left, right, true)) orelse false;
        },
        .greater => {
            return (try less_than(rt, right, left, false)) orelse false;
        },
        .less_equal => {
            const result = (try less_than(rt, right, left, false)) orelse return false;
            return !result;
        },
        .greater_equal => {
            const result = (try less_than(rt, left, right, true)) orelse return false;
            return !result;
        },
    }
}

//
// InstanceofOperator: Symbol.hasInstance when the target has one, else OrdinaryHasInstance.
//
pub fn instance_of(rt: *Runtime, value: Value, target: Value) Thrown!bool {
    if (!value_module.is_object(target)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Right-hand side of 'instanceof' is not ");
        if (object.is_callable(target)) {
            errors.append_text(rt, &message, "callable");
        } else {
            errors.append_text(rt, &message, "an object");
        }
        return errors.throw_built(rt, .type_error, &message);
    }
    const key = runtime_state.well_known_symbol(rt, .has_instance);
    const handler = try conversions.get_method(rt, target, key);
    if (handler != value_module.undefined_value) {
        const result = try function.call(rt, handler, target, &.{value});
        return conversions.to_boolean(result);
    }
    if (!object.is_callable(target)) {
        return errors.throw_type_error(rt, "Right-hand side of 'instanceof' is not callable");
    }
    return ordinary_has_instance(rt, target, value);
}

//
// OrdinaryHasInstance: whether the constructor's `prototype` is on the value's prototype chain;
// a bound function asks its target.
//
pub fn ordinary_has_instance(rt: *Runtime, constructor: Value, value: Value) Thrown!bool {
    if (!object.is_callable(constructor)) {
        return false;
    }
    if (object_layout.class_of(constructor) == .bound_function) {
        const bound = object_layout.layout_of(object_layout.BoundFunctionObject, constructor);
        return instance_of(rt, value, bound.target);
    }
    if (!value_module.is_object(value)) {
        return false;
    }
    const prototype = try object.get_named(rt, constructor, .prototype);
    if (!value_module.is_object(prototype)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Function has non-object prototype '");
        errors.append_value(rt, &message, prototype);
        errors.append_text(rt, &message, "' in instanceof check");
        return errors.throw_built(rt, .type_error, &message);
    }
    var current = try object.get_prototype_of(rt, value);
    while (current != value_module.null_value) {
        if (current == prototype) {
            return true;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return false;
}

//
// The `in` operator: HasProperty of the key on an object; a TypeError for any other target.
//
pub fn has_property_operator(rt: *Runtime, key: Value, target: Value) Thrown!bool {
    if (!value_module.is_object(target)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot use 'in' operator to search for '");
        if (value_module.is_symbol(key)) {
            errors.append_value(rt, &message, key);
        } else {
            const text = try conversions.to_string(rt, key);
            errors.append_string(rt, &message, text);
        }
        errors.append_text(rt, &message, "' in ");
        if (value_module.is_string(target)) {
            errors.append_string(rt, &message, target);
        } else {
            errors.append_value(rt, &message, target);
        }
        return errors.throw_built(rt, .type_error, &message);
    }
    const property_key = try conversions.to_property_key(rt, key);
    return object.has_property(rt, target, property_key);
}

test {
    _ = @import("operators.test.zig");
}
