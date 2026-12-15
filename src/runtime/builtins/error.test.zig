//
// Tests of error.zig, through the shared test runtime.
//

const std = @import("std");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

const call = test_runtime.call;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

test "Error constructors set message and cause and toString joins name and message" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const names = [_][]const u8{ "Error", "TypeError", "RangeError", "SyntaxError", "ReferenceError", "EvalError", "URIError" };
    for (names) |name| {
        const made = try test_runtime.call_value(rt, name, undefined_value, &.{test_runtime.text(rt, "m")});
        const expected = try std.fmt.allocPrint(testing.allocator, "{s}: m", .{name});
        defer testing.allocator.free(expected);
        try test_runtime.expect_text(rt, call(rt, "Error.prototype.toString", made, &.{}), expected);
        const constructed = test_runtime.construct(rt, name, &.{});
        try test_runtime.expect_text(rt, call(rt, "Error.prototype.toString", constructed.value, &.{}), name);
    }
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, "cause"), number(7));
    const with_cause = test_runtime.construct(rt, "Error", &.{ test_runtime.text(rt, "x"), options }).value;
    const cause = try object.get_property(rt, with_cause, object.key_from_bytes(rt, "cause"));
    try testing.expectEqual(number(7), cause);
    const plain = object.create_plain_object(rt);
    try test_runtime.expect_text(rt, call(rt, "Error.prototype.toString", plain, &.{}), "Error");
    try test_runtime.expect_thrown(rt, call(rt, "Error.prototype.toString", number(1), &.{}), "TypeError");
    const aggregate = test_runtime.construct(rt, "AggregateError", &.{ try test_runtime.call_value(rt, "Array.of", undefined_value, &.{}), test_runtime.text(rt, "a") });
    try test_runtime.expect_text(rt, call(rt, "Error.prototype.toString", aggregate.value, &.{}), "AggregateError: a");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "AggregateError", &.{number(1)}), "TypeError");
    const target = object.create_plain_object(rt);
    try test_runtime.expect_value(call(rt, "Error.captureStackTrace", undefined_value, &.{target}), undefined_value);
    try test_runtime.expect_thrown(rt, call(rt, "Error.captureStackTrace", undefined_value, &.{number(1)}), "TypeError");
}

test "toString rejects primitives, captureStackTrace checks its target and stack is kept" {
    const error_builtins = @import("error.zig");
    const define = @import("define.zig");
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, call(rt, "Error.prototype.toString", number(1), &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Error.captureStackTrace", undefined_value, &.{number(1)}), "TypeError");
    const target = object.create_object(rt, value_module.null_value);
    try test_runtime.expect_value(call(rt, "Error.captureStackTrace", undefined_value, &.{target}), undefined_value);
    const stack = try object.get_property(rt, target, object.key_from_bytes(rt, "stack"));
    try testing.expect(value_module.is_string(stack));
    const made = try test_runtime.call_value(rt, "Error", undefined_value, &.{test_runtime.text(rt, "m")});
    const native: define.NativeCall = .{ .callee = undefined_value, .this = made, .arguments = &.{number(5)}, .new_target = undefined_value };
    try testing.expect(value_module.is_string(try error_builtins.stack_getter(rt, &native)));
    try test_runtime.expect_value(test_runtime.outcome_of(rt, error_builtins.stack_setter(rt, &native)), undefined_value);
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, made, object.key_from_bytes(rt, "stack"))), 5);
    const on_number: define.NativeCall = .{ .callee = undefined_value, .this = number(1), .arguments = &.{number(5)}, .new_target = undefined_value };
    try test_runtime.expect_value(test_runtime.outcome_of(rt, error_builtins.stack_getter(rt, &on_number)), undefined_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, error_builtins.stack_setter(rt, &on_number)), undefined_value);
    const list = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2) });
    const copied = try error_builtins.iterable_to_array(rt, list);
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, copied, object.key_from_bytes(rt, "length"))), 2);
}

test "Error.isError is true only for objects made by an error constructor" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = try test_runtime.call_value(rt, "TypeError", undefined_value, &.{test_runtime.text(rt, "m")});
    try test_runtime.expect_value(call(rt, "Error.isError", undefined_value, &.{made}), true_value);
    const plain = object.create_plain_object(rt);
    try test_runtime.expect_value(call(rt, "Error.isError", undefined_value, &.{plain}), false_value);
    try test_runtime.expect_value(call(rt, "Error.isError", undefined_value, &.{number(1)}), false_value);
    try test_runtime.expect_value(call(rt, "Error.isError", undefined_value, &.{}), false_value);
}

test "SuppressedError keeps its error and suppressed values and a message" {
    const error_builtins = @import("error.zig");
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = test_runtime.construct(rt, "SuppressedError", &.{ number(1), number(2), test_runtime.text(rt, "m") }).value;
    try testing.expectEqual(number(1), try object.get_property(rt, made, object.key_from_bytes(rt, "error")));
    try testing.expectEqual(number(2), try object.get_property(rt, made, object.key_from_bytes(rt, "suppressed")));
    try test_runtime.expect_text(rt, call(rt, "Error.prototype.toString", made, &.{}), "SuppressedError: m");
    const called = try test_runtime.call_value(rt, "SuppressedError", undefined_value, &.{});
    try test_runtime.expect_text(rt, call(rt, "Error.prototype.toString", called, &.{}), "SuppressedError");
    try testing.expectEqual(undefined_value, try object.get_property(rt, called, object.key_from_bytes(rt, "error")));
    const built = error_builtins.create_suppressed_error(rt, number(3), number(4));
    try test_runtime.expect_text(rt, call(rt, "Error.prototype.toString", built, &.{}), "SuppressedError: An error was suppressed during disposal");
    try test_runtime.expect_value(call(rt, "Error.isError", undefined_value, &.{built}), true_value);
}
