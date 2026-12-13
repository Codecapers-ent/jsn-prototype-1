//
// Tests for proxy.zig.
//

const std = @import("std");
const object = @import("object.zig");
const platform_module = @import("platform.zig");
const proxy = @import("proxy.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;

const imports_none: [1]u64 = .{0};

//
// Makes a runtime on the host for one test.
//
pub fn create_test_runtime(platform: *platform_module.Platform) *Runtime {
    platform_module.init_platform(platform, .linux, &imports_none);
    return realm.create_runtime(platform, @frameAddress());
}

test "find_key finds a key or returns null" {
    try testing.expectEqual(@as(?usize, 1), proxy.find_key(&.{ 1, 2 }, 2));
    try testing.expectEqual(@as(?usize, null), proxy.find_key(&.{1}, 3));
}

test "a proxy without traps forwards every internal method to its target" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const target = object.create_plain_object(rt);
    const handler = object.create_plain_object(rt);
    const made = try proxy.create(rt, target, handler);
    const key = object.key_from_bytes(rt, "a");
    try object.set_property(rt, made, key, value_module.from_number(1));
    try testing.expectEqual(value_module.from_number(1), try object.get_property(rt, target, key));
    try testing.expectEqual(value_module.from_number(1), try object.get_property(rt, made, key));
    try testing.expect(try object.has_property(rt, made, key));
    try testing.expectEqual(@as(u64, 1), (try object.own_property_keys(rt, made)).count);
    try testing.expect(try object.delete(rt, made, key));
    try testing.expect(!try object.has_property(rt, target, key));
    try testing.expect(try object.is_extensible(rt, made));
    try testing.expect(try object.prevent_extensions(rt, made));
    try testing.expect(!try object.is_extensible(rt, target));
    try testing.expectEqual(try object.get_prototype_of(rt, target), try object.get_prototype_of(rt, made));
}

test "a revoked proxy throws on every operation and is no array" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const target = object.create_plain_object(rt);
    const made = try proxy.create(rt, target, object.create_plain_object(rt));
    proxy.revoke(made);
    try testing.expectEqual(value_module.null_value, proxy.target_of(made));
    try testing.expectError(error.Thrown, object.get_prototype_of(rt, made));
    try testing.expect(!object.is_array(made));
}

test "create refuses a primitive target or handler" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const target = object.create_plain_object(rt);
    try testing.expectError(error.Thrown, proxy.create(rt, target, value_module.undefined_value));
    try testing.expectError(error.Thrown, proxy.create(rt, value_module.null_value, target));
}

test "complete_descriptor fills a generic descriptor as a data descriptor" {
    var descriptor: object.PropertyDescriptor = .{};
    proxy.complete_descriptor(&descriptor);
    try testing.expect(object.is_data_descriptor(&descriptor));
    try testing.expect(proxy.is_non_configurable(&descriptor));
    var accessor: object.PropertyDescriptor = .{ .fields = object.descriptor_field.has_get };
    proxy.complete_descriptor(&accessor);
    try testing.expect(object.is_accessor_descriptor(&accessor));
}

const test_runtime = @import("test-runtime.zig");
const function = @import("function.zig");

//
// Makes a handler whose traps named in `traps` are the built-ins at the paths in `paths`.
//
fn handler_with(rt: *Runtime, traps: []const []const u8, paths: []const []const u8) !value_module.Value {
    const handler = object.create_plain_object(rt);
    for (traps, paths) |trap, path| {
        try object.set_property(rt, handler, object.key_from_bytes(rt, trap), test_runtime.lookup(rt, path));
    }
    return handler;
}

//
// Expects a thrown TypeError and clears it.
//
fn expect_type_error(rt: *Runtime, result: anytype) !void {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = value_module.undefined_value;
        try test_runtime.expect_thrown(rt, .{ .thrown = thrown }, "TypeError");
    }
}

fn freeze(rt: *Runtime, target: value_module.Value) !void {
    _ = try test_runtime.call_value(rt, "Object.freeze", value_module.undefined_value, &.{target});
}

