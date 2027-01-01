//
// Implements node:child_process in Zig, following node's lib/child_process.js and
// lib/internal/child_process.js from v26.15.0 function by function: spawn, exec,
// execFile and fork, their synchronous forms, and the ChildProcess class with its
// stdio streams and exit, close, error, spawn, message and disconnect events. The
// process itself is started, waited for and signalled through the platform layer in
// src/runtime/platform.zig, which is the runtime's only access to the operating
// system. Pipe reading and exit waiting run on the immediate queue, polling the
// platform layer, because the event loop has no descriptor readiness yet.
// node-modules.zig evaluates the module by calling evaluate_child_process here.
// docs/child-process.md explains how child processes work and where jsn differs.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const ipc_channel = @import("node-ipc-channel.zig");
const node_buffer = @import("node-buffer.zig");
const node_globals_process = @import("node-globals-process.zig");
const node_uv_errors = @import("node-uv-errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// The names node:child_process exports besides the default export, in the order the
// default export object holds them, which is the order evaluate_child_process fills
// their cells in.
//
pub const export_names = [_][]const u8{
    "_forkChild", "ChildProcess", "exec",     "execFile", "execFileSync",
    "execSync",   "fork",         "spawn",    "spawnSync",
};

//
// One signal name with its number on each operating system jsn runs on, for the
// killSignal option, ChildProcess.kill and the signal names exit and close carry.
// A number of zero means the system has no such signal, as node's signal table
// leaves it out there.
//
pub const SignalName = struct {
    //
    // The signal's name, such as SIGTERM.
    //
    name: []const u8,

    //
    // The signal's number on Linux, or zero when Linux has no such signal.
    //
    linux: u32,

    //
    // The signal's number on macOS, or zero when macOS has no such signal.
    //
    macos: u32,

    //
    // The signal's number on Windows, or zero when Windows has no such signal.
    //
    windows: u32,
};

//
// The signals node knows, in the order of node's signal table: the POSIX signals
// with each system's numbers, then the signals only some systems define.
//
pub const signal_names = [_]SignalName{
    .{ .name = "SIGHUP", .linux = 1, .macos = 1, .windows = 1 },
    .{ .name = "SIGINT", .linux = 2, .macos = 2, .windows = 2 },
    .{ .name = "SIGQUIT", .linux = 3, .macos = 3, .windows = 3 },
    .{ .name = "SIGILL", .linux = 4, .macos = 4, .windows = 4 },
    .{ .name = "SIGTRAP", .linux = 5, .macos = 5, .windows = 5 },
    .{ .name = "SIGABRT", .linux = 6, .macos = 6, .windows = 6 },
    .{ .name = "SIGIOT", .linux = 6, .macos = 6, .windows = 6 },
    .{ .name = "SIGBUS", .linux = 7, .macos = 10, .windows = 7 },
    .{ .name = "SIGFPE", .linux = 8, .macos = 8, .windows = 8 },
    .{ .name = "SIGKILL", .linux = 9, .macos = 9, .windows = 9 },
    .{ .name = "SIGUSR1", .linux = 10, .macos = 30, .windows = 10 },
    .{ .name = "SIGSEGV", .linux = 11, .macos = 11, .windows = 11 },
    .{ .name = "SIGUSR2", .linux = 12, .macos = 31, .windows = 12 },
    .{ .name = "SIGPIPE", .linux = 13, .macos = 13, .windows = 13 },
    .{ .name = "SIGALRM", .linux = 14, .macos = 14, .windows = 14 },
    .{ .name = "SIGTERM", .linux = 15, .macos = 15, .windows = 15 },
    .{ .name = "SIGCHLD", .linux = 17, .macos = 20, .windows = 0 },
    .{ .name = "SIGCONT", .linux = 18, .macos = 19, .windows = 0 },
    .{ .name = "SIGSTOP", .linux = 19, .macos = 17, .windows = 0 },
    .{ .name = "SIGTSTP", .linux = 20, .macos = 18, .windows = 0 },
    .{ .name = "SIGTTIN", .linux = 21, .macos = 21, .windows = 0 },
    .{ .name = "SIGTTOU", .linux = 22, .macos = 22, .windows = 0 },
    .{ .name = "SIGURG", .linux = 23, .macos = 16, .windows = 0 },
    .{ .name = "SIGXCPU", .linux = 24, .macos = 24, .windows = 0 },
    .{ .name = "SIGXFSZ", .linux = 25, .macos = 25, .windows = 0 },
    .{ .name = "SIGVTALRM", .linux = 26, .macos = 26, .windows = 0 },
    .{ .name = "SIGPROF", .linux = 27, .macos = 27, .windows = 0 },
    .{ .name = "SIGWINCH", .linux = 28, .macos = 28, .windows = 28 },
    .{ .name = "SIGIO", .linux = 29, .macos = 23, .windows = 0 },
    .{ .name = "SIGPWR", .linux = 30, .macos = 0, .windows = 0 },
    .{ .name = "SIGSYS", .linux = 31, .macos = 12, .windows = 0 },
    .{ .name = "SIGBREAK", .linux = 0, .macos = 0, .windows = 21 },
    .{ .name = "SIGLOST", .linux = 29, .macos = 0, .windows = 0 },
    .{ .name = "SIGINFO", .linux = 0, .macos = 29, .windows = 0 },
};

//
// Returns the number of signal `name` on this operating system, or null when the
// name is no signal this system has, as node's signal table answers.
//
pub fn signal_number(rt: *Runtime, name: []const u8) ?u32 {
    assert(name.len > 0);
    for (signal_names) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            const number = switch (rt.platform.os) {
                .linux => entry.linux,
                .macos => entry.macos,
                .windows => entry.windows,
            };
            if (number == 0) {
                return null;
            }
            return number;
        }
    }
    return null;
}

//
// Returns the name of signal `number` on this operating system, or null when no
// signal has that number, as node's table answers for an exit status.
//
pub fn signal_name(rt: *Runtime, number: u32) ?[]const u8 {
    assert(number > 0);
    for (signal_names) |entry| {
        const held = switch (rt.platform.os) {
            .linux => entry.linux,
            .macos => entry.macos,
            .windows => entry.windows,
        };
        if (held == number) {
            return entry.name;
        }
    }
    return null;
}

//
// Stops the program for want of memory, as the runtime does when an allocation it
// cannot report fails.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    return node_shared.property(rt, target, name);
}

//
// Calls property `name` of `target` with `target` as `this`.
//
pub fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Calls `callee` with `this` and `arguments`.
//
pub fn call_value(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(callee));
    assert(this != value_module.empty_value);
    return function.call(rt, callee, this, arguments);
}

//
// Returns the text of `value` in a list the caller frees, in UTF-8, as node's
// argument conversion gives the bytes it passes to the operating system.
//
pub fn text_bytes(rt: *Runtime, value: Value) Thrown!std.ArrayList(u8) {
    assert(value_module.is_string(value));
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    string.append_utf8(rt, &bytes, gpa, value, true) catch out_of_memory(rt);
    assert(bytes.items.len < (1 << 32));
    return bytes;
}

//
// Returns whether `value` is a string without a null character, as node's check of
// a file or argument text asks.
//
pub fn is_clean_text(rt: *Runtime, value: Value) bool {
    if (!value_module.is_string(value)) {
        return false;
    }
    const units = string.units_of(rt, value);
    if (units.latin1) |held| {
        return std.mem.indexOfScalar(u8, held, 0) == null;
    }
    for (units.utf16.?) |unit| {
        if (unit == 0) {
            return false;
        }
    }
    return true;
}

//
// Throws the ERR_INVALID_ARG_TYPE error for argument `name`, which had to be
// `expected` and was `received`, through the constructor the shared state holds.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: Value,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const name_value = node_shared.text_value(rt, name);
    return node_shared.throw_node_error(rt, constructor, &.{ name_value, expected, received });
}

//
// Throws the ERR_INVALID_ARG_VALUE error for argument `name` with node's reason
// text, through the constructor the shared state holds.
//
pub fn throw_invalid_arg_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    reason: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(reason.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
    const name_value = node_shared.text_value(rt, name);
    const reason_value = node_shared.text_value(rt, reason);
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ name_value, received, reason_value },
    );
}

//
// Throws the ERR_OUT_OF_RANGE error for argument `name`, which had to be within
// the range `range` describes and was `received`.
//
pub fn throw_out_of_range(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    range: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(range.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
    const name_value = node_shared.text_value(rt, name);
    const range_value = node_shared.text_value(rt, range);
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ name_value, range_value, received },
    );
}

//
// Makes an error of class `class_name` with node's `code` and `message`, as the
// errors node's child_process code makes directly, such as ERR_UNKNOWN_SIGNAL.
//
pub fn make_coded_error(
    rt: *Runtime,
    class_name: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown!Value {
    assert(message.len > 0);
    const constructor = try node_shared.read_global(rt, class_name);
    const made = try function.construct(
        rt,
        constructor,
        &.{node_shared.text_value(rt, message)},
        constructor,
    );
    if (code.len > 0) {
        try node_shared.set_property(rt, made, "code", node_shared.text_value(rt, code));
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Throws an error of class `class_name` with node's `code` and `message`.
//
pub fn throw_coded_error(
    rt: *Runtime,
    class_name: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown {
    assert(code.len > 0);
    assert(message.len > 0);
    const made = try make_coded_error(rt, class_name, code, message);
    return runtime_state.throw_value(rt, made);
}

//
// Returns a Buffer holding `bytes`, through Buffer.from of their latin1 text.
//
pub fn buffer_from_bytes(rt: *Runtime, state: Value, bytes: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const text = string.string_from_latin1(rt, bytes);
    const latin1 = node_shared.text_value(rt, "latin1");
    const made = try call_method(rt, buffer, "from", &.{ text, latin1 });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the bytes of a Buffer, TypedArray or DataView value in a list the caller
// frees, or null when `value` is none of those.
//
pub fn view_bytes(
    rt: *Runtime,
    state: Value,
    value: Value,
) Thrown!?std.ArrayList(u8) {
    assert(value_module.is_object(state));
    if (!value_module.is_object(value)) {
        return null;
    }
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const is_view = try call_method(rt, array_buffer, "isView", &.{value});
    if (is_view != true_value) {
        return null;
    }
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const backing = try property(rt, value, "buffer");
    const offset = try property(rt, value, "byteOffset");
    const length = try property(rt, value, "byteLength");
    const made = try call_method(rt, buffer, "from", &.{ backing, offset, length });
    const latin1 = node_shared.text_value(rt, "latin1");
    const text = try call_method(rt, made, "toString", &.{latin1});
    assert(value_module.is_string(text));
    const units = string.units_of(rt, text);
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    if (units.latin1) |held| {
        bytes.appendSlice(gpa, held) catch out_of_memory(rt);
    } else {
        for (units.utf16.?) |unit| {
            assert(unit < 256);
            bytes.append(gpa, @intCast(unit)) catch out_of_memory(rt);
        }
    }
    assert(bytes.items.len == string.length_of(text));
    return bytes;
}

//
// Returns `bytes` in the encoding `encoding` names: a Buffer for the buffer
// encoding, and the string Buffer gives for the bytes otherwise.
//
pub fn bytes_in_encoding(
    rt: *Runtime,
    state: Value,
    bytes: []const u8,
    encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const made = try buffer_from_bytes(rt, state, bytes);
    if (encoding == undefined_value or encoding == null_value) {
        return made;
    }
    if (value_module.is_string(encoding) and string.equals_latin1(rt, encoding, "buffer")) {
        return made;
    }
    const text = try call_method(rt, made, "toString", &.{encoding});
    assert(value_module.is_string(text));
    return text;
}

//
// The stdio arrangement of one descriptor of a child, as node's stdio option
// describes it: a pipe the parent holds, the parent's own descriptor, /dev/null,
// a descriptor the program gave, an IPC channel, or input bytes for the
// synchronous forms.
//
pub const StdioKind = enum {
    pipe,
    inherit,
    ignore,
    descriptor,
    ipc,
    input,
};

//
// One descriptor's arrangement in the normalized options.
//
pub const StdioEntry = struct {
    //
    // How the child's descriptor is arranged.
    //
    kind: StdioKind = .pipe,

    //
    // The descriptor the program gave, for the descriptor kind.
    //
    descriptor: i64 = -1,

    //
    // The input value the program gave, for the input kind of the synchronous
    // forms: a string, Buffer, TypedArray or DataView.
    //
    input: Value = undefined_value,
};

//
// The normalized spawn arguments, as node's normalizeSpawnArguments gives them:
// the file and arguments as bytes for the platform layer, the environment pairs,
// the stdio arrangement and the options the ChildProcess keeps. The byte lists
// are owned and freed by free_normalized.
//
pub const Normalized = struct {
    //
    // The file value the program gave, for spawnfile and error paths.
    //
    file_value: Value = undefined_value,

    //
    // The file bytes to execute, after the shell transformation.
    //
    file: std.ArrayList(u8) = .empty,

    //
    // The argument values, for spawnargs.
    //
    argument_values: Value = undefined_value,

    //
    // The argument bytes, argv[0] first.
    //
    arguments: std.ArrayList(std.ArrayList(u8)) = .empty,

    //
    // The working directory bytes, or null to inherit.
    //
    cwd: ?std.ArrayList(u8) = null,

    //
    // The environment pairs as "NAME=value" bytes, or null to inherit.
    //
    environment: ?std.ArrayList(std.ArrayList(u8)) = null,

    //
    // The stdio arrangement, stdio_count entries used.
    //
    stdio: [64]StdioEntry = [_]StdioEntry{.{}} ** 64,

    //
    // How many stdio entries the arrangement holds, at least three.
    //
    stdio_count: u32 = 3,

    //
    // Whether the child is detached from the parent's process group.
    //
    detached: bool = false,

    //
    // Whether the child's window is hidden on Windows.
    //
    windows_hide: bool = true,

    //
    // The user id to run as, or null. A negative id is kept, as node keeps it, and
    // the spawn then fails with EINVAL, as node's does.
    //
    uid: ?i64 = null,

    //
    // The group id to run as, or null, with a negative id kept as uid's is.
    //
    gid: ?i64 = null,

    //
    // Whether the arguments go to the Windows command line as given, without
    // quoting, as node's windowsVerbatimArguments option asks.
    //
    windows_verbatim_arguments: bool = false,

    //
    // The AbortSignal of the signal option, or undefined when none was given. Only
    // the asynchronous forms read it, as node reads it there alone.
    //
    signal: Value = undefined_value,

    //
    // The timeout in milliseconds, zero for none.
    //
    timeout: f64 = 0,

    //
    // The signal that ends a timed-out or over-buffer child, by name.
    //
    kill_signal: []const u8 = "SIGTERM",

    //
    // The encoding output is given in, or undefined for Buffer output.
    //
    encoding: Value = undefined_value,

    //
    // The most output bytes each stream may give for exec and the synchronous
    // forms.
    //
    max_buffer: f64 = 1024 * 1024,

    //
    // Whether an IPC channel was asked for, and at which descriptor.
    //
    ipc_index: ?u32 = null,

    //
    // The serialization form for IPC messages, "json" or "advanced".
    //
    serialization: []const u8 = "json",
};

//
// Frees the byte lists a Normalized holds.
//
pub fn free_normalized(rt: *Runtime, normalized: *Normalized) void {
    const gpa = runtime_state.system_allocator(rt);
    normalized.file.deinit(gpa);
    for (normalized.arguments.items) |*held| {
        held.deinit(gpa);
    }
    normalized.arguments.deinit(gpa);
    if (normalized.cwd) |*held| {
        held.deinit(gpa);
    }
    if (normalized.environment) |*pairs| {
        for (pairs.items) |*held| {
            held.deinit(gpa);
        }
        pairs.deinit(gpa);
    }
    normalized.* = .{};
    assert(normalized.arguments.items.len == 0);
}

//
// Returns the default shell for this operating system, as node's options give:
// /bin/sh, or cmd.exe on Windows from the ComSpec environment variable.
//
pub fn default_shell(rt: *Runtime) []const u8 {
    if (rt.platform.os == .windows) {
        return "cmd.exe";
    }
    assert(rt.platform.os == .linux or rt.platform.os == .macos);
    return "/bin/sh";
}

//
// Reads a boolean option, throwing node's error when it is given and is not a
// boolean, and returns it or `fallback` when it is not given.
//
pub fn read_boolean_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
    fallback: bool,
) Thrown!bool {
    assert(name.len > 0);
    if (options == undefined_value) {
        return fallback;
    }
    const given = try property(rt, options, name);
    if (given == undefined_value) {
        return fallback;
    }
    if (given == true_value) {
        return true;
    }
    if (given == false_value) {
        return false;
    }
    var full: [64]u8 = undefined;
    const full_name = std.fmt.bufPrint(&full, "options.{s}", .{name}) catch unreachable;
    const expected = node_shared.text_value(rt, "boolean");
    return throw_invalid_arg_type(rt, state, full_name, expected, given);
}

//
// Reads the timeout option, validating it as node's normalizeSpawnArguments does,
// and returns the milliseconds, zero when none was given.
//
pub fn read_timeout_option(
    rt: *Runtime,
    state: Value,
    options: Value,
) Thrown!f64 {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return 0;
    }
    const given = try property(rt, options, "timeout");
    if (given == undefined_value) {
        return 0;
    }
    if (!value_module.is_number(given)) {
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, "timeout", expected, given);
    }
    const timeout = value_module.to_number_unchecked(given);
    if (timeout != @floor(timeout)) {
        return throw_out_of_range(rt, state, "timeout", "an integer", given);
    }
    if (!(timeout >= 0) or timeout > 9007199254740991) {
        return throw_out_of_range(
            rt,
            state,
            "timeout",
            ">= 0 && <= 9007199254740991",
            given,
        );
    }
    assert(timeout >= 0);
    return timeout;
}

//
// Reads the killSignal option, validating the signal name as node does, and
// returns the name to keep, SIGTERM when none was given. The name bytes are
// copied into `buffer` when the program gave a name outside the signal table's
// own text, which the table check already refused, so the returned text is the
// table's or the default.
//
pub fn read_kill_signal_option(
    rt: *Runtime,
    state: Value,
    options: Value,
) Thrown![]const u8 {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return "SIGTERM";
    }
    const given = try property(rt, options, "killSignal");
    if (given == undefined_value) {
        return "SIGTERM";
    }
    if (value_module.is_number(given)) {
        const number: u32 = @intFromFloat(value_module.to_number_unchecked(given));
        if (signal_name(rt, number)) |name| {
            return name;
        }
        var message: [96]u8 = undefined;
        const text = std.fmt.bufPrint(&message, "Unknown signal: {d}", .{number}) catch
            unreachable;
        return throw_coded_error(rt, "TypeError", "ERR_UNKNOWN_SIGNAL", text);
    }
    if (!value_module.is_string(given)) {
        const expected = node_shared.text_value(rt, "string");
        return throw_invalid_arg_type(rt, state, "options.killSignal", expected, given);
    }
    var bytes = try text_bytes(rt, given);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (signal_number(rt, bytes.items) == null) {
        const gpa = runtime_state.system_allocator(rt);
        var message: std.ArrayList(u8) = .empty;
        defer message.deinit(gpa);
        message.appendSlice(gpa, "Unknown signal: ") catch out_of_memory(rt);
        message.appendSlice(gpa, bytes.items) catch out_of_memory(rt);
        return throw_coded_error(rt, "TypeError", "ERR_UNKNOWN_SIGNAL", message.items);
    }
    for (signal_names) |entry| {
        if (std.mem.eql(u8, entry.name, bytes.items)) {
            return entry.name;
        }
    }
    unreachable;
}

//
// Reads an id option, uid or gid, validating it as node does.
//
pub fn read_id_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
) Thrown!?i64 {
    assert(name.len > 0);
    if (options == undefined_value) {
        return null;
    }
    const given = try property(rt, options, name);
    if (given == undefined_value) {
        return null;
    }
    if (!value_module.is_number(given)) {
        var full: [64]u8 = undefined;
        const full_name = std.fmt.bufPrint(&full, "options.{s}", .{name}) catch unreachable;
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, full_name, expected, given);
    }
    const held = value_module.to_number_unchecked(given);
    if (held != @floor(held)) {
        var full: [64]u8 = undefined;
        const full_name = std.fmt.bufPrint(&full, "options.{s}", .{name}) catch unreachable;
        return throw_out_of_range(rt, state, full_name, "an integer", given);
    }
    if (held < -2147483648 or held > 2147483647) {
        var full: [64]u8 = undefined;
        const full_name = std.fmt.bufPrint(&full, "options.{s}", .{name}) catch unreachable;
        return throw_out_of_range(
            rt,
            state,
            full_name,
            ">= -2147483648 && <= 2147483647",
            given,
        );
    }
    return @intFromFloat(held);
}

