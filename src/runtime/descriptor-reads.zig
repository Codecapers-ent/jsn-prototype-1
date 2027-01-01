//
// The descriptors the event loop reads as libuv reads a pipe or a terminal: a read waits while
// the rest of the program goes on, and its callback runs in the poll phase once bytes have
// arrived. process.stdin and node:tty's ReadStream read this way (docs/event-loop.md).
//

const std = @import("std");
const async_context = @import("async-context.zig");
const event_loop = @import("event-loop.zig");
const platform_module = @import("platform.zig");
const promise = @import("promise.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// What runs when a read finishes: with the value the read was started with, the error number of a
// read that failed or zero, and the bytes, none at the end of the input.
//
pub const Callback = *const fn (rt: *Runtime, held: Value, failed: i32, bytes: []const u8) Thrown!void;

//
// One descriptor being read.
//
pub const DescriptorRead = struct {
    //
    // The value the callback gets, which the collector takes as a root.
    //
    held: Value,

    //
    // The async context the read was started in.
    //
    frame: async_context.Frame,

    //
    // What runs when the read finishes.
    //
    callback: Callback,

    //
    // Whether the program waits for the read. A read the program stopped stays in the list on
    // Windows, where its thread goes on, and its bytes go to the next start.
    //
    active: bool,

    //
    // Whether the read keeps the event loop alive.
    //
    referenced: bool,

    //
    // The read the platform makes.
    //
    waiting: platform_module.WaitingRead,
};

//
// Starts a read of `fd`, whose callback runs once. Does nothing when one is started already.
//
pub fn start(rt: *Runtime, fd: i64, held: Value, callback: Callback) void {
    const gpa = runtime_state.system_allocator(rt);
    const read = find(rt, fd) orelse made: {
        const made = gpa.create(DescriptorRead) catch out_of_memory(rt);
        made.active = false;
        made.referenced = true;
        rt.descriptor_reads.append(gpa, made) catch out_of_memory(rt);
        platform_module.start_waiting_read(&rt.platform, fd, &made.waiting);
        break :made made;
    };
    read.held = held;
    read.callback = callback;
    if (read.active) {
        return;
    }
    read.active = true;
    read.frame = async_context.capture(rt);
}

//
// Stops the read of `fd`, if one is started: its callback won't run.
//
pub fn stop(rt: *Runtime, fd: i64) void {
    const read = find(rt, fd) orelse return;
    read.active = false;
    read.held = value_module.undefined_value;
    if (read.waiting.thread == 0 and !read.waiting.done) {
        remove(rt, read);
    }
}

//
// Says whether the read of `fd` keeps the event loop alive.
//
pub fn set_referenced(rt: *Runtime, fd: i64, referenced: bool) void {
    const read = find(rt, fd) orelse return;
    read.referenced = referenced;
}

//
// Whether the program waits for a read, and whether one of those keeps the event loop alive.
//
pub fn is_waiting(rt: *const Runtime) bool {
    for (rt.descriptor_reads.items) |read| {
        if (read.active) {
            return true;
        }
    }
    return false;
}

pub fn is_referenced(rt: *const Runtime) bool {
    for (rt.descriptor_reads.items) |read| {
        if (read.active and read.referenced) {
            return true;
        }
    }
    return false;
}

//
// The poll phase's reads: waits for `wait_milliseconds`, or for as long as it takes when that is
// -1, for a read to finish, and runs the callback of each that did, with the ticks and microtasks
// after each.
//
pub fn poll(rt: *Runtime, wait_milliseconds: i32) event_loop.Outcome {
    var waiting: [64]*platform_module.WaitingRead = undefined;
    var count: usize = 0;
    var wait = wait_milliseconds;
    for (rt.descriptor_reads.items) |read| {
        if (!read.active) {
            continue;
        }
        if (read.waiting.done) {
            wait = 0;
        } else if (count < waiting.len) {
            waiting[count] = &read.waiting;
            count += 1;
        }
    }
    if (count > 0) {
        const started = platform_module.monotonic_nanoseconds(&rt.platform);
        platform_module.wait_for_reads(&rt.platform, waiting[0..count], wait);
        event_loop.record_idle_wait(rt, started);
    }
    var index: usize = 0;
    while (index < rt.descriptor_reads.items.len) {
        const read = rt.descriptor_reads.items[index];
        if (!read.active or !read.waiting.done) {
            index += 1;
            continue;
        }
        _ = rt.descriptor_reads.orderedRemove(index);
        defer runtime_state.system_allocator(rt).destroy(read);
        const previous = async_context.enter(rt, read.frame);
        const result = read.callback(rt, read.held, read.waiting.failed, read.waiting.buffer[0..read.waiting.count]);
        async_context.restore(rt, previous);
        result catch {
            return .{ .uncaught = promise.take_exception(rt) };
        };
        const outcome = event_loop.drain_microtasks(rt);
        if (outcome != .completed) {
            return outcome;
        }
    }
    return .completed;
}

//
// Calls off and frees every read, when the runtime is freed.
//
pub fn deinit(rt: *Runtime) void {
    const gpa = runtime_state.system_allocator(rt);
    for (rt.descriptor_reads.items) |read| {
        platform_module.cancel_waiting_read(&rt.platform, &read.waiting);
        gpa.destroy(read);
    }
    rt.descriptor_reads.deinit(gpa);
}

//
// The read of `fd`, or null when there is none.
//
fn find(rt: *const Runtime, fd: i64) ?*DescriptorRead {
    for (rt.descriptor_reads.items) |read| {
        if (read.waiting.fd == fd) {
            return read;
        }
    }
    return null;
}

//
// Takes a read out of the list and frees it.
//
fn remove(rt: *Runtime, read: *DescriptorRead) void {
    assert(read.waiting.thread == 0);
    const index = std.mem.indexOfScalar(*DescriptorRead, rt.descriptor_reads.items, read).?;
    _ = rt.descriptor_reads.orderedRemove(index);
    runtime_state.system_allocator(rt).destroy(read);
}

//
// Ends the program when there is no memory for a read.
//
fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

test {
    _ = @import("descriptor-reads.test.zig");
}
