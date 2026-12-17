//
// Built-in area: node-process. The native functions the process global, in
// node-globals-process.zig, calls directly, and a built-in module still written in
// JavaScript reaches through `import.meta.jsn`: the high-resolution clock, the time
// since the program started, its memory use, writes to the standard streams, ending the
// process, and the hooks through which the runtime runs the process's tick queue and its
// 'beforeExit' and 'exit' events. docs/node-modules.md explains the process global.
//

const std = @import("std");
const builtin = @import("builtin");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const console = @import("console.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const heap = @import("../heap.zig");
const inspect = @import("../inspect.zig");
const node_buffer = @import("node-buffer.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Adds the process natives to the object of native functions.
//
pub fn install(rt: *Runtime, native: Value) void {
    _ = define.define_method(rt, native, "hrtime", hrtime, 0);
    _ = define.define_method(rt, native, "uptime", uptime, 0);
    _ = define.define_method(rt, native, "memoryUsage", memory_usage, 0);
    _ = define.define_method(rt, native, "writeStream", write_stream, 2);
    _ = define.define_method(rt, native, "exit", exit, 1);
    _ = define.define_method(rt, native, "setProcessHooks", set_process_hooks, 4);
    _ = define.define_method(rt, native, "reportWriteError", report_write_error, 0);
    object.add_property(
        rt,
        native,
        define.key_of(rt, "arch"),
        string.string_from_latin1(rt, arch_name(builtin.cpu.arch)),
        undefined_value,
        property_table.attribute.default_data,
    );
}

//
// Returns node's name for a processor, as process.arch gives it.
//
pub fn arch_name(arch: std.Target.Cpu.Arch) []const u8 {
    return switch (arch) {
        .x86_64 => "x64",
        .aarch64 => "arm64",
        else => @tagName(arch),
    };
}

//
// hrtime(): the monotonic clock as [seconds, nanoseconds], the pair process.hrtime gives, so
// neither part loses precision as one number of nanoseconds would.
//
pub fn hrtime(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const nanoseconds = platform_module.monotonic_nanoseconds(&rt.platform);
    return hrtime_pair(rt, nanoseconds);
}

//
// Returns the array [seconds, nanoseconds] of a count of nanoseconds.
//
pub fn hrtime_pair(rt: *Runtime, nanoseconds: u64) Value {
    const seconds: f64 = @floatFromInt(nanoseconds / std.time.ns_per_s);
    const rest: f64 = @floatFromInt(nanoseconds % std.time.ns_per_s);
    const pair = array.create_array_from(rt, &.{ value_module.from_number(seconds), value_module.from_number(rest) });
    assert(value_module.is_object(pair));
    return pair;
}

//
// uptime(): the seconds since the program started, with their fraction, as process.uptime gives.
//
pub fn uptime(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    return value_module.from_number(elapsed_seconds(rt.loop_start_nanoseconds, now));
}

//
// Returns the seconds from `start` to `now`, both in nanoseconds, or 0 when `now` is earlier.
//
pub fn elapsed_seconds(start: u64, now: u64) f64 {
    if (now <= start) {
        return 0;
    }
    return @as(f64, @floatFromInt(now - start)) / @as(f64, @floatFromInt(std.time.ns_per_s));
}

//
// memoryUsage(): [rss, heapTotal, heapUsed] in bytes. jsn's heap is the program's memory, so
// rss and heapTotal are the bytes the heap has mapped, its chunks and large cells, and heapUsed
// is what the last collection found live and what was allocated since.
//
pub fn memory_usage(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const usage = heap_usage(&rt.heap);
    return array.create_array_from(rt, &.{
        value_module.from_number(@floatFromInt(usage.total)),
        value_module.from_number(@floatFromInt(usage.total)),
        value_module.from_number(@floatFromInt(usage.used)),
    });
}

//
// The bytes a heap has mapped and the bytes it holds in use.
//
pub const HeapUsage = struct {
    total: u64,
    used: u64,
};

//
// Returns how many bytes `the_heap` has mapped and uses. The used bytes never exceed the mapped
// ones.
//
pub fn heap_usage(the_heap: *const heap.Heap) HeapUsage {
    var total: u64 = the_heap.chunk_starts.items.len * heap.chunk_length;
    for (the_heap.large_cells.items) |cell| {
        total += cell.length;
    }
    const used = @min(total, the_heap.live_bytes + the_heap.bytes_since_collection);
    return .{ .total = total, .used = used };
}

//
// writeStream(fd, chunk): writes `chunk`, a string as UTF-8 or the bytes of an ArrayBuffer view,
// to standard output (1) or standard error (2), as process.stdout.write and process.stderr.write
// do. Returns whether the write succeeded; the process global turns a failure into node's
// 'error' event.
//
pub fn write_stream(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try stream_of(rt, define.argument(call, 0));
    const chunk = define.argument(call, 1);
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    var bytes: []const u8 = undefined;
    if (value_module.is_string(chunk)) {
        inspect.append_string_units(rt, &text, chunk);
        bytes = text.items;
    } else {
        bytes = try node_buffer.bytes_argument(rt, chunk);
    }
    if (bytes.len == 0) {
        return value_module.true_value;
    }
    if (platform_module.write_bytes(&rt.platform, stream, bytes)) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// Returns the stream a file descriptor names: 1 for standard output, 2 for standard error.
//
pub fn stream_of(rt: *Runtime, fd: Value) Thrown!platform_module.Stream {
    if (value_module.is_number(fd)) {
        const number = value_module.to_number_unchecked(fd);
        if (number == 1) {
            return .standard_output;
        }
        if (number == 2) {
            return .standard_error;
        }
    }
    return errors.throw_type_error(rt, "writeStream takes the file descriptor 1 or 2");
}

//
// exit(code): ends the process at once with `code`, as process.exit does once its 'exit'
// listeners have run. Only the low 8 bits reach the system, as on POSIX.
//
pub fn exit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const code = try conversions.to_number(rt, define.argument(call, 0));
    platform_module.exit_process(&rt.platform, exit_status(code));
}

//
// Returns the exit status of a code: its integer part's low 8 bits, or 0 for a code that is
// not a finite number.
//
pub fn exit_status(code: f64) u8 {
    if (!std.math.isFinite(code)) {
        return 0;
    }
    const whole: i64 = @intFromFloat(std.math.clamp(@trunc(code), -9.0e18, 9.0e18));
    return @truncate(@as(u64, @bitCast(whole)));
}

//
// setProcessHooks(ticks, beforeExit, exit, writeFailed): the functions through which the runtime
// runs the process: `ticks()` runs the tick queue and returns whether it ran a callback,
// `beforeExit()` emits 'beforeExit' when the event loop is empty, `exit(code)` emits 'exit' and
// returns the exit code to end with, and `writeFailed()` hears of each failed console write to
// standard output, which process.stdout then reports as node's does.
//
pub fn set_process_hooks(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const ticks = define.argument(call, 0);
    const before_exit = define.argument(call, 1);
    const exit_hook = define.argument(call, 2);
    const write_failed = define.argument(call, 3);
    if (!object.is_callable(ticks) or !object.is_callable(before_exit) or !object.is_callable(exit_hook) or !object.is_callable(write_failed)) {
        return errors.throw_type_error(rt, "setProcessHooks takes four functions");
    }
    rt.tick_hook = ticks;
    rt.before_exit_hook = before_exit;
    rt.exit_hook = exit_hook;
    rt.write_failed_hook = write_failed;
    return undefined_value;
}

//
// reportWriteError(): writes node's report of an 'error' event on standard output that nothing
// listens for on standard error. The process global then ends the program, as node does.
//
pub fn report_write_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    _ = platform_module.write_bytes(&rt.platform, .standard_error, console.unhandled_write_error_text);
    return undefined_value;
}

//
// Runs the process's tick queue, when the process global has set its hooks. Returns whether a
// tick ran, or the exception a tick threw.
//
pub fn run_ticks(rt: *Runtime) Thrown!bool {
    if (rt.tick_hook == undefined_value) {
        return false;
    }
    const ran = try function.call(rt, rt.tick_hook, undefined_value, &.{});
    return ran == value_module.true_value;
}

//
// Emits the process's 'beforeExit' event, when the process global has set its hooks.
//
pub fn run_before_exit(rt: *Runtime) Thrown!void {
    if (rt.before_exit_hook == undefined_value) {
        return;
    }
    _ = try function.call(rt, rt.before_exit_hook, undefined_value, &.{});
}

//
// Emits the process's 'exit' event with `status` and returns the status to end with, which a
// listener can change through process.exitCode, or the exception a listener threw, which ends
// the process with 1 once it is reported. The event is emitted once: the hooks are cleared first.
//
pub fn run_exit(rt: *Runtime, status: u8) Thrown!u8 {
    if (rt.exit_hook == undefined_value) {
        return status;
    }
    const hook = rt.exit_hook;
    rt.exit_hook = undefined_value;
    rt.tick_hook = undefined_value;
    rt.before_exit_hook = undefined_value;
    const result = try function.call(rt, hook, undefined_value, &.{value_module.from_number(@floatFromInt(status))});
    if (!value_module.is_number(result)) {
        return status;
    }
    return exit_status(value_module.to_number_unchecked(result));
}

test {
    _ = @import("node-process.test.zig");
}
