//
// Tests exports-elements.zig.
//

const std = @import("std");
const elements = @import("exports-elements.zig");
const object = @import("object.zig");
const platform_module = @import("platform.zig");
const promise = @import("promise.zig");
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

test "private fields are defined once, read and written" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const name = elements.jsn_private_name_create(rt, @intFromPtr("#x"), 2);
    const target = object.create_plain_object(rt);
    const one = value_module.from_number(1);
    const two = value_module.from_number(2);
    try testing.expectEqual(value_module.false_value, elements.jsn_private_in(rt, name, target));
    try testing.expectEqual(value_module.exception_value, elements.jsn_private_get(rt, target, name));
    _ = promise.take_exception(rt);
    try testing.expectEqual(one, elements.jsn_private_define(rt, target, name, one));
    try testing.expectEqual(value_module.exception_value, elements.jsn_private_define(rt, target, name, one));
    _ = promise.take_exception(rt);
    try testing.expectEqual(two, elements.jsn_private_set(rt, target, name, two));
    try testing.expectEqual(two, elements.jsn_private_get(rt, target, name));
    try testing.expectEqual(value_module.true_value, elements.jsn_private_in(rt, name, target));
}

test "normalize folds dot segments" {
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("/a/c.mjs", elements.normalize(&buffer, "/a/b/../c.mjs").?);
    try testing.expectEqualStrings("a/c", elements.normalize(&buffer, "./a/./c").?);
    try testing.expectEqualStrings("../x", elements.normalize(&buffer, "../x").?);
}
