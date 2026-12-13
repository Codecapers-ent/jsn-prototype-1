//
// Tests conversions.zig.
//

const std = @import("std");
const array = @import("array.zig");
const bigint = @import("bigint.zig");
const conversions = @import("conversions.zig");
const object_layout = @import("object-layout.zig");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

const imports_none: [1]u64 = .{0};

//
// Makes a runtime on the host for one test.
//
pub fn create_test_runtime(platform: *platform_module.Platform) *Runtime {
    platform_module.init_platform(platform, .linux, &imports_none);
    return realm.create_runtime(platform, @frameAddress());
}

test "to_boolean follows ToBoolean for every kind" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expect(!conversions.to_boolean(value_module.from_number(0)));
    try testing.expect(!conversions.to_boolean(value_module.from_number(-0.0)));
    try testing.expect(!conversions.to_boolean(value_module.canonical_nan));
    try testing.expect(conversions.to_boolean(value_module.from_number(-3)));
    try testing.expect(!conversions.to_boolean(string.string_from_latin1(rt, "")));
    try testing.expect(conversions.to_boolean(string.string_from_latin1(rt, "0")));
    try testing.expect(!conversions.to_boolean(bigint.from_integer(rt, 0)));
    try testing.expect(conversions.to_boolean(bigint.from_integer(rt, 5)));
    try testing.expect(conversions.to_boolean(array.create_array(rt, 0)));
    try testing.expect(conversions.to_boolean(symbol.create_symbol(rt, value_module.undefined_value)));
    try testing.expect(conversions.to_boolean(value_module.true_value));
    try testing.expect(!conversions.to_boolean(value_module.false_value));
    try testing.expect(!conversions.to_boolean(value_module.undefined_value));
    try testing.expect(!conversions.to_boolean(value_module.null_value));
}

test "to_number follows ToNumber for primitives and throws for symbols and BigInts" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expectEqual(@as(f64, 2.5), try conversions.to_number(rt, value_module.from_number(2.5)));
    try testing.expectEqual(@as(f64, 12), try conversions.to_number(rt, string.string_from_latin1(rt, " 12 ")));
    try testing.expect(std.math.isNan(try conversions.to_number(rt, value_module.undefined_value)));
    try testing.expectEqual(@as(f64, 0), try conversions.to_number(rt, value_module.null_value));
    try testing.expectEqual(@as(f64, 0), try conversions.to_number(rt, value_module.false_value));
    try testing.expectEqual(@as(f64, 1), try conversions.to_number(rt, value_module.true_value));
    const sym = symbol.create_symbol(rt, value_module.undefined_value);
    try testing.expectError(error.Thrown, conversions.to_number(rt, sym));
    try testing.expectError(error.Thrown, conversions.to_number(rt, bigint.from_integer(rt, 1)));
    const wrapper = try conversions.to_object(rt, value_module.from_number(7));
    try testing.expectEqual(@as(f64, 7), try conversions.to_number(rt, wrapper));
    try testing.expectEqual(@as(f64, 0), try conversions.to_number(rt, array.create_array(rt, 0)));
}

test "to_numeric keeps numbers and BigInts and converts the rest" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const big = bigint.from_integer(rt, 9);
    try testing.expectEqual(big, try conversions.to_numeric(rt, big));
    try testing.expectEqual(value_module.from_number(3), try conversions.to_numeric(rt, value_module.from_number(3)));
    try testing.expectEqual(value_module.from_number(1), try conversions.to_numeric(rt, value_module.true_value));
    const wrapped = try conversions.to_object(rt, big);
    try testing.expect(value_module.is_bigint(try conversions.to_numeric(rt, wrapped)));
}

test "to_string follows ToString" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const text = string.string_from_latin1(rt, "x");
    try testing.expectEqual(text, try conversions.to_string(rt, text));
    try testing.expect(string.equals_latin1(rt, try conversions.to_string(rt, value_module.from_number(-1.5)), "-1.5"));
    try testing.expect(string.equals_latin1(rt, try conversions.to_string(rt, bigint.from_integer(rt, -12)), "-12"));
    try testing.expect(string.equals_latin1(rt, try conversions.to_string(rt, value_module.undefined_value), "undefined"));
    try testing.expect(string.equals_latin1(rt, try conversions.to_string(rt, value_module.null_value), "null"));
    try testing.expect(string.equals_latin1(rt, try conversions.to_string(rt, value_module.true_value), "true"));
    try testing.expect(string.equals_latin1(rt, try conversions.to_string(rt, value_module.false_value), "false"));
    const sym = symbol.create_symbol(rt, value_module.undefined_value);
    try testing.expectError(error.Thrown, conversions.to_string(rt, sym));
    const values = [_]Value{ value_module.from_number(1), value_module.from_number(2) };
    try testing.expect(string.equals_latin1(rt, try conversions.to_string(rt, array.create_array_from(rt, &values)), "1,2"));
}