//
// Reads the serialization option of the asynchronous forms, validating it as
// node does: undefined, 'json' or 'advanced'.
//
pub fn read_serialization_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    normalized: *Normalized,
) Thrown!void {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return;
    }
    const given = try property(rt, options, "serialization");
    if (given == undefined_value) {
        return;
    }
    if (value_module.is_string(given)) {
        if (string.equals_latin1(rt, given, "json")) {
            normalized.serialization = "json";
            return;
        }
        if (string.equals_latin1(rt, given, "advanced")) {
            normalized.serialization = "advanced";
            return;
        }
    }
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
    const name = node_shared.text_value(rt, "options.serialization");
    const reason = node_shared.text_value(rt, "must be one of: undefined, 'json', 'advanced'");
    return node_shared.throw_node_error(rt, constructor, &.{ name, given, reason });
}

//
// Reads the signal option of the asynchronous forms, validating it as an
// AbortSignal as node does, and keeps it for the poll step to watch.
//
pub fn read_signal_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    normalized: *Normalized,
) Thrown!void {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return;
    }
    const given = try property(rt, options, "signal");
    if (given == undefined_value) {
        return;
    }
    const validate = try node_shared.state_get(rt, state, "validateAbortSignal");
    const name = node_shared.text_value(rt, "options.signal");
    _ = try call_value(rt, validate, undefined_value, &.{ given, name });
    normalized.signal = given;
    assert(value_module.is_object(normalized.signal));
}

//
// Reads one stdio entry, as node's getValidStdio and stdio option parsing do:
// 'pipe', 'inherit', 'ignore', 'ipc', a descriptor number, a stream with a
// descriptor, or, for the synchronous forms, input bytes. `index` is the
// descriptor the entry arranges and `sync` says whether input is allowed.
//
pub fn read_stdio_entry(
    rt: *Runtime,
    state: Value,
    given: Value,
    index: u32,
    sync: bool,
) Thrown!StdioEntry {
    assert(index < 64);
    if (given == undefined_value or given == null_value) {
        return .{ .kind = .pipe };
    }
    if (value_module.is_number(given)) {
        const held = value_module.to_number_unchecked(given);
        if (held < 0 or held != @floor(held)) {
            return throw_invalid_arg_value(rt, state, "stdio", "is invalid", given);
        }
        return .{ .kind = .descriptor, .descriptor = @intFromFloat(held) };
    }
    if (value_module.is_string(given)) {
        if (string.equals_latin1(rt, given, "pipe")) {
            return .{ .kind = .pipe };
        }
        if (string.equals_latin1(rt, given, "inherit")) {
            return .{ .kind = .inherit };
        }
        if (string.equals_latin1(rt, given, "ignore")) {
            return .{ .kind = .ignore };
        }
        if (string.equals_latin1(rt, given, "ipc")) {
            return .{ .kind = .ipc };
        }
        if (sync and index == 0) {
            return .{ .kind = .input, .input = given };
        }
        if (!sync) {
            const gpa = runtime_state.system_allocator(rt);
            var bytes = try text_bytes(rt, given);
            defer bytes.deinit(gpa);
            var message: std.ArrayList(u8) = .empty;
            defer message.deinit(gpa);
            message.appendSlice(
                gpa,
                "Asynchronous forks do not support Buffer, TypedArray, DataView or " ++
                    "string input: '",
            ) catch out_of_memory(rt);
            message.appendSlice(gpa, bytes.items) catch out_of_memory(rt);
            message.append(gpa, '\'') catch out_of_memory(rt);
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_INVALID_SYNC_FORK_INPUT",
                message.items,
            );
        }
        return throw_invalid_arg_value(rt, state, "stdio", "is invalid", given);
    }
    if (value_module.is_object(given)) {
        const bytes = try view_bytes(rt, state, given);
        if (bytes) |held| {
            var owned = held;
            owned.deinit(runtime_state.system_allocator(rt));
            if (sync and index == 0) {
                return .{ .kind = .input, .input = given };
            }
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_INVALID_SYNC_FORK_INPUT",
                "Asynchronous forks do not support Buffer, TypedArray, DataView or " ++
                    "string input",
            );
        }
        const fd = try property(rt, given, "fd");
        if (value_module.is_number(fd)) {
            return .{
                .kind = .descriptor,
                .descriptor = @intFromFloat(value_module.to_number_unchecked(fd)),
            };
        }
        return throw_invalid_arg_value(rt, state, "stdio", "is invalid", given);
    }
    return throw_invalid_arg_value(rt, state, "stdio", "is invalid", given);
}

//
// Reads the stdio option into the normalized arrangement, as node's
// normalizeSpawnArguments does: a single word for all three, or an array whose
// entries arrange each descriptor, with missing entries piped.
//
pub fn read_stdio_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    normalized: *Normalized,
    sync: bool,
) Thrown!void {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return;
    }
    const given = try property(rt, options, "stdio");
    if (given == undefined_value) {
        return;
    }
    if (value_module.is_string(given)) {
        if (string.equals_latin1(rt, given, "pipe") or
            string.equals_latin1(rt, given, "inherit") or
            string.equals_latin1(rt, given, "ignore"))
        {
            var index: u32 = 0;
            while (index < 3) : (index += 1) {
                normalized.stdio[index] = try read_stdio_entry(rt, state, given, index, sync);
            }
            return;
        }
        return throw_invalid_arg_value(rt, state, "stdio", "is invalid", given);
    }
    if (!value_module.is_object(given) or object.is_callable(given)) {
        return throw_invalid_arg_value(rt, state, "stdio", "is invalid", given);
    }
    const length = try node_shared.array_length(rt, given);
    if (length > 64) {
        return throw_invalid_arg_value(rt, state, "stdio", "is invalid", given);
    }
    normalized.stdio_count = @max(3, @as(u32, @intCast(length)));
    var index: u32 = 0;
    while (index < normalized.stdio_count) : (index += 1) {
        var entry = undefined_value;
        if (index < length) {
            entry = try node_shared.array_at(rt, given, index);
        }
        normalized.stdio[index] = try read_stdio_entry(rt, state, entry, index, sync);
        if (normalized.stdio[index].kind == .ipc) {
            if (normalized.ipc_index != null) {
                return throw_coded_error(
                    rt,
                    "Error",
                    "ERR_IPC_ONE_PIPE",
                    "Child process can have only one IPC pipe",
                );
            }
            normalized.ipc_index = index;
        }
    }
    assert(normalized.stdio_count >= 3);
}

//
// Reads the env option into environment pairs, as node's normalizeSpawnArguments
// does: each own enumerable property becomes NAME=value with the value converted
// to a string, and an undefined value leaves the name out. A non-object env is
// ignored, as node ignores it. The IPC descriptor is added when a channel was
// asked for, as node adds NODE_CHANNEL_FD.
//
pub fn read_env_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    normalized: *Normalized,
) Thrown!void {
    assert(value_module.is_object(state));
    if (options == undefined_value and normalized.ipc_index == null) {
        return;
    }
    var given = undefined_value;
    if (options != undefined_value) {
        given = try property(rt, options, "env");
    }
    if (!node_shared.has_object_type(given) and normalized.ipc_index == null) {
        return;
    }
    const gpa = runtime_state.system_allocator(rt);
    var pairs: std.ArrayList(std.ArrayList(u8)) = .empty;
    errdefer {
        for (pairs.items) |*held| {
            held.deinit(gpa);
        }
        pairs.deinit(gpa);
    }
    if (node_shared.has_object_type(given)) {
        const keys = try object.own_property_keys(rt, given);
        for (object.keys_of(keys)) |key| {
            if (value_module.is_symbol(key)) {
                continue;
            }
            var descriptor: object.PropertyDescriptor = .{};
            if (!try object.get_own_property(rt, given, key, &descriptor)) {
                continue;
            }
            if (descriptor.fields & object.descriptor_field.enumerable == 0) {
                continue;
            }
            const name = object.key_to_value(rt, key);
            const value = try object.get_property(rt, given, key);
            if (value == undefined_value) {
                continue;
            }
            const text = try conversions.to_string(rt, value);
            var pair: std.ArrayList(u8) = .empty;
            errdefer pair.deinit(gpa);
            var name_bytes = try text_bytes(rt, name);
            defer name_bytes.deinit(gpa);
            pair.appendSlice(gpa, name_bytes.items) catch out_of_memory(rt);
            pair.append(gpa, '=') catch out_of_memory(rt);
            var value_bytes = try text_bytes(rt, text);
            defer value_bytes.deinit(gpa);
            pair.appendSlice(gpa, value_bytes.items) catch out_of_memory(rt);
            pairs.append(gpa, pair) catch out_of_memory(rt);
        }
    } else {
        var buffer: [8192]u8 = undefined;
        var copier: EnvironmentEntryCopier = .{
            .rt = rt,
            .gpa = gpa,
            .pairs = &pairs,
        };
        platform_module.environment_each(&rt.platform, &buffer, &copier);
    }
    if (normalized.ipc_index) |ipc| {
        var pair: std.ArrayList(u8) = .empty;
        var text: [64]u8 = undefined;
        const made = std.fmt.bufPrint(&text, "NODE_CHANNEL_FD={d}", .{ipc}) catch unreachable;
        pair.appendSlice(gpa, made) catch out_of_memory(rt);
        pairs.append(gpa, pair) catch out_of_memory(rt);
        var mode: std.ArrayList(u8) = .empty;
        mode.appendSlice(gpa, "NODE_CHANNEL_SERIALIZATION_MODE=") catch out_of_memory(rt);
        mode.appendSlice(gpa, normalized.serialization) catch out_of_memory(rt);
        pairs.append(gpa, mode) catch out_of_memory(rt);
    }
    normalized.environment = pairs;
    assert(normalized.environment != null);
}

//
// The visitor the environment option's default gives environment_each: it copies each
// "NAME=value" entry of jsn's own environment into the child's list.
//
pub const EnvironmentEntryCopier = struct {
    //
    // The runtime, for out_of_memory when a copy fails.
    //
    rt: *Runtime,
    //
    // The allocator the entries are copied with.
    //
    gpa: std.mem.Allocator,
    //
    // The child's environment list the entries are added to.
    //
    pairs: *std.ArrayList(std.ArrayList(u8)),

    //
    // Adds one entry to the child's list.
    //
    pub fn visit(copier: *EnvironmentEntryCopier, entry: []const u8) bool {
        var pair: std.ArrayList(u8) = .empty;
        pair.appendSlice(copier.gpa, entry) catch out_of_memory(copier.rt);
        copier.pairs.append(copier.gpa, pair) catch out_of_memory(copier.rt);
        return true;
    }
};

//
// Reads the cwd option as node's normalizeSpawnArguments does: a cwd that is not null or
// undefined goes through getValidatedPath(cwd, 'options.cwd'), and the path it gives, a
// string or a Uint8Array, is kept as bytes.
//
pub fn read_cwd_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    normalized: *Normalized,
) Thrown!void {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return;
    }
    const given = try property(rt, options, "cwd");
    if (given == undefined_value or given == null_value) {
        return;
    }
    const path = try validated_path(rt, state, given, "options.cwd");
    if (value_module.is_string(path)) {
        normalized.cwd = try text_bytes(rt, path);
        return;
    }
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    const held = try node_buffer.bytes_argument(rt, path);
    bytes.appendSlice(gpa, held) catch out_of_memory(rt);
    normalized.cwd = bytes;
}

