//
// Tests realm.zig.
//

const std = @import("std");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const imports_none: [1]u64 = .{0};

test "runtime_mapping_length covers a Runtime in whole mapping units" {
    const length = realm.runtime_mapping_length();
    try testing.expect(length >= @sizeOf(runtime_state.Runtime));
    try testing.expectEqual(@as(u64, 0), length % platform_module.mapping_granularity);
}

test "create_runtime fills names, well-known symbols and intrinsics; destroy frees all" {
    var platform: platform_module.Platform = undefined;
    platform_module.init_platform(&platform, .linux, &imports_none);
    const rt = realm.create_runtime(&platform, @frameAddress());
    try testing.expectEqual(value_module.undefined_value, rt.pending_exception);
    try testing.expectEqual(@as(?*const @import("program-info.zig").ProgramInfo, null), rt.program);
    try testing.expectEqual(@as(u64, 1), rt.random_state[0] & 1);
    for (rt.names, 0..) |name, position| {
        const text = runtime_state.name_text(@enumFromInt(position));
        try testing.expect(string.equals_latin1(rt, name, text));
    }
    for (rt.symbols, realm.well_known_descriptions) |slot, description| {
        try testing.expect(string.equals_latin1(rt, symbol.description_of(slot), description));
    }
    for (rt.intrinsics) |value| {
        try testing.expect(value_module.is_object(value));
    }
    try testing.expectEqual(@as(u64, 0), realm.destroy_runtime(rt));
}

test "__create_runtime_seed keeps the first state word odd" {
    var platform: platform_module.Platform = undefined;
    platform_module.init_platform(&platform, .linux, &imports_none);
    const rt = realm.create_runtime(&platform, @frameAddress());
    defer _ = realm.destroy_runtime(rt);
    for (0..4) |_| {
        realm.__create_runtime_seed(rt);
        try testing.expectEqual(@as(u64, 1), rt.random_state[0] & 1);
    }
}
