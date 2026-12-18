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

const object_module = @import("../object.zig");
const define_module = @import("define.zig");

//
// Reads a property of an object; a throw fails the test.
//
fn get(rt: anytype, target: value_module.Value, name: []const u8) !value_module.Value {
    return object_module.get_property(rt, target, define_module.key_of(rt, name)) catch error.TestUnexpectedThrow;
}

//
// Checks an iterator result: its done flag and, when given, its value.
//
fn expect_result(rt: anytype, outcome: test_runtime.Outcome, value: ?value_module.Value, done: bool) !void {
    const result = switch (outcome) {
        .value => |result| result,
        .thrown => return error.TestUnexpectedThrow,
    };
    try testing.expectEqual(value_module.from_boolean(done), try get(rt, result, "done"));
    try testing.expectEqual(value orelse undefined_value, try get(rt, result, "value"));
}

//
// Calls the getter or setter of an accessor of Iterator.prototype.
//
fn call_accessor(rt: anytype, key: value_module.Value, setter: bool, this: value_module.Value, arguments: []const value_module.Value) test_runtime.Outcome {
    var descriptor: object_module.PropertyDescriptor = .{};
    const found = object_module.get_own_property(rt, test_runtime.lookup(rt, "Iterator.prototype"), key, &descriptor) catch false;
    std.debug.assert(found);
    const function = @import("../function.zig");
    return test_runtime.outcome_of(rt, function.call(rt, if (setter) descriptor.setter else descriptor.getter, this, arguments));
}

test "Iterator as a base class and the Iterator.prototype accessor setters" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const prototype = test_runtime.lookup(rt, "Iterator.prototype");
    // Reflect.construct(Iterator, [], Array): new.target is not Iterator, so it constructs.
    const made = try test_runtime.call_value(rt, "Reflect.construct", undefined_value, &.{
        test_runtime.lookup(rt, "Iterator"),
        try test_runtime.call_value(rt, "Array.of", undefined_value, &.{}),
        test_runtime.lookup(rt, "Array"),
    });
    try test_runtime.expect_value(call(rt, "Object.getPrototypeOf", undefined_value, &.{made}), test_runtime.lookup(rt, "Array.prototype"));
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{made}), false_value);
    const constructor_key = define_module.key_of(rt, "constructor");
    const tag_key = test_runtime.lookup(rt, "Symbol.toStringTag");
    try test_runtime.expect_text(rt, call_accessor(rt, tag_key, false, number(1), &.{}), "Iterator");
    for ([_]value_module.Value{ constructor_key, tag_key }) |key| {
        try test_runtime.expect_thrown(rt, call_accessor(rt, key, true, number(1), &.{number(1)}), "TypeError");
        try test_runtime.expect_thrown(rt, call_accessor(rt, key, true, prototype, &.{number(1)}), "TypeError");
    }
    // On another object the setters define an own data property, then set it.
    const target = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{test_runtime.text(rt, "{}")});
    try test_runtime.expect_value(call_accessor(rt, constructor_key, true, target, &.{number(5)}), undefined_value);
    try test_runtime.expect_value(call_accessor(rt, tag_key, true, target, &.{test_runtime.text(rt, "T")}), undefined_value);
    try testing.expectEqual(number(5), try get(rt, target, "constructor"));
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, object_module.get_property(rt, target, tag_key)), "T");
    try test_runtime.expect_value(call(rt, "Object.prototype.propertyIsEnumerable", target, &.{constructor_key}), true_value);
    try test_runtime.expect_value(call_accessor(rt, constructor_key, true, target, &.{number(6)}), undefined_value);
    try testing.expectEqual(number(6), try get(rt, target, "constructor"));
}