//
// node's getValidatedPath(fileURLOrPath, propName), from lib/internal/fs/utils.js: a file URL,
// as node's isURL tells one, becomes its path through fileURLToPath, whose errors are thrown as
// they are (toPathIfFileURL), and validatePath then takes only a string or a Uint8Array, with
// ERR_INVALID_ARG_TYPE for another value and ERR_INVALID_ARG_VALUE for a path holding a null
// byte. Returns the path, a string or a Uint8Array.
//
pub fn validated_path(
    rt: *Runtime,
    state: Value,
    file_url_or_path: Value,
    prop_name: []const u8,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(prop_name.len > 0);
    var path = file_url_or_path;
    if (try node_globals_process.is_url_like(rt, file_url_or_path)) {
        const file_url_to_path = try node_shared.state_get(rt, state, "fileURLToPath");
        path = try call_value(rt, file_url_to_path, undefined_value, &.{file_url_or_path});
    }
    const path_is_string = value_module.is_string(path);
    const path_is_uint8_array = node_globals_process.is_uint8_array_value(path);
    if (!path_is_string and !path_is_uint8_array) {
        const expected = try text_array_of(rt, &.{ "string", "Buffer", "URL" });
        return throw_invalid_arg_type(rt, state, prop_name, expected, path);
    }
    const has_null = if (path_is_string)
        !is_clean_text(rt, path)
    else
        std.mem.indexOfScalar(u8, try node_buffer.bytes_argument(rt, path), 0) != null;
    if (!has_null) {
        return path;
    }
    return throw_invalid_arg_value(
        rt,
        state,
        prop_name,
        "must be a string, Uint8Array, or URL without null bytes",
        path,
    );
}

//
// Makes an array of the strings in `names`, for an error constructor's
// expected-types argument.
//
pub fn text_array_of(rt: *Runtime, names: []const []const u8) Thrown!Value {
    assert(names.len > 0);
    const made = node_shared.make_array(rt);
    for (names) |name| {
        assert(name.len > 0);
        _ = try node_shared.array_push(rt, made, node_shared.text_value(rt, name));
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Normalizes the spawn arguments, as node's normalizeSpawnArguments does: checks
// the file and arguments, reads the options, applies the shell transformation
// and gives the Normalized the platform layer runs. `sync` says whether the
// synchronous forms' input and encoding options apply.
//
pub fn normalize_spawn_arguments(
    rt: *Runtime,
    state: Value,
    file: Value,
    args: Value,
    options: Value,
    sync: bool,
) Thrown!Normalized {
    assert(value_module.is_object(state));
    var normalized: Normalized = .{};
    errdefer free_normalized(rt, &normalized);
    const gpa = runtime_state.system_allocator(rt);
    if (!value_module.is_string(file)) {
        const expected = node_shared.text_value(rt, "string");
        return throw_invalid_arg_type(rt, state, "file", expected, file);
    }
    if (string.length_of(file) == 0) {
        return throw_invalid_arg_value(rt, state, "file", "cannot be empty", file);
    }
    if (!is_clean_text(rt, file)) {
        return throw_invalid_arg_value(
            rt,
            state,
            "file",
            "must be a string without null bytes",
            file,
        );
    }
    normalized.file_value = file;
    var argument_list = node_shared.make_array(rt);
    if (args != undefined_value) {
        if (!node_shared.has_object_type(args)) {
            const expected = node_shared.text_value(rt, "object");
            return throw_invalid_arg_type(rt, state, "args", expected, args);
        }
        argument_list = args;
    }
    if (options != undefined_value and !node_shared.has_object_type(options)) {
        const expected = node_shared.text_value(rt, "object");
        return throw_invalid_arg_type(rt, state, "options", expected, options);
    }
    const argument_count = try node_shared.array_length(rt, argument_list);
    var argv0 = file;
    if (options != undefined_value) {
        const given_argv0 = try property(rt, options, "argv0");
        if (given_argv0 != undefined_value) {
            if (!value_module.is_string(given_argv0)) {
                const expected = node_shared.text_value(rt, "string");
                return throw_invalid_arg_type(
                    rt,
                    state,
                    "options.argv0",
                    expected,
                    given_argv0,
                );
            }
            argv0 = given_argv0;
        }
    }
    normalized.argument_values = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, normalized.argument_values, argv0);
    normalized.arguments.append(gpa, try text_bytes(rt, argv0)) catch out_of_memory(rt);
    var index: u64 = 0;
    while (index < argument_count) : (index += 1) {
        const given = try node_shared.array_at(rt, argument_list, index);
        const text = try conversions.to_string(rt, given);
        if (!is_clean_text(rt, text)) {
            var name: [32]u8 = undefined;
            const made = std.fmt.bufPrint(&name, "args[{d}]", .{index}) catch unreachable;
            return throw_invalid_arg_value(
                rt,
                state,
                made,
                "must be a string without null bytes",
                text,
            );
        }
        _ = try node_shared.array_push(rt, normalized.argument_values, text);
        normalized.arguments.append(gpa, try text_bytes(rt, text)) catch out_of_memory(rt);
    }
    normalized.file = try text_bytes(rt, file);
    normalized.detached = try read_boolean_option(rt, state, options, "detached", false);
    normalized.windows_hide = try read_boolean_option(
        rt,
        state,
        options,
        "windowsHide",
        true,
    );
    normalized.timeout = try read_timeout_option(rt, state, options);
    normalized.kill_signal = try read_kill_signal_option(rt, state, options);
    normalized.uid = try read_id_option(rt, state, options, "uid");
    normalized.gid = try read_id_option(rt, state, options, "gid");
    normalized.windows_verbatim_arguments = try read_boolean_option(
        rt,
        state,
        options,
        "windowsVerbatimArguments",
        false,
    );
    if (!sync) {
        try read_serialization_option(rt, state, options, &normalized);
        try read_signal_option(rt, state, options, &normalized);
    }
    try read_cwd_option(rt, state, options, &normalized);
    try read_stdio_option(rt, state, options, &normalized, sync);
    if (sync) {
        try read_sync_options(rt, state, options, &normalized);
    }
    try read_env_option(rt, state, options, &normalized);
    try apply_shell_option(rt, state, options, &normalized);
    assert(normalized.arguments.items.len >= 1);
    return normalized;
}

//
// Reads the options only the synchronous forms and exec take: input, encoding
// and maxBuffer, validating them as node does.
//
pub fn read_sync_options(
    rt: *Runtime,
    state: Value,
    options: Value,
    normalized: *Normalized,
) Thrown!void {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return;
    }
    const input = try property(rt, options, "input");
    if (input != undefined_value and input != null_value) {
        if (!value_module.is_string(input)) {
            const bytes = try view_bytes(rt, state, input);
            if (bytes) |held| {
                var owned = held;
                owned.deinit(runtime_state.system_allocator(rt));
            } else {
                const expected = try text_array_of(
                    rt,
                    &.{ "string", "Buffer", "TypedArray", "DataView" },
                );
                return throw_invalid_arg_type(
                    rt,
                    state,
                    "options.stdio[0]",
                    expected,
                    input,
                );
            }
        }
        normalized.stdio[0] = .{ .kind = .input, .input = input };
    }
    const encoding = try property(rt, options, "encoding");
    if (encoding != undefined_value and encoding != null_value) {
        if (!value_module.is_string(encoding)) {
            const expected = node_shared.text_value(rt, "string");
            return throw_invalid_arg_type(rt, state, "options.encoding", expected, encoding);
        }
        const buffer = try node_shared.state_get(rt, state, "Buffer");
        const known = try call_method(rt, buffer, "isEncoding", &.{encoding});
        if (known != true_value) {
            const constructor = try node_shared.state_get(rt, state, "ERR_UNKNOWN_ENCODING");
            return node_shared.throw_node_error(rt, constructor, &.{encoding});
        }
        normalized.encoding = encoding;
    }
    try read_max_buffer_option(rt, state, options, normalized);
}

//
// Reads exec and execFile's options: input, encoding and maxBuffer, as node
// reads them there. An encoding Buffer does not know is left as Buffer output,
// where the synchronous forms throw ERR_UNKNOWN_ENCODING.
//
pub fn read_exec_options(
    rt: *Runtime,
    state: Value,
    options: Value,
    normalized: *Normalized,
) Thrown!void {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        normalized.encoding = node_shared.text_value(rt, "utf8");
        return;
    }
    const input = try property(rt, options, "input");
    if (input != undefined_value and input != null_value) {
        if (!value_module.is_string(input)) {
            const bytes = try view_bytes(rt, state, input);
            if (bytes) |held| {
                var owned = held;
                owned.deinit(runtime_state.system_allocator(rt));
            } else {
                const expected = try text_array_of(
                    rt,
                    &.{ "string", "Buffer", "TypedArray", "DataView" },
                );
                return throw_invalid_arg_type(
                    rt,
                    state,
                    "options.stdio[0]",
                    expected,
                    input,
                );
            }
        }
        normalized.stdio[0] = .{ .kind = .input, .input = input };
    }
    const encoding = try property(rt, options, "encoding");
    if (encoding == undefined_value) {
        normalized.encoding = node_shared.text_value(rt, "utf8");
    } else if (value_module.is_string(encoding)) {
        const buffer = try node_shared.state_get(rt, state, "Buffer");
        const known = try call_method(rt, buffer, "isEncoding", &.{encoding});
        if (known == true_value) {
            normalized.encoding = encoding;
        }
    }
    try read_max_buffer_option(rt, state, options, normalized);
    assert(normalized.max_buffer >= 0);
}

//
// Reads the maxBuffer option, validating it as node does.
//
pub fn read_max_buffer_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    normalized: *Normalized,
) Thrown!void {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return;
    }
    const given = try property(rt, options, "maxBuffer");
    if (given == undefined_value) {
        return;
    }
    if (!value_module.is_number(given)) {
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, "options.maxBuffer", expected, given);
    }
    const held = value_module.to_number_unchecked(given);
    if (!(held >= 0)) {
        return throw_out_of_range(rt, state, "options.maxBuffer", ">= 0", given);
    }
    normalized.max_buffer = held;
    assert(normalized.max_buffer >= 0);
}

//
// Applies the shell option, as node's normalizeSpawnArguments does: the command
// and its arguments become one command line run by the shell, /bin/sh -c on
// POSIX and cmd.exe /d /s /c on Windows.
//
pub fn apply_shell_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    normalized: *Normalized,
) Thrown!void {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return;
    }
    const given = try property(rt, options, "shell");
    if (given == undefined_value or given == false_value) {
        return;
    }
    var shell: []const u8 = default_shell(rt);
    var shell_bytes: ?std.ArrayList(u8) = null;
    defer if (shell_bytes) |*held| held.deinit(runtime_state.system_allocator(rt));
    if (value_module.is_string(given)) {
        shell_bytes = try text_bytes(rt, given);
        shell = shell_bytes.?.items;
    } else if (given != true_value) {
        const expected = try text_array_of(rt, &.{ "boolean", "string" });
        return throw_invalid_arg_type(rt, state, "options.shell", expected, given);
    }
    const gpa = runtime_state.system_allocator(rt);
    var command: std.ArrayList(u8) = .empty;
    errdefer command.deinit(gpa);
    command.appendSlice(gpa, normalized.file.items) catch out_of_memory(rt);
    for (normalized.arguments.items[1..]) |held| {
        command.append(gpa, ' ') catch out_of_memory(rt);
        if (rt.platform.os == .windows) {
            command.appendSlice(gpa, held.items) catch out_of_memory(rt);
        } else {
            append_shell_quoted(rt, &command, held.items);
        }
    }
    var file: std.ArrayList(u8) = .empty;
    file.appendSlice(gpa, shell) catch out_of_memory(rt);
    normalized.file.deinit(gpa);
    normalized.file = file;
    for (normalized.arguments.items) |*held| {
        held.deinit(gpa);
    }
    normalized.arguments.clearRetainingCapacity();
    var argv0: std.ArrayList(u8) = .empty;
    argv0.appendSlice(gpa, shell) catch out_of_memory(rt);
    normalized.arguments.append(gpa, argv0) catch out_of_memory(rt);
    if (rt.platform.os == .windows and is_cmd_shell(shell)) {
        // cmd.exe reads the quoted command line as it is, so node passes it
        // with windowsVerbatimArguments and no quoting of its own.
        for ([_][]const u8{ "/d", "/s", "/c" }) |flag| {
            var held: std.ArrayList(u8) = .empty;
            held.appendSlice(gpa, flag) catch out_of_memory(rt);
            normalized.arguments.append(gpa, held) catch out_of_memory(rt);
        }
        var quoted: std.ArrayList(u8) = .empty;
        quoted.append(gpa, '"') catch out_of_memory(rt);
        quoted.appendSlice(gpa, command.items) catch out_of_memory(rt);
        quoted.append(gpa, '"') catch out_of_memory(rt);
        command.deinit(gpa);
        normalized.arguments.append(gpa, quoted) catch out_of_memory(rt);
        normalized.windows_verbatim_arguments = true;
    } else {
        var flag: std.ArrayList(u8) = .empty;
        flag.appendSlice(gpa, "-c") catch out_of_memory(rt);
        normalized.arguments.append(gpa, flag) catch out_of_memory(rt);
        normalized.arguments.append(gpa, command) catch out_of_memory(rt);
    }
    assert(normalized.arguments.items.len >= 3);
}

//
// Whether a Windows shell is cmd.exe, as node's /^(?:.*\\)?cmd(?:\.exe)?$/i
// tells it: cmd or cmd.exe in any case, after any directory.
//
pub fn is_cmd_shell(shell: []const u8) bool {
    var name = shell;
    if (std.mem.lastIndexOfScalar(u8, shell, '\\')) |at| {
        name = shell[at + 1 ..];
    }
    return std.ascii.eqlIgnoreCase(name, "cmd") or std.ascii.eqlIgnoreCase(name, "cmd.exe");
}

//
// Appends `text` to a shell command line, quoted when it holds characters the
// shell would split or expand, as node's shell argument joining does.
//
pub fn append_shell_quoted(rt: *Runtime, command: *std.ArrayList(u8), text: []const u8) void {
    const gpa = runtime_state.system_allocator(rt);
    var plain = text.len > 0;
    for (text) |byte| {
        const word = std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '-' or
            byte == '.' or byte == '/' or byte == ':' or byte == '=' or byte == ',';
        if (!word) {
            plain = false;
        }
    }
    if (plain) {
        command.appendSlice(gpa, text) catch out_of_memory(rt);
        return;
    }
    command.append(gpa, '\'') catch out_of_memory(rt);
    for (text) |byte| {
        if (byte == '\'') {
            command.appendSlice(gpa, "'\\''") catch out_of_memory(rt);
        } else {
            command.append(gpa, byte) catch out_of_memory(rt);
        }
    }
    command.append(gpa, '\'') catch out_of_memory(rt);
    assert(command.items.len > 0);
}

//
// Returns the errno name for `errno` on this operating system, such as ENOENT,
// from node:os's errno table, or UNKNOWN when no name matches.
//
pub fn errno_name(rt: *Runtime, errno: i32) []const u8 {
    return errno_name_on(rt.platform.os, errno);
}

//
// Returns the code libuv gives for the system error `errno`, as node's errors
// carry it: the negated errno on Linux and macOS, and libuv's own code for the
// error's name on Windows, such as -4058 for ENOENT.
//
pub fn uv_error_code(rt: *Runtime, errno: i32) i32 {
    assert(errno != 0);
    if (rt.platform.os != .windows) {
        return -errno;
    }
    const name = errno_name(rt, errno);
    for (node_uv_errors.uv_errors) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            return entry.windows;
        }
    }
    return -errno;
}

//
// Returns the errno name for `errno` on `os`, as errno_name gives it.
//
pub fn errno_name_on(os: platform_module.Os, errno: i32) []const u8 {
    const node_os = @import("node-os.zig");
    assert(errno != 0);
    for (node_os.errno_constants) |entry| {
        const held = switch (os) {
            .linux => entry.linux,
            .macos => entry.macos,
            .windows => entry.windows,
        };
        if (held != null and held.? == errno) {
            return entry.name;
        }
    }
    return "UNKNOWN";
}

