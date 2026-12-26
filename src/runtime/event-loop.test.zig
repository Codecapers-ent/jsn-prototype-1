//
// Tests for event-loop.zig.
//

const std = @import("std");
const array = @import("array.zig");
const async_context = @import("async-context.zig");
const event_loop = @import("event-loop.zig");
const function = @import("function.zig");
const function_info = @import("function-info.zig");
const platform_module = @import("platform.zig");
const promise = @import("promise.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const no_index = runtime_state.no_index;

//
// What the native callbacks below saw: how many times each ran, in order.
//
var calls: u32 = 0;
var order: [16]u8 = undefined;
var order_length: usize = 0;
var last_argument: Value = 0;

fn reset() void {
    calls = 0;
    order_length = 0;
    last_argument = 0;
}

fn record(tag: u8) void {
    calls += 1;
    if (order_length < order.len) {
        order[order_length] = tag;
        order_length += 1;
    }
}

fn callback_a(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ rt, callee, this, new_target };
    if (argument_count > 0) {
        last_argument = arguments[0];
    }
    record('a');
    return undefined_value;
}

fn callback_b(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ rt, callee, this, argument_count, arguments, new_target };
    record('b');
    return undefined_value;
}

fn callback_throws(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ callee, this, argument_count, arguments, new_target };
    record('t');
    return runtime_state.result_of(runtime_state.throw_value(rt, value_module.from_number(7)));
}

// Clears the timer it gets as `this`.
fn callback_clears_self(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ callee, argument_count, arguments, new_target };
    record('c');
    event_loop.clear_timer(rt, this);
    return undefined_value;
}

// Rejects a fresh promise nothing handles.
fn callback_rejects(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ callee, this, argument_count, arguments, new_target };
    record('r');
    const made = promise.create_intrinsic_promise(rt);
    promise.reject_promise(rt, made, value_module.from_number(9));
    return undefined_value;
}

fn native(rt: *Runtime, code: function_info.CompiledFunction) Value {
    return function.create_native_function(rt, code, function.native_name(rt, "f"), 0, .{});
}

test "clamp_delay keeps 1 to delay_max and turns the rest into 1" {
    try testing.expectEqual(@as(f64, 5), event_loop.clamp_delay(5));
    try testing.expectEqual(@as(f64, 1), event_loop.clamp_delay(0));
    try testing.expectEqual(@as(f64, 1), event_loop.clamp_delay(std.math.nan(f64)));
    try testing.expectEqual(@as(f64, 1), event_loop.clamp_delay(event_loop.delay_max + 1));
    try testing.expectEqual(event_loop.delay_max, event_loop.clamp_delay(event_loop.delay_max));
}

//
// Stops the loop's clock at its next reading, as platform.zig's test_monotonic_nanoseconds
// lets a test, and returns that reading in milliseconds.
//
fn freeze_clock(rt: *runtime_state.Runtime) f64 {
    const now = event_loop.update_loop_time(rt);
    set_clock(rt, now);
    return now;
}

//
// Sets the stopped clock to `milliseconds` after the loop started.
//
fn set_clock(rt: *runtime_state.Runtime, milliseconds: f64) void {
    const offset: u64 = @intFromFloat(milliseconds * std.time.ns_per_ms);
    rt.platform.test_monotonic_nanoseconds = rt.loop_start_nanoseconds + offset + 1;
}

