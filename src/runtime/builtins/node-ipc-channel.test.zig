//
// Tests of node-ipc-channel.zig: the IPC channel of node's child_process.
//

const std = @import("std");
const ipc_channel = @import("node-ipc-channel.zig");

const testing = std.testing;

test "the internal prefix is node's" {
    try testing.expectEqualStrings("NODE_", ipc_channel.internal_prefix);
}