//
// Makes the system error a failed spawn gives, as node's spawn error: an Error
// with code, errno, syscall, path and spawnargs, and the message
// "spawn <file> <code>".
//
pub fn make_spawn_error(
    rt: *Runtime,
    state: Value,
    normalized: *const Normalized,
    errno: i32,
    sync: bool,
) Thrown!Value {
    assert(errno != 0);
    assert(value_module.is_object(state));
    const code = errno_name(rt, errno);
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    if (sync) {
        message.appendSlice(gpa, "spawnSync ") catch out_of_memory(rt);
    } else {
        message.appendSlice(gpa, "spawn ") catch out_of_memory(rt);
    }
    message.appendSlice(gpa, normalized.file.items) catch out_of_memory(rt);
    message.append(gpa, ' ') catch out_of_memory(rt);
    message.appendSlice(gpa, code) catch out_of_memory(rt);
    const made = try make_coded_error(rt, "Error", code, message.items);
    try node_shared.set_property(
        rt,
        made,
        "errno",
        value_module.from_number(@floatFromInt(uv_error_code(rt, errno))),
    );
    var syscall: std.ArrayList(u8) = .empty;
    defer syscall.deinit(gpa);
    if (sync) {
        syscall.appendSlice(gpa, "spawnSync ") catch out_of_memory(rt);
    } else {
        syscall.appendSlice(gpa, "spawn ") catch out_of_memory(rt);
    }
    syscall.appendSlice(gpa, normalized.file.items) catch out_of_memory(rt);
    const syscall_text = string.string_from_wtf8(rt, syscall.items);
    try node_shared.set_property(rt, made, "syscall", syscall_text);
    try node_shared.set_property(rt, made, "path", normalized.file_value);
    const spawnargs = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, normalized.argument_values);
    var index: u64 = 1;
    while (index < count) : (index += 1) {
        const held = try node_shared.array_at(rt, normalized.argument_values, index);
        _ = try node_shared.array_push(rt, spawnargs, held);
    }
    try node_shared.set_property(rt, made, "spawnargs", spawnargs);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the environment entries of `environment`, or null when it holds
// none, for the platform request.
//
pub fn environment_items(environment: ?std.ArrayList([]const u8)) ?[]const []const u8 {
    if (environment) |held| {
        return held.items;
    }
    return null;
}

//
// Runs the platform spawn for the normalized arguments and returns the spawned
// record, or the errno that stopped it. The byte slices the platform layer reads
// are gathered here and freed once it returns.
//
pub fn run_platform_spawn(
    rt: *Runtime,
    normalized: *const Normalized,
) struct { errno: i32, spawned: platform_module.ChildSpawned } {
    assert(normalized.arguments.items.len >= 1);
    const gpa = runtime_state.system_allocator(rt);
    var arguments: std.ArrayList([]const u8) = .empty;
    defer arguments.deinit(gpa);
    for (normalized.arguments.items) |held| {
        arguments.append(gpa, held.items) catch out_of_memory(rt);
    }
    var environment: ?std.ArrayList([]const u8) = null;
    defer if (environment) |*held| held.deinit(gpa);
    if (normalized.environment) |pairs| {
        var list: std.ArrayList([]const u8) = .empty;
        for (pairs.items) |held| {
            list.append(gpa, held.items) catch out_of_memory(rt);
        }
        environment = list;
    }
    var stdio: [64]platform_module.ChildStdio = undefined;
    var index: u32 = 0;
    while (index < normalized.stdio_count) : (index += 1) {
        const entry = normalized.stdio[index];
        stdio[index] = .{
            .kind = switch (entry.kind) {
                .pipe, .input, .ipc => .pipe,
                .inherit => .inherit,
                .ignore => .ignore,
                .descriptor => .descriptor,
            },
            .descriptor = entry.descriptor,
        };
    }
    var cwd: ?[]const u8 = null;
    if (normalized.cwd) |held| {
        cwd = held.items;
    }
    if (rt.platform.os != .windows) {
        const bad_uid = normalized.uid != null and normalized.uid.? < 0;
        const bad_gid = normalized.gid != null and normalized.gid.? < 0;
        if (bad_uid or bad_gid) {
            return .{
                .errno = 22,
                .spawned = .{
                    .pid = 0,
                    .descriptors = [_]i64{-1} ** 64,
                },
            };
        }
    }
    var uid: ?u32 = null;
    if (normalized.uid) |held| {
        if (held >= 0) {
            uid = @intCast(held);
        }
    }
    var gid: ?u32 = null;
    if (normalized.gid) |held| {
        if (held >= 0) {
            gid = @intCast(held);
        }
    }
    const request: platform_module.ChildRequest = .{
        .file = normalized.file.items,
        .arguments = arguments.items,
        .environment = environment_items(environment),
        .cwd = cwd,
        .stdio = stdio[0..normalized.stdio_count],
        .detached = normalized.detached,
        .uid = uid,
        .gid = gid,
        .windows_hide = normalized.windows_hide,
        .windows_verbatim_arguments = normalized.windows_verbatim_arguments,
    };
    var spawned: platform_module.ChildSpawned = .{
        .pid = 0,
        .descriptors = [_]i64{-1} ** 64,
    };
    const errno = platform_module.child_spawn(&rt.platform, &request, &spawned);
    return .{ .errno = errno, .spawned = spawned };
}

//
// Returns a field of a record object, or undefined when it holds no such field.
//
pub fn field(rt: *Runtime, record: Value, name: []const u8) Value {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    return property(rt, record, name) catch undefined_value;
}

//
// Stores a field on a record object.
//
pub fn set_field(rt: *Runtime, record: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    node_shared.define_data(rt, record, name, value, attribute.default_data);
}

//
// Returns a number field of a record, or zero when it holds no number.
//
pub fn field_number(rt: *Runtime, record: Value, name: []const u8) f64 {
    const held = field(rt, record, name);
    if (!value_module.is_number(held)) {
        return 0;
    }
    return value_module.to_number_unchecked(held);
}

//
// Stores a number field on a record.
//
pub fn set_field_number(rt: *Runtime, record: Value, name: []const u8, value: f64) void {
    assert(name.len > 0);
    set_field(rt, record, name, value_module.from_number(value));
}

//
// Returns a boolean field of a record.
//
pub fn field_bool(rt: *Runtime, record: Value, name: []const u8) bool {
    return field(rt, record, name) == true_value;
}

//
// Stores a boolean field on a record.
//
pub fn set_field_bool(rt: *Runtime, record: Value, name: []const u8, value: bool) void {
    assert(name.len > 0);
    if (value) {
        set_field(rt, record, name, true_value);
    } else {
        set_field(rt, record, name, false_value);
    }
}

//
// Makes a record object: a null-prototype object holding a child's state, which
// JavaScript code never sees.
//
pub fn make_record(rt: *Runtime) Value {
    const made = object.create_object(rt, null_value);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a native closure holding the shared state, a record and a number in its
// slots, as the stream and polling callbacks keep what they act on.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
    record: Value,
    held: f64,
) Value {
    assert(value_module.is_object(state));
    var name_value = node_shared.text_value(rt, "");
    if (name.len > 0) {
        name_value = define.key_of(rt, name);
    }
    const made = define.create_function(rt, body, name_value, length);
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = record;
    define.slots_of(made)[2] = value_module.from_number(held);
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Emits an event on a child, as its EventEmitter emit does, and returns whether
// a listener heard it. A listener that throws stops the poll step with the
// exception, as node's event delivery does.
//
pub fn emit_child(
    rt: *Runtime,
    child: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!bool {
    assert(name.len > 0);
    assert(value_module.is_object(child));
    const name_value = node_shared.text_value(rt, name);
    var all: [4]Value = undefined;
    all[0] = name_value;
    for (arguments, 0..) |held, index| {
        all[index + 1] = held;
    }
    const result = try call_method(rt, child, "emit", all[0 .. arguments.len + 1]);
    return result == true_value;
}

//
// The read function of a child's stdout or stderr stream: reading is driven by
// the poll step pushing what the pipe gives, so it takes no action, as a paused
// stream's read does until data arrives.
//
pub fn stream_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return undefined_value;
}

//
// The write function of a child's stdin stream: queues the chunk for the poll
// step to write to the pipe, holding its callback until the bytes are written,
// as node's pipe write does.
//
pub fn stream_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const record = define.slots_of(call.callee)[1];
    const chunk = argument(call, 0);
    const callback = argument(call, 2);
    const queue = field(rt, record, "stdinQueue");
    const entry = make_record(rt);
    const bytes = try chunk_bytes(rt, state, chunk, argument(call, 1));
    set_field(rt, entry, "bytes", try buffer_from_bytes(rt, state, bytes.items));
    var owned = bytes;
    owned.deinit(runtime_state.system_allocator(rt));
    set_field(rt, entry, "offset", value_module.from_number(0));
    set_field(rt, entry, "callback", callback);
    _ = try node_shared.array_push(rt, queue, entry);
    schedule_poll(rt, state);
    assert(value_module.is_object(record));
    return undefined_value;
}

//
// The final function of a child's stdin stream: marks the input ended once the
// queued bytes are written, as node's pipe end does.
//
pub fn stream_final_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const record = define.slots_of(call.callee)[1];
    set_field_bool(rt, record, "stdinEnding", true);
    set_field(rt, record, "stdinFinalCallback", argument(call, 0));
    schedule_poll(rt, state);
    assert(value_module.is_object(record));
    return undefined_value;
}

//
// Returns the bytes of a stream write chunk: a Buffer or view as it is, a string
// in the encoding the write named.
//
pub fn chunk_bytes(
    rt: *Runtime,
    state: Value,
    chunk: Value,
    encoding: Value,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_object(state));
    const view = try view_bytes(rt, state, chunk);
    if (view) |held| {
        return held;
    }
    if (value_module.is_string(chunk)) {
        const buffer = try node_shared.state_get(rt, state, "Buffer");
        var made: Value = undefined;
        if (value_module.is_string(encoding)) {
            made = try call_method(rt, buffer, "from", &.{ chunk, encoding });
        } else {
            made = try call_method(rt, buffer, "from", &.{chunk});
        }
        const held = try view_bytes(rt, state, made);
        assert(held != null);
        return held.?;
    }
    const expected = try text_array_of(rt, &.{ "string", "Buffer", "TypedArray", "DataView" });
    return throw_invalid_arg_type(rt, state, "chunk", expected, chunk);
}

//
// Makes a readable stream for one of a child's output pipes, as node's pipe
// streams are Readable streams the poll step pushes into.
//
pub fn make_read_stream(rt: *Runtime, state: Value, record: Value, index: u32) Thrown!Value {
    assert(index < 64);
    const readable = try node_shared.state_get(rt, state, "Readable");
    const options = object.create_plain_object(rt);
    const read = make_closure(rt, stream_read_body, "read", 1, state, record, @floatFromInt(index));
    set_field(rt, options, "read", read);
    const destroy = make_closure(rt, stream_destroy_body, "destroy", 2, state, record, @floatFromInt(index));
    set_field(rt, options, "destroy", destroy);
    const made = try function.construct(rt, readable, &.{options}, readable);
    assert(value_module.is_object(made));
    define_stream_references(rt, state, record, index, made);
    return made;
}

//
// The destroy of a child's stream: closes this end of the pipe, as net.Socket's _destroy closes
// its handle, so the child's reads end and its writes fail.
//
pub fn stream_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[1];
    const index: u32 = @intFromFloat(value_module.to_number_unchecked(define.slots_of(call.callee)[2]));
    try close_pipe(rt, record, index);
    if (index == 0) {
        set_field(rt, record, "stdinQueue", node_shared.make_array(rt));
    }
    return call_value(rt, argument(call, 1), undefined_value, &.{argument(call, 0)});
}

//
// Closes this end of the child's pipe `index` when it is open.
//
fn close_pipe(rt: *Runtime, record: Value, index: u32) Thrown!void {
    const descriptors = field(rt, record, "descriptors");
    const held = try node_shared.array_at(rt, descriptors, index);
    if (!value_module.is_number(held)) {
        return;
    }
    const descriptor: i64 = @intFromFloat(value_module.to_number_unchecked(held));
    if (descriptor >= 0) {
        _ = platform_module.file_close(&rt.platform, descriptor);
        try node_shared.array_set(rt, descriptors, index, value_module.from_number(-1));
    }
}

//
// Gives a child's stream ref and unref, which node's pipe streams have as sockets: whether the
// pipe keeps the event loop alive.
//
fn define_stream_references(rt: *Runtime, state: Value, record: Value, index: u32, stream: Value) void {
    const held: f64 = @floatFromInt(index);
    set_field(rt, stream, "ref", make_closure(rt, stream_ref_body, "ref", 0, state, record, held));
    set_field(rt, stream, "unref", make_closure(rt, stream_unref_body, "unref", 0, state, record, held));
}

//
// stream.ref() and stream.unref() on a child's stream.
//
pub fn stream_ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_stream_referenced(rt, call, true);
}

pub fn stream_unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_stream_referenced(rt, call, false);
}

fn set_stream_referenced(rt: *Runtime, call: *const NativeCall, referenced: bool) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const index: u32 = @intFromFloat(value_module.to_number_unchecked(slots[2]));
    var name: [32]u8 = undefined;
    set_field_bool(rt, slots[1], unreferenced_field(&name, index), !referenced);
    reschedule_poll(rt, slots[0]);
    return call.this;
}

//
// The name of the record's field that says whether the program unreferenced stream `index`.
//
fn unreferenced_field(buffer: *[32]u8, index: u32) []const u8 {
    return std.fmt.bufPrint(buffer, "unreferenced{d}", .{index}) catch unreachable;
}

//
// Makes a writable stream for a child's stdin pipe.
//
pub fn make_write_stream(rt: *Runtime, state: Value, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    const writable = try node_shared.state_get(rt, state, "Writable");
    const options = object.create_plain_object(rt);
    const write = make_closure(rt, stream_write_body, "write", 3, state, record, 0);
    set_field(rt, options, "write", write);
    const final = make_closure(rt, stream_final_body, "final", 1, state, record, 0);
    set_field(rt, options, "final", final);
    const destroy = make_closure(rt, stream_destroy_body, "destroy", 2, state, record, 0);
    set_field(rt, options, "destroy", destroy);
    const made = try function.construct(rt, writable, &.{options}, writable);
    assert(value_module.is_object(made));
    define_stream_references(rt, state, record, 0, made);
    return made;
}

//
// The ChildProcess constructor body: a plain EventEmitter with the fields node's
// constructor sets, which spawn fills in. Calling it without new throws, as a
// class constructor does.
//
pub fn child_process_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "ChildProcess");
    const constructor = try node_shared.state_get(rt, state, "ChildProcess");
    const prototype = try property(rt, constructor, "prototype");
    const made = try node_shared.prototype_from_new_target(rt, call, prototype);
    const child = object.create_object(rt, made);
    try init_child_fields(rt, state, child);
    assert(value_module.is_object(child));
    return child;
}

//
// Sets the fields node's ChildProcess constructor sets on a new child, in node's
// order, and runs the EventEmitter constructor on it.
//
pub fn init_child_fields(rt: *Runtime, state: Value, child: Value) Thrown!void {
    assert(value_module.is_object(child));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    _ = try call_value(rt, emitter, child, &.{});
    const fields = [_]struct { name: []const u8, value: Value }{
        .{ .name = "_closesNeeded", .value = value_module.from_number(1) },
        .{ .name = "_closesGot", .value = value_module.from_number(0) },
        .{ .name = "connected", .value = false_value },
        .{ .name = "signalCode", .value = null_value },
        .{ .name = "exitCode", .value = null_value },
        .{ .name = "killed", .value = false_value },
        .{ .name = "timedOut", .value = false_value },
        .{ .name = "spawnfile", .value = null_value },
        .{ .name = "_handle", .value = object.create_plain_object(rt) },
    };
    for (fields) |held| {
        node_shared.define_data(rt, child, held.name, held.value, attribute.default_data);
    }
    assert(value_module.is_object(child));
}

//
// ChildProcess.prototype.spawn: starts the child for the options object node
// passes it, which spawn and fork build. A program calling it directly gets the
// same start, as node's method does.
//
pub fn child_spawn_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    if (!node_shared.has_object_type(options)) {
        const expected = node_shared.text_value(rt, "object");
        return throw_invalid_arg_type(rt, state, "options", expected, options);
    }
    const file = try property(rt, options, "file");
    const args = try property(rt, options, "args");
    var normalized = try normalize_spawn_arguments(rt, state, file, args, options, false);
    defer free_normalized(rt, &normalized);
    try start_child(rt, state, call.this, &normalized, undefined_value);
    assert(value_module.is_object(call.this));
    return undefined_value;
}