test "timers run in order of expiry, lists of one duration share a list" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    const a = native(rt, callback_a);
    const b = native(rt, callback_b);
    const start = freeze_clock(rt);
    // Several durations so the heap sifts both ways.
    _ = event_loop.start_timer(rt, b, 30, undefined_value, false);
    _ = event_loop.start_timer(rt, a, 10, array.create_array_from(rt, &.{value_module.from_number(4)}), false);
    _ = event_loop.start_timer(rt, b, 20, undefined_value, false);
    _ = event_loop.start_timer(rt, a, 10, undefined_value, false);
    _ = event_loop.start_timer(rt, b, 5, undefined_value, false);
    _ = event_loop.start_timer(rt, b, 40, undefined_value, false);
    try testing.expect(event_loop.is_alive(rt));
    try testing.expectEqual(@as(usize, 5), rt.timer_queue.items.len);
    // Nothing is due yet.
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start));
    try testing.expectEqual(@as(u32, 0), calls);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start + 15));
    try testing.expectEqualStrings("baa", order[0..order_length]);
    try test_runtime.expect_number(.{ .value = last_argument }, 4);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start + 100));
    try testing.expectEqualStrings("baabbb", order[0..order_length]);
    // The fired timers' destroy hooks keep the loop alive until drained.
    try testing.expect(event_loop.is_alive(rt));
    try testing.expectEqual(
        event_loop.Outcome.completed,
        event_loop.drain_destroy_hooks(rt),
    );
    try testing.expect(!event_loop.is_alive(rt));
    try testing.expectEqual(@as(usize, 0), rt.timer_queue.items.len);
    // Freed slots are reused.
    const slots = rt.timer_slots.items.len;
    _ = event_loop.start_timer(rt, a, 1, undefined_value, false);
    try testing.expectEqual(slots, rt.timer_slots.items.len);
    // The loop waits on the operating system's clock again.
    rt.platform.test_monotonic_nanoseconds = 0;
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    try testing.expectEqual(@as(u32, 7), calls);
}

test "a timer starts when it is set, reading the clock afresh as getLibuvNow does" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    const a = native(rt, callback_a);
    const b = native(rt, callback_b);
    const start = freeze_clock(rt);
    // b is set first for 210 ms; a is set 150 ms later in the same turn for 110 ms, so a,
    // due at start + 260, runs after b, due at start + 210.
    _ = event_loop.start_timer(rt, b, 210, undefined_value, false);
    set_clock(rt, start + 150);
    _ = event_loop.start_timer(rt, a, 110, undefined_value, false);
    try testing.expectEqual(start + 150, rt.loop_milliseconds);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start + 300));
    try testing.expectEqualStrings("ba", order[0..order_length]);
}

test "a list whose head is not yet due is pushed back" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    const a = native(rt, callback_a);
    const start = freeze_clock(rt);
    _ = event_loop.start_timer(rt, a, 10, undefined_value, false);
    set_clock(rt, start + 5);
    _ = event_loop.start_timer(rt, a, 10, undefined_value, false);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start + 10));
    try testing.expectEqual(@as(u32, 1), calls);
    try testing.expectEqual(@as(usize, 1), rt.timer_queue.items.len);
    const list = rt.timer_lists.items[rt.timer_queue.items[0]];
    try testing.expectEqual(start + 15, list.expiry_milliseconds);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start + 15));
    try testing.expectEqual(@as(u32, 2), calls);
}

