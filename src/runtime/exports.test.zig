//
// Tests for exports.zig.
//

const std = @import("std");
const exports = @import("exports.zig");
const iteration = @import("iteration.zig");
const object = @import("object.zig");
const promise = @import("promise.zig");
const string = @import("string.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const Value = value_module.Value;
const exception_value = value_module.exception_value;
const false_value = value_module.false_value;
const true_value = value_module.true_value;

fn n(number: f64) Value {
    return test_runtime.number(number);
}

test "bytes_of and values_of turn argument pairs into slices" {
    const text = "hello";
    try testing.expectEqual(@as(usize, 0), exports.bytes_of(0, 0).len);
    try testing.expectEqualStrings("ell", exports.bytes_of(@intFromPtr(text.ptr) + 1, 3));
    const values = [_]Value{ n(1), n(2) };
    try testing.expectEqual(@as(usize, 0), exports.values_of(0, 0).len);
    try testing.expectEqualSlices(Value, &values, exports.values_of(2, @intFromPtr(&values)));
}

test "jsn_string_constant interns once and reuses its cell" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var cell: Value = 0;
    const text = "abc";
    const first = exports.jsn_string_constant(rt, @intFromPtr(&cell), @intFromPtr(text.ptr), 3);
    try testing.expect(string.equals_latin1(rt, first, "abc"));
    try testing.expectEqual(first, cell);
    try testing.expectEqual(first, exports.jsn_string_constant(rt, @intFromPtr(&cell), 0, 0));
}

test "binary operator exports compute numbers and report throws" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try testing.expectEqual(n(5), exports.jsn_add(rt, n(2), n(3)));
    try testing.expectEqual(n(-1), exports.jsn_subtract(rt, n(2), n(3)));
    try testing.expectEqual(n(6), exports.jsn_multiply(rt, n(2), n(3)));
    try testing.expectEqual(n(2.5), exports.jsn_divide(rt, n(5), n(2)));
    try testing.expectEqual(n(1), exports.jsn_remainder(rt, n(7), n(3)));
    try testing.expectEqual(n(8), exports.jsn_exponent(rt, n(2), n(3)));
    try testing.expectEqual(n(8), exports.jsn_shift_left(rt, n(1), n(3)));
    try testing.expectEqual(n(-2), exports.jsn_shift_right(rt, n(-8), n(2)));
    try testing.expectEqual(n(1073741822), exports.jsn_shift_right_unsigned(rt, n(-8), n(2)));
    try testing.expectEqual(n(1), exports.jsn_bitwise_and(rt, n(3), n(5)));
    try testing.expectEqual(n(7), exports.jsn_bitwise_or(rt, n(3), n(5)));
    try testing.expectEqual(n(6), exports.jsn_bitwise_xor(rt, n(3), n(5)));
    const thrown = exports.jsn_subtract(rt, test_runtime.lookup(rt, "Symbol.iterator"), n(1));
    try testing.expectEqual(exception_value, thrown);
    _ = promise.take_exception(rt);
}

test "comparison exports return booleans" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const one_text = test_runtime.text(rt, "1");
    try testing.expectEqual(true_value, exports.jsn_equal(rt, n(1), one_text));
    try testing.expectEqual(false_value, exports.jsn_strict_equal(rt, n(1), one_text));
    try testing.expectEqual(true_value, exports.jsn_strict_not_equal(rt, n(1), one_text));
    try testing.expectEqual(true_value, exports.jsn_less(rt, n(1), n(2)));
    try testing.expectEqual(true_value, exports.jsn_less_equal(rt, n(2), n(2)));
    try testing.expectEqual(false_value, exports.jsn_greater(rt, n(1), n(2)));
    try testing.expectEqual(true_value, exports.jsn_greater_equal(rt, n(2), n(2)));
    try testing.expectEqual(exception_value, exports.jsn_in(rt, n(1), n(2)));
    _ = promise.take_exception(rt);
    try testing.expectEqual(exception_value, exports.jsn_instanceof(rt, n(1), n(2)));
    _ = promise.take_exception(rt);
}

test "jsn_throw and jsn_catch move the pending exception" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try testing.expectEqual(exception_value, exports.jsn_throw(rt, n(9)));
    try testing.expectEqual(n(9), exports.jsn_catch(rt));
    try testing.expectEqual(exception_value, exports.jsn_rethrow(rt, n(4)));
    try testing.expectEqual(n(4), exports.jsn_catch_completion(rt));
    const message = "bad";
    try testing.expectEqual(exception_value, exports.jsn_throw_type_error(rt, @intFromPtr(message.ptr), 3));
    const error_value = exports.jsn_catch(rt);
    try test_runtime.expect_thrown(rt, .{ .thrown = error_value }, "TypeError");
}

