//
// Tests of node-cluster.zig: node:cluster.
//

const std = @import("std");
const cluster = @import("node-cluster.zig");

const testing = std.testing;

test "the policies are node's" {
    try testing.expectEqual(@as(f64, 1), cluster.sched_none);
    try testing.expectEqual(@as(f64, 2), cluster.sched_rr);
}