test "clear, refresh, ref and unref by object and by id" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    const a = native(rt, callback_a);
    const start = freeze_clock(rt);
    const first = event_loop.start_timer(rt, a, 10, undefined_value, false);
    const second = event_loop.start_timer(rt, a, 10, undefined_value, false);
    const third = event_loop.start_timer(rt, a, 50, undefined_value, false);
    try testing.expect(event_loop.find_timer(rt, first) != null);
    try testing.expect(event_loop.find_timer(rt, value_module.from_number(1e9)) == null);
    try testing.expect(event_loop.find_timer(rt, test_runtime.text(rt, "x")) == null);
    try testing.expect(event_loop.find_timer(rt, undefined_value) == null);
    const second_slot = event_loop.find_timer(rt, second).?;
    const second_id: f64 = @floatFromInt(rt.timer_slots.items[second_slot].id);
    try testing.expectEqual(second_slot, event_loop.find_timer(rt, value_module.from_number(second_id)).?);

    // unref / ref, repeated calls change nothing.
    const count = rt.referenced_timer_count;
    event_loop.set_timer_referenced(rt, first, false);
    event_loop.set_timer_referenced(rt, first, false);
    try testing.expectEqual(count - 1, rt.referenced_timer_count);
    event_loop.set_timer_referenced(rt, first, true);
    try testing.expectEqual(count, rt.referenced_timer_count);
    event_loop.set_timer_referenced(rt, undefined_value, true);

    // refresh moves the timer to a later start; a list emptied by it goes away.
    set_clock(rt, start + 30);
    event_loop.refresh_timer(rt, third);
    event_loop.refresh_timer(rt, undefined_value);
    // Clear the middle of a list, then its last member.
    event_loop.clear_timer(rt, value_module.from_number(second_id));
    try testing.expect(event_loop.find_timer(rt, second) == null);
    event_loop.clear_timer(rt, second);
    event_loop.clear_timer(rt, first);
    try testing.expectEqual(@as(usize, 1), rt.timer_queue.items.len);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start + 60));
    try testing.expectEqual(@as(u32, 0), calls);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start + 80));
    try testing.expectEqual(@as(u32, 1), calls);
    // A timer that ran is no longer found, and refresh of it does nothing.
    event_loop.refresh_timer(rt, third);
    try testing.expect(event_loop.find_timer(rt, third) == null);
}

test "an interval repeats until its callback clears it" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    const a = native(rt, callback_a);
    const clears = native(rt, callback_clears_self);
    const start = freeze_clock(rt);
    const interval = event_loop.start_timer(rt, a, 10, undefined_value, true);
    _ = event_loop.start_timer(rt, clears, 15, undefined_value, true);
    // The loop's clock moves with the turns, as update_loop_time would move it.
    set_clock(rt, start + 10);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start + 10));
    try testing.expectEqual(@as(u32, 1), calls);
    try testing.expect(event_loop.find_timer(rt, interval) != null);
    set_clock(rt, start + 20);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, start + 20));
    try testing.expectEqualStrings("aca", order[0..order_length]);
    event_loop.clear_timer(rt, interval);
    try testing.expectEqual(
        event_loop.Outcome.completed,
        event_loop.drain_destroy_hooks(rt),
    );
    try testing.expect(!event_loop.is_alive(rt));
}

test "a throwing timer or a rejection nothing handles ends the turn" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    const throws = native(rt, callback_throws);
    const rejects = native(rt, callback_rejects);
    const start = freeze_clock(rt);
    _ = event_loop.start_timer(rt, throws, 1, undefined_value, false);
    // A timer set later in the turn starts when it is set, as getLibuvNow reads it.
    set_clock(rt, start + 1);
    const outcome = event_loop.run_timers(rt, start + 1);
    try test_runtime.expect_number(.{ .value = outcome.uncaught }, 7);
    _ = event_loop.start_timer(rt, rejects, 1, undefined_value, false);
    const rejected = event_loop.run_timers(rt, start + 2);
    try test_runtime.expect_number(.{ .value = rejected.unhandled_rejection }, 9);
    rt.unhandled_rejections.clearRetainingCapacity();
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
}

