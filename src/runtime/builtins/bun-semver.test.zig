//
// Tests bun-semver.zig: the functions of Bun.semver on a runtime.
//

const std = @import("std");
const bun_semver = @import("bun-semver.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

test "satisfies and order read their arguments as text" {
    var held: test_runtime.TestRuntime = undefined;
    held.init();
    defer held.deinit();
    const rt = held.rt;
    const bun = object.create_plain_object(rt);
    try bun_semver.define_semver(rt, bun, node_shared.make_state(rt));
    const semver = try node_shared.property(rt, bun, "semver");
    const version = test_runtime.text(rt, "1.2.3");
    const range = test_runtime.text(rt, "^1.0.0");
    const found = try node_shared.call_method(rt, semver, "satisfies", &.{ version, range });
    try testing.expectEqual(value_module.true_value, found);
    const other = test_runtime.text(rt, "1.10.0");
    const order = try node_shared.call_method(rt, semver, "order", &.{ version, other });
    try testing.expectEqual(value_module.from_number(-1), order);
    const invalid = node_shared.call_method(rt, semver, "order", &.{ range, other });
    try testing.expectError(error.Thrown, invalid);
}
