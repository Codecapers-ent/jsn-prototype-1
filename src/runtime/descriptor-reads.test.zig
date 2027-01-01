//
// Tests descriptor-reads.zig with a pipe of the test's own: on Windows the pipe is the platform's
// standard input, the one descriptor it has a handle for.
//

const std = @import("std");
const builtin = @import("builtin");
const descriptor_reads = @import("descriptor-reads.zig");
const event_loop = @import("event-loop.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// The pipe a test reads: the descriptor to read, and what write_to and close_writer use.
//
const Pipe = struct {
    read: i64,
    writer: u64,

    //
    // Makes the pipe.
    //
    fn init(rt: *Runtime) !Pipe {
        if (builtin.os.tag == .windows) {
            const create_pipe = struct {
                extern "kernel32" fn CreatePipe(*u64, *u64, ?*anyopaque, u32) callconv(.winapi) i32;
            }.CreatePipe;
            var reader: u64 = 0;
            var writer: u64 = 0;
            try testing.expect(create_pipe(&reader, &writer, null, 0) != 0);
            rt.platform.standard_input = reader;
            return .{ .read = 0, .writer = writer };
        }
        var descriptors: [2]std.posix.fd_t = undefined;
        try testing.expectEqual(0, std.posix.system.pipe(&descriptors));
        return .{ .read = descriptors[0], .writer = @intCast(descriptors[1]) };
    }

    //
    // Writes to the pipe.
    //
    fn write(pipe: Pipe, bytes: []const u8) !void {
        if (builtin.os.tag == .windows) {
            const write_file = struct {
                extern "kernel32" fn WriteFile(u64, [*]const u8, u32, *u32, ?*anyopaque) callconv(.winapi) i32;
            }.WriteFile;
            var written: u32 = 0;
            try testing.expect(write_file(pipe.writer, bytes.ptr, @intCast(bytes.len), &written, null) != 0);
            return;
        }
        const written = std.posix.system.write(@intCast(pipe.writer), bytes.ptr, bytes.len);
        try testing.expectEqual(bytes.len, @as(usize, @intCast(written)));
    }

    //
    // Closes the end the test writes to.
    //
    fn close_writer(pipe: Pipe) void {
        if (builtin.os.tag == .windows) {
            _ = struct {
                extern "kernel32" fn CloseHandle(u64) callconv(.winapi) i32;
            }.CloseHandle(pipe.writer);
            return;
        }
        _ = std.posix.system.close(@intCast(pipe.writer));
    }
};

//
// What the callback below got.
//
var calls: u32 = 0;
var last_held: Value = 0;
var last_failed: i32 = 0;
var last_bytes: [16]u8 = undefined;
var last_length: usize = 0;

fn record(_: *Runtime, held: Value, failed: i32, bytes: []const u8) runtime_state.Thrown!void {
    calls += 1;
    last_held = held;
    last_failed = failed;
    last_length = bytes.len;
    @memcpy(last_bytes[0..bytes.len], bytes);
}

fn record_and_throw(rt: *Runtime, _: Value, _: i32, _: []const u8) runtime_state.Thrown!void {
    return runtime_state.throw_value(rt, test_runtime.number(7));
}

test "a read waits until bytes arrive, then until the end of the input" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const pipe = try Pipe.init(rt);
    calls = 0;
    descriptor_reads.start(rt, pipe.read, test_runtime.number(5), record);
    descriptor_reads.start(rt, pipe.read, test_runtime.number(6), record);
    try testing.expect(descriptor_reads.is_waiting(rt) and descriptor_reads.is_referenced(rt));
    // Nothing has arrived: the wait ends with its time.
    try testing.expectEqual(event_loop.Outcome.completed, descriptor_reads.poll(rt, 1));
    try testing.expectEqual(@as(u32, 0), calls);
    try pipe.write("hello");
    try testing.expectEqual(event_loop.Outcome.completed, descriptor_reads.poll(rt, -1));
    try testing.expectEqual(@as(u32, 1), calls);
    try testing.expectEqual(test_runtime.number(6), last_held);
    try testing.expectEqual(@as(i32, 0), last_failed);
    try testing.expectEqualStrings("hello", last_bytes[0..last_length]);
    // A read runs its callback once.
    try testing.expect(!descriptor_reads.is_waiting(rt));
    descriptor_reads.start(rt, pipe.read, test_runtime.number(5), record);
    descriptor_reads.set_referenced(rt, pipe.read, false);
    try testing.expect(descriptor_reads.is_waiting(rt) and !descriptor_reads.is_referenced(rt));
    pipe.close_writer();
    _ = descriptor_reads.poll(rt, -1);
    try testing.expectEqual(@as(u32, 2), calls);
    try testing.expectEqual(@as(usize, 0), last_length);
}

test "a stopped read gives nothing, and what arrives goes to the next one" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const pipe = try Pipe.init(rt);
    defer pipe.close_writer();
    calls = 0;
    descriptor_reads.start(rt, pipe.read, test_runtime.number(1), record);
    descriptor_reads.stop(rt, pipe.read);
    descriptor_reads.stop(rt, pipe.read);
    try testing.expect(!descriptor_reads.is_waiting(rt));
    try pipe.write("later");
    try testing.expectEqual(event_loop.Outcome.completed, descriptor_reads.poll(rt, 0));
    try testing.expectEqual(@as(u32, 0), calls);
    descriptor_reads.start(rt, pipe.read, test_runtime.number(2), record);
    _ = descriptor_reads.poll(rt, -1);
    try testing.expectEqual(@as(u32, 1), calls);
    try testing.expectEqual(test_runtime.number(2), last_held);
    try testing.expectEqualStrings("later", last_bytes[0..last_length]);
}

test "a read keeps the event loop going, and an exception its callback throws ends it" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const pipe = try Pipe.init(rt);
    defer pipe.close_writer();
    try pipe.write("x");
    descriptor_reads.start(rt, pipe.read, value_module.undefined_value, record_and_throw);
    const outcome = event_loop.run_event_loop(rt);
    try testing.expectEqual(test_runtime.number(7), outcome.uncaught);
}

test "a runtime can be freed while a read waits" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    const pipe = try Pipe.init(host.rt);
    defer pipe.close_writer();
    descriptor_reads.start(host.rt, pipe.read, value_module.undefined_value, record);
    _ = descriptor_reads.poll(host.rt, 0);
    host.deinit();
}

test "a descriptor that can't be read gives its error" {
    if (builtin.os.tag == .windows) {
        return check_bad_handle();
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    calls = 0;
    // No process has this descriptor open.
    descriptor_reads.start(host.rt, 1_000_000, value_module.undefined_value, record);
    _ = descriptor_reads.poll(host.rt, -1);
    try testing.expectEqual(@as(u32, 1), calls);
    try testing.expect(last_failed != 0);
}

//
// The same on Windows, with no handle for standard input.
//
fn check_bad_handle() !void {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    host.rt.platform.standard_input = 0;
    calls = 0;
    descriptor_reads.start(host.rt, 0, value_module.undefined_value, record);
    _ = descriptor_reads.poll(host.rt, -1);
    try testing.expectEqual(@as(u32, 1), calls);
    try testing.expect(last_failed != 0);
}