test "immediates run in order, skip cleared ones and stop on a throw" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    const a = native(rt, callback_a);
    const b = native(rt, callback_b);
    const throws = native(rt, callback_throws);
    const rejects = native(rt, callback_rejects);
    try testing.expect(!event_loop.has_pending_immediates(rt));
    _ = event_loop.queue_immediate(rt, a, array.create_array_from(rt, &.{value_module.from_number(3)}));
    const cleared = event_loop.queue_immediate(rt, b, undefined_value);
    _ = event_loop.queue_immediate(rt, b, undefined_value);
    event_loop.clear_immediate(rt, cleared);
    event_loop.clear_immediate(rt, undefined_value);
    event_loop.clear_immediate(rt, test_runtime.text(rt, "no"));
    try testing.expect(event_loop.has_pending_immediates(rt));
    try testing.expect(event_loop.is_alive(rt));
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_immediates(rt));
    try testing.expectEqualStrings("ab", order[0..order_length]);
    try test_runtime.expect_number(.{ .value = last_argument }, 3);
    try testing.expectEqual(@as(usize, 0), rt.immediates.items.len);
    // Clearing one already run does nothing.
    event_loop.clear_immediate(rt, cleared);

    _ = event_loop.queue_immediate(rt, throws, undefined_value);
    _ = event_loop.queue_immediate(rt, a, undefined_value);
    const outcome = event_loop.run_immediates(rt);
    try test_runtime.expect_number(.{ .value = outcome.uncaught }, 7);
    try testing.expect(event_loop.has_pending_immediates(rt));
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));

    _ = event_loop.queue_immediate(rt, rejects, undefined_value);
    const rejected = event_loop.run_event_loop(rt);
    try test_runtime.expect_number(.{ .value = rejected.unhandled_rejection }, 9);
    rt.unhandled_rejections.clearRetainingCapacity();
}

test "run_event_loop waits for a timer and drains microtasks first" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    const a = native(rt, callback_a);
    const throws = native(rt, callback_throws);
    _ = event_loop.update_loop_time(rt);
    _ = event_loop.start_timer(rt, a, 2, undefined_value, false);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    try testing.expectEqual(@as(u32, 1), calls);

    // A rejection pending before the loop starts.
    const made = promise.create_intrinsic_promise(rt);
    promise.reject_promise(rt, made, value_module.from_number(5));
    const rejected = event_loop.run_event_loop(rt);
    try test_runtime.expect_number(.{ .value = rejected.unhandled_rejection }, 5);
    rt.unhandled_rejections.clearRetainingCapacity();

    // A timer that throws inside the loop's turn.
    _ = event_loop.queue_immediate(rt, a, undefined_value);
    _ = event_loop.start_timer(rt, throws, 1, undefined_value, false);
    rt.loop_milliseconds = 0;
    var outcome = event_loop.run_event_loop(rt);
    while (outcome == .completed and event_loop.is_alive(rt)) {
        outcome = event_loop.run_event_loop(rt);
    }
    try test_runtime.expect_number(.{ .value = outcome.uncaught }, 7);
}

//
// Records a delivered signal's number and stops the loop staying alive for it, as the
// process global's signal hook does when its last listener is removed.
//
fn callback_signal(
    rt: *Runtime,
    callee: Value,
    this: Value,
    argument_count: u64,
    arguments: [*]const Value,
    new_target: Value,
) callconv(.c) Value {
    _ = .{ callee, this, new_target };
    if (argument_count > 0) {
        last_argument = arguments[0];
    }
    record('s');
    rt.signal_listeners = 0;
    return undefined_value;
}

//
// Checks signal listeners keep the loop alive, a recorded signal is delivered to the
// signal hook with its number in the drain, and the loop ends once the hook removes the
// last listener. The pending mask is taken first, because it is shared by the test
// process.
//
test "signals keep the loop alive and reach the signal hook" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    _ = platform_module.take_pending_signals(&rt.platform);
    rt.signal_hook = native(rt, callback_signal);
    rt.signal_listeners = 1;
    try testing.expect(event_loop.is_alive(rt));

    platform_module.record_pending_signal(2);
    try testing.expectEqual(
        event_loop.Outcome.completed,
        event_loop.run_event_loop(rt),
    );
    try testing.expectEqual(@as(u32, 1), calls);
    try testing.expectEqualStrings("s", order[0..order_length]);
    try test_runtime.expect_number(.{ .value = last_argument }, 2);
    try testing.expect(!event_loop.is_alive(rt));

    // With no hook set, a recorded signal stays pending for a later hook.
    rt.signal_hook = undefined_value;
    platform_module.record_pending_signal(15);
    try testing.expectEqual(
        event_loop.Outcome.completed,
        event_loop.drain_microtasks(rt),
    );
    try testing.expectEqual(@as(u32, 1), calls);
    rt.signal_hook = native(rt, callback_signal);
    rt.signal_listeners = 1;
    try testing.expectEqual(
        event_loop.Outcome.completed,
        event_loop.drain_microtasks(rt),
    );
    try testing.expectEqual(@as(u32, 2), calls);
    try test_runtime.expect_number(.{ .value = last_argument }, 15);
}

