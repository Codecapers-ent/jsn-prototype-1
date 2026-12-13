//
// Tests for runtime.zig.
//

const std = @import("std");
const runtime = @import("runtime.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;

test "report_uncaught returns exit status 1 for a primitive and for an object" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    //
    // A descriptor no file has makes the report's write fail quietly, so the test writes nothing to
    // standard error, which the build runner would count against the test step.
    //
    rt.platform.standard_error = 999_999;
    try testing.expectEqual(@as(u8, 1), runtime.report_uncaught(rt, test_runtime.number(42)));
    const error_value = test_runtime.construct(rt, "Error", &.{test_runtime.text(rt, "boom")});
    try testing.expectEqual(@as(u8, 1), runtime.report_uncaught(rt, error_value.value));
    try testing.expectEqual(value_module.undefined_value, rt.pending_exception);
}
