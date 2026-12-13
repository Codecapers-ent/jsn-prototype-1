//
// Tests for iterator.zig.
//

const std = @import("std");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const call = test_runtime.call;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

fn values_of(rt: anytype, items: []const value_module.Value) !value_module.Value {
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, items);
    return test_runtime.call_value(rt, "Array.prototype.values", array, &.{});
}

test "Iterator helpers" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const items = [_]value_module.Value{ number(0), number(1), number(2), number(3) };
    const to_array = "Iterator.prototype.toArray";
    const join = "Array.prototype.join";
    const truthy = test_runtime.lookup(rt, "Boolean");
    const to_string = test_runtime.lookup(rt, "String");
    const of = test_runtime.lookup(rt, "Array.of");

    const mapped = try test_runtime.call_value(rt, "Iterator.prototype.map", try values_of(rt, &items), &.{to_string});
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, to_array, mapped, &.{}), &.{}), "0,1,2,3");
    const filtered = try test_runtime.call_value(rt, "Iterator.prototype.filter", try values_of(rt, &items), &.{truthy});
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, to_array, filtered, &.{}), &.{}), "1,2,3");
    const taken = try test_runtime.call_value(rt, "Iterator.prototype.take", try values_of(rt, &items), &.{number(2)});
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, to_array, taken, &.{}), &.{}), "0,1");
    const dropped = try test_runtime.call_value(rt, "Iterator.prototype.drop", try values_of(rt, &items), &.{number(3)});
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, to_array, dropped, &.{}), &.{}), "3");
    const flat = try test_runtime.call_value(rt, "Iterator.prototype.flatMap", try values_of(rt, &items), &.{of});
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, to_array, flat, &.{}), &.{}), "0,0,1,1,2,2,3,3");

    // Helper next/return after the end.
    const helper = try test_runtime.call_value(rt, "Iterator.prototype.take", try values_of(rt, &items), &.{number(1)});
    _ = try test_runtime.call_value(rt, "Iterator.prototype.toArray", helper, &.{});

    try test_runtime.expect_number(call(rt, "Iterator.prototype.reduce", try values_of(rt, &items), &.{test_runtime.lookup(rt, "Math.max")}), 3);
    try test_runtime.expect_number(call(rt, "Iterator.prototype.reduce", try values_of(rt, &items), &.{ test_runtime.lookup(rt, "Math.max"), number(9) }), 9);
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.prototype.reduce", try values_of(rt, &.{}), &.{test_runtime.lookup(rt, "Math.max")}), "TypeError");
    try test_runtime.expect_value(call(rt, "Iterator.prototype.forEach", try values_of(rt, &items), &.{truthy}), undefined_value);
    try test_runtime.expect_value(call(rt, "Iterator.prototype.some", try values_of(rt, &items), &.{truthy}), true_value);
    try test_runtime.expect_value(call(rt, "Iterator.prototype.some", try values_of(rt, &.{number(0)}), &.{truthy}), false_value);
    try test_runtime.expect_value(call(rt, "Iterator.prototype.every", try values_of(rt, &items), &.{truthy}), false_value);
    try test_runtime.expect_value(call(rt, "Iterator.prototype.every", try values_of(rt, &.{number(1)}), &.{truthy}), true_value);
    try test_runtime.expect_number(call(rt, "Iterator.prototype.find", try values_of(rt, &items), &.{truthy}), 1);
    try test_runtime.expect_value(call(rt, "Iterator.prototype.find", try values_of(rt, &.{number(0)}), &.{truthy}), undefined_value);

    // Errors.
    const names = [_][]const u8{ "Iterator.prototype.map", "Iterator.prototype.filter", "Iterator.prototype.flatMap", "Iterator.prototype.reduce", "Iterator.prototype.forEach", "Iterator.prototype.some", "Iterator.prototype.every", "Iterator.prototype.find" };
    for (names) |name| {
        try test_runtime.expect_thrown(rt, call(rt, name, try values_of(rt, &items), &.{number(1)}), "TypeError");
        try test_runtime.expect_thrown(rt, call(rt, name, number(1), &.{truthy}), "TypeError");
    }
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.prototype.take", try values_of(rt, &items), &.{number(-1)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.prototype.take", try values_of(rt, &items), &.{number(std.math.nan(f64))}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.prototype.drop", try values_of(rt, &items), &.{number(-1)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.prototype.toArray", number(1), &.{}), "TypeError");
    const bad_flat = try test_runtime.call_value(rt, "Iterator.prototype.flatMap", try values_of(rt, &items), &.{truthy});
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.prototype.toArray", bad_flat, &.{}), "TypeError");
}

test "Iterator constructor and Iterator.from" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, call(rt, "Iterator", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Iterator", &.{}), "TypeError");
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2) });
    const from_array = try test_runtime.call_value(rt, "Iterator.from", undefined_value, &.{array});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", try test_runtime.call_value(rt, "Iterator.prototype.toArray", from_array, &.{}), &.{}), "1,2");
    const from_string = try test_runtime.call_value(rt, "Iterator.from", undefined_value, &.{test_runtime.text(rt, "ab")});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", try test_runtime.call_value(rt, "Iterator.prototype.toArray", from_string, &.{}), &.{}), "a,b");
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.from", undefined_value, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.from", undefined_value, &.{undefined_value}), "TypeError");
    // An object with a next method but no Symbol.iterator is wrapped.
    const plain = try test_runtime.call_value(rt, "Object.create", undefined_value, &.{value_module.null_value});
    const wrapped = test_runtime.call(rt, "Iterator.from", undefined_value, &.{plain});
    _ = wrapped;
}

test "Iterator.prototype accessors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const prototype = test_runtime.lookup(rt, "Iterator.prototype");
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Iterator.prototype.constructor", prototype), test_runtime.lookup(rt, "Iterator"));
}

test "the GeneratorFunction, AsyncGeneratorFunction and AsyncFunction constructors throw an EvalError" {
    const iterator = @import("iterator.zig");
    const json_test = @import("json.test.zig");
    const object = @import("../object.zig");
    const platform_module = @import("../platform.zig");
    const realm = @import("../realm.zig");
    const runtime_state = @import("../runtime-state.zig");
    const string = @import("../string.zig");
    var platform: platform_module.Platform = undefined;
    const rt = json_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const body = [_]value_module.Value{string.string_from_latin1(rt, "return 1")};
    const expected = runtime_state.intrinsic(rt, .eval_error_prototype);
    try testing.expectError(error.Thrown, json_test.call_body(rt, iterator.generator_function_constructor, &body));
    try testing.expectEqual(expected, try object.get_prototype_of(rt, rt.pending_exception));
    rt.pending_exception = undefined_value;
    try testing.expectError(error.Thrown, json_test.call_body(rt, iterator.async_generator_function_constructor, &body));
    try testing.expectEqual(expected, try object.get_prototype_of(rt, rt.pending_exception));
    rt.pending_exception = undefined_value;
    try testing.expectError(error.Thrown, json_test.call_body(rt, iterator.async_function_constructor, &body));
    try testing.expectEqual(expected, try object.get_prototype_of(rt, rt.pending_exception));
    rt.pending_exception = undefined_value;
}