const all_traps = [_][]const u8{
    "getPrototypeOf", "setPrototypeOf", "isExtensible",   "preventExtensions",
    "getOwnPropertyDescriptor", "defineProperty", "has", "get", "set", "deleteProperty",
    "ownKeys", "apply", "construct",
};
const reflect_paths = [_][]const u8{
    "Reflect.getPrototypeOf", "Reflect.setPrototypeOf", "Reflect.isExtensible",
    "Reflect.preventExtensions", "Reflect.getOwnPropertyDescriptor", "Reflect.defineProperty",
    "Reflect.has", "Reflect.get", "Reflect.set", "Reflect.deleteProperty", "Reflect.ownKeys",
    "Reflect.apply", "Reflect.construct",
};

test "traps that forward through Reflect pass every invariant check" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const target = object.create_plain_object(rt);
    const handler = try handler_with(rt, &all_traps, &reflect_paths);
    const made = try proxy.create(rt, target, handler);
    const key = object.key_from_bytes(rt, "a");
    const one = value_module.from_number(1);
    try testing.expect(try object.set(rt, made, key, one, made));
    try testing.expectEqual(one, try object.get_property(rt, made, key));
    try testing.expect(try object.has_property(rt, made, key));
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, made, key, &descriptor));
    try testing.expect(!try object.get_own_property(rt, made, object.key_from_bytes(rt, "zz"), &descriptor));
    try testing.expect(try object.define_own_property(rt, made, object.key_from_bytes(rt, "b"), &descriptor));
    try testing.expectEqual(@as(u64, 2), (try object.own_property_keys(rt, made)).count);
    try testing.expect(try object.delete(rt, made, object.key_from_bytes(rt, "b")));
    const prototype = try object.get_prototype_of(rt, made);
    try testing.expect(try object.set_prototype_of(rt, made, prototype));
    try testing.expect(try object.is_extensible(rt, made));
    try testing.expect(try object.prevent_extensions(rt, made));
    try testing.expect(!try object.is_extensible(rt, made));
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, made));
    try testing.expect(try object.set_prototype_of(rt, made, prototype));
    try testing.expectEqual(@as(u64, 1), (try object.own_property_keys(rt, made)).count);
    try testing.expect(!try object.get_own_property(rt, made, object.key_from_bytes(rt, "zz"), &descriptor));

    // A frozen target: the same traps still pass the non-configurable checks.
    try freeze(rt, target);
    try testing.expect(try object.get_own_property(rt, made, key, &descriptor));
    try testing.expectEqual(one, try object.get_property(rt, made, key));
    try testing.expect(try object.has_property(rt, made, key));
    try testing.expect(!try object.delete(rt, made, key));
    try testing.expect(!try object.set(rt, made, key, value_module.from_number(2), made));

    // Functions: apply and construct forward through Reflect, and without traps.
    const callee = test_runtime.lookup(rt, "Number");
    const callable = try proxy.create(rt, callee, handler);
    try testing.expectEqual(one, try function.call(rt, callable, value_module.undefined_value, &.{one}));
    const constructed = try function.construct(rt, callable, &.{one}, callable);
    try testing.expect(value_module.is_object(constructed));
    const bare = try proxy.create(rt, callee, object.create_plain_object(rt));
    try testing.expectEqual(one, try function.call(rt, bare, value_module.undefined_value, &.{one}));
    try testing.expect(value_module.is_object(try function.construct(rt, bare, &.{one}, bare)));
    try testing.expectEqual(callee, proxy.target_of(bare));
}

test "a trap that is not callable throws, null and undefined forward" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const target = object.create_plain_object(rt);
    const handler = object.create_plain_object(rt);
    try object.set_property(rt, handler, object.key_from_bytes(rt, "get"), value_module.from_number(1));
    try object.set_property(rt, handler, object.key_from_bytes(rt, "has"), value_module.null_value);
    const made = try proxy.create(rt, target, handler);
    try expect_type_error(rt, object.get_property(rt, made, object.key_from_bytes(rt, "a")));
    try testing.expect(!try object.has_property(rt, made, object.key_from_bytes(rt, "a")));
    proxy.revoke(made);
    try expect_type_error(rt, object.has_property(rt, made, object.key_from_bytes(rt, "a")));
}

