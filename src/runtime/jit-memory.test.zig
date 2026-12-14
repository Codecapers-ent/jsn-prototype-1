const std = @import("std");
const test_runtime = @import("test-runtime.zig");
const builtin = @import("builtin");
const jit_memory = @import("jit-memory.zig");
const platform_module = @import("platform.zig");


fn host_platform(platform: *platform_module.Platform) void {
    test_runtime.init_host_platform(platform);
}

test "mapping_length_of rounds up to whole mappings" {
    const granularity = platform_module.mapping_granularity;
    try std.testing.expectEqual(granularity, jit_memory.mapping_length_of(1));
    try std.testing.expectEqual(granularity, jit_memory.mapping_length_of(granularity));
    try std.testing.expectEqual(2 * granularity, jit_memory.mapping_length_of(granularity + 1));
}

test "finish_code makes written code executable" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) {
        return error.SkipZigTest;
    }
    var platform: platform_module.Platform = undefined;
    host_platform(&platform);
    var mapping = jit_memory.map_code(&platform, 16).?;
    defer jit_memory.unmap_code(&platform, &mapping);
    // mov eax, 42; ret
    const code = [_]u8{ 0xB8, 42, 0, 0, 0, 0xC3 };
    @memcpy(mapping.memory[0..code.len], &code);
    try std.testing.expect(jit_memory.finish_code(&platform, &mapping));
    try std.testing.expect(mapping.executable);
    const function: *const fn () callconv(.c) u32 = @ptrCast(mapping.memory);
    try std.testing.expectEqual(@as(u32, 42), function());
}

test "finish_code reports failure where executable memory is not wired" {
    var platform: platform_module.Platform = undefined;
    host_platform(&platform);
    var mapping = jit_memory.map_code(&platform, 16).?;
    defer jit_memory.unmap_code(&platform, &mapping);
    // Windows does not wire executable memory yet; the host's own system unmaps the mapping.
    const host_os = platform.os;
    platform.os = .windows;
    try std.testing.expect(!jit_memory.finish_code(&platform, &mapping));
    platform.os = host_os;
}