//
// ChildProcess.prototype.kill: sends a signal to the child, SIGTERM when none is
// named, and returns whether the signal was sent, as node's kill does. A child
// that has exited, or never started, gives false.
//
pub fn child_kill_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try child_record(rt, state, call.this);
    var name: []const u8 = "SIGTERM";
    const given = argument(call, 0);
    if (given != undefined_value) {
        if (value_module.is_number(given)) {
            const number: u32 = @intFromFloat(value_module.to_number_unchecked(given));
            name = signal_name(rt, number) orelse {
                var message: [96]u8 = undefined;
                const text = std.fmt.bufPrint(&message, "Unknown signal: {d}", .{number}) catch
                    unreachable;
                return throw_coded_error(rt, "TypeError", "ERR_UNKNOWN_SIGNAL", text);
            };
        } else if (value_module.is_string(given)) {
            var bytes = try text_bytes(rt, given);
            defer bytes.deinit(runtime_state.system_allocator(rt));
            if (signal_number(rt, bytes.items) == null) {
                const gpa = runtime_state.system_allocator(rt);
                var message: std.ArrayList(u8) = .empty;
                defer message.deinit(gpa);
                message.appendSlice(gpa, "Unknown signal: ") catch out_of_memory(rt);
                message.appendSlice(gpa, bytes.items) catch out_of_memory(rt);
                return throw_coded_error(rt, "TypeError", "ERR_UNKNOWN_SIGNAL", message.items);
            }
            for (signal_names) |entry| {
                if (std.mem.eql(u8, entry.name, bytes.items)) {
                    name = entry.name;
                }
            }
        } else {
            const expected = try text_array_of(rt, &.{ "string", "number" });
            return throw_invalid_arg_type(rt, state, "signal", expected, given);
        }
    }
    const sent = kill_child(rt, record, name);
    if (sent) {
        try node_shared.set_property(rt, call.this, "killed", true_value);
    }
    if (sent) {
        return true_value;
    }
    return false_value;
}

//
// Sends signal `name` to the child a record holds and returns whether it was
// sent. A detached child is signalled by process group, as node's kill does for
// a child it started detached.
//
pub fn kill_child(rt: *Runtime, record: Value, name: []const u8) bool {
    assert(name.len > 0);
    if (field_bool(rt, record, "exited")) {
        return false;
    }
    const pid = field_number(rt, record, "pid");
    if (pid <= 0) {
        return false;
    }
    const number = signal_number(rt, name) orelse return false;
    var target: i64 = @intFromFloat(pid);
    if (field_bool(rt, record, "detached") and rt.platform.os != .windows) {
        target = -target;
    }
    const failed = platform_module.kill_process(&rt.platform, target, number);
    if (failed == null and rt.platform.os == .windows) {
        // Windows ends a process with no signal, and libuv reports the signal
        // a kill sent as the one that ended it, as node gives it.
        set_field_number(rt, record, "killedSignal", @floatFromInt(number));
    }
    return failed == null;
}

//
// ChildProcess.prototype.ref: the child keeps the event loop alive again.
//
pub fn child_ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try child_record(rt, state, call.this);
    set_field_bool(rt, record, "refed", true);
    reschedule_poll(rt, state);
    assert(value_module.is_object(record));
    return undefined_value;
}

//
// ChildProcess.prototype.unref: the child no longer keeps the event loop alive.
//
pub fn child_unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try child_record(rt, state, call.this);
    set_field_bool(rt, record, "refed", false);
    assert(value_module.is_object(record));
    return undefined_value;
}

//
// Returns the record of a ChildProcess, or throws ERR_INVALID_THIS when `this`
// is no child this module made.
//
pub fn child_record(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    return node_shared.instance_state(rt, state, "holders", this, "ChildProcess");
}

//
// Makes the ChildProcess class, extending EventEmitter as node's class does,
// with spawn, kill, ref and unref on its prototype.
//
pub fn create_child_process_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const emitter_prototype = try property(rt, emitter, "prototype");
    const prototype = object.create_object(rt, emitter_prototype);
    const constructor = node_shared.create_class(
        rt,
        child_process_constructor_body,
        "ChildProcess",
        0,
        prototype,
        emitter,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "spawn", child_spawn_method_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "kill", child_kill_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "ref", child_ref_body, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "unref", child_unref_body, 0, state, false, @src());
    // send and disconnect are own properties of a child with an IPC channel, as
    // node's setupChannel defines them there and not on the prototype; start_child
    // sets the channel up through node-ipc-channel.zig.
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Starts a child on a ChildProcess object from the normalized arguments, as
// ChildProcess.prototype.spawn does: runs the platform spawn, sets pid,
// spawnfile, spawnargs and the stdio streams, and queues the poll step that
// reads the pipes and waits for the exit. A spawn that fails sets no pid and
// queues the error and close events, as node does. `exec` is the exec record
// when exec or execFile started the child, holding its callback and buffers.
//
pub fn start_child(
    rt: *Runtime,
    state: Value,
    child: Value,
    normalized: *const Normalized,
    exec: Value,
) Thrown!void {
    assert(value_module.is_object(child));
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "child", child);
    set_field_bool(rt, record, "exited", false);
    set_field_bool(rt, record, "closeEmitted", false);
    set_field_bool(rt, record, "errorEmitted", false);
    set_field_bool(rt, record, "refed", true);
    set_field_bool(rt, record, "detached", normalized.detached);
    set_field_number(rt, record, "pid", 0);
    set_field_number(rt, record, "timeout", normalized.timeout);
    set_field(rt, record, "killSignal", node_shared.text_value(rt, normalized.kill_signal));
    set_field_number(rt, record, "maxBuffer", normalized.max_buffer);
    set_field(rt, record, "encoding", normalized.encoding);
    set_field(rt, record, "exec", exec);
    set_field(rt, record, "stdinQueue", node_shared.make_array(rt));
    set_field(rt, record, "stdoutChunks", node_shared.make_array(rt));
    set_field(rt, record, "stderrChunks", node_shared.make_array(rt));
    set_field_number(rt, record, "stdoutLength", 0);
    set_field_number(rt, record, "stderrLength", 0);
    set_field(rt, record, "signal", normalized.signal);
    set_field(rt, record, "ipcChannel", undefined_value);
    if (normalized.timeout > 0) {
        const now = platform_module.monotonic_nanoseconds(&rt.platform);
        const deadline = @as(f64, @floatFromInt(now)) / 1_000_000.0 + normalized.timeout;
        set_field_number(rt, record, "deadline", deadline);
    }
    const holders = try node_shared.state_get(rt, state, "holders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ child, record });
    try node_shared.set_property(rt, child, "spawnfile", normalized.file_value);
    try node_shared.set_property(rt, child, "spawnargs", normalized.argument_values);
    const result = run_platform_spawn(rt, normalized);
    const descriptors = node_shared.make_array(rt);
    var index: u32 = 0;
    while (index < normalized.stdio_count) : (index += 1) {
        const descriptor = result.spawned.descriptors[index];
        _ = try node_shared.array_push(
            rt,
            descriptors,
            value_module.from_number(@floatFromInt(descriptor)),
        );
        if (descriptor >= 0) {
            _ = platform_module.child_set_nonblocking(&rt.platform, descriptor, true);
        }
    }
    set_field(rt, record, "descriptors", descriptors);
    set_field_number(rt, record, "stdioCount", @floatFromInt(normalized.stdio_count));
    const stdio = node_shared.make_array(rt);
    index = 0;
    while (index < normalized.stdio_count) : (index += 1) {
        const entry = normalized.stdio[index];
        var stream = null_value;
        if (entry.kind == .pipe or entry.kind == .input) {
            if (index == 0) {
                stream = try make_write_stream(rt, state, record);
            } else {
                stream = try make_read_stream(rt, state, record, index);
            }
        }
        _ = try node_shared.array_push(rt, stdio, stream);
    }
    try node_shared.set_property(rt, child, "stdio", stdio);
    try node_shared.set_property(rt, child, "stdin", try node_shared.array_at(rt, stdio, 0));
    try node_shared.set_property(rt, child, "stdout", try node_shared.array_at(rt, stdio, 1));
    try node_shared.set_property(rt, child, "stderr", try node_shared.array_at(rt, stdio, 2));
    if (normalized.ipc_index) |ipc| {
        // Add .send() method and start listening for IPC data: node's setupChannel, on the
        // parent's end of the socket pair, which the channel owns from now on. A child that
        // never started has no channel and stays disconnected.
        const descriptor = result.spawned.descriptors[ipc];
        if (result.errno == 0 and descriptor >= 0) {
            const shared = try node_shared.state_get(rt, state, "ipcShared");
            const channel = try ipc_channel.setup_channel(
                rt,
                shared,
                child,
                descriptor,
                normalized.serialization,
                true,
            );
            set_field(rt, record, "ipcChannel", channel);
            try node_shared.array_set(rt, descriptors, ipc, value_module.from_number(-1));
        }
    }
    if (exec != undefined_value) {
        const input = field(rt, exec, "inputBytes");
        if (value_module.is_object(input)) {
            const entry = make_record(rt);
            set_field(rt, entry, "bytes", input);
            set_field_number(rt, entry, "offset", 0);
            set_field(rt, entry, "callback", undefined_value);
            const queue = field(rt, record, "stdinQueue");
            _ = try node_shared.array_push(rt, queue, entry);
            set_field_bool(rt, record, "stdinEnding", true);
        }
    }
    if (result.errno != 0) {
        const made = try make_spawn_error(rt, state, normalized, result.errno, false);
        set_field(rt, record, "spawnError", made);
        set_field_bool(rt, record, "exited", true);
        set_field_number(rt, record, "exitCode", @floatFromInt(uv_error_code(rt, result.errno)));
        const handle = object.create_plain_object(rt);
        try node_shared.set_property(rt, child, "_handle", handle);
        try add_child(rt, state, record);
        schedule_poll(rt, state);
        return;
    }
    set_field_number(rt, record, "pid", @floatFromInt(result.spawned.pid));
    try node_shared.set_property(
        rt,
        child,
        "pid",
        value_module.from_number(@floatFromInt(result.spawned.pid)),
    );
    const handle = object.create_plain_object(rt);
    try node_shared.set_property(
        rt,
        handle,
        "pid",
        value_module.from_number(@floatFromInt(result.spawned.pid)),
    );
    try node_shared.set_property(rt, child, "_handle", handle);
    set_field_bool(rt, record, "spawnEmitted", false);
    if (value_module.is_object(normalized.signal)) {
        const aborted = try property(rt, normalized.signal, "aborted");
        if (aborted == true_value) {
            if (kill_child(rt, record, normalized.kill_signal)) {
                try node_shared.set_property(rt, child, "killed", true_value);
            }
        }
    }
    try add_child(rt, state, record);
    schedule_poll(rt, state);
    assert(field_number(rt, record, "pid") > 0);
}

//
// Adds a child record to the shared state's list of running children.
//
pub fn add_child(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const children = try node_shared.state_get(rt, state, "children");
    _ = try node_shared.array_push(rt, children, record);
    assert(try node_shared.array_length(rt, children) >= 1);
}

//
// Queues the poll step again, on the immediate queue, where it waits on a timer that doesn't
// keep the event loop alive: something has been referenced, so the next step decides anew.
//
pub fn reschedule_poll(rt: *Runtime, state: Value) void {
    const timer = field(rt, state, "pollTimer");
    if (timer != undefined_value) {
        event_loop.clear_timer(rt, timer);
        set_field(rt, state, "pollTimer", undefined_value);
        set_field_bool(rt, state, "pollScheduled", false);
        schedule_poll(rt, state);
    }
}

//
// Whether a running child keeps the event loop alive, as its process handle does in node until
// its unref(), and as each of its output pipes does until its end or its own unref().
//
pub fn keeps_loop_alive(rt: *Runtime, record: Value) Thrown!bool {
    if (field_bool(rt, record, "refed")) {
        return true;
    }
    const stdio = try property(rt, field(rt, record, "child"), "stdio");
    const count: u32 = @intFromFloat(field_number(rt, record, "stdioCount"));
    var index: u32 = 1;
    while (index < count) : (index += 1) {
        var name: [32]u8 = undefined;
        if (!value_module.is_object(try node_shared.array_at(rt, stdio, index)) or field_bool(rt, record, unreferenced_field(&name, index))) {
            continue;
        }
        const ended = std.fmt.bufPrint(&name, "ended{d}", .{index}) catch unreachable;
        if (!field_bool(rt, record, ended)) {
            return true;
        }
    }
    return false;
}

//
// Queues the poll step on the immediate queue when children are running and no
// step is queued, so pipe data and exits are delivered between callbacks.
//
pub fn schedule_poll(rt: *Runtime, state: Value) void {
    assert(value_module.is_object(state));
    if (field_bool(rt, state, "pollScheduled")) {
        return;
    }
    set_field_bool(rt, state, "pollScheduled", true);
    const step = make_closure(rt, poll_step_body, "", 0, state, state, 0);
    _ = event_loop.queue_immediate(rt, step, undefined_value);
}

//
// One poll step: reads every running child's pipes, writes its queued stdin and
// IPC bytes, checks timeouts and exits, emits the events that are due, and
// queues the next step while a child is still running: on the immediate queue
// when one keeps the event loop alive, and otherwise on a timer that doesn't,
// so that the children are still looked at while something else does.
//
pub fn poll_step_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    set_field_bool(rt, state, "pollScheduled", false);
    set_field(rt, state, "pollTimer", undefined_value);
    const children = try node_shared.state_get(rt, state, "children");
    var any_active = false;
    var any_alive = false;
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, children)) {
        const record = try node_shared.array_at(rt, children, index);
        const active = try poll_child(rt, state, record);
        if (active) {
            any_active = true;
            if (try keeps_loop_alive(rt, record)) {
                any_alive = true;
            }
            index += 1;
        } else {
            _ = try node_shared.array_remove_at(rt, children, index);
        }
    }
    if (any_alive) {
        platform_module.sleep_nanoseconds(&rt.platform, 1_000_000);
        schedule_poll(rt, state);
    } else if (any_active and !field_bool(rt, state, "pollScheduled")) {
        set_field_bool(rt, state, "pollScheduled", true);
        const step = make_closure(rt, poll_step_body, "", 0, state, state, 0);
        const timer = event_loop.start_timer(rt, step, 1, undefined_value, false);
        event_loop.set_timer_referenced(rt, timer, false);
        set_field(rt, state, "pollTimer", timer);
    }
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Polls one child: delivers the spawn event, reads its output pipes into their
// streams and the exec buffers, writes queued stdin and IPC bytes, ends the
// child on timeout or over-buffer output, and emits exit and close when they
// are due. Returns whether the child is still running.
//
pub fn poll_child(rt: *Runtime, state: Value, record: Value) Thrown!bool {
    assert(value_module.is_object(record));
    const child = field(rt, record, "child");
    if (field(rt, record, "spawnError") != undefined_value) {
        if (!field_bool(rt, record, "errorEmitted")) {
            set_field_bool(rt, record, "errorEmitted", true);
            const made = field(rt, record, "spawnError");
            _ = try emit_child(rt, child, "error", &.{made});
            try finish_exec(rt, state, record, made);
        }
        if (!field_bool(rt, record, "closeEmitted")) {
            set_field_bool(rt, record, "closeEmitted", true);
            const code = value_module.from_number(field_number(rt, record, "exitCode"));
            _ = try emit_child(rt, child, "close", &.{ code, null_value });
        }
        return false;
    }
    if (!field_bool(rt, record, "spawnEmitted")) {
        set_field_bool(rt, record, "spawnEmitted", true);
        _ = try emit_child(rt, child, "spawn", &.{});
    }
    try check_abort(rt, state, record);
    try write_queued(rt, state, record, "stdinQueue", 0);
    try finish_stdin(rt, state, record);
    var index: u32 = 1;
    const count: u32 = @intFromFloat(field_number(rt, record, "stdioCount"));
    while (index < count) : (index += 1) {
        try read_pipe(rt, state, record, index);
    }
    const timeout = field_number(rt, record, "timeout");
    if (timeout > 0 and !field_bool(rt, record, "exited") and
        !field_bool(rt, record, "timedOut"))
    {
        const now = platform_module.monotonic_nanoseconds(&rt.platform);
        const now_ms = @as(f64, @floatFromInt(now)) / 1_000_000.0;
        if (now_ms >= field_number(rt, record, "deadline")) {
            set_field_bool(rt, record, "timedOut", true);
            try node_shared.set_property(rt, child, "timedOut", true_value);
            const name = field(rt, record, "killSignal");
            var bytes = try text_bytes(rt, name);
            defer bytes.deinit(runtime_state.system_allocator(rt));
            if (kill_child(rt, record, bytes.items)) {
                try node_shared.set_property(rt, child, "killed", true_value);
            }
        }
    }
    if (!field_bool(rt, record, "exited")) {
        // The IPC channel is read before the child is reaped, as libuv reads a ready pipe
        // before the exit it hears from SIGCHLD in node: a child that closed its channel
        // and then exited gives 'disconnect', on the tick after the channel's end, before
        // 'exit'. When this read ends the channel, the exit waits for the next step.
        const ipc = field(rt, record, "ipcChannel");
        if (ipc != undefined_value and !ipc_channel.is_closed(rt, ipc)) {
            try ipc_channel.poll(rt, ipc);
            if (ipc_channel.is_closed(rt, ipc)) {
                return true;
            }
        }
        var exit: platform_module.ChildExit = .{ .exited = false, .code = 0, .signal = 0 };
        var waited: i32 = 0;
        if (field_bool(rt, record, "reaped")) {
            // Reaped on an earlier step, whose read of the channel then found its end.
            exit = .{
                .exited = field_bool(rt, record, "reapedExited"),
                .code = @intFromFloat(field_number(rt, record, "reapedCode")),
                .signal = @intFromFloat(field_number(rt, record, "reapedSignal")),
            };
        } else {
            const pid: i64 = @intFromFloat(field_number(rt, record, "pid"));
            waited = platform_module.child_wait(&rt.platform, pid, false, &exit);
            if (waited == 0 and ipc != undefined_value and !ipc_channel.is_closed(rt, ipc)) {
                // A child that has exited has no end of the channel open, so the channel's end
                // is there to read now even when the read above came before the child closed
                // its end: read it, and when that ends the channel, give the exit on the next
                // step, after 'disconnect', as node does when both are ready at once.
                try ipc_channel.poll(rt, ipc);
                if (ipc_channel.is_closed(rt, ipc)) {
                    set_field_bool(rt, record, "reaped", true);
                    set_field_bool(rt, record, "reapedExited", exit.exited);
                    set_field_number(rt, record, "reapedCode", @floatFromInt(exit.code));
                    set_field_number(rt, record, "reapedSignal", @floatFromInt(exit.signal));
                    return true;
                }
            }
        }
        if (waited == 0) {
            set_field_bool(rt, record, "exited", true);
            const killed = field_number(rt, record, "killedSignal");
            if (exit.signal == 0 and killed > 0) {
                exit.signal = @intFromFloat(killed);
            }
            if (exit.signal != 0) {
                const name = signal_name(rt, exit.signal) orelse "SIGTERM";
                set_field(rt, record, "signalCode", node_shared.text_value(rt, name));
                try node_shared.set_property(
                    rt,
                    child,
                    "signalCode",
                    node_shared.text_value(rt, name),
                );
            } else {
                set_field_number(rt, record, "exitCode", @floatFromInt(exit.code));
                try node_shared.set_property(
                    rt,
                    child,
                    "exitCode",
                    value_module.from_number(@floatFromInt(exit.code)),
                );
            }
            index = 1;
            while (index < count) : (index += 1) {
                try read_pipe(rt, state, record, index);
                try end_pipe_stream(rt, state, record, index);
            }
            const code_value = field(rt, record, "exitCode");
            var code = null_value;
            if (value_module.is_number(code_value)) {
                code = code_value;
            }
            var signal = field(rt, record, "signalCode");
            if (!value_module.is_string(signal)) {
                signal = null_value;
            }
            _ = try emit_child(rt, child, "exit", &.{ code, signal });
            try finish_exec(rt, state, record, undefined_value);
        }
    }
    // The channel counts toward 'close' as node's maybeClose counts it: the event waits
    // for the channel's end too.
    const channel = field(rt, record, "ipcChannel");
    const channel_open = channel != undefined_value and !ipc_channel.is_closed(rt, channel);
    if (field_bool(rt, record, "exited") and !field_bool(rt, record, "closeEmitted") and
        !channel_open)
    {
        set_field_bool(rt, record, "closeEmitted", true);
        try close_descriptors(rt, record);
        const code_value = field(rt, record, "exitCode");
        var code = null_value;
        if (value_module.is_number(code_value)) {
            code = code_value;
        }
        var signal = field(rt, record, "signalCode");
        if (!value_module.is_string(signal)) {
            signal = null_value;
        }
        _ = try emit_child(rt, child, "close", &.{ code, signal });
        return false;
    }
    return !field_bool(rt, record, "closeEmitted");
}

