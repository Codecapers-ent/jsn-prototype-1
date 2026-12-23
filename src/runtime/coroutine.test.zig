//
// Tests coroutine.zig.
//

const std = @import("std");
const coroutine = @import("coroutine.zig");
const gc = @import("gc.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;

//
// What the test entry function records as it runs.
//
const Progress = struct {
    steps: u64,
    collect: bool,
};

//
// Counts a step, suspends, counts another, collects garbage when asked, suspends again and
// finishes.
//
fn stepping_entry(rt: *Runtime, argument: u64) callconv(coroutine.switch_call) noreturn {
    const progress: *Progress = @ptrFromInt(argument);
    progress.steps += 1;
    coroutine.suspend_coroutine(rt);
    progress.steps += 1;
    if (progress.collect) {
        gc.collect_garbage(rt);
    }
    coroutine.suspend_coroutine(rt);
    progress.steps += 1;
    coroutine.finish_coroutine(rt);
}

//
// What unwinding_entry saw: its return address, and how many frames a stack trace took from it.
//
const Unwound = struct {
    return_address: usize,
    frames: usize,
};

//
// Records its return address and takes a stack trace, as the debug allocator does for each block
// allocated on a coroutine, then finishes.
//
fn unwinding_entry(rt: *Runtime, argument: u64) callconv(coroutine.switch_call) noreturn {
    const unwound: *Unwound = @ptrFromInt(argument);
    unwound.return_address = @returnAddress();
    var addresses: [64]usize = undefined;
    const trace = std.debug.captureCurrentStackTrace(.{}, &addresses);
    unwound.frames = trace.return_addresses.len;
    coroutine.finish_coroutine(rt);
}

test "a coroutine's entry function returns to 0, so a stack trace taken on it ends there" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var unwound: Unwound = .{ .return_address = 1, .frames = 0 };
    const address = coroutine.create_coroutine(rt, &unwinding_entry, @intFromPtr(&unwound));
    coroutine.resume_coroutine(rt, address);
    try testing.expect(coroutine.is_finished(address));
    try testing.expectEqual(@as(usize, 0), unwound.return_address);
    // The trace holds at most the entry function's own frames, and none of the native stack's.
    try testing.expect(unwound.frames < 64);
    coroutine.release_coroutine(rt, address);
    coroutine.release_pooled_stacks(rt);
}

test "record_address_of and stack_top_of place the record at the top of the mapping" {
    const mapping: u64 = 0x10_0000;
    const address = coroutine.record_address_of(mapping);
    try testing.expectEqual(@as(u64, 0), address % 16);
    try testing.expect(address + @sizeOf(coroutine.Coroutine) <= mapping + coroutine.mapping_length);
    try testing.expectEqual(address, coroutine.stack_top_of(address));
}

test "a coroutine runs, suspends, resumes and finishes" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var progress: Progress = .{ .steps = 0, .collect = true };
    const address = coroutine.create_coroutine(rt, &stepping_entry, @intFromPtr(&progress));
    const record: *const coroutine.Coroutine = @ptrFromInt(address);
    try testing.expectEqual(coroutine.coroutine_state.fresh, record.state);
    coroutine.resume_coroutine(rt, address);
    try testing.expectEqual(@as(u64, 1), progress.steps);
    try testing.expectEqual(coroutine.coroutine_state.suspended, record.state);
    try testing.expectEqual(@as(u64, 0), rt.current_coroutine);
    var mark_stack: gc.MarkStack = .empty;
    coroutine.scan_suspended_stack(rt, &mark_stack, address);
    mark_stack.deinit(runtime_state.system_allocator(rt));
    coroutine.resume_coroutine(rt, address);
    try testing.expectEqual(@as(u64, 2), progress.steps);
    coroutine.resume_coroutine(rt, address);
    try testing.expectEqual(@as(u64, 3), progress.steps);
    try testing.expect(coroutine.is_finished(address));
    var finished_stack: gc.MarkStack = .empty;
    coroutine.scan_suspended_stack(rt, &finished_stack, address);
    try testing.expectEqual(@as(usize, 0), finished_stack.items.len);
    coroutine.release_coroutine(rt, address);
    try testing.expectEqual(address, rt.free_coroutine_stacks);
    var reused_progress: Progress = .{ .steps = 0, .collect = false };
    const reused = coroutine.create_coroutine(rt, &stepping_entry, @intFromPtr(&reused_progress));
    try testing.expectEqual(address, reused);
    try testing.expectEqual(@as(u64, 0), rt.free_coroutine_stacks);
    coroutine.release_coroutine(rt, reused);
    coroutine.release_pooled_stacks(rt);
    try testing.expectEqual(@as(u64, 0), rt.free_coroutine_stacks);
}

test "release_coroutine unmaps stacks once the pool is full" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var progress: Progress = .{ .steps = 0, .collect = false };
    var addresses: [coroutine.pooled_stack_max + 1]u64 = undefined;
    for (&addresses) |*slot| {
        slot.* = coroutine.create_coroutine(rt, &stepping_entry, @intFromPtr(&progress));
    }
    for (addresses) |address| {
        coroutine.release_coroutine(rt, address);
    }
    var pooled_count: u64 = 0;
    var pooled = rt.free_coroutine_stacks;
    while (pooled != 0) {
        pooled_count += 1;
        const record: *const coroutine.Coroutine = @ptrFromInt(pooled);
        pooled = record.next_free;
    }
    try testing.expectEqual(coroutine.pooled_stack_max, pooled_count);
    coroutine.release_pooled_stacks(rt);
}
