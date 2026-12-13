//
// Tests of proxy-reflect.zig, through the shared test runtime.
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

test "Reflect functions forward to the internal methods and check their target" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const key = test_runtime.text(rt, "a");
    try test_runtime.expect_value(call(rt, "Reflect.set", undefined_value, &.{ target, key, number(1) }), true_value);
    try test_runtime.expect_number(call(rt, "Reflect.get", undefined_value, &.{ target, key }), 1);
    try test_runtime.expect_value(call(rt, "Reflect.has", undefined_value, &.{ target, key }), true_value);
    const descriptor = try test_runtime.call_value(rt, "Reflect.getOwnPropertyDescriptor", undefined_value, &.{ target, key });
    try test_runtime.expect_value(call(rt, "Reflect.defineProperty", undefined_value, &.{ target, test_runtime.text(rt, "b"), descriptor }), true_value);
    const keys = try test_runtime.call_value(rt, "Reflect.ownKeys", undefined_value, &.{target});
    try testing.expect(value_module.is_object(keys));
    try test_runtime.expect_value(call(rt, "Reflect.deleteProperty", undefined_value, &.{ target, key }), true_value);
    try test_runtime.expect_value(call(rt, "Reflect.isExtensible", undefined_value, &.{target}), true_value);
    try test_runtime.expect_value(call(rt, "Reflect.getPrototypeOf", undefined_value, &.{target}), test_runtime.lookup(rt, "Object.prototype"));
    try test_runtime.expect_value(call(rt, "Reflect.setPrototypeOf", undefined_value, &.{ target, value_module.null_value }), true_value);
    try test_runtime.expect_value(call(rt, "Reflect.preventExtensions", undefined_value, &.{target}), true_value);
    try test_runtime.expect_value(call(rt, "Reflect.setPrototypeOf", undefined_value, &.{ target, object.create_plain_object(rt) }), false_value);
    const arguments = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(5) });
    try test_runtime.expect_number(call(rt, "Reflect.apply", undefined_value, &.{ test_runtime.lookup(rt, "Math.max"), undefined_value, arguments }), 5);
    const empty = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{});
    const made = try test_runtime.call_value(rt, "Reflect.construct", undefined_value, &.{ test_runtime.lookup(rt, "Set"), empty });
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Set.prototype.size", made), 0);
    const names = [_][]const u8{ "Reflect.get", "Reflect.set", "Reflect.has", "Reflect.ownKeys", "Reflect.deleteProperty", "Reflect.isExtensible", "Reflect.getPrototypeOf", "Reflect.preventExtensions", "Reflect.getOwnPropertyDescriptor", "Reflect.defineProperty", "Reflect.setPrototypeOf" };
    for (names) |name| {
        try test_runtime.expect_thrown(rt, call(rt, name, undefined_value, &.{ number(1), key }), "TypeError");
    }
    try test_runtime.expect_thrown(rt, call(rt, "Reflect.apply", undefined_value, &.{ number(1), undefined_value, arguments }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Reflect.construct", undefined_value, &.{ number(1), arguments }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Reflect.construct", undefined_value, &.{ test_runtime.lookup(rt, "Set"), arguments, number(1) }), "TypeError");
}

test "Proxy needs new and Proxy.revocable returns a revoke function" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const handler = object.create_plain_object(rt);
    try test_runtime.expect_thrown(rt, call(rt, "Proxy", undefined_value, &.{ target, handler }), "TypeError");
    const made = test_runtime.construct(rt, "Proxy", &.{ target, handler });
    try testing.expect(value_module.is_object(made.value));
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Proxy", &.{ number(1), handler }), "TypeError");
    const record = try test_runtime.call_value(rt, "Proxy.revocable", undefined_value, &.{ target, handler });
    const revoke = try object.get_property(rt, record, object.key_from_bytes(rt, "revoke"));
    const proxy_value = try object.get_property(rt, record, object.key_from_bytes(rt, "proxy"));
    _ = try @import("../function.zig").call(rt, revoke, undefined_value, &.{});
    _ = try @import("../function.zig").call(rt, revoke, undefined_value, &.{});
    try test_runtime.expect_thrown(rt, call(rt, "Reflect.get", undefined_value, &.{ proxy_value, test_runtime.text(rt, "a") }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Proxy.revocable", undefined_value, &.{ number(1), handler }), "TypeError");
}
