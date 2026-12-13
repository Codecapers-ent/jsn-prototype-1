//
// Tests iteration.zig.
//

const std = @import("std");
const iteration = @import("iteration.zig");
const object = @import("object.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;

test "iteration steps arrays and iterators and closes them" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2) });
    try testing.expect(try iteration.is_plain_array_iteration(rt, array));
    try testing.expect(!try iteration.is_plain_array_iteration(rt, number(1)));
    // Array: fast path.
    const record = try iteration.get_iterator(rt, array, false);
    try testing.expectEqual(number(1), try iteration.step(rt, record));
    try testing.expectEqual(number(2), try iteration.step(rt, record));
    try testing.expectEqual(value_module.empty_value, try iteration.step(rt, record));
    try testing.expectEqual(value_module.empty_value, try iteration.step(rt, record));
    try iteration.close_iterator(rt, record);
    // An array iterator object: the generic next path.
    const values = try test_runtime.call_value(rt, "Array.prototype.values", array, &.{});
    const generic = try iteration.get_iterator(rt, values, false);
    try testing.expectEqual(number(1), try iteration.step(rt, generic));
    try iteration.close_iterator(rt, generic);
    iteration.close_on_throw(rt, generic);
    // A string is iterable.
    const string_record = try iteration.get_iterator(rt, test_runtime.text(rt, "ab"), false);
    try testing.expect(try iteration.step(rt, string_record) != value_module.empty_value);
    // Non-iterables throw.
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, iteration.get_iterator(rt, number(1), false)), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, iteration.get_iterator(rt, undefined_value, false)), "TypeError");
}

test "for-in keys" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(5), number(6) });
    const state = try iteration.for_in_create(rt, array);
    try test_runtime.expect_text(rt, .{ .value = try iteration.for_in_step(rt, state) }, "0");
    try test_runtime.expect_text(rt, .{ .value = try iteration.for_in_step(rt, state) }, "1");
    try testing.expectEqual(value_module.empty_value, try iteration.for_in_step(rt, state));
    const none = try iteration.for_in_create(rt, undefined_value);
    try testing.expectEqual(value_module.empty_value, try iteration.for_in_step(rt, none));
    const string_keys = try iteration.for_in_create(rt, test_runtime.text(rt, "x"));
    try test_runtime.expect_text(rt, .{ .value = try iteration.for_in_step(rt, string_keys) }, "0");
    try testing.expect(iteration.__contains(&.{number(1)}, number(1)));
    try testing.expect(!iteration.__contains(&.{number(1)}, number(2)));
    _ = object;
}
