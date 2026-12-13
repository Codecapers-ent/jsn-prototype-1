//
// Tests for exports.zig.
//

const std = @import("std");
const exports = @import("exports.zig");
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