//
// Ends the child when its AbortSignal has aborted, as node's signal handling
// does: the child is killed with the kill signal and an AbortError is emitted
// as its error event, once. The poll step checks the signal each step rather
// than hearing its abort event, so the error can arrive a step after node's.
//
pub fn check_abort(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const signal = field(rt, record, "signal");
    if (!value_module.is_object(signal)) {
        return;
    }
    if (field_bool(rt, record, "abortEmitted") or field_bool(rt, record, "exited")) {
        return;
    }
    const aborted = try property(rt, signal, "aborted");
    if (aborted != true_value) {
        return;
    }
    set_field_bool(rt, record, "abortEmitted", true);
    const child = field(rt, record, "child");
    const name = field(rt, record, "killSignal");
    var bytes = try text_bytes(rt, name);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (kill_child(rt, record, bytes.items)) {
        try node_shared.set_property(rt, child, "killed", true_value);
    }
    const made = try make_coded_error(rt, "Error", "ABORT_ERR", "The operation was aborted");
    try node_shared.set_property(rt, made, "name", node_shared.text_value(rt, "AbortError"));
    set_field(rt, record, "abortError", made);
    _ = state;
    const listeners = try call_method(
        rt,
        child,
        "listenerCount",
        &.{node_shared.text_value(rt, "error")},
    );
    const heard = value_module.is_number(listeners) and
        value_module.to_number_unchecked(listeners) > 0;
    if (heard or field(rt, record, "exec") == undefined_value) {
        _ = try emit_child(rt, child, "error", &.{made});
    }
    assert(field_bool(rt, record, "abortEmitted"));
}

//
// Closes the parent pipe descriptors a record holds.
//
pub fn close_descriptors(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const count: u32 = @intFromFloat(field_number(rt, record, "stdioCount"));
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        try close_pipe(rt, record, index);
    }
}

//
// Reads what one output pipe gives into its stream and the exec buffers, ending
// the stream at the pipe's end. Output past maxBuffer for exec ends the child
// with the kill signal and records node's maxBuffer error.
//
pub fn read_pipe(rt: *Runtime, state: Value, record: Value, index: u32) Thrown!void {
    assert(index >= 1 and index < 64);
    const descriptors = field(rt, record, "descriptors");
    const held = try node_shared.array_at(rt, descriptors, index);
    if (!value_module.is_number(held)) {
        return;
    }
    const descriptor: i64 = @intFromFloat(value_module.to_number_unchecked(held));
    if (descriptor < 0) {
        return;
    }
    var buffer: [65536]u8 = undefined;
    var rounds: u32 = 0;
    while (rounds < 16) : (rounds += 1) {
        var read_count: u32 = 0;
        const errno = platform_module.file_read(
            &rt.platform,
            descriptor,
            &buffer,
            -1,
            &read_count,
        );
        if (errno != 0) {
            return;
        }
        if (read_count == 0) {
            try end_pipe_stream(rt, state, record, index);
            return;
        }
        const chunk = try buffer_from_bytes(rt, state, buffer[0..read_count]);
        const child = field(rt, record, "child");
        const stdio = try property(rt, child, "stdio");
        const stream = try node_shared.array_at(rt, stdio, index);
        if (value_module.is_object(stream)) {
            _ = try call_method(rt, stream, "push", &.{chunk});
        }
        if (field(rt, record, "exec") != undefined_value and index <= 2) {
            var chunks_name: []const u8 = "stderrChunks";
            var length_name: []const u8 = "stderrLength";
            if (index == 1) {
                chunks_name = "stdoutChunks";
                length_name = "stdoutLength";
            }
            const chunks = field(rt, record, chunks_name);
            _ = try node_shared.array_push(rt, chunks, chunk);
            const total = field_number(rt, record, length_name) +
                @as(f64, @floatFromInt(read_count));
            set_field_number(rt, record, length_name, total);
            if (total > field_number(rt, record, "maxBuffer") and
                !field_bool(rt, record, "maxBufferExceeded"))
            {
                set_field_bool(rt, record, "maxBufferExceeded", true);
                const name = field(rt, record, "killSignal");
                var bytes = try text_bytes(rt, name);
                defer bytes.deinit(runtime_state.system_allocator(rt));
                if (kill_child(rt, record, bytes.items)) {
                    try node_shared.set_property(rt, child, "killed", true_value);
                }
            }
        }
    }
    assert(rounds <= 16);
}

//
// Ends one output pipe's stream once, as the pipe's end does.
//
pub fn end_pipe_stream(rt: *Runtime, state: Value, record: Value, index: u32) Thrown!void {
    assert(index >= 1 and index < 64);
    _ = state;
    var name: [32]u8 = undefined;
    const made = std.fmt.bufPrint(&name, "ended{d}", .{index}) catch unreachable;
    if (field_bool(rt, record, made)) {
        return;
    }
    set_field_bool(rt, record, made, true);
    const child = field(rt, record, "child");
    const stdio = try property(rt, child, "stdio");
    const stream = try node_shared.array_at(rt, stdio, index);
    if (value_module.is_object(stream)) {
        _ = try call_method(rt, stream, "push", &.{null_value});
    }
    assert(field_bool(rt, record, made));
}

//
// Writes queued stdin bytes to the child's pipe, calling each write's callback
// when its bytes are written, as node's pipe write does.
//
pub fn write_queued(
    rt: *Runtime,
    state: Value,
    record: Value,
    queue_name: []const u8,
    index: u32,
) Thrown!void {
    assert(queue_name.len > 0);
    const descriptors = field(rt, record, "descriptors");
    const held = try node_shared.array_at(rt, descriptors, index);
    if (!value_module.is_number(held)) {
        return;
    }
    const descriptor: i64 = @intFromFloat(value_module.to_number_unchecked(held));
    if (descriptor < 0) {
        return;
    }
    const queue = field(rt, record, queue_name);
    while (try node_shared.array_length(rt, queue) > 0) {
        const entry = try node_shared.array_at(rt, queue, 0);
        const bytes_value = field(rt, entry, "bytes");
        const bytes = (try view_bytes(rt, state, bytes_value)).?;
        var owned = bytes;
        defer owned.deinit(runtime_state.system_allocator(rt));
        const offset: u32 = @intFromFloat(field_number(rt, entry, "offset"));
        if (offset >= owned.items.len) {
            _ = try node_shared.array_remove_at(rt, queue, 0);
            const callback = field(rt, entry, "callback");
            if (object.is_callable(callback)) {
                _ = try call_value(rt, callback, undefined_value, &.{});
            }
            continue;
        }
        var written: u32 = 0;
        const errno = platform_module.file_write(
            &rt.platform,
            descriptor,
            owned.items[offset..],
            -1,
            &written,
        );
        if (errno != 0) {
            if (errno == 32) {
                _ = try node_shared.array_remove_at(rt, queue, 0);
                const callback = field(rt, entry, "callback");
                if (object.is_callable(callback)) {
                    const made = try make_coded_error(
                        rt,
                        "Error",
                        "EPIPE",
                        "write EPIPE",
                    );
                    _ = try call_value(rt, callback, undefined_value, &.{made});
                }
                continue;
            }
            return;
        }
        set_field_number(rt, entry, "offset", @floatFromInt(offset + written));
        if (written == 0) {
            return;
        }
    }
    assert(try node_shared.array_length(rt, queue) == 0);
}

//
// Ends the child's stdin pipe once its queue is written and the stream ended,
// calling the stream's final callback.
//
pub fn finish_stdin(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (!field_bool(rt, record, "stdinEnding") or field_bool(rt, record, "stdinEnded")) {
        return;
    }
    const queue = field(rt, record, "stdinQueue");
    if (try node_shared.array_length(rt, queue) > 0) {
        return;
    }
    set_field_bool(rt, record, "stdinEnded", true);
    try close_pipe(rt, record, 0);
    const callback = field(rt, record, "stdinFinalCallback");
    if (object.is_callable(callback)) {
        _ = try call_value(rt, callback, undefined_value, &.{});
    }
    assert(field_bool(rt, record, "stdinEnded"));
}

//
// Gives the exec callback its result when the child exits or fails to start:
// the error, stdout and stderr in the encoding asked for, as node's exec
// callback receives them.
//
pub fn finish_exec(
    rt: *Runtime,
    state: Value,
    record: Value,
    spawn_error: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    const exec = field(rt, record, "exec");
    if (exec == undefined_value or field_bool(rt, record, "execDone")) {
        return;
    }
    set_field_bool(rt, record, "execDone", true);
    const callback = field(rt, exec, "callback");
    const stdout = try joined_chunks(rt, state, record, "stdoutChunks");
    const stderr = try joined_chunks(rt, state, record, "stderrChunks");
    var stdout_bytes = stdout.items;
    var stderr_bytes = stderr.items;
    if (field_bool(rt, record, "maxBufferExceeded")) {
        const limit: u64 = @intFromFloat(field_number(rt, record, "maxBuffer"));
        if (stdout_bytes.len > limit) {
            stdout_bytes = stdout_bytes[0..@intCast(limit)];
        }
        if (stderr_bytes.len > limit) {
            stderr_bytes = stderr_bytes[0..@intCast(limit)];
        }
    }
    const encoding = field(rt, record, "encoding");
    const stdout_value = try bytes_in_encoding(rt, state, stdout_bytes, encoding);
    const stderr_value = try bytes_in_encoding(rt, state, stderr_bytes, encoding);
    var owned_stdout = stdout;
    defer owned_stdout.deinit(runtime_state.system_allocator(rt));
    var owned_stderr = stderr;
    defer owned_stderr.deinit(runtime_state.system_allocator(rt));
    var failure = spawn_error;
    if (failure == undefined_value) {
        failure = try exec_failure(rt, state, record, stderr.items);
    }
    if (object.is_callable(callback)) {
        const child = field(rt, record, "child");
        _ = try call_value(rt, callback, child, &.{ failure, stdout_value, stderr_value });
    }
    assert(field_bool(rt, record, "execDone"));
}

//
// Returns the bytes of the chunks a record gathered, joined.
//
pub fn joined_chunks(
    rt: *Runtime,
    state: Value,
    record: Value,
    name: []const u8,
) Thrown!std.ArrayList(u8) {
    assert(name.len > 0);
    const chunks = field(rt, record, name);
    const gpa = runtime_state.system_allocator(rt);
    var all: std.ArrayList(u8) = .empty;
    errdefer all.deinit(gpa);
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, chunks)) : (index += 1) {
        const chunk = try node_shared.array_at(rt, chunks, index);
        const bytes = (try view_bytes(rt, state, chunk)).?;
        var owned = bytes;
        defer owned.deinit(gpa);
        all.appendSlice(gpa, owned.items) catch out_of_memory(rt);
    }
    assert(all.items.len < (1 << 32));
    return all;
}

//
// Makes the error exec gives for a child that failed, timed out or gave too
// much output, or null when it succeeded, as node's exec error is made.
//
pub fn exec_failure(
    rt: *Runtime,
    state: Value,
    record: Value,
    stderr: []const u8,
) Thrown!Value {
    assert(value_module.is_object(state));
    const abort_error = field(rt, record, "abortError");
    if (value_module.is_object(abort_error)) {
        return abort_error;
    }
    const exec = field(rt, record, "exec");
    const command = field(rt, exec, "command");
    const gpa = runtime_state.system_allocator(rt);
    if (field_bool(rt, record, "maxBufferExceeded")) {
        var message: std.ArrayList(u8) = .empty;
        defer message.deinit(gpa);
        message.appendSlice(gpa, "stdout maxBuffer length exceeded") catch out_of_memory(rt);
        const made = try make_coded_error(
            rt,
            "Error",
            "ERR_CHILD_PROCESS_STDIO_MAXBUFFER",
            message.items,
        );
        try set_exec_error_fields(rt, record, made, command);
        return made;
    }
    const code = field(rt, record, "exitCode");
    const signal = field(rt, record, "signalCode");
    const failed = field_bool(rt, record, "timedOut") or
        (value_module.is_number(code) and value_module.to_number_unchecked(code) != 0) or
        value_module.is_string(signal);
    if (!failed) {
        return null_value;
    }
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, "Command failed: ") catch out_of_memory(rt);
    var command_bytes = try text_bytes(rt, command);
    defer command_bytes.deinit(gpa);
    message.appendSlice(gpa, command_bytes.items) catch out_of_memory(rt);
    message.append(gpa, '\n') catch out_of_memory(rt);
    message.appendSlice(gpa, stderr) catch out_of_memory(rt);
    const made = try make_coded_error(rt, "Error", "", message.items);
    const child = field(rt, record, "child");
    const killed = try property(rt, child, "killed");
    try node_shared.set_property(rt, made, "killed", killed);
    if (value_module.is_number(code)) {
        try node_shared.set_property(rt, made, "code", code);
    } else {
        try node_shared.set_property(rt, made, "code", null_value);
    }
    if (value_module.is_string(signal)) {
        try node_shared.set_property(rt, made, "signal", signal);
    } else {
        try node_shared.set_property(rt, made, "signal", null_value);
    }
    try node_shared.set_property(rt, made, "cmd", command);
    assert(value_module.is_object(made));
    return made;
}

