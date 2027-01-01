//
// The event loop, modelled on Node's (lib/internal/timers.js over libuv): timers of one duration
// wait in one list in the order they started, the lists wait in a min-heap keyed by expiry then
// list id, and a list runs every timer of it that is due before the next list. The microtask
// queue (promise jobs and queueMicrotask) drains after module evaluation and after every timer
// and immediate callback; a rejection still unhandled once it drains ends the program. Each turn
// runs the due timers, waits for the next one when no immediate is queued, then runs the
// immediates queued before the turn. Signals the platform handler recorded are delivered in
// the drain, after the tick queue and the jobs of a turn, by calling the runtime's signal
// hook once per signal; signal listeners keep the loop alive, and its wait is capped while
// any exist so a signal is delivered promptly even when the next timer is far off.
//

const std = @import("std");
const array = @import("array.zig");
const async_context = @import("async-context.zig");
const console = @import("builtins/console.zig");
const node_process = @import("builtins/node-process.zig");
const descriptor_reads = @import("descriptor-reads.zig");
const function = @import("function.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const platform_module = @import("platform.zig");
const promise = @import("promise.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Immediate = runtime_state.Immediate;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Timer = runtime_state.Timer;
const TimerList = runtime_state.TimerList;
const TimerObject = object_layout.TimerObject;
const Value = value_module.Value;
const no_index = runtime_state.no_index;
const empty_value = value_module.empty_value;
const undefined_value = value_module.undefined_value;

//
// The longest delay a timer takes, in milliseconds (2^31 - 1, as Node's TIMEOUT_MAX); a delay
// outside 1 to this becomes 1.
//
pub const delay_max: f64 = 2147483647;

//
// How a stretch of JavaScript work ended: normally, with an exception nothing caught, or with a
// promise rejection nothing handled.
//
pub const Outcome = union(enum) {
    completed,
    uncaught: Value,
    unhandled_rejection: Value,
};

//
// Reads the loop's clock: whole milliseconds of the monotonic clock since the runtime started,
// stored in loop_milliseconds for the timers started until the next reading.
//
pub fn update_loop_time(rt: *Runtime) f64 {
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    var elapsed: u64 = 0;
    if (now > rt.loop_start_nanoseconds) {
        elapsed = now - rt.loop_start_nanoseconds;
    }
    const milliseconds: f64 = @floatFromInt(elapsed / std.time.ns_per_ms);
    assert(milliseconds >= rt.loop_milliseconds);
    rt.loop_milliseconds = milliseconds;
    return milliseconds;
}

//
// Node's processTicksAndRejections: the tick queue, then the microtask queue until it is empty,
// again and again while a turn of the tick queue ran something, then the rejections nothing
// handled. The tick queue holds the 'error' events of failed writes and the callbacks of
// process.nextTick, which the process global runs through its tick hook.
//
pub fn drain_microtasks(rt: *Runtime) Outcome {
    return __drain(rt, true);
}

//
// drain_microtasks without the first turn of the tick queue: the microtasks right after the
// entry module, which node runs before any tick (run_program runs the ticks first when the
// entry module was evaluated synchronously).
//
pub fn drain_microtasks_after_ticks(rt: *Runtime) Outcome {
    return __drain(rt, false);
}

//
// The loop of drain_microtasks, which starts with the tick queue when `ticks_first` is set.
//
pub fn __drain(rt: *Runtime, ticks_first: bool) Outcome {
    var run_ticks = ticks_first;
    while (true) {
        // A turn that skips the ticks is followed by one that runs them.
        var ran = !run_ticks;
        if (run_ticks) {
            console.process_failed_writes(rt);
            ran = node_process.run_ticks(rt) catch {
                return .{ .uncaught = promise.take_exception(rt) };
            };
        }
        run_ticks = true;
        // Jobs can queue ticks and fail writes, which the next turn runs.
        const had_jobs = rt.job_queue_head < rt.jobs.items.len;
        if (promise.run_jobs(rt)) |thrown| {
            return .{ .uncaught = thrown };
        }
        // Signals are delivered after the ticks and jobs of a turn, as node's loop
        // delivers them between callbacks; a listener can queue ticks and jobs, which
        // the next turn runs.
        const delivered = deliver_pending_signals(rt) catch {
            return .{ .uncaught = promise.take_exception(rt) };
        };
        if (!ran and !had_jobs and !delivered) {
            if (!rt.standard_output_failed) {
                break;
            }
        }
    }
    if (rt.unhandled_rejections.items.len > 0) {
        const rejected = rt.unhandled_rejections.items[0];
        return .{ .unhandled_rejection = promise.promise_of(rejected).result };
    }
    return .completed;
}

//
// Calls the runtime's signal hook once for each signal the platform handler has recorded
// since the last call, with the signal number as its one argument, in signal number
// order, and returns whether any signal was delivered. When no hook is set the recorded
// signals are left pending, so a signal that arrives before the process global loads is
// delivered once it has. The hook is called directly, as the tick hook is called through
// node-process, because the process global owns what a signal means and this file owns
// when it is delivered.
//
pub fn deliver_pending_signals(rt: *Runtime) runtime_state.Thrown!bool {
    if (rt.signal_hook == undefined_value) {
        return false;
    }
    const pending = platform_module.take_pending_signals(&rt.platform);
    if (pending == 0) {
        return false;
    }
    var signal: u32 = 0;
    while (signal < 64) {
        if (pending & (@as(u64, 1) << @intCast(signal)) != 0) {
            const argument = value_module.from_number(@floatFromInt(signal));
            _ = try function.call(rt, rt.signal_hook, undefined_value, &.{argument});
        }
        signal += 1;
    }
    return true;
}

//
// Converts a delay argument the way Node's Timeout constructor does: a number from 1 to
// delay_max stays, anything else becomes 1.
//
pub fn clamp_delay(delay: f64) f64 {
    if (delay >= 1 and delay <= delay_max) {
        return delay;
    }
    return 1;
}

//
// Starts a timer: takes a free slot, makes its Timeout object (prototype Timeout.prototype) and
// puts it in the list of its duration. Returns the Timeout object.
//
pub fn start_timer(rt: *Runtime, callback: Value, delay: f64, arguments: Value, repeat: bool) Value {
    assert(object.is_callable(callback));
    assert(delay >= 1 and delay <= delay_max);
    const gpa = runtime_state.system_allocator(rt);
    var slot: u32 = @intCast(rt.timer_slots.items.len);
    for (rt.timer_slots.items, 0..) |*timer, position| {
        if (timer.callback == empty_value) {
            slot = @intCast(position);
            break;
        }
    }
    if (slot == rt.timer_slots.items.len) {
        rt.timer_slots.append(gpa, undefined) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        rt.timer_slots.items[slot].callback = empty_value;
    }
    const prototype = runtime_state.intrinsic(rt, .timeout_prototype);
    const made = object.allocate_object(rt, TimerObject, .timeout, prototype);
    const handle = object_layout.value_of_object(&made.object);
    const async_id = async_context.allocate_id(rt, "Timeout", handle);
    const id = rt.next_timer_id;
    rt.next_timer_id += 1;
    made.id = value_module.from_number(@floatFromInt(id));
    made.slot = slot;
    rt.timer_slots.items[slot] = .{
        .id = id,
        .object = object_layout.value_of_object(&made.object),
        .callback = callback,
        .arguments = arguments,
        .start_milliseconds = 0,
        .duration_milliseconds = delay,
        .repeat = @intFromBool(repeat),
        .referenced = 1,
        .async_context = rt.async_context,
        .async_id = async_id,
        .async_trigger_id = rt.async_execution_id,
        .list = no_index,
        .previous = no_index,
        .next = no_index,
    };
    rt.referenced_timer_count += 1;
    insert_timer(rt, slot, get_libuv_now(rt));
    return rt.timer_slots.items[slot].object;
}

//
// binding.getLibuvNow(): Environment::GetNowUint64 (src/env.cc) calls uv_update_time before
// uv_now, so the loop's clock is read afresh, and a timer set late in a turn starts when it
// is set, not when the turn began.
//
pub fn get_libuv_now(rt: *Runtime) f64 {
    return update_loop_time(rt);
}

//
// Node's insert(): records the timer's start and appends it to the list of its duration, making
// the list (due at start + duration, with a new id) when there is none.
//
pub fn insert_timer(rt: *Runtime, slot: u32, start: f64) void {
    const timer = &rt.timer_slots.items[slot];
    assert(timer.list == no_index);
    timer.start_milliseconds = start;
    const list_index = list_for_duration(rt, timer.duration_milliseconds, start);
    const list = &rt.timer_lists.items[list_index];
    timer.list = list_index;
    timer.previous = list.tail;
    timer.next = no_index;
    if (list.tail == no_index) {
        list.head = slot;
    } else {
        rt.timer_slots.items[list.tail].next = slot;
    }
    list.tail = slot;
}

//
// Returns the index of the list of a duration, making one due at start + duration when no list
// of that duration waits.
//
pub fn list_for_duration(rt: *Runtime, duration: f64, start: f64) u32 {
    var free: u32 = @intCast(rt.timer_lists.items.len);
    for (rt.timer_lists.items, 0..) |list, position| {
        if (!list_is_queued(rt, @intCast(position))) {
            if (free == rt.timer_lists.items.len) {
                free = @intCast(position);
            }
            continue;
        }
        if (list.duration_milliseconds == duration) {
            return @intCast(position);
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    if (free == rt.timer_lists.items.len) {
        rt.timer_lists.append(gpa, undefined) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    rt.timer_queue.append(gpa, free) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    rt.timer_lists.items[free] = .{
        .duration_milliseconds = duration,
        .expiry_milliseconds = start + duration,
        .id = rt.next_timer_list_id,
        .head = no_index,
        .tail = no_index,
        .queue_position = @intCast(rt.timer_queue.items.len - 1),
    };
    rt.next_timer_list_id += 1;
    sift_up(rt, rt.timer_lists.items[free].queue_position);
    return free;
}

//
// Returns whether a timer list waits in the queue. A list that empties while its timers run stays
// queued, so timers of its duration set from those callbacks join it as in Node.
//
pub fn list_is_queued(rt: *const Runtime, list_index: u32) bool {
    const position = rt.timer_lists.items[list_index].queue_position;
    if (position >= rt.timer_queue.items.len) {
        return false;
    }
    return rt.timer_queue.items[position] == list_index;
}

//
// Returns whether timer list `left` runs before `right`: earlier expiry, then lower id.
//
pub fn list_runs_before(rt: *const Runtime, left: u32, right: u32) bool {
    const a = &rt.timer_lists.items[left];
    const b = &rt.timer_lists.items[right];
    if (a.expiry_milliseconds != b.expiry_milliseconds) {
        return a.expiry_milliseconds < b.expiry_milliseconds;
    }
    return a.id < b.id;
}

//
// Swaps two entries of the timer queue and updates their lists' positions.
//
pub fn swap_queue_entries(rt: *Runtime, first: u32, second: u32) void {
    const queue = rt.timer_queue.items;
    std.mem.swap(u32, &queue[first], &queue[second]);
    rt.timer_lists.items[queue[first]].queue_position = first;
    rt.timer_lists.items[queue[second]].queue_position = second;
}

//
// Moves a queue entry towards the root while it runs before its parent.
//
pub fn sift_up(rt: *Runtime, start: u32) void {
    var position = start;
    while (position > 0) {
        const parent = (position - 1) / 2;
        if (!list_runs_before(rt, rt.timer_queue.items[position], rt.timer_queue.items[parent])) {
            return;
        }
        swap_queue_entries(rt, position, parent);
        position = parent;
    }
}

//
// Moves a queue entry towards the leaves while a child runs before it.
//
pub fn sift_down(rt: *Runtime, start: u32) void {
    var position = start;
    const count: u32 = @intCast(rt.timer_queue.items.len);
    while (true) {
        var smallest = position;
        const left = position * 2 + 1;
        const right = left + 1;
        const queue = rt.timer_queue.items;
        if (left < count and list_runs_before(rt, queue[left], queue[smallest])) {
            smallest = left;
        }
        if (right < count and list_runs_before(rt, queue[right], queue[smallest])) {
            smallest = right;
        }
        if (smallest == position) {
            return;
        }
        swap_queue_entries(rt, position, smallest);
        position = smallest;
    }
}

//
// Takes a list out of the queue and frees it.
//
pub fn remove_list(rt: *Runtime, list_index: u32) void {
    const position = rt.timer_lists.items[list_index].queue_position;
    const last: u32 = @intCast(rt.timer_queue.items.len - 1);
    assert(rt.timer_queue.items[position] == list_index);
    if (position != last) {
        swap_queue_entries(rt, position, last);
    }
    _ = rt.timer_queue.pop();
    if (position != last) {
        sift_down(rt, position);
        sift_up(rt, position);
    }
    rt.timer_lists.items[list_index].head = no_index;
    rt.timer_lists.items[list_index].tail = no_index;
    rt.timer_lists.items[list_index].id = 0;
}

//
// Takes a timer out of its list; the list stays even when it empties.
//
pub fn unlink_timer(rt: *Runtime, slot: u32) void {
    const timer = &rt.timer_slots.items[slot];
    assert(timer.list != no_index);
    const list = &rt.timer_lists.items[timer.list];
    if (timer.previous == no_index) {
        list.head = timer.next;
    } else {
        rt.timer_slots.items[timer.previous].next = timer.next;
    }
    if (timer.next == no_index) {
        list.tail = timer.previous;
    } else {
        rt.timer_slots.items[timer.next].previous = timer.previous;
    }
    timer.list = no_index;
    timer.previous = no_index;
    timer.next = no_index;
}

//
// Frees a timer's slot and stops it keeping the loop alive.
//
pub fn release_timer(rt: *Runtime, slot: u32) void {
    const timer = &rt.timer_slots.items[slot];
    assert(timer.callback != empty_value);
    if (timer.referenced == 1) {
        rt.referenced_timer_count -= 1;
    }
    timer.callback = empty_value;
    timer.arguments = undefined_value;
    timer.object = undefined_value;
}

//
// Returns the slot of a live timer by its Timeout object or its id, or null.
//
pub fn find_timer(rt: *Runtime, handle: Value) ?u32 {
    if (value_module.is_object(handle) and object_layout.class_of(handle) == .timeout) {
        const slot = object_layout.layout_of(TimerObject, handle).slot;
        const timer = &rt.timer_slots.items[slot];
        if (timer.callback != empty_value and timer.object == handle) {
            return @intCast(slot);
        }
        return null;
    }
    if (!value_module.is_number(handle)) {
        return null;
    }
    const id = value_module.to_number_unchecked(handle);
    for (rt.timer_slots.items, 0..) |timer, position| {
        if (timer.callback != empty_value and @as(f64, @floatFromInt(timer.id)) == id) {
            return @intCast(position);
        }
    }
    return null;
}

//
// clearTimeout and clearInterval: stops a timer, freeing its list when it empties (Node's
// unenroll). A timer whose callback runs now is out of its list already.
//
pub fn clear_timer(rt: *Runtime, handle: Value) void {
    const slot = find_timer(rt, handle) orelse return;
    const list_index = rt.timer_slots.items[slot].list;
    if (list_index != no_index) {
        unlink_timer(rt, slot);
        if (rt.timer_lists.items[list_index].head == no_index) {
            remove_list(rt, list_index);
        }
    }
    const async_id = rt.timer_slots.items[slot].async_id;
    release_timer(rt, slot);
    async_context.queue_destroy(rt, async_id);
}

//
// Sets whether a timer keeps the event loop alive (ref, unref).
//
pub fn set_timer_referenced(rt: *Runtime, handle: Value, referenced: bool) void {
    const slot = find_timer(rt, handle) orelse return;
    const timer = &rt.timer_slots.items[slot];
    const wanted = @intFromBool(referenced);
    if (timer.referenced == wanted) {
        return;
    }
    timer.referenced = wanted;
    if (referenced) {
        rt.referenced_timer_count += 1;
    } else {
        rt.referenced_timer_count -= 1;
    }
}

//
// Timeout.prototype.refresh: starts the timer again from now, at the end of its list.
//
pub fn refresh_timer(rt: *Runtime, handle: Value) void {
    const slot = find_timer(rt, handle) orelse return;
    const list_index = rt.timer_slots.items[slot].list;
    if (list_index == no_index) {
        // A timer refreshed from its own callback is in no list while the callback runs.
        // node's refresh puts it back, and listOnTimeout then keeps it rather than
        // destroying it, so it fires again a duration later.
        insert_timer(rt, slot, get_libuv_now(rt));
        return;
    }
    unlink_timer(rt, slot);
    if (rt.timer_lists.items[list_index].head == no_index) {
        remove_list(rt, list_index);
    }
    insert_timer(rt, slot, get_libuv_now(rt));
}

//
// Calls a timer or immediate callback with `this` and the extra arguments array.
//
pub fn call_callback(rt: *Runtime, callback: Value, this: Value, arguments: Value) Thrown!void {
    if (arguments == undefined_value) {
        _ = try function.call(rt, callback, this, &.{});
        return;
    }
    _ = try function.call(rt, callback, this, array.dense_elements_of(arguments));
}

//
// Node's processTimers: runs every list due by `now`, earliest first.
//
pub fn run_timers(rt: *Runtime, now: f64) Outcome {
    while (rt.timer_queue.items.len > 0) {
        const list_index = rt.timer_queue.items[0];
        if (rt.timer_lists.items[list_index].expiry_milliseconds > now) {
            return .completed;
        }
        const outcome = run_timer_list(rt, list_index, now);
        if (outcome != .completed) {
            return outcome;
        }
    }
    return .completed;
}

//
// Node's listOnTimeout: runs the list's timers that are due, draining the microtasks after each;
// at the first one that is not due, puts the list back with that timer's expiry (at least
// now + 1) and a new id. Repeating timers start again from the clock read before their call.
//
pub fn run_timer_list(rt: *Runtime, list_index: u32, now: f64) Outcome {
    const list_id = rt.timer_lists.items[list_index].id;
    const duration = rt.timer_lists.items[list_index].duration_milliseconds;
    while (true) {
        const list = &rt.timer_lists.items[list_index];
        if (list.id != list_id or list.head == no_index) {
            break;
        }
        const slot = list.head;
        const timer = &rt.timer_slots.items[slot];
        if (now - timer.start_milliseconds < duration) {
            list.expiry_milliseconds = @max(timer.start_milliseconds + duration, now + 1);
            list.id = rt.next_timer_list_id;
            rt.next_timer_list_id += 1;
            sift_down(rt, list.queue_position);
            return .completed;
        }
        unlink_timer(rt, slot);
        const callback = timer.callback;
        const this = timer.object;
        const arguments = timer.arguments;
        const async_id = timer.async_id;
        // node reads binding.getLibuvNow() before a repeating timer's callback, for its
        // next start.
        var start: f64 = 0;
        if (timer.repeat == 1) {
            start = get_libuv_now(rt);
        }
        const previous = async_context.enter(rt, .{
            .context = timer.async_context,
            .id = async_id,
            .trigger_id = timer.async_trigger_id,
            .resource = this,
        });
        async_context.notify_before(rt, async_id);
        const call_result = call_callback(rt, callback, this, arguments);
        async_context.notify_after(rt, async_id);
        async_context.restore(rt, previous);
        // The timer starts again or is released whether or not its callback threw, as
        // node's listOnTimeout does in a finally block, so a program that takes the
        // exception keeps its interval.
        const after = &rt.timer_slots.items[slot];
        if (after.callback != empty_value and after.object == this and after.list == no_index) {
            if (after.repeat == 1) {
                insert_timer(rt, slot, start);
            } else {
                release_timer(rt, slot);
                async_context.queue_destroy(rt, async_id);
            }
        }
        call_result catch {
            return .{ .uncaught = promise.take_exception(rt) };
        };
        const outcome = drain_microtasks(rt);
        if (outcome != .completed) {
            return outcome;
        }
    }
    const list = &rt.timer_lists.items[list_index];
    if (list.id == list_id and list.head == no_index) {
        remove_list(rt, list_index);
    }
    return .completed;
}

//
// Queues a setImmediate callback and returns its Immediate object.
//
pub fn queue_immediate(rt: *Runtime, callback: Value, arguments: Value) Value {
    assert(object.is_callable(callback));
    const prototype = runtime_state.intrinsic(rt, .immediate_prototype);
    const made = object.allocate_object(rt, TimerObject, .immediate, prototype);
    made.id = value_module.from_number(@floatFromInt(rt.immediates.items.len));
    made.slot = rt.immediates.items.len;
    const handle = object_layout.value_of_object(&made.object);
    const async_id = async_context.allocate_id(rt, "Immediate", handle);
    rt.immediates.append(runtime_state.system_allocator(rt), .{
        .object = handle,
        .callback = callback,
        .arguments = arguments,
        .async_context = rt.async_context,
        .async_id = async_id,
        .async_trigger_id = rt.async_execution_id,
    }) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return handle;
}

//
// clearImmediate: drops a queued immediate.
//
pub fn clear_immediate(rt: *Runtime, handle: Value) void {
    const immediate = queued_immediate(rt, handle) orelse return;
    immediate.callback = empty_value;
    async_context.queue_destroy(rt, immediate.async_id);
}

//
// Returns the queued immediate `handle` is, or null for one that ran, runs or was cleared.
//
pub fn queued_immediate(rt: *Runtime, handle: Value) ?*runtime_state.Immediate {
    if (!value_module.is_object(handle) or object_layout.class_of(handle) != .immediate) {
        return null;
    }
    const slot = object_layout.layout_of(TimerObject, handle).slot;
    if (slot < rt.immediate_head or slot >= rt.immediates.items.len) {
        return null;
    }
    const immediate = &rt.immediates.items[slot];
    return if (immediate.object == handle and immediate.callback != empty_value) immediate else null;
}

//
// Returns whether an immediate that keeps the event loop alive waits to run. One whose unref()
// was called runs with the others when something else brings the loop round, as node's do.
//
pub fn has_pending_immediates(rt: *const Runtime) bool {
    for (rt.immediates.items[rt.immediate_head..]) |immediate| {
        if (immediate.callback != empty_value and immediate.referenced != 0) {
            return true;
        }
    }
    return false;
}

//
// Node's processImmediate: runs the immediates queued before this call, draining the
// microtasks after each; ones they queue wait for the next turn.
//
pub fn run_immediates(rt: *Runtime) Outcome {
    const end = rt.immediates.items.len;
    while (rt.immediate_head < end) {
        const immediate = rt.immediates.items[rt.immediate_head];
        rt.immediate_head += 1;
        if (immediate.callback == empty_value) {
            continue;
        }
        rt.immediates.items[rt.immediate_head - 1].callback = empty_value;
        const previous = async_context.enter(rt, .{
            .context = immediate.async_context,
            .id = immediate.async_id,
            .trigger_id = immediate.async_trigger_id,
            .resource = immediate.object,
        });
        async_context.notify_before(rt, immediate.async_id);
        const call_result = call_callback(
            rt,
            immediate.callback,
            immediate.object,
            immediate.arguments,
        );
        async_context.notify_after(rt, immediate.async_id);
        async_context.restore(rt, previous);
        async_context.queue_destroy(rt, immediate.async_id);
        call_result catch {
            return .{ .uncaught = promise.take_exception(rt) };
        };
        const outcome = drain_microtasks(rt);
        if (outcome != .completed) {
            return outcome;
        }
    }
    if (rt.immediate_head == rt.immediates.items.len) {
        rt.immediates.clearRetainingCapacity();
        rt.immediate_head = 0;
    }
    return .completed;
}

//
// The longest the loop waits in one sleep while signal listeners exist, in nanoseconds:
// the signal handler only records the signal, and on Windows it runs on another thread
// and does not wake the sleep, so the wait is capped at this and the loop looks again.
// Ten milliseconds keeps a signal's delivery prompt without spinning.
//
pub const signal_wait_cap_nanoseconds: u64 = 10 * std.time.ns_per_ms;

//
// Adds the nanoseconds since `started`, a monotonic clock reading taken
// before a wait, to the event loop idle time nodeTiming.idleTime and
// eventLoopUtilization read. A wait that ended before it started, which a
// clock that never goes backwards does not give, adds no idle time.
//
pub fn record_idle_wait(rt: *Runtime, started: u64) void {
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    assert(started > 0);
    if (now > started) {
        rt.milestones.loop_idle_nanoseconds += now - started;
    }
    assert(rt.milestones.loop_idle_nanoseconds >= 0);
}

//
// Sleeps for `nanoseconds` as an event loop wait, counting the sleep in
// the loop idle time record_idle_wait keeps.
//
pub fn sleep_idle(rt: *Runtime, nanoseconds: u64) void {
    assert(nanoseconds > 0);
    const started = platform_module.monotonic_nanoseconds(&rt.platform);
    const idle_before = rt.milestones.loop_idle_nanoseconds;
    platform_module.sleep_nanoseconds(&rt.platform, nanoseconds);
    record_idle_wait(rt, started);
    assert(rt.milestones.loop_idle_nanoseconds >= idle_before);
}

//
// Waits until the earliest timer list is due, on the monotonic clock, or for
// signal_wait_cap_nanoseconds when signal listeners exist and that is sooner.
// The wait is event loop idle time, as node's loop counts its wait for the
// next timer.
//
pub fn wait_for_timers(rt: *Runtime) void {
    assert(rt.timer_queue.items.len > 0);
    const expiry = rt.timer_lists.items[rt.timer_queue.items[0]].expiry_milliseconds;
    const due_milliseconds: u64 = @intFromFloat(@ceil(expiry));
    var due = rt.loop_start_nanoseconds + due_milliseconds * std.time.ns_per_ms;
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    if (rt.signal_listeners > 0) {
        if (due > now + signal_wait_cap_nanoseconds) {
            due = now + signal_wait_cap_nanoseconds;
        }
    }
    if (due > now) {
        sleep_idle(rt, due - now);
    }
}

//
// Returns whether the loop has more to do: a referenced timer, a queued immediate, a
// signal listener, a referenced socket or server, a referenced read of a descriptor, or a
// referenced or closing message port.
//
pub fn is_alive(rt: *const Runtime) bool {
    if (async_context.destroy_queued(rt)) {
        return true;
    }
    if (rt.referenced_timer_count > 0) {
        return true;
    }
    if (rt.signal_listeners > 0) {
        return true;
    }
    if (rt.io_referenced > 0) {
        return true;
    }
    if (rt.message_referenced > 0 or rt.message_closing > 0) {
        return true;
    }
    if (rt.io_closing > 0) {
        return true;
    }
    if (descriptor_reads.is_referenced(rt)) {
        return true;
    }
    return has_pending_immediates(rt);
}

//
// Returns whether a message port has messages to look at or a close callback to run,
// so the poll phase must not wait, as libuv does not block with an async handle sent
// or a handle closing.
//
pub fn has_port_work(rt: *const Runtime) bool {
    return rt.message_pending > 0 or rt.message_closing > 0 or rt.io_closing > 0;
}

//
// Calls the message port hook with `start`, then with `start + 1` again and again,
// draining the ticks and microtasks after each call that ran a callback, until it
// returns false: the poll phase's message delivery for start 0 and the close phase's
// close callbacks for start 2.
//
pub fn run_port_pass(rt: *Runtime, start: u32) Outcome {
    assert(start == 0 or start == 2);
    assert(rt.message_hook != undefined_value);
    const first = value_module.from_number(@floatFromInt(start));
    _ = function.call(rt, rt.message_hook, undefined_value, &.{first}) catch {
        return .{ .uncaught = promise.take_exception(rt) };
    };
    const step = value_module.from_number(@floatFromInt(start + 1));
    while (true) {
        const ran = function.call(rt, rt.message_hook, undefined_value, &.{step}) catch {
            return .{ .uncaught = promise.take_exception(rt) };
        };
        if (ran != value_module.true_value) {
            return .completed;
        }
        const outcome = drain_microtasks(rt);
        if (outcome != .completed) {
            return outcome;
        }
    }
}

//
// The poll phase's message delivery: the messages waiting on message ports, as node's
// uv_async_t callbacks deliver them, when any port has some.
//
pub fn run_port_messages(rt: *Runtime) Outcome {
    if (rt.message_hook == undefined_value or rt.message_pending == 0) {
        return .completed;
    }
    return run_port_pass(rt, 0);
}

//
// The close phase: the close callbacks of the message ports closing, as libuv runs
// its closing handles' callbacks at the end of a turn.
//
pub fn run_port_closes(rt: *Runtime) Outcome {
    if (rt.message_hook == undefined_value or rt.message_closing == 0) {
        return .completed;
    }
    return run_port_pass(rt, 2);
}

//
// The close phase for sockets: calls node:net's close hook, which emits the 'close' event of
// each socket destroyed since the last close phase, draining the ticks and microtasks after
// each, as libuv calls each closed handle's close callback through node's MakeCallback.
//
pub fn run_socket_closes(rt: *Runtime) Outcome {
    if (rt.io_close_hook == undefined_value or rt.io_closing == 0) {
        return .completed;
    }
    _ = function.call(rt, rt.io_close_hook, undefined_value, &.{}) catch {
        return .{ .uncaught = promise.take_exception(rt) };
    };
    return drain_microtasks(rt);
}

//
// Returns the longest the poll phase may wait for something to become ready, in milliseconds:
// zero when an immediate waits or a timer is due, the time until the earliest timer otherwise,
// capped while signal listeners exist as wait_for_timers caps its wait, and -1 when no timer
// waits.
//
pub fn poll_wait(rt: *const Runtime) f64 {
    var wait_milliseconds: f64 = -1;
    if (has_pending_immediates(rt) or has_port_work(rt)) {
        wait_milliseconds = 0;
    } else if (rt.timer_queue.items.len > 0) {
        const expiry = rt.timer_lists.items[rt.timer_queue.items[0]].expiry_milliseconds;
        wait_milliseconds = @max(0, @ceil(expiry - rt.loop_milliseconds));
    }
    if (rt.signal_listeners > 0) {
        const cap: f64 = @floatFromInt(signal_wait_cap_nanoseconds / std.time.ns_per_ms);
        if (wait_milliseconds < 0 or wait_milliseconds > cap) {
            wait_milliseconds = cap;
        }
    }
    return wait_milliseconds;
}

//
// The longest the loop waits for a socket while it also waits for a read of a descriptor, in
// milliseconds: each has its own wait, so it looks at the two in turn.
//
pub const shared_wait_milliseconds: f64 = 1;

//
// Calls the socket poll hook with the longest it may wait for a socket to become ready. Returns
// whether the hook ran anything, and false when no hook is set.
//
pub fn poll_io(rt: *Runtime) Outcome {
    if (rt.io_hook == undefined_value) {
        return .completed;
    }
    var wait_milliseconds = poll_wait(rt);
    if (descriptor_reads.is_waiting(rt) and (wait_milliseconds < 0 or wait_milliseconds > shared_wait_milliseconds)) {
        wait_milliseconds = shared_wait_milliseconds;
    }
    const argument = value_module.from_number(wait_milliseconds);
    _ = function.call(rt, rt.io_hook, undefined_value, &.{argument}) catch {
        return .{ .uncaught = promise.take_exception(rt) };
    };
    return drain_microtasks(rt);
}

//
// Runs the event loop after the module graph evaluated: microtasks, then turns of timers, a
// wait, message port deliveries, immediates and port close callbacks, until nothing keeps
// the loop alive or a callback throws.
//
pub fn run_event_loop(rt: *Runtime) Outcome {
    if (rt.milestones.loop_start == 0) {
        rt.milestones.loop_start = platform_module.monotonic_nanoseconds(&rt.platform);
    }
    var outcome = drain_microtasks_after_ticks(rt);
    if (outcome != .completed) {
        return outcome;
    }
    outcome = run_timers(rt, update_loop_time(rt));
    while (outcome == .completed and is_alive(rt)) {
        outcome = drain_destroy_hooks(rt);
        if (outcome != .completed) {
            break;
        }
        if (!is_alive(rt)) {
            break;
        }
        const reads = descriptor_reads.is_waiting(rt);
        if (rt.io_hook != undefined_value and rt.io_open > 0) {
            // Sockets wait: the poll hook waits for one to become ready, for no
            // longer than the next timer or immediate allows, and runs what became
            // ready, as node's poll phase does.
            _ = update_loop_time(rt);
            outcome = poll_io(rt);
            if (outcome == .completed and reads) {
                outcome = descriptor_reads.poll(rt, 0);
            }
            if (outcome != .completed) {
                break;
            }
        } else if (reads) {
            _ = update_loop_time(rt);
            outcome = descriptor_reads.poll(rt, @intFromFloat(@min(poll_wait(rt), std.math.maxInt(i32))));
            if (outcome != .completed) {
                break;
            }
        } else if (has_port_work(rt)) {
            // A message port has messages or a close callback waiting: no wait.
        } else if (!has_pending_immediates(rt) and rt.timer_queue.items.len > 0) {
            wait_for_timers(rt);
        } else {
            const idle = rt.signal_listeners > 0 or rt.message_referenced > 0;
            if (!has_pending_immediates(rt) and idle) {
                // No timer is due and only signal listeners or referenced message
                // ports keep the loop alive: wait, capped as wait_for_timers caps
                // its wait. A port no message can reach keeps node waiting too.
                sleep_idle(rt, signal_wait_cap_nanoseconds);
            }
        }
        outcome = run_port_messages(rt);
        if (outcome != .completed) {
            break;
        }
        outcome = run_immediates(rt);
        if (outcome != .completed) {
            break;
        }
        outcome = run_port_closes(rt);
        if (outcome != .completed) {
            break;
        }
        outcome = run_socket_closes(rt);
        if (outcome != .completed) {
            break;
        }
        outcome = drain_destroy_hooks(rt);
        if (outcome != .completed) {
            break;
        }
        outcome = run_timers(rt, update_loop_time(rt));
        if (outcome != .completed) {
            break;
        }
        // A turn in which no timer or immediate ran still delivers the signals that
        // arrived while it waited.
        outcome = drain_microtasks(rt);
    }
    if (outcome == .completed and async_context.destroy_queued(rt)) {
        outcome = drain_destroy_hooks(rt);
    }
    return outcome;
}

//
// Calls the queued destroy hooks, then drains the ticks and microtasks they
// queue, again and again while either leaves destroy hooks queued. Node
// calls destroy hooks once a turn of the loop, after the timers and after
// the immediates, not in the microtask checkpoint after each callback, so
// run_event_loop calls this at those points and drain_microtasks does not.
//
pub fn drain_destroy_hooks(rt: *Runtime) Outcome {
    while (async_context.destroy_queued(rt)) {
        _ = async_context.drain_destroy(rt);
        const outcome = drain_microtasks(rt);
        if (outcome != .completed) {
            return outcome;
        }
    }
    return .completed;
}

test {
    _ = @import("event-loop.test.zig");
}