test "queued destroy hooks keep the loop alive until drained" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try testing.expect(!event_loop.is_alive(rt));
    async_context.queue_destroy(rt, 42);
    try testing.expect(event_loop.is_alive(rt));
    try testing.expectEqual(
        event_loop.Outcome.completed,
        event_loop.drain_destroy_hooks(rt),
    );
    try testing.expect(!async_context.destroy_queued(rt));
    try testing.expect(!event_loop.is_alive(rt));
    try testing.expectEqual(
        event_loop.Outcome.completed,
        event_loop.drain_destroy_hooks(rt),
    );
}

test "the loop records its start and counts timer waits as idle" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    const a = native(rt, callback_a);
    try testing.expectEqual(@as(u64, 0), rt.milestones.loop_start);
    // How long the loop waits for the timer depends on when the system runs it, so the test
    // checks the idle time against the time it measures around the loop, not a fixed figure.
    const before = platform_module.monotonic_nanoseconds(&rt.platform);
    _ = event_loop.start_timer(rt, a, 20, undefined_value, false);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    const after = platform_module.monotonic_nanoseconds(&rt.platform);
    try testing.expectEqual(@as(u32, 1), calls);
    try testing.expect(rt.milestones.loop_start >= before);
    try testing.expect(rt.milestones.loop_idle_nanoseconds <= after - before);
    const started = rt.milestones.loop_start;
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    try testing.expectEqual(started, rt.milestones.loop_start);
    // A wait the loop sleeps through counts as idle time, all of it and no more.
    const idle_before = rt.milestones.loop_idle_nanoseconds;
    const sleep_start = platform_module.monotonic_nanoseconds(&rt.platform);
    event_loop.sleep_idle(rt, 5 * std.time.ns_per_ms);
    const sleep_end = platform_module.monotonic_nanoseconds(&rt.platform);
    try testing.expect(rt.milestones.loop_idle_nanoseconds > idle_before);
    try testing.expect(rt.milestones.loop_idle_nanoseconds - idle_before <= sleep_end - sleep_start);
}

// A message hook: phase 3 rejects a fresh promise nothing handles and says it ran.
fn hook_rejects(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ callee, this, new_target };
    if (argument_count > 0 and arguments[0] == value_module.from_number(3)) {
        record('r');
        const made = promise.create_intrinsic_promise(rt);
        promise.reject_promise(rt, made, value_module.from_number(9));
        return value_module.true_value;
    }
    return value_module.false_value;
}

test "a message port pass ends with the error its hook or a drain gives" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    reset();
    // A hook that throws when the pass starts ends it with the error.
    rt.message_hook = native(rt, callback_throws);
    rt.message_pending = 1;
    try testing.expect(event_loop.has_port_work(rt));
    const thrown = event_loop.run_port_messages(rt);
    try test_runtime.expect_number(.{ .value = thrown.uncaught }, 7);
    // A delivery whose drain finds an unhandled rejection ends the pass with it.
    rt.message_hook = native(rt, hook_rejects);
    rt.message_pending = 0;
    rt.message_closing = 1;
    const rejected = event_loop.run_port_closes(rt);
    try testing.expect(rejected == .unhandled_rejection);
    try testing.expectEqualStrings("tr", order[0..order_length]);
    rt.message_closing = 0;
    rt.unhandled_rejections.clearRetainingCapacity();
    rt.message_hook = undefined_value;
}
