//
// Tests platform-linux.zig.
//

const std = @import("std");
const builtin = @import("builtin");
const platform_linux = @import("platform-linux.zig");

//
// Checks process_id gives the id the test process has.
//
test "process_id gives the process's id" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    try std.testing.expectEqual(@as(u32, @intCast(std.os.linux.getpid())), platform_linux.process_id());
}
