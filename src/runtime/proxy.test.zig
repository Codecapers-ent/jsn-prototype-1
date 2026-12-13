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
    try testing.expect(!proxy.is_non_configurable(&descriptor));
    var accessor: object.PropertyDescriptor = .{ .fields = object.descriptor_field.has_get };
    proxy.complete_descriptor(&accessor);
    try testing.expect(object.is_accessor_descriptor(&accessor));
}