test "a saved return completion survives jsn_catch_completion and jsn_rethrow" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    _ = exports.jsn_throw(rt, n(3));
    rt.pending_is_return = 1;
    const saved = exports.jsn_catch_completion(rt);
    try testing.expect(value_module.is_object(saved));
    try testing.expectEqual(@as(u64, 0), rt.pending_is_return);
    try testing.expectEqual(exception_value, exports.jsn_rethrow(rt, saved));
    try testing.expectEqual(@as(u64, 1), rt.pending_is_return);
    try testing.expectEqual(n(3), rt.pending_exception);
    try testing.expectEqual(exception_value, exports.jsn_catch(rt));
    rt.pending_is_return = 0;
    try testing.expectEqual(n(3), exports.jsn_catch(rt));
}

test "jsn_iterator_close_completion closes after a return or a throw completion" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const array = try test_runtime.call_value(rt, "Array.of", value_module.undefined_value, &.{n(1)});
    // A return completion closes the iterator and reports what return() throws.
    _ = exports.jsn_throw(rt, n(3));
    rt.pending_is_return = 1;
    const saved_return = exports.jsn_catch_completion(rt);
    const values = try test_runtime.call_value(rt, "Array.prototype.values", array, &.{});
    const record = try iteration.get_iterator(rt, values, false);
    try testing.expectEqual(value_module.undefined_value, exports.jsn_iterator_close_completion(rt, record, saved_return));
    // A throw completion closes it and keeps the pending exception.
    _ = exports.jsn_throw(rt, n(4));
    const saved_throw = exports.jsn_catch_completion(rt);
    const other = try iteration.get_iterator(rt, try test_runtime.call_value(rt, "Array.prototype.values", array, &.{}), false);
    try testing.expectEqual(value_module.undefined_value, exports.jsn_iterator_close_completion(rt, other, saved_throw));
}

test "jsn_initialize_fields runs nothing for a constructor with no field initializer" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const target = try test_runtime.call_value(rt, "Object", value_module.undefined_value, &.{});
    try testing.expectEqual(value_module.undefined_value, exports.jsn_initialize_fields(rt, test_runtime.lookup(rt, "Object"), target));
}

test "jsn_with_get and jsn_with_set reach the object of a with statement as V8 does" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const target = object.create_plain_object(rt);
    const key = object.key_from_bytes(rt, "x");
    // A property gone since the lookup reads as undefined and is made again by a write.
    try testing.expectEqual(value_module.undefined_value, exports.jsn_with_get(rt, target, key));
    try testing.expectEqual(n(1), exports.jsn_with_set(rt, target, key, n(1)));
    try testing.expectEqual(n(1), exports.jsn_with_get(rt, target, key));
    // A refused write throws only in strict mode code.
    _ = try test_runtime.call_value(rt, "Object.freeze", value_module.undefined_value, &.{target});
    try testing.expectEqual(n(2), exports.jsn_with_set_non_strict(rt, target, key, n(2)));
    try testing.expectEqual(n(1), exports.jsn_with_get(rt, target, key));
    try expect_throws(rt, exports.jsn_with_set(rt, target, key, n(2)));
}

fn expect_throws(rt: *@import("runtime-state.zig").Runtime, result: Value) !void {
    try testing.expectEqual(exception_value, result);
    _ = promise.take_exception(rt);
}

test "unary and conversion exports" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const symbol = test_runtime.lookup(rt, "Symbol.iterator");
    try testing.expectEqual(n(-2), exports.jsn_negate(rt, n(2)));
    try testing.expectEqual(n(-3), exports.jsn_bitwise_not(rt, n(2)));
    try testing.expect(string.equals_latin1(rt, exports.jsn_typeof(rt, n(2)), "number"));
    try testing.expectEqual(false_value, exports.jsn_logical_not(rt, n(2)));
    try testing.expectEqual(true_value, exports.jsn_to_boolean(rt, n(2)));
    try testing.expectEqual(n(12), exports.jsn_to_number(rt, test_runtime.text(rt, "12")));
    try expect_throws(rt, exports.jsn_to_number(rt, symbol));
    try testing.expectEqual(n(3), exports.jsn_to_numeric(rt, n(3)));
    try testing.expectEqual(n(4), exports.jsn_increment(rt, n(3)));
    try testing.expectEqual(n(2), exports.jsn_decrement(rt, n(3)));
    try testing.expectEqual(symbol, exports.jsn_to_property_key(rt, symbol));
    try testing.expect(string.equals_latin1(rt, exports.jsn_to_string(rt, n(5)), "5"));
    try testing.expect(value_module.is_object(exports.jsn_to_object(rt, n(5))));
    try testing.expectEqual(n(5), exports.jsn_require_object_coercible(rt, n(5)));
    try expect_throws(rt, exports.jsn_require_object_coercible(rt, value_module.undefined_value));
}

