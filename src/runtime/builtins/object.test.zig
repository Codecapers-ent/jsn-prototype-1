//
// Tests of object.zig (the Object constructor and Object.prototype), through the shared test
// runtime.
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

//
// Returns the length property of an array as a number.
//
fn length_of(rt: *@import("../runtime-state.zig").Runtime, array: value_module.Value) !f64 {
    const length = try object.get_property(rt, array, object.key_from_bytes(rt, "length"));
    return value_module.to_number_unchecked(length);
}

test "Object static functions read, define and lock properties" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const key = test_runtime.text(rt, "a");
    try object.set_property(rt, target, object.key_from_bytes(rt, "a"), number(1));
    try testing.expectEqual(@as(f64, 1), try length_of(rt, try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{target})));
    try testing.expectEqual(@as(f64, 1), try length_of(rt, try test_runtime.call_value(rt, "Object.values", undefined_value, &.{target})));
    const entries = try test_runtime.call_value(rt, "Object.entries", undefined_value, &.{target});
    try testing.expectEqual(@as(f64, 1), try length_of(rt, entries));
    const back = try test_runtime.call_value(rt, "Object.fromEntries", undefined_value, &.{entries});
    try test_runtime.expect_value(call(rt, "Object.hasOwn", undefined_value, &.{ back, key }), true_value);
    try test_runtime.expect_value(call(rt, "Object.prototype.hasOwnProperty", target, &.{key}), true_value);
    try test_runtime.expect_value(call(rt, "Object.prototype.propertyIsEnumerable", target, &.{key}), true_value);
    try test_runtime.expect_value(call(rt, "Object.prototype.propertyIsEnumerable", target, &.{test_runtime.text(rt, "z")}), false_value);
    const copy = object.create_plain_object(rt);
    try test_runtime.expect_value(call(rt, "Object.assign", undefined_value, &.{ copy, target, undefined_value }), copy);
    try test_runtime.expect_value(call(rt, "Object.is", undefined_value, &.{ number(0), number(-0.0) }), false_value);
    try test_runtime.expect_value(call(rt, "Object.is", undefined_value, &.{ number(std.math.nan(f64)), number(std.math.nan(f64)) }), true_value);
    const descriptor = try test_runtime.call_value(rt, "Object.getOwnPropertyDescriptor", undefined_value, &.{ target, key });
    try test_runtime.expect_value(call(rt, "Object.defineProperty", undefined_value, &.{ copy, test_runtime.text(rt, "b"), descriptor }), copy);
    const descriptors = try test_runtime.call_value(rt, "Object.getOwnPropertyDescriptors", undefined_value, &.{target});
    _ = try test_runtime.call_value(rt, "Object.defineProperties", undefined_value, &.{ copy, descriptors });
    try test_runtime.expect_thrown(rt, call(rt, "Object.defineProperty", undefined_value, &.{ number(1), key, descriptor }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Object.defineProperty", undefined_value, &.{ copy, key, number(1) }), "TypeError");
    try testing.expectEqual(@as(f64, 2), try length_of(rt, try test_runtime.call_value(rt, "Object.getOwnPropertyNames", undefined_value, &.{copy})));
    try testing.expectEqual(@as(f64, 0), try length_of(rt, try test_runtime.call_value(rt, "Object.getOwnPropertySymbols", undefined_value, &.{copy})));
    try test_runtime.expect_value(call(rt, "Object.isExtensible", undefined_value, &.{copy}), true_value);
    try test_runtime.expect_value(call(rt, "Object.isFrozen", undefined_value, &.{copy}), false_value);
    try test_runtime.expect_value(call(rt, "Object.isSealed", undefined_value, &.{copy}), false_value);
    _ = try test_runtime.call_value(rt, "Object.seal", undefined_value, &.{copy});
    try test_runtime.expect_value(call(rt, "Object.isSealed", undefined_value, &.{copy}), true_value);
    _ = try test_runtime.call_value(rt, "Object.freeze", undefined_value, &.{copy});
    try test_runtime.expect_value(call(rt, "Object.isFrozen", undefined_value, &.{copy}), true_value);
    _ = try test_runtime.call_value(rt, "Object.preventExtensions", undefined_value, &.{target});
    try test_runtime.expect_value(call(rt, "Object.isExtensible", undefined_value, &.{target}), false_value);
    try test_runtime.expect_value(call(rt, "Object.isFrozen", undefined_value, &.{number(1)}), true_value);
    try test_runtime.expect_value(call(rt, "Object.freeze", undefined_value, &.{number(1)}), number(1));
    try test_runtime.expect_thrown(rt, call(rt, "Object.keys", undefined_value, &.{undefined_value}), "TypeError");
}

test "Object prototypes, create and the Object.prototype methods" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const parent = object.create_plain_object(rt);
    const child = try test_runtime.call_value(rt, "Object.create", undefined_value, &.{parent});
    try test_runtime.expect_value(call(rt, "Object.getPrototypeOf", undefined_value, &.{child}), parent);
    try test_runtime.expect_value(call(rt, "Object.prototype.isPrototypeOf", parent, &.{child}), true_value);
    try test_runtime.expect_value(call(rt, "Object.prototype.isPrototypeOf", parent, &.{number(1)}), false_value);
    try test_runtime.expect_value(call(rt, "Object.setPrototypeOf", undefined_value, &.{ child, value_module.null_value }), child);
    try test_runtime.expect_value(call(rt, "Object.getPrototypeOf", undefined_value, &.{child}), value_module.null_value);
    try test_runtime.expect_thrown(rt, call(rt, "Object.create", undefined_value, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Object.setPrototypeOf", undefined_value, &.{ child, number(1) }), "TypeError");
    _ = try test_runtime.call_value(rt, "Object.setPrototypeOf", undefined_value, &.{ child, parent });
    try test_runtime.expect_thrown(rt, call(rt, "Object.setPrototypeOf", undefined_value, &.{ parent, child }), "TypeError");
    try test_runtime.expect_text(rt, call(rt, "Object.prototype.toString", parent, &.{}), "[object Object]");
    try test_runtime.expect_text(rt, call(rt, "Object.prototype.toString", undefined_value, &.{}), "[object Undefined]");
    try test_runtime.expect_text(rt, call(rt, "Object.prototype.toString", value_module.null_value, &.{}), "[object Null]");
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{});
    try test_runtime.expect_text(rt, call(rt, "Object.prototype.toString", array, &.{}), "[object Array]");
    try test_runtime.expect_text(rt, call(rt, "Object.prototype.toLocaleString", parent, &.{}), "[object Object]");
    try test_runtime.expect_value(call(rt, "Object.prototype.valueOf", parent, &.{}), parent);
    try test_runtime.expect_thrown(rt, call(rt, "Object.prototype.valueOf", undefined_value, &.{}), "TypeError");
    const grouped = try test_runtime.call_value(rt, "Object.groupBy", undefined_value, &.{ array, test_runtime.lookup(rt, "Math.max") });
    try testing.expect(value_module.is_object(grouped));
    const made = test_runtime.construct(rt, "Object", &.{});
    try testing.expect(value_module.is_object(made.value));
    const wrapped = try test_runtime.call_value(rt, "Object", undefined_value, &.{number(1)});
    try testing.expect(value_module.is_object(wrapped));
}
