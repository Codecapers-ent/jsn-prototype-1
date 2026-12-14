//
// Tests of the native stack limit.
//

const std = @import("std");
const coroutine = @import("coroutine.zig");
const object = @import("object.zig");
const stack_limit = @import("stack-limit.zig");
const test_runtime = @import("test-runtime.zig");

const testing = std.testing;

test "main_budget_of gives Windows the smaller budget" {
    try testing.expectEqual(stack_limit.main_stack_budget_windows, stack_limit.main_budget_of(.windows));
    try testing.expectEqual(stack_limit.main_stack_budget_unix, stack_limit.main_budget_of(.linux));
    try testing.expectEqual(stack_limit.main_stack_budget_unix, stack_limit.main_budget_of(.macos));
}

test "stack_limit_of is the stack base less the budget on the main stack, or 0 for a low base" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const saved = rt.stack_base;
    defer rt.stack_base = saved;
    rt.stack_base = 1024;
    try testing.expectEqual(@as(u64, 0), stack_limit.stack_limit_of(rt));
    rt.stack_base = 0x4000_0000;
    const budget = stack_limit.main_budget_of(rt.platform.os);
    try testing.expectEqual(0x4000_0000 - budget, stack_limit.stack_limit_of(rt));
    try testing.expect(stack_limit.is_exhausted(rt, 0x4000_0000 - budget - 8));
    try testing.expect(!stack_limit.is_exhausted(rt, 0x4000_0000 - budget));
}

test "stack_limit_of on a coroutine is its mapping above the guard plus the margin" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var record: coroutine.Coroutine = std.mem.zeroes(coroutine.Coroutine);
    record.mapping = 0x10_0000;
    const saved = rt.current_coroutine;
    defer rt.current_coroutine = saved;
    rt.current_coroutine = @intFromPtr(&record);
    try testing.expectEqual(0x10_0000 + coroutine.guard_length + stack_limit.coroutine_stack_margin, stack_limit.stack_limit_of(rt));
}

test "check_stack passes on a healthy stack and throws a RangeError past the limit" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    rt.stack_base = test_runtime.stack_base_of_test();
    try stack_limit.check_stack(rt);
    try object.enter_native(rt);
    object.leave_native(rt);
    rt.stack_base = std.math.maxInt(u64);
    try testing.expectError(error.Thrown, stack_limit.check_stack(rt));
    rt.pending_exception = @import("value.zig").undefined_value;
    try testing.expectError(error.Thrown, object.enter_native(rt));
    try testing.expectEqual(@as(u64, 0), rt.native_depth);
    rt.stack_base = test_runtime.stack_base_of_test();
}
