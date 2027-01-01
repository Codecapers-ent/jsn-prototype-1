//
// Implements node:internal/globals/stdin in Zig: process.stdin, a translation of getStdin in
// lib/internal/bootstrap/switches/is_main_thread.js from v26.15.0. A program holds it when one
// of its modules names stdin (src/lib/node-modules.zig). The module's dependencies are
// node:internal/globals/process, node:internal/errors, node:buffer, node:stream, node:tty and
// node:fs, in that order.
//
// Standard input that is a pipe is a net.Socket in node. Here it is a Readable with the parts of
// a socket that reading uses, because node:net reads only sockets, and so is a file on Windows,
// where node:fs takes no standard stream's descriptor. Reading follows net.Socket's
// tryReadStart and onStreamRead (lib/net.js, lib/internal/stream_base_commons.js), over the
// event loop's reads of descriptors (descriptor-reads.zig). docs/node-modules.md explains it.
//

const std = @import("std");
const define = @import("define.zig");
const descriptor_reads = @import("../descriptor-reads.zig");
const event_loop = @import("../event-loop.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_tty = @import("node-tty.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// The descriptor of standard input.
//
const standard_input: i64 = 0;

//
// The positions of the module's dependencies.
//
const Dependency = enum(u64) { process, errors, buffer, stream, tty, fs };

//
// The file type bits of a stat mode.
//
const mode_type_mask: u32 = 0o170000;
const mode_pipe: u32 = 0o010000;
const mode_character_device: u32 = 0o020000;
const mode_regular: u32 = 0o100000;
const mode_socket: u32 = 0o140000;

//
// Gives node:internal/globals/process the function that makes process.stdin the first time a
// program reads it.
//
pub fn evaluate_process_stdin(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const kept = [_]struct { name: []const u8, from: Dependency, as: []const u8 }{
        .{ .name = "default", .from = .process, .as = "process" },
        .{ .name = "Buffer", .from = .buffer, .as = "Buffer" },
        .{ .name = "Readable", .from = .stream, .as = "Readable" },
        .{ .name = "default", .from = .tty, .as = "tty" },
        .{ .name = "default", .from = .fs, .as = "fs" },
    };
    for (kept) |entry| {
        node_shared.state_set(rt, state, entry.as, try node_modules.dependency_export(rt, index, @intFromEnum(entry.from), entry.name));
    }
    const get_stdin = node_shared.make_plain_function(rt, get_stdin_body, "getStdin", 0, state);
    const set_get_stdin = try node_modules.dependency_export(rt, index, @intFromEnum(Dependency.process), "setGetStdin");
    _ = try u.invoke(rt, set_get_stdin, undefined_value, &.{get_stdin});
}

//
// getStdin(): makes the stream for what standard input is.
//
pub fn get_stdin_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const fd = u.number(@floatFromInt(standard_input));
    const stdin = switch (guess_handle_type(rt)) {
        .tty => try u.construct(rt, try u.get(rt, try node_shared.state_get(rt, state, "tty"), "ReadStream"), &.{fd}),
        .file => made: {
            if (rt.platform.os == .windows) {
                break :made try make_stream(rt, state, true);
            }
            const options = u.plain(rt);
            try u.put(rt, options, "fd", fd);
            try u.put(rt, options, "autoClose", false_value);
            const read_stream = try u.get(rt, try node_shared.state_get(rt, state, "fs"), "ReadStream");
            break :made try u.construct(rt, read_stream, &.{ null_value, options });
        },
        .pipe => try make_stream(rt, state, false),
        .unknown => made: {
            // A contentless input.
            const options = u.plain(rt);
            try u.put(rt, options, "read", node_shared.make_plain_function(rt, read_nothing_body, "read", 0, state));
            const made = try u.construct(rt, try node_shared.state_get(rt, state, "Readable"), &.{options});
            _ = try u.call(rt, made, "push", &.{null_value});
            break :made made;
        },
    };
    try u.put(rt, stdin, "fd", fd);
    node_shared.state_set(rt, state, "stdin", stdin);
    // pause() stops the reading once the stream is paused, one tick later, so that the process
    // can end.
    _ = try u.call(rt, stdin, "on", &.{ u.text(rt, "pause"), node_shared.make_plain_function(rt, pause_body, "", 0, state) });
    return stdin;
}

//
// guessHandleType(0): what standard input is, as libuv's uv_guess_handle tells it.
//
fn guess_handle_type(rt: *Runtime) enum { tty, file, pipe, unknown } {
    if (platform_module.stream_is_tty(&rt.platform, .standard_input)) {
        return .tty;
    }
    var stat: platform_module.FileStat = undefined;
    if (platform_module.fd_stat(&rt.platform, standard_input, &stat) != 0) {
        return .unknown;
    }
    return switch (stat.mode & mode_type_mask) {
        mode_regular, mode_character_device => .file,
        mode_pipe, mode_socket => .pipe,
        else => .unknown,
    };
}

//
// The read() of a stream with nothing to read.
//
fn read_nothing_body(_: *Runtime, _: *const NativeCall) Thrown!Value {
    return undefined_value;
}