test "to_object throws for nullish values and wraps every other primitive" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expectError(error.Thrown, conversions.to_object(rt, value_module.undefined_value));
    try testing.expectError(error.Thrown, conversions.to_object(rt, value_module.null_value));
    const already = array.create_array(rt, 0);
    try testing.expectEqual(already, try conversions.to_object(rt, already));
    try testing.expectEqual(object_layout.ObjectClass.number_wrapper, object_layout.class_of(try conversions.to_object(rt, value_module.from_number(1))));
    try testing.expectEqual(object_layout.ObjectClass.boolean_wrapper, object_layout.class_of(try conversions.to_object(rt, value_module.true_value)));
    try testing.expectEqual(object_layout.ObjectClass.string_wrapper, object_layout.class_of(try conversions.to_object(rt, string.string_from_latin1(rt, "ab"))));
    try testing.expectEqual(object_layout.ObjectClass.symbol_wrapper, object_layout.class_of(try conversions.to_object(rt, symbol.create_symbol(rt, value_module.undefined_value))));
    try testing.expectEqual(object_layout.ObjectClass.bigint_wrapper, object_layout.class_of(try conversions.to_object(rt, bigint.from_integer(rt, 1))));
}

test "to_property_key returns keys for numbers, strings, symbols and objects" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const sym = symbol.create_symbol(rt, value_module.undefined_value);
    try testing.expectEqual(sym, try conversions.to_property_key(rt, sym));
    const wrapped_symbol = try conversions.to_object(rt, sym);
    try testing.expectEqual(sym, try conversions.to_property_key(rt, wrapped_symbol));
    const from_text = try conversions.to_property_key(rt, string.string_from_latin1(rt, "name"));
    try testing.expectEqual(from_text, try conversions.to_property_key(rt, try conversions.to_object(rt, string.string_from_latin1(rt, "name"))));
    const from_number = try conversions.to_property_key(rt, value_module.from_number(1.5));
    try testing.expectEqual(from_number, try conversions.to_property_key(rt, string.string_from_latin1(rt, "1.5")));
}

test "integer_or_infinity, number_to_int32 and number_to_uint32 follow the spec" {
    try testing.expectEqual(@as(f64, 0), conversions.integer_or_infinity(std.math.nan(f64)));
    try testing.expectEqual(std.math.inf(f64), conversions.integer_or_infinity(std.math.inf(f64)));
    try testing.expectEqual(@as(u64, 0), @as(u64, @bitCast(conversions.integer_or_infinity(-0.5))));
    try testing.expectEqual(@as(f64, -3), conversions.integer_or_infinity(-3.9));
    try testing.expectEqual(@as(u32, 0), conversions.number_to_uint32(std.math.nan(f64)));
    try testing.expectEqual(@as(u32, 0), conversions.number_to_uint32(-std.math.inf(f64)));
    try testing.expectEqual(@as(u32, 4294967295), conversions.number_to_uint32(-1));
    try testing.expectEqual(@as(u32, 1), conversions.number_to_uint32(4294967297));
    try testing.expectEqual(@as(u32, 4294967295), conversions.number_to_uint32(-4294967297));
    try testing.expectEqual(@as(u32, 0), conversions.number_to_uint32(1e300));
    try testing.expectEqual(@as(i32, -2147483648), conversions.number_to_int32(2147483648));
    try testing.expectEqual(@as(i32, -1), conversions.number_to_int32(4294967295.7));
}

test "to_integer_or_infinity, to_int32, to_uint32 and to_length convert first" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expectEqual(@as(f64, 4), try conversions.to_integer_or_infinity(rt, string.string_from_latin1(rt, "4.7")));
    try testing.expectEqual(@as(i32, -1), try conversions.to_int32(rt, value_module.from_number(4294967295)));
    try testing.expectEqual(@as(u32, 4294967295), try conversions.to_uint32(rt, value_module.from_number(-1)));
    try testing.expectEqual(@as(f64, 0), try conversions.to_length(rt, value_module.from_number(-5)));
    try testing.expectEqual(@as(f64, 3), try conversions.to_length(rt, value_module.from_number(3.5)));
    try testing.expectEqual(@as(f64, 9007199254740991), try conversions.to_length(rt, value_module.from_number(1e300)));
}

