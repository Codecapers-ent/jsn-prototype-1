//
// Tests for bigint-exports.zig.
//

const std = @import("std");
const bigint = @import("bigint.zig");
const bigint_exports = @import("bigint-exports.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Value = value_module.Value;

test "jsn_bigint_constant parses a literal once and caches it in its cell" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    var cell: Value = 0;
    const literal = "0x1_fn";
    const first = bigint_exports.jsn_bigint_constant(rt, @intFromPtr(&cell), @intFromPtr(literal.ptr), literal.len);
    try testing.expect(value_module.is_bigint(first));
    try testing.expectEqual(first, cell);
    try test_runtime.expect_text(rt, .{ .value = bigint.to_string(rt, first, 10) }, "31");
    const other = "7n";
    const second = bigint_exports.jsn_bigint_constant(rt, @intFromPtr(&cell), @intFromPtr(other.ptr), other.len);
    try testing.expectEqual(first, second);
}
