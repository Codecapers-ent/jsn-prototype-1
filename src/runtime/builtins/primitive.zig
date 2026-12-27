//
// The constructors and prototypes of the primitive types: String (with its iterator), Number
// (with its constants and predicates), Boolean and BigInt. RegExp lives in regexp.zig.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const generator = @import("../generator.zig");
const number_format = @import("../number-format.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const ArrayIteratorObject = object_layout.ArrayIteratorObject;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const WrapperObject = object_layout.WrapperObject;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// Installs String, Number, Boolean and BigInt.
//
pub fn install(rt: *Runtime) void {
    install_string(rt);
    install_number(rt);
    install_boolean(rt);
    install_bigint(rt);
}

//
// Makes a primitive type's prototype: a wrapper object of `class` around `primitive`, as
// ECMA-262 makes String.prototype, Number.prototype and Boolean.prototype.
//
pub fn make_wrapper_prototype(rt: *Runtime, class: object_layout.ObjectClass, primitive: Value) Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const made = object.allocate_object(rt, WrapperObject, class, object_prototype);
    made.primitive = primitive;
    return object_layout.value_of_object(&made.object);
}

//
// Returns the primitive `this` is or wraps when it has the type `class` wraps, else null.
//
pub fn this_primitive(this: Value, class: object_layout.ObjectClass) ?Value {
    if (value_module.is_object(this)) {
        if (object_layout.class_of(this) == class) {
            return object_layout.layout_of(WrapperObject, this).primitive;
        }
        return null;
    }
    const matches = switch (class) {
        .string_wrapper => value_module.is_string(this),
        .number_wrapper => value_module.is_number(this),
        .boolean_wrapper => value_module.is_boolean(this),
        .bigint_wrapper => value_module.is_bigint(this),
        else => false,
    };
    if (matches) {
        return this;
    }
    return null;
}

//
// Throws V8's TypeError for a method called on the wrong type: "X.prototype.m requires that
// 'this' be a T".
//
pub fn throw_incompatible(rt: *Runtime, method: []const u8, type_name: []const u8) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " requires that 'this' be a ");
    errors.append_text(rt, &message, type_name);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Makes a wrapper object for `new String/Number/Boolean` from new.target's prototype.
//
pub fn construct_wrapper(rt: *Runtime, call: *const NativeCall, primitive: Value, default: runtime_state.Intrinsic) Thrown!Value {
    const prototype = try function.prototype_from_constructor_in(rt, call.new_target, .primitive, default);
    const made = conversions.create_wrapper(rt, primitive);
    object_layout.object_of(made).prototype = prototype;
    return made;
}

//
// Installs String and String.prototype.
//
pub fn install_string(rt: *Runtime) void {
    const empty = runtime_state.name_value(rt, .empty);
    const prototype = make_wrapper_prototype(rt, .string_wrapper, empty);
    const length_key = runtime_state.name_value(rt, .length);
    object.define_property_with_attributes(rt, prototype, length_key, value_module.from_number(0), 0);
    define.set_intrinsic(rt, .string_prototype, prototype);
    const constructor = define.create_constructor(rt, string_constructor, "String", 1, prototype, 0);
    define.set_intrinsic(rt, .string_constructor, constructor);
    _ = define.define_method(rt, constructor, "fromCharCode", from_char_code, 1);
    _ = define.define_method(rt, prototype, "toString", string_value_of, 0);
    _ = define.define_method(rt, prototype, "valueOf", string_value_of, 0);
    const writable_configurable = attribute.writable | attribute.configurable;
    _ = define.define_symbol_method(rt, prototype, .iterator, string_iterator, 0, writable_configurable);
    const iterator_prototype = object.create_object(rt, runtime_state.intrinsic(rt, .iterator_prototype));
    define.set_intrinsic(rt, .string_iterator_prototype, iterator_prototype);
    _ = define.define_method(rt, iterator_prototype, "next", string_iterator_next, 0);
    define.define_string_tag(rt, iterator_prototype, "String Iterator");
}

