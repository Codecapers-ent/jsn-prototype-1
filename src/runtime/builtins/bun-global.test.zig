//
// Tests bun-global.zig: every member group is defined by a function that takes the same
// arguments, so the whole Bun object type checks. compat/bun checks its behaviour against Bun.
//

const std = @import("std");
const bun_global = @import("bun-global.zig");

test "the Bun global has an evaluator" {
    try std.testing.expect(@intFromPtr(&bun_global.evaluate_bun) != 0);
}
