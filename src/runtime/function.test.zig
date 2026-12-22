//
// Tests function.zig.
//

const std = @import("std");
const define = @import("builtins/define.zig");
const function = @import("function.zig");
const object = @import("object.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const undefined_value = value_module.undefined_value;

test "prototype_from_constructor throws for a revoked proxy only when it needs the realm" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = test_runtime.lookup(rt, "Object");
    const handler = object.create_object(rt, value_module.null_value);
    const revocable = try test_runtime.call_value(rt, "Proxy.revocable", undefined_value, &.{ target, handler });
    const proxy = try object.get_property(rt, revocable, define.key_of(rt, "proxy"));
    const revoke = try object.get_property(rt, revocable, define.key_of(rt, "revoke"));
    // A live proxy reaches its target's prototype.
    const found = try function.prototype_from_constructor(rt, proxy, .object_prototype);
    try testing.expect(value_module.is_object(found));
    const bound = try test_runtime.call_value(rt, "Function.prototype.bind", proxy, &.{});
    try function.check_function_realm(rt, bound);
    _ = try function.call(rt, revoke, undefined_value, &.{});
    // Revoked, the proxy has no realm, through a bound function too.
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.prototype_from_constructor(rt, proxy, .object_prototype)), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.prototype_from_constructor(rt, bound, .object_prototype)), "TypeError");
    try function.check_function_realm(rt, target);
}

test "super_construct constructs with the active function's parent and defines no field" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const parent = test_runtime.lookup(rt, "Object");
    const active = object.create_object(rt, parent);
    const made = try function.super_construct(rt, active, parent, &.{});
    try testing.expect(value_module.is_object(made));
    const orphan = object.create_object(rt, value_module.null_value);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.super_construct(rt, orphan, parent, &.{})), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.super_call(rt, orphan, parent, &.{})), "TypeError");
}
