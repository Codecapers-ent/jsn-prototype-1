//
// Unit tests for stack-guard.zig.
//

const std = @import("std");

const stack_guard = @import("stack-guard.zig");

//
// Calls itself until a check refuses, and returns how deep it got, up to `depth_max`.
//
fn descend(depth: u32, depth_max: u32) u32 {
    var frame: [1024]u8 = undefined;
    std.mem.doNotOptimizeAway(&frame);
    if (depth == depth_max) {
        return depth;
    }
    stack_guard.check(.{ .line = depth + 1, .column = 7 }) catch return depth;
    return descend(depth + 1, depth_max);
}

test "a check passes on a thread without a limit" {
    stack_guard.end();
    try stack_guard.check(.{ .line = 1, .column = 1 });
    try std.testing.expectEqual(null, stack_guard.take_exhausted());
}

test "a check refuses before the stack ends and keeps the place in the source" {
    stack_guard.begin(stack_guard.reserve + 256 * 1024);
    defer stack_guard.end();
    const depth = descend(0, 4096);
    try std.testing.expect(depth > 0);
    try std.testing.expect(depth <= 256);
    const location = stack_guard.take_exhausted().?;
    try std.testing.expectEqual(depth + 1, location.line);
    try std.testing.expectEqual(7, location.column);
    try std.testing.expectEqual(null, stack_guard.take_exhausted());
}

test "a check without a place keeps the place of the check before it" {
    stack_guard.begin(stack_guard.reserve + 16);
    defer stack_guard.end();
    try std.testing.expectEqual(0, descend(0, 1));
    _ = stack_guard.take_exhausted();
    try std.testing.expectError(error.OutOfMemory, check_from_a_frame());
    try std.testing.expectEqual(1, stack_guard.take_exhausted().?.line);
}

//
// Calls check_here from under a frame of its own.
//
fn check_from_a_frame() !void {
    var frame: [1024]u8 = undefined;
    std.mem.doNotOptimizeAway(&frame);
    try stack_guard.check_here();
}