//
// Makes the stream of a pipe, or of a file, which isn't destroyed at its end, as autoClose: false
// has it.
//
fn make_stream(rt: *Runtime, state: Value, is_file: bool) Thrown!Value {
    const options = u.plain(rt);
    try u.put(rt, options, "emitClose", false_value);
    try u.put(rt, options, "autoDestroy", u.boolean(!is_file));
    try u.put(rt, options, "read", node_shared.make_plain_function(rt, read_body, "read", 1, state));
    try u.put(rt, options, "destroy", node_shared.make_plain_function(rt, destroy_body, "destroy", 2, state));
    const stream = try u.construct(rt, try node_shared.state_get(rt, state, "Readable"), &.{options});
    const handle = u.plain(rt);
    try u.put(rt, handle, "reading", false_value);
    try u.put(rt, handle, "fd", u.number(@floatFromInt(standard_input)));
    try u.put(rt, handle, "readStart", node_shared.make_plain_function(rt, read_start_body, "readStart", 0, state));
    try u.put(rt, handle, "readStop", node_shared.make_plain_function(rt, read_stop_body, "readStop", 0, state));
    try u.put(rt, stream, "_handle", handle);
    try u.put(rt, stream, "ref", node_shared.make_plain_function(rt, ref_body, "ref", 0, state));
    try u.put(rt, stream, "unref", node_shared.make_plain_function(rt, unref_body, "unref", 0, state));
    node_shared.state_set(rt, state, "referenced", true_value);
    try u.put(rt, stream, "writable", false_value);
    return stream;
}

//
// net.Socket's _read: starts reading when the handle doesn't read yet.
//
fn read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = try u.get(rt, call.this, "_handle");
    if (!u.truthy(try u.get(rt, handle, "reading"))) {
        try u.put(rt, handle, "reading", true_value);
        _ = try u.call(rt, handle, "readStart", &.{});
    }
    return undefined_value;
}

//
// The handle's readStart and readStop.
//
fn read_start_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    start_reading(rt, node_shared.state_of(call)) catch |failure| return failure;
    return u.number(0);
}

fn read_stop_body(rt: *Runtime, _: *const NativeCall) Thrown!Value {
    descriptor_reads.stop(rt, standard_input);
    return u.number(0);
}

fn start_reading(rt: *Runtime, state: Value) Thrown!void {
    descriptor_reads.start(rt, standard_input, state, on_stream_read);
    descriptor_reads.set_referenced(rt, standard_input, u.truthy(try node_shared.state_get(rt, state, "referenced")));
}

//
// onStreamRead: gives the stream what a read got, and reads on until the stream has enough.
//
fn on_stream_read(rt: *Runtime, state: Value, failed: i32, bytes: []const u8) Thrown!void {
    const stream = try node_shared.state_get(rt, state, "stdin");
    const handle = try u.get(rt, stream, "_handle");
    if (failed != 0) {
        _ = try u.call(rt, stream, "destroy", &.{try node_tty.make_system_error(rt, state, failed, "read")});
        return;
    }
    if (bytes.len == 0) {
        _ = try u.call(rt, stream, "push", &.{null_value});
        _ = try u.call(rt, stream, "read", &.{u.number(0)});
        return;
    }
    const pushed = try u.call(rt, stream, "push", &.{try node_tty.buffer_from_bytes(rt, state, bytes)});
    if (!u.truthy(pushed)) {
        try u.put(rt, handle, "reading", false_value);
    } else if (u.truthy(try u.get(rt, handle, "reading")) and !u.truthy(try u.get(rt, stream, "destroyed"))) {
        try start_reading(rt, state);
    }
}

//
// net.Socket's _destroy: stops reading, and emits 'close' after the turn, from the handle's close
// callback, with whether an error closed it.
//
fn destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    descriptor_reads.stop(rt, standard_input);
    const failure = argument(call, 0);
    node_shared.state_set(rt, state, "hadError", u.boolean(!u.nullish(failure)));
    const close = node_shared.make_plain_function(rt, emit_close_body, "", 0, state);
    _ = event_loop.queue_immediate(rt, close, undefined_value);
    return u.invoke(rt, argument(call, 1), undefined_value, &.{failure});
}

fn emit_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try node_shared.state_get(rt, state, "stdin");
    return u.call(rt, stream, "emit", &.{ u.text(rt, "close"), try node_shared.state_get(rt, state, "hadError") });
}

//
// The 'pause' listener, and onpause, which it runs on the next tick.
//
fn pause_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const on_pause = node_shared.make_plain_function(rt, on_pause_body, "onpause", 0, state);
    return u.call(rt, try node_shared.state_get(rt, state, "process"), "nextTick", &.{on_pause});
}

fn on_pause_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stdin = try node_shared.state_get(rt, node_shared.state_of(call), "stdin");
    const handle = try u.get(rt, stdin, "_handle");
    if (!u.truthy(handle)) {
        return undefined_value;
    }
    if (u.truthy(try u.get(rt, handle, "reading")) and !u.truthy(try u.get(rt, stdin, "readableFlowing"))) {
        try u.put(rt, try u.get(rt, stdin, "_readableState"), "reading", false_value);
        try u.put(rt, handle, "reading", false_value);
        _ = try u.call(rt, handle, "readStop", &.{});
    }
    return undefined_value;
}

//
// ref() and unref(): whether waiting for input keeps the program alive.
//
fn ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_referenced(rt, call, true);
}

fn unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_referenced(rt, call, false);
}

fn set_referenced(rt: *Runtime, call: *const NativeCall, referenced: bool) Thrown!Value {
    node_shared.state_set(rt, node_shared.state_of(call), "referenced", u.boolean(referenced));
    descriptor_reads.set_referenced(rt, standard_input, referenced);
    return call.this;
}

test {
    _ = @import("node-process-stdin.test.zig");
}
