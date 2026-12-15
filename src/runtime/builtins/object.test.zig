//
// Tests of object.zig (the Object constructor and Object.prototype), through the shared test
// runtime.
//

const std = @import("std");
const function = @import("../function.zig");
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

//
// Calls the setter of Object.prototype.__proto__ with `this` and one argument.
//
fn call_proto_setter(rt: *@import("../runtime-state.zig").Runtime, this: value_module.Value, prototype: value_module.Value) test_runtime.Outcome {
    const owner = test_runtime.lookup(rt, "Object.prototype");
    var descriptor: object.PropertyDescriptor = .{};
    const found = object.get_own_property(rt, owner, object.key_from_bytes(rt, "__proto__"), &descriptor) catch false;
    std.debug.assert(found);
    return test_runtime.outcome_of(rt, function.call(rt, descriptor.setter, this, &.{prototype}));
}

test "Object.prototype.toString tags, Object with another new.target and failing static calls" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const to_string = "Object.prototype.toString";
    try test_runtime.expect_text(rt, call(rt, to_string, test_runtime.lookup(rt, "Math.max"), &.{}), "[object Function]");
    const made_error = test_runtime.construct(rt, "Error", &.{});
    try test_runtime.expect_text(rt, call(rt, to_string, made_error.value, &.{}), "[object Error]");
    try test_runtime.expect_text(rt, call(rt, to_string, true_value, &.{}), "[object Boolean]");
    try test_runtime.expect_text(rt, call(rt, to_string, number(1), &.{}), "[object Number]");
    try test_runtime.expect_text(rt, call(rt, to_string, test_runtime.text(rt, "s"), &.{}), "[object String]");
    const date = test_runtime.construct(rt, "Date", &.{number(0)});
    try test_runtime.expect_text(rt, call(rt, to_string, date.value, &.{}), "[object Date]");
    const regexp = test_runtime.construct(rt, "RegExp", &.{test_runtime.text(rt, "a")});
    try test_runtime.expect_text(rt, call(rt, to_string, regexp.value, &.{}), "[object RegExp]");

    // Reflect.construct(Object, [], Array): an ordinary object from Array.prototype.
    const object_constructor = test_runtime.lookup(rt, "Object");
    const array_constructor = test_runtime.lookup(rt, "Array");
    const derived = try function.construct(rt, object_constructor, &.{}, array_constructor);
    try test_runtime.expect_value(call(rt, "Object.getPrototypeOf", undefined_value, &.{derived}), test_runtime.lookup(rt, "Array.prototype"));
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{derived}), false_value);

    // Descriptors with a getter or setter that is not a function.
    const target = object.create_plain_object(rt);
    const key = test_runtime.text(rt, "a");
    const bad_getter = object.create_plain_object(rt);
    try object.set_property(rt, bad_getter, object.key_from_bytes(rt, "get"), number(1));
    try test_runtime.expect_thrown(rt, call(rt, "Object.defineProperty", undefined_value, &.{ target, key, bad_getter }), "TypeError");
    const bad_setter = object.create_plain_object(rt);
    try object.set_property(rt, bad_setter, object.key_from_bytes(rt, "set"), number(1));
    try test_runtime.expect_thrown(rt, call(rt, "Object.defineProperty", undefined_value, &.{ target, key, bad_setter }), "TypeError");

    // Integrity tests on primitives and a non-extensible object with a configurable property.
    try object.set_property(rt, target, object.key_from_bytes(rt, "a"), number(1));
    _ = try test_runtime.call_value(rt, "Object.preventExtensions", undefined_value, &.{target});
    try test_runtime.expect_value(call(rt, "Object.isSealed", undefined_value, &.{target}), false_value);
    try test_runtime.expect_value(call(rt, "Object.isSealed", undefined_value, &.{number(1)}), true_value);
    try test_runtime.expect_value(call(rt, "Object.isExtensible", undefined_value, &.{number(1)}), false_value);
    try test_runtime.expect_thrown(rt, call(rt, "Object.setPrototypeOf", undefined_value, &.{ target, object.create_plain_object(rt) }), "TypeError");

    // Object.fromEntries of nothing and of a non-object entry.
    try test_runtime.expect_thrown(rt, call(rt, "Object.fromEntries", undefined_value, &.{undefined_value}), "TypeError");
    const not_entries = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{number(1)});
    try test_runtime.expect_thrown(rt, call(rt, "Object.fromEntries", undefined_value, &.{not_entries}), "TypeError");

    // A missing own property has no descriptor; an unrelated object is no prototype of another.
    try test_runtime.expect_value(call(rt, "Object.getOwnPropertyDescriptor", undefined_value, &.{ target, test_runtime.text(rt, "z") }), undefined_value);
    try test_runtime.expect_value(call(rt, "Object.prototype.isPrototypeOf", object.create_plain_object(rt), &.{object.create_plain_object(rt)}), false_value);
}

