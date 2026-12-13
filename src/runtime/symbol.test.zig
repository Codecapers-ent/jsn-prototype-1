//
// Tests symbol.zig.
//

const std = @import("std");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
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

test "create_symbol makes distinct public symbols with their description" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const description = string.string_from_latin1(rt, "tag");
    const first = symbol.create_symbol(rt, description);
    const second = symbol.create_symbol(rt, value_module.undefined_value);
    try testing.expect(value_module.is_symbol(first));
    try testing.expect(first != second);
    try testing.expectEqual(description, symbol.description_of(first));
    try testing.expectEqual(value_module.undefined_value, symbol.description_of(second));
    try testing.expect(!symbol.is_private(first));
    try testing.expect(symbol.hash_of(first) != symbol.hash_of(second));
}

test "create_private_name sets the private bit and keeps the hash's low bits" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const name = symbol.create_private_name(rt, string.string_from_latin1(rt, "#x"));
    try testing.expect(symbol.is_private(name));
    try testing.expect(string.equals_latin1(rt, symbol.description_of(name), "#x"));
    const cell: *const symbol.SymbolCell = @ptrFromInt(value_module.pointer_of(name));
    try testing.expectEqual(@as(u32, @truncate(cell.hash)), symbol.hash_of(name));
}
