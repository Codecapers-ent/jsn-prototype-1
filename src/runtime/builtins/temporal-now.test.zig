//
// Tests for temporal-now.zig: Temporal.Now.instant and Temporal.Now.timeZoneId through the
// shared test runtime, whose host is in UTC.
//

const std = @import("std");
const runtime_state = @import("../runtime-state.zig");
const temporal_instant = @import("temporal-instant.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const undefined_value = value_module.undefined_value;

test "the current instant and time zone" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const now = try test_runtime.call_value(rt, "Temporal.Now.instant", undefined_value, &.{});
    try std.testing.expect(temporal_instant.epoch_of(now) > 1_700_000_000_000_000_000);
    const zone = try test_runtime.call_value(rt, "Temporal.Now.timeZoneId", undefined_value, &.{});
    try std.testing.expect(value_module.is_string(zone));
    _ = runtime_state;
}