//
// String(value): ToString, a symbol's descriptive string for a plain call; `new String` wraps.
//
pub fn string_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var text = runtime_state.name_value(rt, .empty);
    if (call.arguments.len > 0) {
        const value = call.arguments[0];
        if (call.new_target == undefined_value and value_module.is_symbol(value)) {
            return symbol_builtins.symbol_descriptive_string(rt, value);
        }
        text = try conversions.to_string(rt, value);
    }
    if (call.new_target == undefined_value) {
        return text;
    }
    return construct_wrapper(rt, call, text, .string_prototype);
}

//
// String.fromCharCode(...codeUnits).
//
pub fn from_char_code(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const units = gpa.alloc(u16, call.arguments.len) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(units);

    for (call.arguments, 0..) |value, position| {
        units[position] = @truncate(conversions.number_to_uint32(try conversions.to_number(rt, value)));
    }
    return string.string_from_utf16(rt, units);
}

//
// String.prototype.toString() and valueOf(): the string `this` is or wraps.
//
pub fn string_value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return this_primitive(call.this, .string_wrapper) orelse {
        return throw_incompatible(rt, "String.prototype.valueOf", "String");
    };
}

//
// String.prototype[Symbol.iterator](): an iterator over the string's code points.
//
pub fn string_iterator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (value_module.is_nullish(call.this)) {
        return errors.throw_type_error(rt, "String.prototype[Symbol.iterator] called on null or undefined");
    }
    const text = try conversions.to_string(rt, call.this);
    const prototype = runtime_state.intrinsic(rt, .string_iterator_prototype);
    const made = object.allocate_object(rt, ArrayIteratorObject, .string_iterator, prototype);
    made.iterated = text;
    made.index = 0;
    made.kind = object_layout.iteration_kind.values;
    return object_layout.value_of_object(&made.object);
}

//
// %StringIteratorPrototype%.next(): the next code point as a string (a lone surrogate alone).
//
pub fn string_iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = call.this;
    if (!value_module.is_object(this) or object_layout.class_of(this) != .string_iterator) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Method String Iterator.prototype.next called on incompatible receiver ");
        errors.append_plain_value(rt, &message, this);
        return errors.throw_built(rt, .type_error, &message);
    }
    const layout = object_layout.layout_of(ArrayIteratorObject, this);
    if (layout.iterated == undefined_value) {
        return generator.create_iter_result(rt, undefined_value, true);
    }
    const text = layout.iterated;
    const length = string.length_of(text);
    const start: u32 = @intCast(layout.index);
    if (start >= length) {
        layout.iterated = undefined_value;
        return generator.create_iter_result(rt, undefined_value, true);
    }
    const units = string.units_of(rt, text);
    var end = start + 1;
    const first = string.unit_at(units, start);
    if (first >= 0xD800 and first <= 0xDBFF and end < length) {
        const second = string.unit_at(units, end);
        if (second >= 0xDC00 and second <= 0xDFFF) {
            end += 1;
        }
    }
    layout.index = end;
    return generator.create_iter_result(rt, string.substring(rt, text, start, end), false);
}

//
// Installs Number and Number.prototype.
//
pub fn install_number(rt: *Runtime) void {
    const prototype = make_wrapper_prototype(rt, .number_wrapper, value_module.from_number(0));
    define.set_intrinsic(rt, .number_prototype, prototype);
    const constructor = define.create_constructor(rt, number_constructor, "Number", 1, prototype, 0);
    define.set_intrinsic(rt, .number_constructor, constructor);
    const constants = [_]struct { name: []const u8, value: f64 }{
        .{ .name = "EPSILON", .value = std.math.floatEps(f64) },
        .{ .name = "MAX_SAFE_INTEGER", .value = 9007199254740991 },
        .{ .name = "MAX_VALUE", .value = std.math.floatMax(f64) },
        .{ .name = "MIN_SAFE_INTEGER", .value = -9007199254740991 },
        .{ .name = "MIN_VALUE", .value = std.math.floatTrueMin(f64) },
        .{ .name = "NaN", .value = std.math.nan(f64) },
        .{ .name = "NEGATIVE_INFINITY", .value = -std.math.inf(f64) },
        .{ .name = "POSITIVE_INFINITY", .value = std.math.inf(f64) },
    };
    for (constants) |constant| {
        define.define_value(rt, constructor, constant.name, value_module.from_number(constant.value), 0);
    }
    _ = define.define_method(rt, constructor, "isFinite", number_is_finite, 1);
    _ = define.define_method(rt, constructor, "isInteger", number_is_integer, 1);
    _ = define.define_method(rt, constructor, "isNaN", number_is_nan, 1);
    _ = define.define_method(rt, constructor, "isSafeInteger", number_is_safe_integer, 1);
    _ = define.define_method(rt, prototype, "toString", number_to_string, 1);
    _ = define.define_method(rt, prototype, "valueOf", number_value_of, 0);
}