//
// Sets the fields node's maxBuffer error carries.
//
pub fn set_exec_error_fields(
    rt: *Runtime,
    record: Value,
    made: Value,
    command: Value,
) Thrown!void {
    assert(value_module.is_object(made));
    const child = field(rt, record, "child");
    const killed = try property(rt, child, "killed");
    try node_shared.set_property(rt, made, "killed", killed);
    const signal = field(rt, record, "signalCode");
    if (value_module.is_string(signal)) {
        try node_shared.set_property(rt, made, "signal", signal);
    } else {
        try node_shared.set_property(rt, made, "signal", field(rt, record, "killSignal"));
    }
    try node_shared.set_property(rt, made, "cmd", command);
    assert(value_module.is_object(record));
}

//
// Makes a new ChildProcess object, as spawn and fork do through the class.
//
pub fn make_child(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ChildProcess");
    const made = try function.construct(rt, constructor, &.{}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// spawn: starts a child process and returns its ChildProcess, as node's spawn
// does. The arguments may be (file), (file, args), (file, options) or
// (file, args, options).
//
pub fn spawn_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const file = argument(call, 0);
    var args = argument(call, 1);
    var options = argument(call, 2);
    if (options == undefined_value and node_shared.has_object_type(args) and
        !try is_array_value(rt, args))
    {
        options = args;
        args = undefined_value;
    }
    var normalized = try normalize_spawn_arguments(rt, state, file, args, options, false);
    defer free_normalized(rt, &normalized);
    const child = try make_child(rt, state);
    try start_child(rt, state, child, &normalized, undefined_value);
    assert(value_module.is_object(child));
    return child;
}

//
// Returns whether `value` is an array, as Array.isArray answers.
//
pub fn is_array_value(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const array_constructor = try node_shared.read_global(rt, "Array");
    const result = try call_method(rt, array_constructor, "isArray", &.{value});
    return result == true_value;
}

//
// execFile: runs a file, gathers its output and calls the callback with the
// error, stdout and stderr, returning the ChildProcess, as node's execFile
// does. The callback may be the second, third or fourth argument.
//
pub fn exec_file_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const file = argument(call, 0);
    var args = argument(call, 1);
    var options = argument(call, 2);
    var callback = argument(call, 3);
    if (object.is_callable(args)) {
        callback = args;
        args = undefined_value;
        options = undefined_value;
    } else if (object.is_callable(options)) {
        callback = options;
        options = undefined_value;
    }
    if (options == undefined_value and node_shared.has_object_type(args) and
        !try is_array_value(rt, args))
    {
        options = args;
        args = undefined_value;
    }
    return exec_common(rt, state, file, args, options, callback, false);
}

//
// exec: runs a command through the shell and calls the callback with the error,
// stdout and stderr, returning the ChildProcess, as node's exec does.
//
pub fn exec_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const command = argument(call, 0);
    if (!value_module.is_string(command)) {
        const expected = node_shared.text_value(rt, "string");
        return throw_invalid_arg_type(rt, state, "command", expected, command);
    }
    var options = argument(call, 1);
    var callback = argument(call, 2);
    if (object.is_callable(options)) {
        callback = options;
        options = undefined_value;
    }
    return exec_common(rt, state, command, undefined_value, options, callback, true);
}

//
// The shared body of exec and execFile: normalizes with the shell forced for
// exec, reads maxBuffer and encoding, starts the child with an exec record and
// returns it. A callback that is not a function is ignored, as node ignores it
// when none was given; a given non-function callback throws, as node's
// validation does.
//
pub fn exec_common(
    rt: *Runtime,
    state: Value,
    file: Value,
    args: Value,
    options: Value,
    callback: Value,
    shell: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    var held_options = options;
    if (shell) {
        held_options = try options_with_shell(rt, options);
    }
    if (callback != undefined_value and !object.is_callable(callback)) {
        const expected = node_shared.text_value(rt, "function");
        return throw_invalid_arg_type(rt, state, "callback", expected, callback);
    }
    var normalized = try normalize_spawn_arguments(
        rt,
        state,
        file,
        args,
        held_options,
        false,
    );
    defer free_normalized(rt, &normalized);
    try read_exec_options(rt, state, held_options, &normalized);
    const exec = make_record(rt);
    if (normalized.stdio[0].kind == .input) {
        const bytes = try input_bytes(rt, state, &normalized, normalized.stdio[0].input);
        var owned = bytes;
        defer owned.deinit(runtime_state.system_allocator(rt));
        set_field(rt, exec, "inputBytes", try buffer_from_bytes(rt, state, owned.items));
        normalized.stdio[0] = .{ .kind = .pipe };
    }
    set_field(rt, exec, "callback", callback);
    if (shell) {
        set_field(rt, exec, "command", file);
    } else {
        set_field(rt, exec, "command", try command_text(rt, &normalized));
    }
    const child = try make_child(rt, state);
    try start_child(rt, state, child, &normalized, exec);
    const record = try child_record(rt, state, child);
    if (field(rt, exec, "input") != undefined_value) {
        _ = record;
    }
    assert(value_module.is_object(child));
    return child;
}

//
// Returns an options object like `options` with shell set true, for exec, whose
// command always runs through a shell unless the program named one.
//
pub fn options_with_shell(rt: *Runtime, options: Value) Thrown!Value {
    const made = object.create_plain_object(rt);
    if (node_shared.has_object_type(options)) {
        const keys = try object.own_property_keys(rt, options);
        for (object.keys_of(keys)) |key| {
            if (value_module.is_symbol(key)) {
                continue;
            }
            const value = try object.get_property(rt, options, key);
            try object.set_property(rt, made, key, value);
        }
    }
    const shell = try property(rt, made, "shell");
    if (shell == undefined_value) {
        try node_shared.set_property(rt, made, "shell", true_value);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the command text execFile's error carries: the file and its arguments
// joined with spaces, as node's error message gives them.
//
pub fn command_text(rt: *Runtime, normalized: *const Normalized) Thrown!Value {
    assert(normalized.arguments.items.len >= 1);
    const gpa = runtime_state.system_allocator(rt);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    text.appendSlice(gpa, normalized.file.items) catch out_of_memory(rt);
    for (normalized.arguments.items[1..]) |held| {
        text.append(gpa, ' ') catch out_of_memory(rt);
        text.appendSlice(gpa, held.items) catch out_of_memory(rt);
    }
    const made = string.string_from_wtf8(rt, text.items);
    assert(value_module.is_string(made));
    return made;
}

//
// fork: runs a module in a new process with an IPC channel, as node's fork does:
// the executable is options.execPath or process.execPath, the module path and
// arguments follow, and stdio gains an ipc entry unless the program arranged
// one. The child jsn starts is the generated executable, which runs its own
// program; a Node.js child with process.send is the documented difference.
//
pub fn fork_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const module_path = argument(call, 0);
    var args = argument(call, 1);
    var options = argument(call, 2);
    //
    // node's fork: modulePath = getValidatedPath(modulePath, 'modulePath'), before the
    // other arguments are looked at. A Uint8Array path becomes the string of its bytes, as
    // spawn later takes each argument.
    //
    const validated = try validated_path(rt, state, module_path, "modulePath");
    var module_text: Value = validated;
    if (!value_module.is_string(validated)) {
        module_text = string.string_from_wtf8(rt, try node_buffer.bytes_argument(rt, validated));
    }
    //
    // args == null is no arguments; an object that is not an array is the options, and
    // anything else must be an array (validateArray).
    //
    if (args == undefined_value or args == null_value) {
        args = undefined_value;
    } else if (node_shared.has_object_type(args) and !try is_array_value(rt, args)) {
        options = args;
        args = undefined_value;
    } else if (!try is_array_value(rt, args)) {
        const expected = try text_array_of(rt, &.{"Array"});
        return throw_invalid_arg_type(rt, state, "args", expected, args);
    }
    const held_options = try fork_options(rt, state, options);
    const process = try node_shared.state_get(rt, state, "process");
    var exec_path = try property(rt, held_options, "execPath");
    if (!value_module.is_string(exec_path)) {
        exec_path = try property(rt, process, "execPath");
    }
    const exec_argv = try property(rt, held_options, "execArgv");
    const fork_args = node_shared.make_array(rt);
    if (try is_array_value(rt, exec_argv)) {
        var index: u64 = 0;
        while (index < try node_shared.array_length(rt, exec_argv)) : (index += 1) {
            _ = try node_shared.array_push(
                rt,
                fork_args,
                try node_shared.array_at(rt, exec_argv, index),
            );
        }
    }
    // Departure: a module path that is process.execPath, the generated executable itself,
    // runs the program again without it as an argument, since a compiled program is its
    // own script. cluster's default exec is process.execPath for that reason.
    const process_exec_path = try property(rt, process, "execPath");
    const is_self = value_module.is_string(process_exec_path) and
        value_module.is_string(module_text) and
        conversions.same_value(rt, module_text, process_exec_path);
    if (!is_self) {
        _ = try node_shared.array_push(rt, fork_args, module_text);
    }
    if (try is_array_value(rt, args)) {
        var index: u64 = 0;
        while (index < try node_shared.array_length(rt, args)) : (index += 1) {
            const held = try node_shared.array_at(rt, args, index);
            _ = try node_shared.array_push(rt, fork_args, held);
        }
    }
    var normalized = try normalize_spawn_arguments(
        rt,
        state,
        exec_path,
        fork_args,
        held_options,
        false,
    );
    defer free_normalized(rt, &normalized);
    const child = try make_child(rt, state);
    try start_child(rt, state, child, &normalized, undefined_value);
    assert(value_module.is_object(child));
    return child;
}

//
// Returns fork's options with the stdio arrangement fork gives: silent pipes or
// inherited streams, plus an ipc entry, as node's fork builds them.
//
pub fn fork_options(rt: *Runtime, state: Value, options: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    if (node_shared.has_object_type(options)) {
        const keys = try object.own_property_keys(rt, options);
        for (object.keys_of(keys)) |key| {
            if (value_module.is_symbol(key)) {
                continue;
            }
            const value = try object.get_property(rt, options, key);
            try object.set_property(rt, made, key, value);
        }
    }
    const stdio = try property(rt, made, "stdio");
    if (stdio == undefined_value) {
        const silent = try read_boolean_option(rt, state, made, "silent", false);
        const arrangement = node_shared.make_array(rt);
        var word: []const u8 = "inherit";
        if (silent) {
            word = "pipe";
        }
        var index: u32 = 0;
        while (index < 3) : (index += 1) {
            _ = try node_shared.array_push(rt, arrangement, node_shared.text_value(rt, word));
        }
        _ = try node_shared.array_push(rt, arrangement, node_shared.text_value(rt, "ipc"));
        try node_shared.set_property(rt, made, "stdio", arrangement);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// _forkChild(fd, serializationMode): sets the IPC channel up on the process object
// over descriptor `fd`, as node's _forkChild does for a forked child. The process
// global does this itself at startup when NODE_CHANNEL_FD is set, as node's
// setupChildProcessIpcChannel does, so a program rarely calls it.
//
pub fn fork_child_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const shared = try node_shared.state_get(rt, state, "ipcShared");
    const fd = try conversions.to_number(rt, argument(call, 0));
    if (!(fd >= 0 and fd < 1 << 31)) {
        return undefined_value;
    }
    var mode: []const u8 = "json";
    const given = argument(call, 1);
    if (value_module.is_string(given) and string.equals_latin1(rt, given, "advanced")) {
        mode = "advanced";
    }
    _ = try ipc_channel.fork_child(rt, shared, @intFromFloat(fd), mode);
    return undefined_value;
}

//
// The result of running a child synchronously: its pid, exit code or signal,
// the output each pipe gave, and the error that stopped it, if any.
//
pub const SyncResult = struct {
    //
    // The child's pid, or zero when it never started.
    //
    pid: i64 = 0,

    //
    // The exit code, or null when a signal ended the child or it never started.
    //
    status: ?i32 = null,

    //
    // The signal that ended the child, by name, or null.
    //
    signal: ?[]const u8 = null,

    //
    // The bytes each stdio pipe gave, by descriptor index.
    //
output: [64]std.ArrayList(u8) = [_]std.ArrayList(u8){.empty} ** 64,

    //
    // The spawn error, when the child never started or was ended by timeout or
    // maxBuffer.
    //
    failure: Value = undefined_value,
};

//
// Frees a SyncResult's output lists.
//
pub fn free_sync_result(rt: *Runtime, result: *SyncResult) void {
    const gpa = runtime_state.system_allocator(rt);
    for (&result.output) |*held| {
        held.deinit(gpa);
    }
    result.* = .{};
    assert(result.pid == 0);
}

//
// Runs a child synchronously, as node's spawnSync does through its internal
// spawn: writes the input, reads the output pipes, waits for the exit, and
// ends the child on timeout or output past maxBuffer.
//
pub fn run_sync(
    rt: *Runtime,
    state: Value,
    normalized: *const Normalized,
) Thrown!SyncResult {
    assert(value_module.is_object(state));
    var result: SyncResult = .{};
    errdefer free_sync_result(rt, &result);
    const spawned = run_platform_spawn(rt, normalized);
    if (spawned.errno != 0) {
        result.failure = try make_spawn_error(rt, state, normalized, spawned.errno, true);
        return result;
    }
    result.pid = spawned.spawned.pid;
    var descriptors = spawned.spawned.descriptors;
    var index: u32 = 0;
    while (index < normalized.stdio_count) : (index += 1) {
        if (descriptors[index] >= 0) {
            _ = platform_module.child_set_nonblocking(&rt.platform, descriptors[index], true);
        }
    }
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(runtime_state.system_allocator(rt));
    if (normalized.stdio[0].kind == .input) {
        input = try input_bytes(rt, state, normalized, normalized.stdio[0].input);
    }
    var input_offset: u32 = 0;
    var input_done = descriptors[0] < 0 or normalized.stdio[0].kind != .input;
    if (input_done and descriptors[0] >= 0 and normalized.stdio[0].kind == .pipe) {
        _ = platform_module.file_close(&rt.platform, descriptors[0]);
        descriptors[0] = -1;
    }
    var ended = false;
    var exit: platform_module.ChildExit = .{ .exited = false, .code = 0, .signal = 0 };
    const start = platform_module.monotonic_nanoseconds(&rt.platform);
    var timed_out = false;
    var over_buffer = false;
    var killed_signal: u32 = 0;
    while (!ended) {
        if (!input_done) {
            if (input_offset >= input.items.len) {
                _ = platform_module.file_close(&rt.platform, descriptors[0]);
                descriptors[0] = -1;
                input_done = true;
            } else {
                var written: u32 = 0;
                const errno = platform_module.file_write(
                    &rt.platform,
                    descriptors[0],
                    input.items[input_offset..],
                    -1,
                    &written,
                );
                if (errno == 32) {
                    _ = platform_module.file_close(&rt.platform, descriptors[0]);
                    descriptors[0] = -1;
                    input_done = true;
                } else if (errno == 0) {
                    input_offset += written;
                }
            }
        }
        index = 1;
        while (index < normalized.stdio_count) : (index += 1) {
            if (descriptors[index] < 0) {
                continue;
            }
            var buffer: [65536]u8 = undefined;
            var read_count: u32 = 0;
            const errno = platform_module.file_read(
                &rt.platform,
                descriptors[index],
                &buffer,
                -1,
                &read_count,
            );
            if (errno == 0 and read_count > 0) {
                result.output[index].appendSlice(
                    runtime_state.system_allocator(rt),
                    buffer[0..read_count],
                ) catch out_of_memory(rt);
                if (index <= 2 and
                    @as(f64, @floatFromInt(result.output[index].items.len)) >
                        normalized.max_buffer and !over_buffer)
                {
                    over_buffer = true;
                    const number = signal_number(rt, normalized.kill_signal) orelse 15;
                    if (platform_module.kill_process(&rt.platform, result.pid, number) == null) {
                        killed_signal = number;
                    }
                }
            }
        }
        const waited = platform_module.child_wait(&rt.platform, result.pid, false, &exit);
        if (waited == 0) {
            ended = true;
        } else {
            if (normalized.timeout > 0 and !timed_out) {
                const now = platform_module.monotonic_nanoseconds(&rt.platform);
                const elapsed = @as(f64, @floatFromInt(now - start)) / 1_000_000.0;
                if (elapsed >= normalized.timeout) {
                    timed_out = true;
                    const number = signal_number(rt, normalized.kill_signal) orelse 15;
                    if (platform_module.kill_process(&rt.platform, result.pid, number) == null) {
                        killed_signal = number;
                    }
                }
            }
            platform_module.sleep_nanoseconds(&rt.platform, 1_000_000);
        }
    }
    index = 1;
    while (index < normalized.stdio_count) : (index += 1) {
        if (descriptors[index] < 0) {
            continue;
        }
        var rounds: u32 = 0;
        while (rounds < 64) : (rounds += 1) {
            var buffer: [65536]u8 = undefined;
            var read_count: u32 = 0;
            const errno = platform_module.file_read(
                &rt.platform,
                descriptors[index],
                &buffer,
                -1,
                &read_count,
            );
            if (errno != 0 or read_count == 0) {
                break;
            }
            result.output[index].appendSlice(
                runtime_state.system_allocator(rt),
                buffer[0..read_count],
            ) catch out_of_memory(rt);
        }
    }
    index = 0;
    while (index < normalized.stdio_count) : (index += 1) {
        if (descriptors[index] >= 0) {
            _ = platform_module.file_close(&rt.platform, descriptors[index]);
        }
    }
    if (exit.signal == 0 and killed_signal != 0 and rt.platform.os == .windows) {
        // Windows ends a process with no signal; libuv reports the signal
        // the kill sent, as node gives it.
        exit.signal = killed_signal;
    }
    if (exit.signal != 0) {
        result.signal = signal_name(rt, exit.signal);
    } else {
        result.status = exit.code;
    }
    if (timed_out) {
        result.failure = try make_sync_failure(rt, normalized, "ETIMEDOUT");
    } else if (over_buffer) {
        result.failure = try make_sync_failure(rt, normalized, "ENOBUFS");
    }
    assert(result.pid > 0);
    return result;
}

//
// Makes the error a timed-out or over-buffer synchronous child gives, with
// node's code and message.
//
pub fn make_sync_failure(
    rt: *Runtime,
    normalized: *const Normalized,
    code: []const u8,
) Thrown!Value {
    assert(code.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, "spawnSync ") catch out_of_memory(rt);
    message.appendSlice(gpa, normalized.file.items) catch out_of_memory(rt);
    message.append(gpa, ' ') catch out_of_memory(rt);
    message.appendSlice(gpa, code) catch out_of_memory(rt);
    const made = try make_coded_error(rt, "Error", code, message.items);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the bytes of a synchronous input value, in the encoding option when
// the input is a string, as node's input conversion does.
//
pub fn input_bytes(
    rt: *Runtime,
    state: Value,
    normalized: *const Normalized,
    input: Value,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_object(state));
    const view = try view_bytes(rt, state, input);
    if (view) |held| {
        return held;
    }
    assert(value_module.is_string(input));
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    var made: Value = undefined;
    if (value_module.is_string(normalized.encoding)) {
        made = try call_method(rt, buffer, "from", &.{ input, normalized.encoding });
    } else {
        made = try call_method(rt, buffer, "from", &.{input});
    }
    const held = try view_bytes(rt, state, made);
    assert(held != null);
    return held.?;
}

//
// spawnSync: runs a child synchronously and gives the result object node gives,
// with pid, output, stdout, stderr, status, signal and error.
//
pub fn spawn_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const file = argument(call, 0);
    var args = argument(call, 1);
    var options = argument(call, 2);
    if (options == undefined_value and node_shared.has_object_type(args) and
        !try is_array_value(rt, args))
    {
        options = args;
        args = undefined_value;
    }
    var normalized = try normalize_spawn_arguments(rt, state, file, args, options, true);
    defer free_normalized(rt, &normalized);
    var result = try run_sync(rt, state, &normalized);
    defer free_sync_result(rt, &result);
    const made = object.create_plain_object(rt);
    try node_shared.set_property(
        rt,
        made,
        "pid",
        value_module.from_number(@floatFromInt(result.pid)),
    );
    if (result.pid == 0) {
        try node_shared.set_property(rt, made, "output", null_value);
        try node_shared.set_property(rt, made, "stdout", undefined_value);
        try node_shared.set_property(rt, made, "stderr", undefined_value);
    } else {
        const output = node_shared.make_array(rt);
        var index: u32 = 0;
        while (index < normalized.stdio_count) : (index += 1) {
            var held = null_value;
            if (index >= 1 and normalized.stdio[index].kind == .pipe) {
                held = try bytes_in_encoding(
                    rt,
                    state,
                    result.output[index].items,
                    normalized.encoding,
                );
            }
            _ = try node_shared.array_push(rt, output, held);
        }
        try node_shared.set_property(rt, made, "output", output);
        try node_shared.set_property(rt, made, "stdout", try node_shared.array_at(rt, output, 1));
        try node_shared.set_property(rt, made, "stderr", try node_shared.array_at(rt, output, 2));
    }
    if (result.status) |status| {
        try node_shared.set_property(
            rt,
            made,
            "status",
            value_module.from_number(@floatFromInt(status)),
        );
    } else {
        try node_shared.set_property(rt, made, "status", null_value);
    }
    if (result.signal) |name| {
        try node_shared.set_property(rt, made, "signal", node_shared.text_value(rt, name));
    } else {
        try node_shared.set_property(rt, made, "signal", null_value);
    }
    if (result.failure != undefined_value) {
        try node_shared.set_property(rt, made, "error", result.failure);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// execFileSync: runs a file synchronously and gives its stdout, throwing the
// error node throws when the child fails, with status, signal, stdout and
// stderr on it.
//
pub fn exec_file_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const file = argument(call, 0);
    var args = argument(call, 1);
    var options = argument(call, 2);
    if (options == undefined_value and node_shared.has_object_type(args) and
        !try is_array_value(rt, args))
    {
        options = args;
        args = undefined_value;
    }
    return exec_sync_common(rt, state, file, args, options, false);
}

//
// execSync: runs a command through the shell synchronously and gives its
// stdout, throwing as execFileSync does when the child fails.
//
pub fn exec_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const command = argument(call, 0);
    if (!value_module.is_string(command)) {
        const expected = node_shared.text_value(rt, "string");
        return throw_invalid_arg_type(rt, state, "command", expected, command);
    }
    const options = argument(call, 1);
    return exec_sync_common(rt, state, command, undefined_value, options, true);
}

//
// The shared body of execSync and execFileSync.
//
pub fn exec_sync_common(
    rt: *Runtime,
    state: Value,
    file: Value,
    args: Value,
    options: Value,
    shell: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    var held_options = options;
    if (shell) {
        held_options = try options_with_shell(rt, options);
    }
    var normalized = try normalize_spawn_arguments(rt, state, file, args, held_options, true);
    defer free_normalized(rt, &normalized);
    var result = try run_sync(rt, state, &normalized);
    defer free_sync_result(rt, &result);
    var stdio_given = false;
    if (held_options != undefined_value) {
        stdio_given = try property(rt, held_options, "stdio") != undefined_value;
    }
    if (!stdio_given and result.output[2].items.len > 0) {
        var written: u32 = 0;
        _ = platform_module.file_write(
            &rt.platform,
            2,
            result.output[2].items,
            -1,
            &written,
        );
    }
    const stdout = try bytes_in_encoding(
        rt,
        state,
        result.output[1].items,
        normalized.encoding,
    );
    const stderr = try bytes_in_encoding(
        rt,
        state,
        result.output[2].items,
        normalized.encoding,
    );
    const failed = result.failure != undefined_value or result.signal != null or
        (result.status != null and result.status.? != 0);
    if (!failed) {
        return stdout;
    }
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, "Command failed: ") catch out_of_memory(rt);
    if (shell) {
        var command_bytes = try text_bytes(rt, file);
        defer command_bytes.deinit(gpa);
        message.appendSlice(gpa, command_bytes.items) catch out_of_memory(rt);
    } else {
        const command = try command_text(rt, &normalized);
        var command_bytes = try text_bytes(rt, command);
        defer command_bytes.deinit(gpa);
        message.appendSlice(gpa, command_bytes.items) catch out_of_memory(rt);
    }
    message.append(gpa, '\n') catch out_of_memory(rt);
    message.appendSlice(gpa, result.output[2].items) catch out_of_memory(rt);
    var made: Value = undefined;
    if (result.failure != undefined_value and result.pid == 0) {
        made = result.failure;
    } else {
        made = try make_coded_error(rt, "Error", "", message.items);
    }
    if (result.status) |status| {
        try node_shared.set_property(
            rt,
            made,
            "status",
            value_module.from_number(@floatFromInt(status)),
        );
    } else {
        try node_shared.set_property(rt, made, "status", null_value);
    }
    if (result.signal) |name| {
        try node_shared.set_property(rt, made, "signal", node_shared.text_value(rt, name));
    } else {
        try node_shared.set_property(rt, made, "signal", null_value);
    }
    try node_shared.set_property(
        rt,
        made,
        "pid",
        value_module.from_number(@floatFromInt(result.pid)),
    );
    const output = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, output, null_value);
    _ = try node_shared.array_push(rt, output, stdout);
    _ = try node_shared.array_push(rt, output, stderr);
    try node_shared.set_property(rt, made, "output", output);
    try node_shared.set_property(rt, made, "stdout", stdout);
    try node_shared.set_property(rt, made, "stderr", stderr);
    return runtime_state.throw_value(rt, made);
}