test "Iterator.from wraps an iterator that does not inherit from Iterator.prototype" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const inner = try values_of(rt, &.{ number(1), number(2), number(3) });
    const bound_next = try test_runtime.call_value(rt, "Function.prototype.bind", try get(rt, inner, "next"), &.{inner});
    const plain = try test_runtime.call_value(rt, "Object.create", undefined_value, &.{value_module.null_value});
    try object_module.set_property(rt, plain, define_module.key_of(rt, "next"), bound_next);
    const wrapped = try test_runtime.call_value(rt, "Iterator.from", undefined_value, &.{plain});
    try testing.expect(wrapped != plain);
    const next = try get(rt, wrapped, "next");
    const @"return" = try get(rt, wrapped, "return");
    const function = @import("../function.zig");
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, next, wrapped, &.{})), number(1), false);
    // No return method on the wrapped iterator: done.
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, @"return", wrapped, &.{})), null, true);
    // With one, its result is passed on.
    try object_module.set_property(rt, plain, define_module.key_of(rt, "return"), bound_next);
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, @"return", wrapped, &.{})), number(2), false);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, next, number(1), &.{})), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, @"return", plain, &.{})), "TypeError");
}

test "Iterator helper return, infinite limits and throwing callbacks" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const function = @import("../function.zig");
    const pair = [_]value_module.Value{ number(1), number(2) };
    // return before the first next closes the underlying iterator; after that the helper is done.
    const mapped = try test_runtime.call_value(rt, "Iterator.prototype.map", try values_of(rt, &pair), &.{test_runtime.lookup(rt, "Number")});
    const helper_return = try get(rt, mapped, "return");
    const helper_next = try get(rt, mapped, "next");
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, helper_return, mapped, &.{})), null, true);
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, helper_next, mapped, &.{})), null, true);
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, helper_return, mapped, &.{})), null, true);
    // return in the middle of flatMap closes the inner iterator too.
    const flat = try test_runtime.call_value(rt, "Iterator.prototype.flatMap", try values_of(rt, &pair), &.{test_runtime.lookup(rt, "Array.of")});
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, helper_next, flat, &.{})), number(1), false);
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, helper_return, flat, &.{})), null, true);
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, helper_next, flat, &.{})), null, true);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, helper_next, number(1), &.{})), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, helper_return, try values_of(rt, &pair), &.{})), "TypeError");
    // take(Infinity), drop(Infinity) and drop past the end.
    const join = "Array.prototype.join";
    const all = try test_runtime.call_value(rt, "Iterator.prototype.take", try values_of(rt, &pair), &.{number(std.math.inf(f64))});
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Iterator.prototype.toArray", all, &.{}), &.{}), "1,2");
    const none = try test_runtime.call_value(rt, "Iterator.prototype.drop", try values_of(rt, &pair), &.{number(std.math.inf(f64))});
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Iterator.prototype.toArray", none, &.{}), &.{}), "");
    const past = try test_runtime.call_value(rt, "Iterator.prototype.drop", try values_of(rt, &pair), &.{number(5)});
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Iterator.prototype.toArray", past, &.{}), &.{}), "");
    // A limit that cannot become a number, and a map callback that throws.
    const symbol = try test_runtime.call_value(rt, "Symbol", undefined_value, &.{});
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.prototype.take", try values_of(rt, &pair), &.{symbol}), "TypeError");
    const throwing = try test_runtime.call_value(rt, "Iterator.prototype.map", try values_of(rt, &.{number(0.5)}), &.{test_runtime.lookup(rt, "BigInt")});
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.prototype.toArray", throwing, &.{}), "RangeError");
}

test "Array iterators over array-likes and an incompatible receiver" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const over_string = try test_runtime.call_value(rt, "Array.prototype.values", test_runtime.text(rt, "ab"), &.{});
    const letters = try test_runtime.call_value(rt, "Array.from", undefined_value, &.{over_string});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", letters, &.{}), "a,b");
    const entries = try test_runtime.call_value(rt, "Array.prototype.entries", test_runtime.text(rt, "ab"), &.{});
    const pairs = try test_runtime.call_value(rt, "Array.from", undefined_value, &.{entries});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", pairs, &.{test_runtime.text(rt, "|")}), "0,a|1,b");
    const next = try get(rt, over_string, "next");
    const function = @import("../function.zig");
    const plain = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{test_runtime.text(rt, "{}")});
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, next, plain, &.{})), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, next, number(1), &.{})), "TypeError");
}

