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

test "normalize folds a leading parent and refuses a path that does not fit" {
    var buffer: [4]u8 = undefined;
    try testing.expectEqualStrings("b", elements.normalize(&buffer, "a/../b").?);
    try testing.expect(elements.normalize(&buffer, "abcdef") == null);
}

test "super property get and set use the home object's prototype" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const base = object.create_plain_object(rt);
    const home = object.create_plain_object(rt);
    _ = try object.set_prototype_of(rt, home, base);
    const this = object.create_plain_object(rt);
    const key = object.key_from_bytes(rt, "p");
    const one = value_module.from_number(1);
    try testing.expectEqual(one, elements.jsn_set_super_property(rt, home, this, key, one));
    // The write lands on the receiver, so the base still has no `p`.
    try testing.expectEqual(one, try object.get(rt, this, key, this));
    try testing.expectEqual(value_module.undefined_value, elements.jsn_get_super_property(rt, home, this, key));
    _ = try object.set_prototype_of(rt, home, value_module.null_value);
    try testing.expectEqual(value_module.exception_value, elements.jsn_get_super_property(rt, home, this, key));
    _ = promise.take_exception(rt);
    // A frozen receiver refuses the write, which a strict super assignment throws.
    _ = try object.set_prototype_of(rt, home, base);
    _ = try object.set_integrity_level(rt, this, true);
    try testing.expectEqual(value_module.exception_value, elements.jsn_set_super_property(rt, home, this, key, one));
    _ = promise.take_exception(rt);
}

test "template objects are made once with cooked, undefined and raw parts" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    // Two parts: cooked "a" raw "a"; cooked undefined raw "\\u".
    const record = [_]u64{ 2, 1, 1, 'a' | ('a' << 8), std.math.maxInt(u64), 2, '\\' | ('u' << 8) };
    var cell: value_module.Value = 0;
    const strings = elements.jsn_template_object(rt, @intFromPtr(&cell), @intFromPtr(&record));
    try testing.expectEqual(strings, cell);
    try testing.expectEqual(strings, elements.jsn_template_object(rt, @intFromPtr(&cell), 0));
    try testing.expectEqual(value_module.undefined_value, try object.get(rt, strings, object.index_key(1), strings));
}

test "arguments objects hold the values and a length" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const values = [_]value_module.Value{ value_module.from_number(4), value_module.from_number(5) };
    const arguments = elements.jsn_arguments_create(rt, 2, @intFromPtr(&values), value_module.undefined_value);
    try testing.expectEqual(values[1], try object.get(rt, arguments, object.index_key(1), arguments));
    const length = try object.get(rt, arguments, runtime_state.name_value(rt, .length), arguments);
    try testing.expectEqual(value_module.from_number(2), length);
}
