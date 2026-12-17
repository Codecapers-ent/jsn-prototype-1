//
// Built-in area: node-process. The native functions the process global, in
// node-globals-process.zig, calls directly: the high-resolution clock, the time since the
// program started, its memory use, writes to the standard streams, ending the process, and
// the hooks through which the runtime runs the process's tick queue and its 'beforeExit' and
// 'exit' events. docs/node-modules.md explains the process global.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const console = @import("console.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const heap = @import("../heap.zig");
const inspect = @import("../inspect.zig");
const node_buffer = @import("node-buffer.zig");
const platform_module = @import("../platform.zig");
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

//
// Returns whether `name` can name an environment variable: not empty and holding no
// equals sign, as node's process.env silently refuses the others.
//
pub fn is_environment_name(name: []const u8) bool {
    if (name.len == 0) {
        return false;
    }
    assert(name.len > 0);
    return std.mem.indexOfScalar(u8, name, '=') == null;
}

//
// One environment entry split at its first equals sign: the name and the value, where
// the value keeps any later equals signs. An entry with no equals sign has an empty
// value, as a Windows entry such as "=C:=C:\" splits at its second character's sign.
//
pub const EnvironmentEntry = struct {
    name: []const u8,
    value: []const u8,
};

//
// Splits an environment entry of the form "NAME=value" into its name and value. A
// leading equals sign belongs to the name, as in the hidden Windows drive entries.
//
pub fn split_environment_entry(entry: []const u8) EnvironmentEntry {
    assert(entry.len > 0);
    var start: usize = 0;
    if (entry[0] == '=') {
        start = 1;
    }
    const at = std.mem.indexOfScalarPos(u8, entry, start, '=') orelse {
        return .{
            .name = entry,
            .value = "",
        };
    };
    assert(at >= start);
    return .{
        .name = entry[0..at],
        .value = entry[at + 1 ..],
    };
}

//
// Returns whether two environment names are the same name: exactly, or without regard
// to letter case on Windows, where `ignore_case` is set, as node's process.env reads
// them there.
//
pub fn environment_names_equal(left: []const u8, right: []const u8, ignore_case: bool) bool {
    if (ignore_case) {
        return std.ascii.eqlIgnoreCase(left, right);
    }
    return std.mem.eql(u8, left, right);
}

//
// Parses an octal mask string such as "022" as process.umask takes it, and returns
// the mask, or null when the text is not octal digits within 32 bits.
//
pub fn parse_octal_mask(text: []const u8) ?u32 {
    if (text.len == 0) {
        return null;
    }
    assert(text.len > 0);
    var mask: u64 = 0;
    for (text) |digit| {
        if (digit < '0' or digit > '7') {
            return null;
        }
        mask = mask * 8 + (digit - '0');
        if (mask > 0xffff_ffff) {
            return null;
        }
    }
    assert(mask <= 0xffff_ffff);
    return @intCast(mask);
}

//
// Returns `current` less `previous`, never below zero: one figure of process.cpuUsage
// with a previous reading taken from it, in microseconds.
//
pub fn cpu_usage_difference(current: u64, previous: f64) f64 {
    assert(current >= 0);
    const now: f64 = @floatFromInt(current);
    if (previous >= now) {
        return 0;
    }
    assert(previous < now);
    return now - previous;
}

//
// Returns node's description of an error name, for the message of a system error such
// as process.chdir's, or a general description for a name not listed here.
//
pub fn error_description(name: []const u8) []const u8 {
    assert(name.len > 0);
    const descriptions = [_]struct { name: []const u8, text: []const u8 }{
        .{ .name = "EACCES", .text = "permission denied" },
        .{ .name = "EBADF", .text = "bad file descriptor" },
        .{ .name = "EINVAL", .text = "invalid argument" },
        .{ .name = "EIO", .text = "i/o error" },
        .{ .name = "ELOOP", .text = "too many symbolic links encountered" },
        .{ .name = "ENAMETOOLONG", .text = "name too long" },
        .{ .name = "ENOENT", .text = "no such file or directory" },
        .{ .name = "ENOMEM", .text = "not enough memory" },
        .{ .name = "ENOTDIR", .text = "not a directory" },
        .{ .name = "EPERM", .text = "operation not permitted" },
        .{ .name = "ESRCH", .text = "no such process" },
    };
    for (descriptions) |description| {
        if (std.mem.eql(u8, description.name, name)) {
            return description.text;
        }
    }
    assert(name.len > 0);
    return "unknown error";
}

//
// Returns whether `name` is an encoding process.stdin.setEncoding takes, in any of
// node's spellings of it, as Buffer.isEncoding tells it.
//
pub fn is_encoding_name(name: []const u8) bool {
    assert(name.len > 0);
    const names = [_][]const u8{
        "utf8",       "utf-8",      "utf16le",    "utf-16le",   "ucs2",
        "ucs-2",      "latin1",     "binary",     "ascii",      "base64",
        "base64url",  "hex",
    };
    for (names) |candidate| {
        if (std.ascii.eqlIgnoreCase(name, candidate)) {
            return true;
        }
    }
    assert(name.len > 0);
    return false;
}

//
// Writes `bytes` into `output` as hexadecimal text, two lower-case digits per byte,
// as a stdin chunk in the hex encoding is given. The caller owns `output`.
//
pub fn append_hex(output: *std.ArrayList(u8), gpa: std.mem.Allocator, bytes: []const u8) !void {
    assert(bytes.len < (1 << 32));
    const digits = "0123456789abcdef";
    for (bytes) |byte| {
        try output.append(gpa, digits[byte >> 4]);
        try output.append(gpa, digits[byte & 0x0f]);
    }
    assert(output.items.len >= bytes.len * 2);
}

//
// Writes `bytes` into `output` as base64 text, or base64url text when `url` is set,
// as a stdin chunk in either encoding is given. The caller owns `output`.
//
pub fn append_base64(
    output: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    bytes: []const u8,
    url: bool,
) !void {
    assert(bytes.len < (1 << 32));
    var alphabet: []const u8 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    if (url) {
        alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    }
    var index: usize = 0;
    while (index + 3 <= bytes.len) : (index += 3) {
        const group: u32 = (@as(u32, bytes[index]) << 16) |
            (@as(u32, bytes[index + 1]) << 8) | bytes[index + 2];
        try output.append(gpa, alphabet[(group >> 18) & 0x3f]);
        try output.append(gpa, alphabet[(group >> 12) & 0x3f]);
        try output.append(gpa, alphabet[(group >> 6) & 0x3f]);
        try output.append(gpa, alphabet[group & 0x3f]);
    }
    const rest = bytes.len - index;
    if (rest == 1) {
        const group: u32 = @as(u32, bytes[index]) << 16;
        try output.append(gpa, alphabet[(group >> 18) & 0x3f]);
        try output.append(gpa, alphabet[(group >> 12) & 0x3f]);
        if (!url) {
            try output.appendSlice(gpa, "==");
        }
    }
    if (rest == 2) {
        const group: u32 = (@as(u32, bytes[index]) << 16) | (@as(u32, bytes[index + 1]) << 8);
        try output.append(gpa, alphabet[(group >> 18) & 0x3f]);
        try output.append(gpa, alphabet[(group >> 12) & 0x3f]);
        try output.append(gpa, alphabet[(group >> 6) & 0x3f]);
        if (!url) {
            try output.append(gpa, '=');
        }
    }
    assert(index <= bytes.len);
}

test {
    _ = @import("node-process.test.zig");
}