test "property, object and array exports" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const key = test_runtime.text(rt, "k");
    const target = exports.jsn_object_create(rt);
    try testing.expectEqual(n(1), exports.jsn_set_property(rt, target, key, n(1)));
    try testing.expectEqual(n(1), exports.jsn_get_property(rt, target, key));
    _ = exports.jsn_define_data_property(rt, target, test_runtime.text(rt, "d"), n(2));
    try testing.expectEqual(n(2), exports.jsn_get_property(rt, target, test_runtime.text(rt, "d")));
    try testing.expectEqual(true_value, exports.jsn_delete_property(rt, target, key));
    try testing.expectEqual(value_module.undefined_value, exports.jsn_get_property(rt, target, key));
    try expect_throws(rt, exports.jsn_get_property(rt, value_module.undefined_value, key));
    try expect_throws(rt, exports.jsn_set_property(rt, value_module.undefined_value, key, n(1)));
    try expect_throws(rt, exports.jsn_delete_property(rt, value_module.undefined_value, key));
    _ = exports.jsn_set_property(rt, n(1), key, n(1));
    _ = promise.take_exception(rt);
    _ = exports.jsn_object_set_prototype(rt, target, value_module.null_value);
    _ = exports.jsn_object_set_prototype(rt, target, n(1));
    _ = promise.take_exception(rt);

    const list = exports.jsn_array_create(rt);
    _ = exports.jsn_array_append(rt, list, n(1));
    _ = exports.jsn_array_append(rt, list, n(2));
    try testing.expectEqual(n(2), exports.jsn_get_property(rt, list, test_runtime.text(rt, "length")));
    const values = [_]Value{ n(1), n(2), n(3) };
    const from = exports.jsn_array_from_arguments(rt, 3, @intFromPtr(&values));
    try testing.expectEqual(n(3), exports.jsn_get_property(rt, from, test_runtime.text(rt, "length")));
    const rest = exports.jsn_rest_array(rt, 3, @intFromPtr(&values), 1);
    try testing.expectEqual(n(2), exports.jsn_get_property(rt, rest, test_runtime.text(rt, "length")));
    const empty_rest = exports.jsn_rest_array(rt, 3, @intFromPtr(&values), 5);
    try testing.expectEqual(n(0), exports.jsn_get_property(rt, empty_rest, test_runtime.text(rt, "length")));

    // Spread, CopyDataProperties and object rest.
    const max = test_runtime.lookup(rt, "Math.max");
    try testing.expectEqual(n(3), exports.jsn_call(rt, max, value_module.undefined_value, 3, @intFromPtr(&values)));
    try testing.expectEqual(n(3), exports.jsn_call_spread(rt, max, value_module.undefined_value, from));
    const object_constructor = test_runtime.lookup(rt, "Object");
    try testing.expect(value_module.is_object(exports.jsn_construct(rt, object_constructor, 0, 0, object_constructor)));
    try testing.expect(value_module.is_object(exports.jsn_construct_spread(rt, object_constructor, list, object_constructor)));
    try expect_throws(rt, exports.jsn_call(rt, n(1), value_module.undefined_value, 0, 0));
    const source = exports.jsn_object_create(rt);
    _ = exports.jsn_set_property(rt, source, test_runtime.text(rt, "a"), n(1));
    _ = exports.jsn_set_property(rt, source, test_runtime.text(rt, "b"), n(2));
    const copy = exports.jsn_object_create(rt);
    try testing.expectEqual(copy, exports.jsn_copy_data_properties(rt, copy, source));
    try testing.expectEqual(n(2), exports.jsn_get_property(rt, copy, test_runtime.text(rt, "b")));
    try testing.expectEqual(copy, exports.jsn_copy_data_properties(rt, copy, value_module.null_value));
    const excluded = exports.jsn_array_create(rt);
    _ = exports.jsn_array_append(rt, excluded, test_runtime.text(rt, "a"));
    const rest_object = exports.jsn_object_rest(rt, source, excluded);
    try testing.expectEqual(value_module.undefined_value, exports.jsn_get_property(rt, rest_object, test_runtime.text(rt, "a")));
    try testing.expectEqual(n(2), exports.jsn_get_property(rt, rest_object, test_runtime.text(rt, "b")));
}