//
// Number(value): ToNumeric, a BigInt converted to its number; `new Number` wraps.
//
pub fn number_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var number: f64 = 0;
    if (call.arguments.len > 0) {
        const numeric = try conversions.to_numeric(rt, call.arguments[0]);
        if (value_module.is_bigint(numeric)) {
            number = bigint.to_number(numeric);
        } else {
            number = value_module.to_number_unchecked(numeric);
        }
    }
    const value = value_module.from_number(number);
    if (call.new_target == undefined_value) {
        return value;
    }
    return construct_wrapper(rt, call, value, .number_prototype);
}

//
// Returns the number argument 0 is, or null for any other value.
//
pub fn number_argument(call: *const NativeCall) ?f64 {
    const value = argument(call, 0);
    if (!value_module.is_number(value)) {
        return null;
    }
    return value_module.to_number_unchecked(value);
}

//
// Number.isFinite(value).
//
pub fn number_is_finite(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const number = number_argument(call) orelse return value_module.false_value;
    return value_module.from_boolean(std.math.isFinite(number));
}

//
// Number.isInteger(value).
//
pub fn number_is_integer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const number = number_argument(call) orelse return value_module.false_value;
    return value_module.from_boolean(std.math.isFinite(number) and @trunc(number) == number);
}

//
// Number.isNaN(value).
//
pub fn number_is_nan(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const number = number_argument(call) orelse return value_module.false_value;
    return value_module.from_boolean(std.math.isNan(number));
}

//
// Number.isSafeInteger(value).
//
pub fn number_is_safe_integer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const number = number_argument(call) orelse return value_module.false_value;
    const integer = std.math.isFinite(number) and @trunc(number) == number;
    return value_module.from_boolean(integer and @abs(number) <= 9007199254740991);
}

//
// Number.prototype.toString(radix): decimal, or the digits of a radix from 2 to 36.
//
pub fn number_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = this_primitive(call.this, .number_wrapper) orelse {
        return throw_incompatible(rt, "Number.prototype.toString", "Number");
    };
    const number = value_module.to_number_unchecked(value);
    var radix: f64 = 10;
    if (argument(call, 0) != undefined_value) {
        radix = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    }
    if (radix < 2 or radix > 36) {
        return errors.throw_range_error(rt, "toString() radix must be between 2 and 36");
    }
    if (radix == 10) {
        return number_format.number_to_string(rt, number);
    }
    return number_format.number_to_string_radix(rt, number, @intFromFloat(radix));
}

//
// Number.prototype.valueOf().
//
pub fn number_value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return this_primitive(call.this, .number_wrapper) orelse {
        return throw_incompatible(rt, "Number.prototype.valueOf", "Number");
    };
}

//
// Installs Boolean and Boolean.prototype.
//
pub fn install_boolean(rt: *Runtime) void {
    const prototype = make_wrapper_prototype(rt, .boolean_wrapper, value_module.false_value);
    define.set_intrinsic(rt, .boolean_prototype, prototype);
    const constructor = define.create_constructor(rt, boolean_constructor, "Boolean", 1, prototype, 0);
    define.set_intrinsic(rt, .boolean_constructor, constructor);
    _ = define.define_method(rt, prototype, "toString", boolean_to_string, 0);
    _ = define.define_method(rt, prototype, "valueOf", boolean_value_of, 0);
}