//
// Defines the util.promisify custom function on exec or execFile, as node
// defines it: a function of the same name and length returning a promise for
// an object holding stdout and stderr, under
// Symbol(nodejs.util.promisify.custom). `kind` is zero for exec and one for
// execFile, kept in the function's slots.
//
pub fn define_promisify_custom(
    rt: *Runtime,
    state: Value,
    target: Value,
    name: []const u8,
    length: u32,
    kind: f64,
) Thrown!void {
    assert(object.is_callable(target));
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const key = try call_method(rt, symbol_global, "for", &.{
        node_shared.text_value(rt, "nodejs.util.promisify.custom"),
    });
    const made = make_closure(rt, promisify_body, name, length, state, state, kind);
    object.define_property_with_attributes(rt, target, key, made, attribute.default_data);
    assert(object.is_callable(made));
}

//
// The promisify custom body: runs exec or execFile with a callback that
// resolves the promise with stdout and stderr, or rejects it with the error
// holding stdout and stderr, as node's promisified forms do.
//
pub fn promisify_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const kind = value_module.to_number_unchecked(define.slots_of(call.callee)[2]);
    const promise_value = promise.create_intrinsic_promise(rt);
    const resolving = promise.create_resolving_functions(rt, promise_value);
    const capability: promise.Capability = .{
        .promise = promise_value,
        .resolve = resolving[0],
        .reject = resolving[1],
    };
    const record = make_record(rt);
    set_field(rt, record, "resolve", capability.resolve);
    set_field(rt, record, "reject", capability.reject);
    const callback = make_closure(rt, promisify_callback_body, "", 3, state, record, 0);
    var arguments: [4]Value = .{
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        callback,
    };
    var count: u32 = 3;
    if (kind == 1) {
        count = 4;
    } else {
        arguments[2] = callback;
    }
    const child_call: NativeCall = .{
        .callee = call.callee,
        .this = call.this,
        .new_target = call.new_target,
        .arguments = arguments[0..count],
    };
    var started: Thrown!Value = undefined;
    if (kind == 1) {
        started = exec_file_body(rt, &child_call);
    } else {
        started = exec_body(rt, &child_call);
    }
    _ = started catch {
        const thrown = promise.take_exception(rt);
        _ = try call_value(rt, capability.reject, undefined_value, &.{thrown});
        return capability.promise;
    };
    assert(value_module.is_object(capability.promise));
    return capability.promise;
}

//
// The callback promisify_body gives exec or execFile: resolves with an object
// holding stdout and stderr, or rejects with the error, which gains stdout
// and stderr fields, as node's promisified forms give them.
//
pub fn promisify_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[1];
    const failure = argument(call, 0);
    const stdout = argument(call, 1);
    const stderr = argument(call, 2);
    if (failure == null_value or failure == undefined_value) {
        const made = object.create_plain_object(rt);
        try node_shared.set_property(rt, made, "stdout", stdout);
        try node_shared.set_property(rt, made, "stderr", stderr);
        const resolve = field(rt, record, "resolve");
        _ = try call_value(rt, resolve, undefined_value, &.{made});
        return undefined_value;
    }
    try node_shared.set_property(rt, failure, "stdout", stdout);
    try node_shared.set_property(rt, failure, "stderr", stderr);
    const reject = field(rt, record, "reject");
    _ = try call_value(rt, reject, undefined_value, &.{failure});
    assert(value_module.is_object(record));
    return undefined_value;
}

//
// Fills node:child_process's exports: the default object and each function and
// the ChildProcess class as named exports, in node's order. The dependencies
// are node:internal/errors, node:buffer, node:stream, node:events,
// node:internal/globals/process and node:url, in that order.
//
pub fn evaluate_child_process(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_OUT_OF_RANGE",
        "ERR_UNKNOWN_ENCODING", "ERR_INVALID_THIS", "validateAbortSignal",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const buffer = try node_modules.dependency_export(rt, index, 1, "Buffer");
    node_shared.state_set(rt, state, "Buffer", buffer);
    const readable = try node_modules.dependency_export(rt, index, 2, "Readable");
    node_shared.state_set(rt, state, "Readable", readable);
    const writable = try node_modules.dependency_export(rt, index, 2, "Writable");
    node_shared.state_set(rt, state, "Writable", writable);
    const emitter = try node_modules.dependency_export(rt, index, 3, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    const process = try node_modules.dependency_export(rt, index, 4, "default");
    node_shared.state_set(rt, state, "process", process);
    const file_url_to_path = try node_modules.dependency_export(rt, index, 5, "fileURLToPath");
    node_shared.state_set(rt, state, "fileURLToPath", file_url_to_path);
    node_shared.state_set(rt, state, "holders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "children", node_shared.make_array(rt));
    const ipc_shared = try ipc_channel.make_shared(rt, index, 0, emitter, process);
    node_shared.state_set(rt, state, "ipcShared", ipc_shared);
    set_field_bool(rt, state, "pollScheduled", false);
    const child_process = try create_child_process_class(rt, state);
    node_shared.state_set(rt, state, "ChildProcess", child_process);
    const made = object.create_plain_object(rt);
    const entries = [_]struct {
        name: []const u8,
        body: ?define.NativeBody,
        length: u32,
    }{
        .{ .name = "_forkChild", .body = fork_child_body, .length = 2 },
        .{ .name = "ChildProcess", .body = null, .length = 0 },
        .{ .name = "exec", .body = exec_body, .length = 3 },
        .{ .name = "execFile", .body = exec_file_body, .length = 4 },
        .{ .name = "execFileSync", .body = exec_file_sync_body, .length = 3 },
        .{ .name = "execSync", .body = exec_sync_body, .length = 2 },
        .{ .name = "fork", .body = fork_body, .length = 1 },
        .{ .name = "spawn", .body = spawn_body, .length = 3 },
        .{ .name = "spawnSync", .body = spawn_sync_body, .length = 3 },
    };
    inline for (entries) |entry| {
        var value = child_process;
        if (entry.body) |body| {
            value = node_shared.make_plain_function(rt, body, entry.name, entry.length, state);
        }
        node_shared.define_data(rt, made, entry.name, value, attribute.default_data);
        try node_modules.set_export(rt, index, entry.name, value);
    }
    const exec_value = try property(rt, made, "exec");
    try define_promisify_custom(rt, state, exec_value, "exec", 3, 0);
    const exec_file_value = try property(rt, made, "execFile");
    try define_promisify_custom(rt, state, exec_file_value, "execFile", 4, 1);
    try node_modules.set_export(rt, index, "default", made);
    assert(value_module.is_object(made));
}

test {
    _ = @import("node-child-process.test.zig");
}
