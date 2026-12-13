//
// Tests value-array.zig.
//

const std = @import("std");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");
const value_array = @import("value-array.zig");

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

test "allocate_value_array fills every slot with undefined" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const cell = value_array.allocate_value_array(rt, 5);
    try testing.expectEqual(@as(u64, 5), value_array.capacity_of(cell));
    for (value_array.values_of(cell)) |slot| {
        try testing.expectEqual(value_module.undefined_value, slot);
    }
    const empty = value_array.allocate_value_array(rt, 0);
    try testing.expectEqual(@as(usize, 0), value_array.values_of(empty).len);
}

test "capacity_of is 0 for no array" {
    try testing.expectEqual(@as(u64, 0), value_array.capacity_of(0));
}

test "grow_value_array keeps a large enough array and doubles a small one" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const first = value_array.grow_value_array(rt, 0, 0, 1);
    try testing.expectEqual(@as(u64, 4), value_array.capacity_of(first));
    value_array.values_of(first)[0] = value_module.from_number(1);
    value_array.values_of(first)[1] = value_module.from_number(2);
    try testing.expectEqual(first, value_array.grow_value_array(rt, first, 2, 4));
    const grown = value_array.grow_value_array(rt, first, 2, 5);
    try testing.expect(grown != first);
    try testing.expectEqual(@as(u64, 8), value_array.capacity_of(grown));
    try testing.expectEqual(value_module.from_number(1), value_array.values_of(grown)[0]);
    try testing.expectEqual(value_module.from_number(2), value_array.values_of(grown)[1]);
    try testing.expectEqual(value_module.undefined_value, value_array.values_of(grown)[2]);
    const large = value_array.grow_value_array(rt, grown, 0, 100);
    try testing.expectEqual(@as(u64, 100), value_array.capacity_of(large));
}

test "value_array_from copies the values" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const values = [_]value_module.Value{ value_module.true_value, value_module.null_value };
    const cell = value_array.value_array_from(rt, &values);
    try testing.expectEqualSlices(value_module.Value, &values, value_array.values_of(cell));
}