test "flatMap closes the underlying iterator when the inner iterator throws" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const function = @import("../function.zig");
    const bind = "Function.prototype.bind";
    // A next or return that throws: BigInt("x") is a SyntaxError.
    const throwing = try test_runtime.call_value(rt, bind, test_runtime.lookup(rt, "BigInt"), &.{ undefined_value, test_runtime.text(rt, "x") });
    const failing_next = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{test_runtime.text(rt, "{}")});
    try object_module.set_property(rt, failing_next, define_module.key_of(rt, "next"), throwing);
    // Object.bind(undefined, holder) returns holder whatever it is called with.
    const returns_failing_next = try test_runtime.call_value(rt, bind, test_runtime.lookup(rt, "Object"), &.{ undefined_value, failing_next });
    const pair = [_]value_module.Value{ number(1), number(2) };
    const flat = try test_runtime.call_value(rt, "Iterator.prototype.flatMap", try values_of(rt, &pair), &.{returns_failing_next});
    try test_runtime.expect_thrown(rt, call(rt, "Iterator.prototype.toArray", flat, &.{}), "SyntaxError");
    // An inner iterator whose return throws: the helper's return throws and the helper is done.
    const step = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{test_runtime.text(rt, "{\"done\":false,\"value\":7}")});
    const failing_return = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{test_runtime.text(rt, "{}")});
    try object_module.set_property(rt, failing_return, define_module.key_of(rt, "next"), try test_runtime.call_value(rt, bind, test_runtime.lookup(rt, "Object"), &.{ undefined_value, step }));
    try object_module.set_property(rt, failing_return, define_module.key_of(rt, "return"), throwing);
    const returns_failing_return = try test_runtime.call_value(rt, bind, test_runtime.lookup(rt, "Object"), &.{ undefined_value, failing_return });
    const closing = try test_runtime.call_value(rt, "Iterator.prototype.flatMap", try values_of(rt, &pair), &.{returns_failing_return});
    const helper_next = try get(rt, closing, "next");
    const helper_return = try get(rt, closing, "return");
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, helper_next, closing, &.{})), number(7), false);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, helper_return, closing, &.{})), "SyntaxError");
    try expect_result(rt, test_runtime.outcome_of(rt, function.call(rt, helper_next, closing, &.{})), null, true);
}

test "Generator and AsyncGenerator methods reject an incompatible receiver" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const function = @import("../function.zig");
    const runtime_state = @import("../runtime-state.zig");
    const generator_prototype = runtime_state.intrinsic(rt, .generator_prototype);
    const async_generator_prototype = runtime_state.intrinsic(rt, .async_generator_prototype);
    inline for (.{ "next", "return", "throw" }) |name| {
        const method = try get(rt, generator_prototype, name);
        try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, method, number(1), &.{})), "TypeError");
        // The async methods return a promise rejected with a TypeError instead of throwing.
        const async_method = try get(rt, async_generator_prototype, name);
        const promise = test_runtime.outcome_of(rt, function.call(rt, async_method, number(1), &.{})).value;
        try test_runtime.expect_text(rt, call(rt, "Object.prototype.toString", promise, &.{}), "[object Promise]");
    }
}

test "Array iterators throw once their typed array's buffer is detached" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const object = @import("../object.zig");
    const bytes = test_runtime.construct(rt, "Uint8Array", &.{number(2)}).value;
    const iterator = try test_runtime.call_value(rt, "Array.prototype.keys", bytes, &.{});
    const next = try get(rt, iterator, "next");
    const function = @import("../function.zig");
    const result = try function.call(rt, next, iterator, &.{});
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, result, object.key_from_bytes(rt, "value"))), 0);
    const buffer = try object.get_property(rt, bytes, object.key_from_bytes(rt, "buffer"));
    _ = try test_runtime.call_value(rt, "ArrayBuffer.prototype.transfer", buffer, &.{});
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, next, iterator, &.{})), "TypeError");
}