test "traps that break invariants throw TypeErrors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const key = object.key_from_bytes(rt, "a");
    const one = value_module.from_number(1);

    // A primitive prototype, and a wrong prototype of a non-extensible target.
    {
        const target = object.create_plain_object(rt);
        try expect_type_error(rt, object.get_prototype_of(rt, try proxy.create(rt, target, try handler_with(rt, &.{"getPrototypeOf"}, &.{"Number"}))));
        const made = try proxy.create(rt, target, try handler_with(rt, &.{"getPrototypeOf"}, &.{"Object"}));
        try testing.expectEqual(target, try object.get_prototype_of(rt, made));
        try freeze(rt, target);
        try expect_type_error(rt, object.get_prototype_of(rt, made));
    }
    // setPrototypeOf, isExtensible and preventExtensions that answer true wrongly.
    {
        const target = object.create_plain_object(rt);
        const truthy = try handler_with(rt, &.{ "setPrototypeOf", "isExtensible", "preventExtensions" }, &.{ "Boolean", "Boolean", "Boolean" });
        const made = try proxy.create(rt, target, truthy);
        try testing.expect(try object.set_prototype_of(rt, made, value_module.null_value));
        try expect_type_error(rt, object.prevent_extensions(rt, made));
        try freeze(rt, target);
        try expect_type_error(rt, object.is_extensible(rt, made));
        try expect_type_error(rt, object.set_prototype_of(rt, made, value_module.null_value));
        const falsy = try handler_with(rt, &.{ "setPrototypeOf", "preventExtensions" }, &.{ "Array.isArray", "Array.isArray" });
        const other = try proxy.create(rt, target, falsy);
        try testing.expect(!try object.set_prototype_of(rt, other, value_module.null_value));
        try testing.expect(!try object.prevent_extensions(rt, other));
    }
    // getOwnPropertyDescriptor: a primitive result, undefined for a frozen property.
    {
        const target = object.create_plain_object(rt);
        try object.set_property(rt, target, key, one);
        var descriptor: object.PropertyDescriptor = .{};
        const primitive = try proxy.create(rt, target, try handler_with(rt, &.{"getOwnPropertyDescriptor"}, &.{"Array.isArray"}));
        try expect_type_error(rt, object.get_own_property(rt, primitive, key, &descriptor));
        // Undefined: false for a configurable property of an extensible target.
        const missing = try proxy.create(rt, target, try handler_with(rt, &.{"getOwnPropertyDescriptor"}, &.{"Function.prototype"}));
        try testing.expect(!try object.get_own_property(rt, missing, key, &descriptor));
        try testing.expect(!try object.get_own_property(rt, missing, object.key_from_bytes(rt, "zz"), &descriptor));
        // The target itself as the result: a generic descriptor that completes as
        // non-configurable, which the configurable target property contradicts.
        const generic = try proxy.create(rt, target, try handler_with(rt, &.{"getOwnPropertyDescriptor"}, &.{"Object"}));
        try expect_type_error(rt, object.get_own_property(rt, generic, key, &descriptor));
        try testing.expect(try object.prevent_extensions(rt, target));
        try expect_type_error(rt, object.get_own_property(rt, missing, key, &descriptor));
        try freeze(rt, target);
        try expect_type_error(rt, object.get_own_property(rt, missing, key, &descriptor));
        try expect_type_error(rt, object.get_own_property(rt, generic, key, &descriptor));
    }
    // has false for a frozen property, delete true for a frozen property.
    {
        const target = object.create_plain_object(rt);
        try object.set_property(rt, target, key, one);
        try freeze(rt, target);
        const made = try proxy.create(rt, target, try handler_with(rt, &.{ "has", "deleteProperty", "defineProperty", "set", "get" }, &.{ "Array.isArray", "Boolean", "Boolean", "Boolean", "Object" }));
        try expect_type_error(rt, object.has_property(rt, made, key));
        try expect_type_error(rt, object.delete(rt, made, key));
        var descriptor: object.PropertyDescriptor = .{};
        try expect_type_error(rt, object.define_own_property(rt, made, object.key_from_bytes(rt, "new"), &descriptor));
        try expect_type_error(rt, object.set(rt, made, key, value_module.from_number(2), made));
        try expect_type_error(rt, object.get_property(rt, made, key));
        try testing.expect(!try object.has_property(rt, made, object.key_from_bytes(rt, "new")));
    }
    // ownKeys: a primitive result, a non-key element, and missing keys.
    {
        const target = object.create_plain_object(rt);
        try object.set_property(rt, target, key, one);
        try expect_type_error(rt, object.own_property_keys(rt, try proxy.create(rt, target, try handler_with(rt, &.{"ownKeys"}, &.{"Number"}))));
        try expect_type_error(rt, object.own_property_keys(rt, try proxy.create(rt, target, try handler_with(rt, &.{"ownKeys"}, &.{"Array.of"}))));
        const empty = try proxy.create(rt, target, try handler_with(rt, &.{"ownKeys"}, &.{"Array"}));
        try freeze(rt, target);
        try expect_type_error(rt, object.own_property_keys(rt, empty));
    }
    // apply on a non-callable target, construct returning a primitive.
    {
        const target = object.create_plain_object(rt);
        const made = try proxy.create(rt, target, object.create_plain_object(rt));
        try expect_type_error(rt, function.call(rt, made, value_module.undefined_value, &.{}));
        const callee = test_runtime.lookup(rt, "Object");
        const bad = try proxy.create(rt, callee, try handler_with(rt, &.{"construct"}, &.{"Array.isArray"}));
        try expect_type_error(rt, function.construct(rt, bad, &.{}, bad));
    }
}