test "throw helper and global binding exports" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const text = "x";
    try expect_throws(rt, exports.jsn_throw_reference_error(rt, @intFromPtr(text.ptr), 1));
    try expect_throws(rt, exports.jsn_throw_syntax_error(rt, @intFromPtr(text.ptr), 1));
    try expect_throws(rt, exports.jsn_throw_range_error(rt, @intFromPtr(text.ptr), 1));
    try expect_throws(rt, exports.jsn_throw_uninitialized(rt, @intFromPtr(text.ptr), 1));
    try expect_throws(rt, exports.jsn_throw_const_assignment(rt, @intFromPtr(text.ptr), 1));

    const missing = exports.jsn_to_property_key(rt, test_runtime.text(rt, "no_such_global_binding"));
    const math = exports.jsn_to_property_key(rt, test_runtime.text(rt, "Math"));
    try testing.expect(value_module.is_object(exports.jsn_get_global(rt, math)));
    try expect_throws(rt, exports.jsn_get_global(rt, missing));
    try expect_throws(rt, exports.jsn_set_global(rt, missing, n(1)));
    const name = exports.jsn_to_property_key(rt, test_runtime.text(rt, "globalThis"));
    const global_this = exports.jsn_get_global(rt, name);
    _ = exports.jsn_set_property(rt, global_this, test_runtime.text(rt, "g"), n(1));
    try testing.expectEqual(n(7), exports.jsn_set_global(rt, exports.jsn_to_property_key(rt, test_runtime.text(rt, "g")), n(7)));
    try testing.expect(string.equals_latin1(rt, exports.jsn_typeof_global(rt, missing), "undefined"));
    try testing.expect(string.equals_latin1(rt, exports.jsn_typeof_global(rt, math), "object"));
    try testing.expectEqual(value_module.undefined_value, exports.jsn_this_global(rt));
    const environment = exports.jsn_environment_create(rt, 0, 2);
    const words: [*]const u64 = @ptrFromInt(environment);
    try testing.expectEqual(value_module.undefined_value, words[3]);
}

//
// Checks the exports non-strict code calls: a write to a frozen object is ignored, a delete of a
// property that cannot be deleted gives false, a write to an undeclared name makes a global
// property that a delete of the name removes, and `this` becomes the global object for undefined
// and null and a wrapper for a primitive.
//
test "non-strict mode exports ignore failed writes and bind this" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const key = test_runtime.text(rt, "k");
    const frozen = exports.jsn_object_create(rt);
    _ = exports.jsn_set_property(rt, frozen, key, n(1));
    _ = try object.set_integrity_level(rt, frozen, true);
    try testing.expectEqual(n(2), exports.jsn_set_property_non_strict(rt, frozen, key, n(2)));
    try testing.expectEqual(n(1), exports.jsn_get_property(rt, frozen, key));
    try testing.expectEqual(n(3), exports.jsn_set_property_non_strict(rt, n(5), key, n(3)));
    try expect_throws(rt, exports.jsn_set_property_non_strict(rt, value_module.undefined_value, key, n(1)));
    try testing.expectEqual(false_value, exports.jsn_delete_property_non_strict(rt, frozen, key));
    const plain = exports.jsn_object_create(rt);
    _ = exports.jsn_set_property(rt, plain, key, n(1));
    try testing.expectEqual(true_value, exports.jsn_delete_property_non_strict(rt, plain, key));
    try expect_throws(rt, exports.jsn_delete_property_non_strict(rt, value_module.null_value, key));

    const name = exports.jsn_to_property_key(rt, test_runtime.text(rt, "made_by_non_strict_code"));
    try testing.expectEqual(n(4), exports.jsn_set_global_non_strict(rt, name, n(4)));
    try testing.expectEqual(n(4), exports.jsn_get_global(rt, name));
    try testing.expectEqual(true_value, exports.jsn_delete_global(rt, name));
    try expect_throws(rt, exports.jsn_get_global(rt, name));
    const nan = exports.jsn_to_property_key(rt, test_runtime.text(rt, "NaN"));
    try testing.expectEqual(false_value, exports.jsn_delete_global(rt, nan));

    const global_this = exports.jsn_get_global(rt, exports.jsn_to_property_key(rt, test_runtime.text(rt, "globalThis")));
    try testing.expectEqual(global_this, exports.jsn_non_strict_this(rt, value_module.undefined_value));
    try testing.expectEqual(global_this, exports.jsn_non_strict_this(rt, value_module.null_value));
    try testing.expectEqual(frozen, exports.jsn_non_strict_this(rt, frozen));
    try testing.expect(value_module.is_object(exports.jsn_non_strict_this(rt, n(5))));
}