test "Object.prototype.__proto__ reads and sets the prototype" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const object_prototype = test_runtime.lookup(rt, "Object.prototype");
    const plain = object.create_plain_object(rt);
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Object.prototype.__proto__", plain), object_prototype);
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Object.prototype.__proto__", number(1)), test_runtime.lookup(rt, "Number.prototype"));
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Object.prototype.__proto__", undefined_value), "TypeError");

    try test_runtime.expect_thrown(rt, call_proto_setter(rt, value_module.null_value, plain), "TypeError");
    try test_runtime.expect_thrown(rt, call_proto_setter(rt, undefined_value, plain), "TypeError");
    // A prototype that is neither an object nor null, and a primitive this, are ignored.
    try test_runtime.expect_value(call_proto_setter(rt, plain, number(1)), undefined_value);
    try test_runtime.expect_value(call(rt, "Object.getPrototypeOf", undefined_value, &.{plain}), object_prototype);
    try test_runtime.expect_value(call_proto_setter(rt, number(1), plain), undefined_value);
    const parent = object.create_plain_object(rt);
    try test_runtime.expect_value(call_proto_setter(rt, plain, parent), undefined_value);
    try test_runtime.expect_value(call(rt, "Object.getPrototypeOf", undefined_value, &.{plain}), parent);
    // A cycle and a non-extensible object are refused.
    try test_runtime.expect_thrown(rt, call_proto_setter(rt, parent, plain), "TypeError");
    try test_runtime.expect_value(call_proto_setter(rt, plain, value_module.null_value), undefined_value);
    try test_runtime.expect_value(call(rt, "Object.getPrototypeOf", undefined_value, &.{plain}), value_module.null_value);
    _ = try test_runtime.call_value(rt, "Object.preventExtensions", undefined_value, &.{parent});
    try test_runtime.expect_thrown(rt, call_proto_setter(rt, parent, plain), "TypeError");
}

test "Object.groupBy groups items by the callback's result" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const items = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1.5), number(1.2), number(2.3) });
    const grouped = try test_runtime.call_value(rt, "Object.groupBy", undefined_value, &.{ items, test_runtime.lookup(rt, "Math.floor") });
    try test_runtime.expect_value(call(rt, "Object.getPrototypeOf", undefined_value, &.{grouped}), value_module.null_value);
    const ones = try object.get_property(rt, grouped, object.key_from_bytes(rt, "1"));
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", ones, &.{}), "1.5,1.2");
    const twos = try object.get_property(rt, grouped, object.key_from_bytes(rt, "2"));
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", twos, &.{}), "2.3");
    try testing.expectEqual(@as(f64, 2), try length_of(rt, try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{grouped})));
    try test_runtime.expect_thrown(rt, call(rt, "Object.groupBy", undefined_value, &.{ items, number(1) }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Object.groupBy", undefined_value, &.{ undefined_value, test_runtime.lookup(rt, "Math.floor") }), "TypeError");
    // A callback that throws (join with an undefined this) stops the grouping.
    try test_runtime.expect_thrown(rt, call(rt, "Object.groupBy", undefined_value, &.{ items, test_runtime.lookup(rt, "Array.prototype.join") }), "TypeError");
}

test "Object.prototype legacy accessor methods define and look up accessors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const value_of = test_runtime.lookup(rt, "Object.prototype.valueOf");
    const max = test_runtime.lookup(rt, "Math.max");
    const v = test_runtime.text(rt, "v");
    const w = test_runtime.text(rt, "w");
    try test_runtime.expect_value(call(rt, "Object.prototype.__defineGetter__", target, &.{ v, value_of }), undefined_value);
    try testing.expectEqual(target, try object.get_property(rt, target, object.key_from_bytes(rt, "v")));
    try test_runtime.expect_value(call(rt, "Object.prototype.__lookupGetter__", target, &.{v}), value_of);
    try test_runtime.expect_value(call(rt, "Object.prototype.__lookupSetter__", target, &.{v}), undefined_value);
    try test_runtime.expect_value(call(rt, "Object.prototype.__defineSetter__", target, &.{ w, max }), undefined_value);
    try test_runtime.expect_value(call(rt, "Object.prototype.__lookupSetter__", target, &.{w}), max);
    try test_runtime.expect_value(call(rt, "Object.prototype.__lookupGetter__", target, &.{w}), undefined_value);
    try test_runtime.expect_value(call(rt, "Object.prototype.propertyIsEnumerable", target, &.{v}), true_value);

    // Lookups walk the prototype chain; a data property or no property gives undefined.
    const child = try test_runtime.call_value(rt, "Object.create", undefined_value, &.{target});
    try test_runtime.expect_value(call(rt, "Object.prototype.__lookupGetter__", child, &.{v}), value_of);
    try test_runtime.expect_value(call(rt, "Object.prototype.__lookupGetter__", child, &.{test_runtime.text(rt, "nope")}), undefined_value);
    try test_runtime.expect_value(call(rt, "Object.prototype.__lookupGetter__", child, &.{test_runtime.text(rt, "toString")}), undefined_value);

    try test_runtime.expect_thrown(rt, call(rt, "Object.prototype.__defineGetter__", target, &.{ v, number(1) }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Object.prototype.__defineSetter__", target, &.{ v, number(1) }), "TypeError");
}