test "proxy invariants: non-extensible targets and accessors without getter or setter" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const call = test_runtime.call;
    const text = test_runtime.text;
    const undef = value_module.undefined_value;
    const reflect_set = "Reflect.set";

    const target = test_runtime.construct(rt, "Object", &.{}).value;
    _ = call(rt, reflect_set, undef, &.{ target, text(rt, "a"), test_runtime.number(1) });
    const accessor = test_runtime.construct(rt, "Object", &.{}).value;
    _ = call(rt, reflect_set, undef, &.{ accessor, text(rt, "set"), test_runtime.lookup(rt, "Function.prototype") });
    _ = call(rt, "Object.defineProperty", undef, &.{ target, text(rt, "onlySet"), accessor });
    const getter_only = test_runtime.construct(rt, "Object", &.{}).value;
    _ = call(rt, reflect_set, undef, &.{ getter_only, text(rt, "get"), test_runtime.lookup(rt, "Function.prototype") });
    _ = call(rt, "Object.defineProperty", undef, &.{ target, text(rt, "onlyGet"), getter_only });
    _ = call(rt, "Object.preventExtensions", undef, &.{target});

    const handler = test_runtime.construct(rt, "Object", &.{}).value;
    _ = call(rt, reflect_set, undef, &.{ handler, text(rt, "has"), test_runtime.lookup(rt, "Array.isArray") });
    _ = call(rt, reflect_set, undef, &.{ handler, text(rt, "deleteProperty"), test_runtime.lookup(rt, "Boolean") });
    _ = call(rt, reflect_set, undef, &.{ handler, text(rt, "get"), test_runtime.lookup(rt, "Boolean") });
    _ = call(rt, reflect_set, undef, &.{ handler, text(rt, "set"), test_runtime.lookup(rt, "Boolean") });
    const proxy_value = test_runtime.construct(rt, "Proxy", &.{ target, handler }).value;

    try test_runtime.expect_thrown(rt, call(rt, "Reflect.has", undef, &.{ proxy_value, text(rt, "a") }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Reflect.deleteProperty", undef, &.{ proxy_value, text(rt, "a") }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Reflect.get", undef, &.{ proxy_value, text(rt, "onlySet") }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Reflect.set", undef, &.{ proxy_value, text(rt, "onlyGet"), test_runtime.number(1) }), "TypeError");
}
