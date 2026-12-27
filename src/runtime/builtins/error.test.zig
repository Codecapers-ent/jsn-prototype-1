//
// Tests of error.zig, through the shared test runtime.
//

const std = @import("std");
const object = @import("../object.zig");
const string = @import("../string.zig");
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

test "the stack follows Error.stackTraceLimit as the error is made, as V8's does" {
    //
    // node v26: a limit of 0, a fraction below 1 or a negative limit gives the header alone; a
    // limit that is not a number, an accessor or no limit at all gives an own stack that is
    // undefined; a limit of 1 or more gives the frame line. The limit when the error was made
    // counts, not the limit when the stack is read.
    //
    const errors = @import("../errors.zig");
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const error_class = test_runtime.lookup(rt, "Error");
    const limit_key = object.key_from_bytes(rt, "stackTraceLimit");
    const stack_key = object.key_from_bytes(rt, "stack");
    const message = test_runtime.text(rt, "m");
    const header_limits = [_]f64{ 0, 0.5, -3, std.math.nan(f64) };
    for (header_limits) |limit| {
        try object.set_property(rt, error_class, limit_key, number(limit));
        try testing.expectEqual(errors.StackCapture.header_only, errors.stack_capture(rt));
        const made = try test_runtime.call_value(rt, "TypeError", undefined_value, &.{message});
        try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, object.get_property(rt, made, stack_key)), "TypeError: m");
    }
    try object.set_property(rt, error_class, limit_key, number(0));
    const made_at_zero = try test_runtime.call_value(rt, "Error", undefined_value, &.{message});
    try object.set_property(rt, error_class, limit_key, number(1));
    try testing.expectEqual(errors.StackCapture.with_frame, errors.stack_capture(rt));
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, object.get_property(rt, made_at_zero, stack_key)), "Error: m");
    const made_at_one = try test_runtime.call_value(rt, "Error", undefined_value, &.{message});
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, object.get_property(rt, made_at_one, stack_key)), "Error: m" ++ errors.stack_frame_line);
    try object.set_property(rt, error_class, limit_key, test_runtime.text(rt, "3"));
    try testing.expectEqual(errors.StackCapture.absent, errors.stack_capture(rt));
    const made_with_text = try test_runtime.call_value(rt, "Error", undefined_value, &.{message});
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(object.ordinary_get_own_property(rt, made_with_text, stack_key, &descriptor));
    try test_runtime.expect_value(test_runtime.outcome_of(rt, object.get_property(rt, made_with_text, stack_key)), undefined_value);
    // A thrown ERR_INVALID_ARG_TYPE of the runtime keeps no stack either.
    try test_runtime.expect_thrown(rt, call(rt, "Error.captureStackTrace", undefined_value, &.{number(1)}), "TypeError");
    try testing.expect(try object.delete(rt, error_class, limit_key));
    try testing.expectEqual(errors.StackCapture.absent, errors.stack_capture(rt));
    // captureStackTrace follows the limit too.
    try object.set_property(rt, error_class, limit_key, number(0));
    const target = object.create_plain_object(rt);
    try object.set_property(rt, target, object.key_from_bytes(rt, "message"), test_runtime.text(rt, "hi"));
    try test_runtime.expect_value(call(rt, "Error.captureStackTrace", undefined_value, &.{target}), undefined_value);
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, object.get_property(rt, target, stack_key)), "Error: hi");
    // The header getter gives undefined for a primitive this.
    const error_builtins = @import("error.zig");
    const define = @import("define.zig");
    const on_number: define.NativeCall = .{ .callee = undefined_value, .this = number(1), .arguments = &.{}, .new_target = undefined_value };
    try test_runtime.expect_value(test_runtime.outcome_of(rt, error_builtins.stack_header_getter(rt, &on_number)), undefined_value);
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

test "the error prototypes list their own keys in V8's order" {
    //
    // node: Object.getOwnPropertyNames(Error.prototype) is constructor, name, message,
    // toString, and each other error prototype's is constructor, name, message.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const cases = [_]struct { path: []const u8, names: []const u8 }{
        .{ .path = "Error.prototype", .names = "constructor,name,message,toString" },
        .{ .path = "TypeError.prototype", .names = "constructor,name,message" },
        .{ .path = "RangeError.prototype", .names = "constructor,name,message" },
        .{ .path = "ReferenceError.prototype", .names = "constructor,name,message" },
        .{ .path = "SyntaxError.prototype", .names = "constructor,name,message" },
        .{ .path = "EvalError.prototype", .names = "constructor,name,message" },
        .{ .path = "URIError.prototype", .names = "constructor,name,message" },
        .{ .path = "AggregateError.prototype", .names = "constructor,name,message" },
        .{ .path = "SuppressedError.prototype", .names = "constructor,name,message" },
    };
    for (cases) |entry| {
        const names = try test_runtime.call_value(rt, "Object.getOwnPropertyNames", value_module.undefined_value, &.{test_runtime.lookup(rt, entry.path)});
        const joined = try test_runtime.call_value(rt, "Array.prototype.join", names, &.{});
        const units = string.units_of(rt, joined);
        try std.testing.expectEqualStrings(entry.names, units.latin1.?);
    }
}

test "Error.captureStackTrace keeps an object's stack in its place among its keys" {
    //
    // node: an object with keys a, stack and b keeps that order after
    // Error.captureStackTrace, and so does an error whose stack was read before.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    for ([_][]const u8{ "a", "stack", "b" }) |name| {
        try object.set_property(rt, target, object.key_from_bytes(rt, name), value_module.from_number(1));
    }
    _ = try test_runtime.call_value(rt, "Error.captureStackTrace", value_module.undefined_value, &.{target});
    const names = try test_runtime.call_value(rt, "Object.getOwnPropertyNames", value_module.undefined_value, &.{target});
    const joined = try test_runtime.call_value(rt, "Array.prototype.join", names, &.{});
    try std.testing.expectEqualStrings("a,stack,b", string.units_of(rt, joined).latin1.?);
}