//
// Boolean(value): ToBoolean; `new Boolean` wraps.
//
pub fn boolean_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = value_module.from_boolean(conversions.to_boolean(argument(call, 0)));
    if (call.new_target == undefined_value) {
        return value;
    }
    return construct_wrapper(rt, call, value, .boolean_prototype);
}

//
// Boolean.prototype.toString(): "true" or "false".
//
pub fn boolean_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = this_primitive(call.this, .boolean_wrapper) orelse {
        return throw_incompatible(rt, "Boolean.prototype.toString", "Boolean");
    };
    return conversions.to_string(rt, value);
}

//
// Boolean.prototype.valueOf().
//
pub fn boolean_value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return this_primitive(call.this, .boolean_wrapper) orelse {
        return throw_incompatible(rt, "Boolean.prototype.valueOf", "Boolean");
    };
}

//
// Installs BigInt and BigInt.prototype.
//
pub fn install_bigint(rt: *Runtime) void {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    define.set_intrinsic(rt, .bigint_prototype, prototype);
    const constructor = define.create_constructor(rt, bigint_constructor, "BigInt", 1, prototype, 0);
    define.set_intrinsic(rt, .bigint_constructor, constructor);
    _ = define.define_method(rt, prototype, "toString", bigint_to_string, 0);
    _ = define.define_method(rt, prototype, "valueOf", bigint_value_of, 0);
    define.define_string_tag(rt, prototype, "BigInt");
}

//
// BigInt(value): an integral number, or ToBigInt of any other primitive; `new BigInt` throws.
//
pub fn bigint_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target != undefined_value) {
        return errors.throw_type_error(rt, "BigInt is not a constructor");
    }
    const primitive = try conversions.to_primitive(rt, argument(call, 0), .number);
    if (value_module.is_number(primitive)) {
        const number = value_module.to_number_unchecked(primitive);
        if (!std.math.isFinite(number) or @trunc(number) != number) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "The number ");
            errors.append_value(rt, &message, primitive);
            errors.append_text(rt, &message, " cannot be converted to a BigInt because it is not an integer");
            return errors.throw_built(rt, .range_error, &message);
        }
        return bigint.from_number(rt, number);
    }
    return to_bigint(rt, primitive);
}

//
// ToBigInt: an object is first made a primitive with the number hint, which may call into
// JavaScript; then booleans, BigInts and integer strings convert and the rest throw.
//
pub fn to_bigint(rt: *Runtime, input: Value) Thrown!Value {
    const value = try conversions.to_primitive(rt, input, .number);
    std.debug.assert(!value_module.is_object(value));
    if (value_module.is_bigint(value)) {
        return value;
    }
    if (value == value_module.true_value) {
        return bigint.from_integer(rt, 1);
    }
    if (value == value_module.false_value) {
        return bigint.from_integer(rt, 0);
    }
    if (value_module.is_string(value)) {
        if (operators.string_to_bigint(rt, value)) |converted| {
            return converted;
        }
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot convert ");
        errors.append_string(rt, &message, value);
        errors.append_text(rt, &message, " to a BigInt");
        return errors.throw_built(rt, .syntax_error, &message);
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Cannot convert ");
    if (value_module.is_symbol(value)) {
        errors.append_text(rt, &message, "Symbol()");
    } else {
        errors.append_value(rt, &message, value);
    }
    errors.append_text(rt, &message, " to a BigInt");
    return errors.throw_built(rt, .type_error, &message);
}

//
// BigInt.prototype.toString(radix).
//
pub fn bigint_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = this_primitive(call.this, .bigint_wrapper) orelse {
        return throw_incompatible(rt, "BigInt.prototype.toString", "BigInt");
    };
    var radix: f64 = 10;
    if (argument(call, 0) != undefined_value) {
        radix = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    }
    if (radix < 2 or radix > 36) {
        return errors.throw_range_error(rt, "toString() radix must be between 2 and 36");
    }
    return bigint.to_string(rt, value, @intFromFloat(radix));
}

//
// BigInt.prototype.valueOf().
//
pub fn bigint_value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return this_primitive(call.this, .bigint_wrapper) orelse {
        return throw_incompatible(rt, "BigInt.prototype.valueOf", "BigInt");
    };
}

test {
    _ = @import("primitive.test.zig");
}