test "length_of_array_like reads an array's length and an object's length property" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const values = [_]Value{ value_module.null_value, value_module.null_value, value_module.null_value };
    try testing.expectEqual(@as(f64, 3), try conversions.length_of_array_like(rt, array.create_array_from(rt, &values)));
    const wrapper = try conversions.to_object(rt, string.string_from_latin1(rt, "abcd"));
    try testing.expectEqual(@as(f64, 4), try conversions.length_of_array_like(rt, wrapper));
}

test "same_value, same_value_zero and same_value_non_number compare by the spec" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const zero = value_module.from_number(0);
    const negative_zero = value_module.from_number(-0.0);
    try testing.expect(!conversions.same_value(rt, zero, negative_zero));
    try testing.expect(conversions.same_value(rt, value_module.canonical_nan, value_module.canonical_nan));
    try testing.expect(conversions.same_value_zero(rt, zero, negative_zero));
    try testing.expect(conversions.same_value_zero(rt, value_module.canonical_nan, value_module.canonical_nan));
    try testing.expect(!conversions.same_value_zero(rt, value_module.canonical_nan, zero));
    try testing.expect(conversions.same_value(rt, string.string_from_latin1(rt, "ab"), string.string_from_latin1(rt, "ab")));
    try testing.expect(conversions.same_value_zero(rt, bigint.from_integer(rt, 4), bigint.from_integer(rt, 4)));
    try testing.expect(!conversions.same_value_non_number(rt, bigint.from_integer(rt, 4), bigint.from_integer(rt, 5)));
    try testing.expect(!conversions.same_value_non_number(rt, zero, value_module.null_value));
    try testing.expect(conversions.same_value_non_number(rt, value_module.null_value, value_module.null_value));
}

test "prototype_of_primitive, get_method and get_value_property look up the prototype" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const text = string.string_from_latin1(rt, "abc");
    try testing.expectEqual(runtime_state.intrinsic(rt, .string_prototype), conversions.prototype_of_primitive(rt, text));
    try testing.expectEqual(runtime_state.intrinsic(rt, .number_prototype), conversions.prototype_of_primitive(rt, value_module.from_number(1)));
    try testing.expectEqual(runtime_state.intrinsic(rt, .boolean_prototype), conversions.prototype_of_primitive(rt, value_module.true_value));
    try testing.expectEqual(runtime_state.intrinsic(rt, .symbol_prototype), conversions.prototype_of_primitive(rt, symbol.create_symbol(rt, value_module.undefined_value)));
    try testing.expectEqual(runtime_state.intrinsic(rt, .bigint_prototype), conversions.prototype_of_primitive(rt, bigint.from_integer(rt, 1)));
    const length = try conversions.get_value_property(rt, text, runtime_state.name_value(rt, .length));
    try testing.expectEqual(value_module.from_number(3), length);
    const missing = try conversions.get_method(rt, text, try conversions.to_property_key(rt, string.string_from_latin1(rt, "no-such-method")));
    try testing.expectEqual(value_module.undefined_value, missing);
    try testing.expectError(error.Thrown, conversions.get_method(rt, text, runtime_state.name_value(rt, .length)));
}

test "get_value_property reads string indexes and throws for nullish targets" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const text = string.string_from_latin1(rt, "abc");
    const one = try conversions.to_property_key(rt, value_module.from_number(1));
    try testing.expect(string.equals_latin1(rt, try conversions.get_value_property(rt, text, one), "b"));
    const nine = try conversions.to_property_key(rt, value_module.from_number(9));
    try testing.expectEqual(value_module.undefined_value, try conversions.get_value_property(rt, text, nine));
    try testing.expectError(error.Thrown, conversions.get_value_property(rt, value_module.null_value, one));
    const values = [_]Value{value_module.true_value};
    const list = array.create_array_from(rt, &values);
    try testing.expectEqual(value_module.true_value, try conversions.get_value_property(rt, list, try conversions.to_property_key(rt, value_module.from_number(0))));
}

test "to_primitive returns primitives unchanged and honours the hint order" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expectEqual(value_module.null_value, try conversions.to_primitive(rt, value_module.null_value, .number));
    const wrapper = try conversions.to_object(rt, value_module.from_number(5));
    try testing.expectEqual(value_module.from_number(5), try conversions.to_primitive(rt, wrapper, .number));
    const as_string = try conversions.to_primitive(rt, wrapper, .string);
    try testing.expect(string.equals_latin1(rt, as_string, "5"));
    const sym = symbol.create_symbol(rt, value_module.undefined_value);
    const wrapped_symbol = try conversions.to_object(rt, sym);
    try testing.expectEqual(sym, try conversions.to_primitive(rt, wrapped_symbol, .default));
}
