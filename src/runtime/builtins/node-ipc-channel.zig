//
// The IPC channel of node's child_process, shared by both ends: setupChannel and the Control
// class of node's lib/internal/child_process.js and _forkChild of lib/child_process.js from
// v26.15.0, function by function, with the json form of lib/internal/child_process/
// serialization.js. A ChildProcess that fork or an 'ipc' stdio entry made gets its end from
// node-child-process.zig, and a process started with NODE_CHANNEL_FD in its environment gets
// the other end on its process object from node-globals-process.zig, as node's
// setupChildProcessIpcChannel gives it before the program runs. The channel is the socket
// pair the platform layer makes for the 'ipc' entry; a repeating one-millisecond timer polls
// it, referenced while the channel is, because the event loop has no descriptor readiness
// for it yet. docs/worker-threads.md explains the channel and where jsn departs from node.
//
// Departures, which docs/worker-threads.md lists:
// - Handles cannot be sent: send with a handle throws ERR_INVALID_HANDLE_TYPE whatever the
//   handle is, where node sends a net.Socket, net.Server or dgram.Socket over the socket
//   pair, and a NODE_HANDLE message from a node peer is answered with NODE_HANDLE_NACK, as
//   node answers one whose handle did not arrive.
// - A write the socket cannot take at once waits in a queue the poll timer flushes, as
//   libuv's write queue does, so a callback for it comes from the timer.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_os = @import("node-os.zig");
const ipc_serdes = @import("node-ipc-serdes.zig");
const node_shared = @import("node-shared.zig");
const node_uv_errors = @import("node-uv-errors.zig");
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
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// The prefix of the cmd of an internal message, node's INTERNAL_PREFIX, which goes to the
// 'internalMessage' event instead of 'message'.
//
pub const internal_prefix = "NODE_";

//
// The size past which _send reports that the other end is behind, node's
// `channel.writeQueueSize < (65536 * 2)`.
//
pub const write_queue_limit: f64 = 65536 * 2;

//
// How long the poll timer waits between looks at the channel, in milliseconds.
//
pub const poll_interval: f64 = 1;

//
// The names of node:internal/errors the channel reads from its shared state.
//
pub const error_names = [_][]const u8{
    "ERR_INVALID_ARG_TYPE",
    "ERR_MISSING_ARGS",
    "ERR_IPC_CHANNEL_CLOSED",
    "ERR_IPC_DISCONNECTED",
    "ERR_INVALID_HANDLE_TYPE",
    "ERR_INVALID_STATE",
    "validateObject",
};

//
// Makes the shared state the channels of one module use: the error classes and validator
// of node:internal/errors, which is dependency `errors_position` of the module at `index`,
// EventEmitter, the process object, and the Control class, made once here.
//
pub fn make_shared(
    rt: *Runtime,
    index: u64,
    errors_position: u32,
    emitter: Value,
    process: Value,
) Thrown!Value {
    assert(value_module.is_object(emitter));
    const shared = node_shared.make_state(rt);
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, errors_position, name);
        node_shared.state_set(rt, shared, name, value);
    }
    node_shared.state_set(rt, shared, "EventEmitter", emitter);
    node_shared.state_set(rt, shared, "process", process);
    node_shared.state_set(rt, shared, "controls", try node_shared.make_weak_map(rt));
    const control = try create_control_class(rt, shared);
    node_shared.state_set(rt, shared, "Control", control);
    const invalid_state = try node_shared.state_get(rt, shared, "ERR_INVALID_STATE");
    node_shared.state_set(rt, shared, "ipcSerdes", try ipc_serdes.make_state(rt, invalid_state));
    assert(value_module.is_object(shared));
    return shared;
}

//
// Makes the Control class: an EventEmitter whose refCounted and unrefCounted count the
// listeners and writes that keep the channel referenced, and whose ref and unref set its
// state for good, as node's class Control does.
//
pub fn create_control_class(rt: *Runtime, shared: Value) Thrown!Value {
    const emitter = try node_shared.state_get(rt, shared, "EventEmitter");
    const emitter_prototype = try node_shared.property(rt, emitter, "prototype");
    const prototype = object.create_object(rt, emitter_prototype);
    const constructor = node_shared.create_class(
        rt,
        control_constructor_body,
        "Control",
        1,
        prototype,
        emitter,
        shared,
    );
    node_shared.define_kept_method(rt, prototype, "refCounted", control_ref_counted_body, 0, shared, false, @src());
    node_shared.define_kept_method(rt, prototype, "unrefCounted", control_unref_counted_body, 0, shared, false, @src());
    node_shared.define_kept_method(rt, prototype, "ref", control_ref_body, 0, shared, false, @src());
    node_shared.define_kept_method(rt, prototype, "unref", control_unref_body, 0, shared, false, @src());
    node_shared.define_accessor_on(rt, prototype, "fd", control_fd_body, null, shared, false);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// The Control constructor, which only the channel calls: node's class has no public
// constructor, and a program calling it gets an EventEmitter with no channel.
//
pub fn control_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Control");
    const control = try node_shared.state_get(rt, shared, "Control");
    const fallback = try node_shared.property(rt, control, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const emitter = try node_shared.state_get(rt, shared, "EventEmitter");
    _ = try function.call(rt, emitter, made, &.{});
    return made;
}

//
// Returns the channel record of a Control, or null for a Control no channel made.
//
pub fn record_of_control(rt: *Runtime, shared: Value, control: Value) Thrown!?Value {
    if (!value_module.is_object(control)) {
        return null;
    }
    const controls = try node_shared.state_get(rt, shared, "controls");
    const held = try node_shared.call_weak_map(rt, controls, "get", &.{control});
    if (!value_module.is_object(held)) {
        return null;
    }
    return held;
}

//
// Control.prototype.refCounted: the first count refs the channel, unless the program set
// its state with ref or unref.
//
pub fn control_ref_counted_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = node_shared.state_of(call);
    const record = try record_of_control(rt, shared, call.this) orelse return undefined_value;
    ref_counted(rt, record);
    return undefined_value;
}

//
// Control.prototype.unrefCounted: the last count unrefs the channel, unless the program
// set its state with ref or unref.
//
pub fn control_unref_counted_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = node_shared.state_of(call);
    const record = try record_of_control(rt, shared, call.this) orelse return undefined_value;
    unref_counted(rt, record);
    return undefined_value;
}

//
// Control.prototype.ref: refs the channel for good.
//
pub fn control_ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = node_shared.state_of(call);
    const record = try record_of_control(rt, shared, call.this) orelse return undefined_value;
    set_field_bool(rt, record, "refExplicitlySet", true);
    set_referenced(rt, record, true);
    return undefined_value;
}

//
// Control.prototype.unref: unrefs the channel for good.
//
pub fn control_unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = node_shared.state_of(call);
    const record = try record_of_control(rt, shared, call.this) orelse return undefined_value;
    set_field_bool(rt, record, "refExplicitlySet", true);
    set_referenced(rt, record, false);
    return undefined_value;
}

//
// The fd getter of a Control: the channel's descriptor, or undefined once it closed.
//
pub fn control_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = node_shared.state_of(call);
    const record = try record_of_control(rt, shared, call.this) orelse return undefined_value;
    if (field_bool(rt, record, "closed")) {
        return undefined_value;
    }
    return field(rt, record, "descriptor");
}

//
// Counts one more reason to keep the channel referenced, as Control's refCounted does.
//
pub fn ref_counted(rt: *Runtime, record: Value) void {
    const refs = field_number(rt, record, "refs") + 1;
    set_field_number(rt, record, "refs", refs);
    if (refs == 1 and !field_bool(rt, record, "refExplicitlySet")) {
        set_referenced(rt, record, true);
    }
}

//
// Counts one reason fewer, as Control's unrefCounted does.
//
pub fn unref_counted(rt: *Runtime, record: Value) void {
    const refs = field_number(rt, record, "refs") - 1;
    set_field_number(rt, record, "refs", refs);
    if (refs == 0 and !field_bool(rt, record, "refExplicitlySet")) {
        set_referenced(rt, record, false);
    }
}

//
// Refs or unrefs the channel: its poll timer keeps the event loop alive only while it is
// referenced, as the pipe handle does in node.
//
pub fn set_referenced(rt: *Runtime, record: Value, referenced: bool) void {
    set_field_bool(rt, record, "referenced", referenced);
    const timer = field(rt, record, "timer");
    if (timer != undefined_value) {
        event_loop.set_timer_referenced(rt, timer, referenced);
    }
}

//
// node's _forkChild(fd, serializationMode): opens the channel on descriptor `descriptor`
// unreferenced, sets it up on the process object, and counts each 'message' and
// 'disconnect' listener the process gains or loses toward keeping it referenced.
//
pub fn fork_child(
    rt: *Runtime,
    shared: Value,
    descriptor: i64,
    serialization: []const u8,
) Thrown!Value {
    assert(descriptor >= 0);
    const process = try node_shared.state_get(rt, shared, "process");
    const record = try setup_channel(rt, shared, process, descriptor, serialization, false);
    const on_new = make_closure(rt, fork_child_new_listener_body, "onNewListener", 1, shared, record, undefined_value);
    _ = try node_shared.call_method(rt, process, "on", &.{ text(rt, "newListener"), on_new });
    const on_remove = make_closure(rt, fork_child_remove_listener_body, "onRemoveListener", 1, shared, record, undefined_value);
    _ = try node_shared.call_method(rt, process, "on", &.{ text(rt, "removeListener"), on_remove });
    return record;
}

//
// _forkChild's onNewListener: a 'message' or 'disconnect' listener counts toward keeping
// the channel referenced.
//
pub fn fork_child_new_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[1];
    const name = argument(call, 0);
    if (is_text(rt, name, "message") or is_text(rt, name, "disconnect")) {
        ref_counted(rt, record);
    }
    return undefined_value;
}

//
// _forkChild's onRemoveListener: the counterpart of onNewListener.
//
pub fn fork_child_remove_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[1];
    const name = argument(call, 0);
    if (is_text(rt, name, "message") or is_text(rt, name, "disconnect")) {
        unref_counted(rt, record);
    }
    return undefined_value;
}

//
// node's setupChannel(target, channel, serializationMode): makes the channel record for
// descriptor `descriptor`, gives `target` its channel (a Control), _handleQueue,
// _pendingMessage, connected, send, _send, disconnect and _disconnect, listens for its
// internal handle messages and new 'message' listeners, and starts reading. `referenced`
// is whether the channel starts referenced: a ChildProcess's does, the process's of a
// forked child does not. Returns the record.
//
pub fn setup_channel(
    rt: *Runtime,
    shared: Value,
    target: Value,
    descriptor: i64,
    serialization: []const u8,
    referenced: bool,
) Thrown!Value {
    assert(value_module.is_object(target));
    const record = object.create_object(rt, null_value);
    set_field(rt, record, "shared", shared);
    set_field(rt, record, "target", target);
    set_field_number(rt, record, "descriptor", @floatFromInt(descriptor));
    set_field(rt, record, "serialization", text(rt, serialization));
    set_field_number(rt, record, "refs", 0);
    set_field_bool(rt, record, "refExplicitlySet", false);
    set_field_bool(rt, record, "referenced", referenced);
    set_field_bool(rt, record, "closed", false);
    set_field_bool(rt, record, "buffering", false);
    // initMessageChannel: the json form's buffer of the text after the last newline.
    set_field(rt, record, "readBuffer", text(rt, ""));
    set_field(rt, record, "writeQueue", node_shared.make_array(rt));
    set_field_number(rt, record, "writeQueueSize", 0);
    set_field(rt, record, "pendingMessages", node_shared.make_array(rt));
    const control_class = try node_shared.state_get(rt, shared, "Control");
    const control = try function.construct(rt, control_class, &.{}, control_class);
    const controls = try node_shared.state_get(rt, shared, "controls");
    _ = try node_shared.call_weak_map(rt, controls, "set", &.{ control, record });
    set_field(rt, record, "control", control);
    try node_shared.set_property(rt, target, "channel", control);
    try node_shared.set_property(rt, target, "_handleQueue", null_value);
    try node_shared.set_property(rt, target, "_pendingMessage", null_value);
    const internal = make_closure(rt, internal_message_body, "", 2, shared, record, undefined_value);
    _ = try node_shared.call_method(rt, target, "on", &.{ text(rt, "internalMessage"), internal });
    const new_listener = make_closure(rt, new_listener_body, "", 0, shared, record, undefined_value);
    _ = try node_shared.call_method(rt, target, "on", &.{ text(rt, "newListener"), new_listener });
    const send = make_closure(rt, send_body, "", 4, shared, record, undefined_value);
    try node_shared.set_property(rt, target, "send", send);
    const send_internal = make_closure(rt, send_internal_body, "", 4, shared, record, undefined_value);
    try node_shared.set_property(rt, target, "_send", send_internal);
    try node_shared.set_property(rt, target, "connected", true_value);
    const disconnect = make_closure(rt, disconnect_body, "", 0, shared, record, undefined_value);
    try node_shared.set_property(rt, target, "disconnect", disconnect);
    const disconnect_internal = make_closure(rt, disconnect_internal_body, "", 0, shared, record, undefined_value);
    try node_shared.set_property(rt, target, "_disconnect", disconnect_internal);
    // channel.readStart(): the poll timer reads and writes from now on.
    _ = platform_module.child_set_nonblocking(&rt.platform, descriptor, true);
    const poller = make_closure(rt, poll_body, "", 0, shared, record, undefined_value);
    const timer = event_loop.start_timer(rt, poller, poll_interval, undefined_value, true);
    set_field(rt, record, "timer", timer);
    event_loop.set_timer_referenced(rt, timer, referenced);
    assert(value_module.is_object(record));
    return record;
}

//
// Returns whether the channel's descriptor has closed, which a ChildProcess counts toward
// its 'close' event as node's maybeClose counts the channel.
//
pub fn is_closed(rt: *Runtime, record: Value) bool {
    return field_bool(rt, record, "closed");
}

//
// The poll timer's callback: writes what the queue holds and reads what the other end sent,
// as libuv's write and read callbacks do for the pipe.
//
pub fn poll_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[1];
    try poll(rt, record);
    return undefined_value;
}

//
// One look at the channel: flushes the write queue, then reads until nothing is waiting.
//
pub fn poll(rt: *Runtime, record: Value) Thrown!void {
    if (field_bool(rt, record, "closed")) {
        return;
    }
    try flush_writes(rt, record);
    var buffer: [65536]u8 = undefined;
    var rounds: u32 = 0;
    while (rounds < 16 and !field_bool(rt, record, "closed")) : (rounds += 1) {
        const descriptor: i64 = @intFromFloat(field_number(rt, record, "descriptor"));
        var read_count: u32 = 0;
        const errno = platform_module.file_read(&rt.platform, descriptor, &buffer, -1, &read_count);
        if (errno != 0 and is_would_block(rt, errno)) {
            return;
        }
        if (errno != 0 or read_count == 0) {
            try on_read_end(rt, record);
            return;
        }
        try on_read(rt, record, buffer[0..read_count]);
    }
}

//
// Returns whether system error `errno` is EAGAIN, which a nonblocking descriptor gives when
// it has nothing to read or no room to write, or ERROR_NO_DATA on Windows.
//
pub fn is_would_block(rt: *Runtime, errno: i32) bool {
    if (rt.platform.os == .windows) {
        return errno == 232 or errno == 11;
    }
    for (node_os.errno_constants) |entry| {
        if (!std.mem.eql(u8, entry.name, "EAGAIN")) {
            continue;
        }
        const held = switch (rt.platform.os) {
            .linux => entry.linux,
            .macos => entry.macos,
            .windows => entry.windows,
        };
        return held != null and held.? == errno;
    }
    return false;
}

//
// channel.onread with data: the json form's parseChannelMessages splits the text at each
// newline and parses each whole line, and each message goes to handleMessage, an internal
// one as internal.
//
pub fn on_read(rt: *Runtime, record: Value, bytes: []const u8) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(gpa);
    const held = field(rt, record, "readBuffer");
    const units = string.units_of(rt, held);
    all.appendSlice(gpa, units.latin1 orelse &.{}) catch out_of_memory(rt);
    all.appendSlice(gpa, bytes) catch out_of_memory(rt);
    if (is_text(rt, field(rt, record, "serialization"), "advanced")) {
        return on_read_advanced(rt, record, all.items);
    }
    var start: usize = 0;
    var messages: std.ArrayList([]const u8) = .empty;
    defer messages.deinit(gpa);
    var position: usize = 0;
    while (position < all.items.len) : (position += 1) {
        if (all.items[position] == '\n') {
            messages.append(gpa, all.items[start..position]) catch out_of_memory(rt);
            start = position + 1;
        }
    }
    set_field(rt, record, "readBuffer", string.string_from_latin1(rt, all.items[start..]));
    set_field_bool(rt, record, "buffering", all.items.len > start);
    const json = try node_shared.read_global(rt, "JSON");
    for (messages.items) |line| {
        const line_text = string.string_from_wtf8(rt, line);
        const message = try node_shared.call_method(rt, json, "parse", &.{line_text});
        if (try is_internal(rt, message)) {
            try handle_message(rt, record, message, undefined_value, true);
        } else {
            try handle_message(rt, record, message, undefined_value, false);
        }
    }
}

//
// The advanced form's parseChannelMessages: each message is its length as a big-endian
// uint32 and then that many bytes of V8's wire format (node-ipc-serdes.zig), and a message split across
// reads waits in the buffer for the rest.
//
pub fn on_read_advanced(rt: *Runtime, record: Value, all: []const u8) Thrown!void {
    var start: usize = 0;
    var messages: [64][2]usize = undefined;
    var count: usize = 0;
    while (all.len - start >= 4 and count < messages.len) {
        const size = std.mem.readInt(u32, all[start..][0..4], .big);
        if (all.len - start - 4 < size) {
            break;
        }
        messages[count] = .{ start + 4, start + 4 + size };
        count += 1;
        start += 4 + size;
    }
    set_field(rt, record, "readBuffer", string.string_from_latin1(rt, all[start..]));
    set_field_bool(rt, record, "buffering", all.len > start);
    for (messages[0..count]) |bounds| {
        const message = try ipc_serdes.deserialize(rt, try serdes_state(rt, record), all[bounds[0]..bounds[1]]);
        if (try is_internal(rt, message)) {
            try handle_message(rt, record, message, undefined_value, true);
        } else {
            try handle_message(rt, record, message, undefined_value, false);
        }
    }
    // More whole messages than one pass takes are read on the next pass.
    if (count == messages.len and all.len - start >= 4) {
        const gpa = runtime_state.system_allocator(rt);
        const rest = gpa.dupe(u8, all[start..]) catch out_of_memory(rt);
        defer gpa.free(rest);
        try on_read_advanced(rt, record, rest);
    }
}

//
// Reads the next message from the channel, waiting for it: the descriptor is blocking until
// a whole message is in the buffer, which a Worker's process does for the message that loads
// it before the program runs. Returns undefined when the channel ends first.
//
pub fn receive_sync(rt: *Runtime, record: Value) Thrown!Value {
    const descriptor: i64 = @intFromFloat(field_number(rt, record, "descriptor"));
    _ = platform_module.child_set_nonblocking(&rt.platform, descriptor, false);
    defer _ = platform_module.child_set_nonblocking(&rt.platform, descriptor, true);
    var buffer: [65536]u8 = undefined;
    while (true) {
        const held = string.units_of(rt, field(rt, record, "readBuffer")).latin1 orelse &.{};
        if (held.len >= 4) {
            const size = std.mem.readInt(u32, held[0..4], .big);
            if (held.len - 4 >= size) {
                const message = try ipc_serdes.deserialize(rt, try serdes_state(rt, record), held[4 .. 4 + size]);
                set_field(rt, record, "readBuffer", string.string_from_latin1(rt, held[4 + size ..]));
                return message;
            }
        }
        var read_count: u32 = 0;
        const errno = platform_module.file_read(&rt.platform, descriptor, &buffer, -1, &read_count);
        if (errno != 0 or read_count == 0) {
            return undefined_value;
        }
        const gpa = runtime_state.system_allocator(rt);
        var all: std.ArrayList(u8) = .empty;
        defer all.deinit(gpa);
        all.appendSlice(gpa, held) catch out_of_memory(rt);
        all.appendSlice(gpa, buffer[0..read_count]) catch out_of_memory(rt);
        set_field(rt, record, "readBuffer", string.string_from_latin1(rt, all.items));
    }
}

//
// Writes everything the queue holds before returning, the descriptor blocking meanwhile, so
// a process about to exit leaves no message behind.
//
pub fn flush_sync(rt: *Runtime, record: Value) Thrown!void {
    if (field_bool(rt, record, "closed")) {
        return;
    }
    const descriptor: i64 = @intFromFloat(field_number(rt, record, "descriptor"));
    _ = platform_module.child_set_nonblocking(&rt.platform, descriptor, false);
    defer _ = platform_module.child_set_nonblocking(&rt.platform, descriptor, true);
    try flush_writes(rt, record);
}

//
// channel.onread at the end of the stream or on a read error: stops buffering, disconnects
// the target, closes the channel and clears target.channel, as node does.
//
pub fn on_read_end(rt: *Runtime, record: Value) Thrown!void {
    set_field_bool(rt, record, "buffering", false);
    const target = field(rt, record, "target");
    _ = try node_shared.call_method(rt, target, "disconnect", &.{});
    close_channel(rt, record);
    try node_shared.set_property(rt, target, "channel", null_value);
}

//
// channel.close(): stops the poll timer and closes the descriptor, once.
//
pub fn close_channel(rt: *Runtime, record: Value) void {
    if (field_bool(rt, record, "closed")) {
        return;
    }
    set_field_bool(rt, record, "closed", true);
    const timer = field(rt, record, "timer");
    if (timer != undefined_value) {
        event_loop.clear_timer(rt, timer);
        set_field(rt, record, "timer", undefined_value);
    }
    const descriptor: i64 = @intFromFloat(field_number(rt, record, "descriptor"));
    if (descriptor >= 0) {
        _ = platform_module.file_close(&rt.platform, descriptor);
    }
}

//
// node's isInternal: an object whose cmd is a string longer than NODE_ that starts with it.
//
pub fn is_internal(rt: *Runtime, message: Value) Thrown!bool {
    if (!value_module.is_object(message) or object.is_callable(message)) {
        return false;
    }
    const cmd = try node_shared.property(rt, message, "cmd");
    if (!value_module.is_string(cmd)) {
        return false;
    }
    if (string.length_of(cmd) <= internal_prefix.len) {
        return false;
    }
    const units = string.units_of(rt, cmd);
    if (units.latin1) |bytes| {
        return std.mem.startsWith(u8, bytes, internal_prefix);
    }
    for (internal_prefix, units.utf16.?[0..internal_prefix.len]) |byte, unit| {
        if (unit != byte) {
            return false;
        }
    }
    return true;
}

//
// node's handleMessage: once the channel is gone nothing more is delivered; otherwise the
// message goes to emit on the next tick, as 'internalMessage' or 'message'.
//
pub fn handle_message(
    rt: *Runtime,
    record: Value,
    message: Value,
    handle: Value,
    internal: bool,
) Thrown!void {
    const target = field(rt, record, "target");
    const channel = try node_shared.property(rt, target, "channel");
    if (!to_boolean(channel)) {
        return;
    }
    var event_name = text(rt, "message");
    if (internal) {
        event_name = text(rt, "internalMessage");
    }
    const shared = field(rt, record, "shared");
    const emit = make_closure(rt, emit_body, "emit", 3, shared, record, undefined_value);
    try next_tick(rt, shared, &.{ emit, event_name, message, handle });
}

//
// node's emit(event, message, handle): an internal message, or any message once the target
// has a 'message' listener, is emitted; any other waits in the channel's pending messages
// for the first listener.
//
pub fn emit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[1];
    const target = field(rt, record, "target");
    const event = argument(call, 0);
    if (is_text(rt, event, "internalMessage") or try listener_count(rt, target, "message") > 0) {
        _ = try node_shared.call_method(rt, target, "emit", &.{ event, argument(call, 1), argument(call, 2) });
        return undefined_value;
    }
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, event);
    _ = try node_shared.array_push(rt, entry, argument(call, 1));
    _ = try node_shared.array_push(rt, entry, argument(call, 2));
    _ = try node_shared.array_push(rt, field(rt, record, "pendingMessages"), entry);
    return undefined_value;
}

//
// The target's newListener listener: on the next tick, once the target has a 'message'
// listener and its channel is still there, the pending messages are emitted in order.
//
pub fn new_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = define.slots_of(call.callee)[0];
    const record = define.slots_of(call.callee)[1];
    const flush = make_closure(rt, flush_pending_body, "", 0, shared, record, undefined_value);
    try next_tick(rt, shared, &.{flush});
    return undefined_value;
}

//
// The tick newListener queues: emits the pending messages once a 'message' listener exists.
//
pub fn flush_pending_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[1];
    const target = field(rt, record, "target");
    const channel = try node_shared.property(rt, target, "channel");
    if (!to_boolean(channel) or try listener_count(rt, target, "message") == 0) {
        return undefined_value;
    }
    const messages = field(rt, record, "pendingMessages");
    const length = try node_shared.array_length(rt, messages);
    if (length == 0) {
        return undefined_value;
    }
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const entry = try node_shared.array_at(rt, messages, index);
        _ = try node_shared.call_method(rt, target, "emit", &.{
            try node_shared.array_at(rt, entry, 0),
            try node_shared.array_at(rt, entry, 1),
            try node_shared.array_at(rt, entry, 2),
        });
    }
    set_field(rt, record, "pendingMessages", node_shared.make_array(rt));
    return undefined_value;
}

//
// The target's internalMessage listener. jsn never sends a handle, so _handleQueue stays
// null and an acknowledgement has nothing to release; a NODE_HANDLE message from a node
// peer arrives without its handle, which node answers with NODE_HANDLE_NACK.
//
pub fn internal_message_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = call.this;
    const message = argument(call, 0);
    const handle = argument(call, 1);
    const cmd = try node_shared.property(rt, message, "cmd");
    if (is_text(rt, cmd, "NODE_HANDLE_ACK") or is_text(rt, cmd, "NODE_HANDLE_NACK")) {
        // Departure: node releases the pending handle and sends the queued messages here.
        // With no handle ever sent there is no queue: _handleQueue is null.
        return undefined_value;
    }
    if (!is_text(rt, cmd, "NODE_HANDLE")) {
        return undefined_value;
    }
    if (!to_boolean(handle)) {
        const nack = object.create_plain_object(rt);
        try node_shared.set_property(rt, nack, "cmd", text(rt, "NODE_HANDLE_NACK"));
        _ = try node_shared.call_method(rt, target, "_send", &.{ nack, null_value, true_value });
        return undefined_value;
    }
    return undefined_value;
}

//
// target.send(message, handle, options, callback): sorts out the optional arguments as
// node does, and sends through _send while connected; otherwise the callback, or an
// 'error' event, gets ERR_IPC_CHANNEL_CLOSED on the next tick, and it returns false.
//
pub fn send_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = define.slots_of(call.callee)[0];
    const message = argument(call, 0);
    var handle = argument(call, 1);
    var options = argument(call, 2);
    var callback = argument(call, 3);
    if (object.is_callable(handle)) {
        callback = handle;
        handle = undefined_value;
        options = undefined_value;
    } else if (object.is_callable(options)) {
        callback = options;
        options = undefined_value;
    } else if (options != undefined_value) {
        const validate = try node_shared.state_get(rt, shared, "validateObject");
        _ = try function.call(rt, validate, undefined_value, &.{ options, text(rt, "options") });
    }
    // options = { swallowErrors: false, ...options }
    const copied = object.create_plain_object(rt);
    try node_shared.set_property(rt, copied, "swallowErrors", false_value);
    try copy_own_enumerable(rt, copied, options);
    const connected = try node_shared.property(rt, call.this, "connected");
    if (to_boolean(connected)) {
        return node_shared.call_method(rt, call.this, "_send", &.{ message, handle, copied, callback });
    }
    const constructor = try node_shared.state_get(rt, shared, "ERR_IPC_CHANNEL_CLOSED");
    const made = try node_shared.make_node_error(rt, constructor, &.{});
    try report_error(rt, shared, call.this, callback, made);
    return false_value;
}

//
// target._send(message, handle, options, callback): checks the message, writes it to the
// channel and calls the callback when the write completes, on the next tick for a write
// that completed at once; a failed write gives the callback, or an 'error' event, node's
// ErrnoException unless options.swallowErrors is set. Returns whether the other end keeps up.
//
pub fn send_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = define.slots_of(call.callee)[0];
    const record = define.slots_of(call.callee)[1];
    var message = argument(call, 0);
    const handle = argument(call, 1);
    var options = argument(call, 2);
    const callback = argument(call, 3);
    if (message == undefined_value) {
        const constructor = try node_shared.state_get(rt, shared, "ERR_MISSING_ARGS");
        return node_shared.throw_node_error(rt, constructor, &.{text(rt, "message")});
    }
    const is_allowed = value_module.is_string(message) or value_module.is_number(message) or
        value_module.is_boolean(message) or message == null_value or
        (value_module.is_object(message) and !object.is_callable(message));
    if (!is_allowed) {
        const constructor = try node_shared.state_get(rt, shared, "ERR_INVALID_ARG_TYPE");
        const expected = node_shared.make_array(rt);
        for ([_][]const u8{ "string", "object", "number", "boolean" }) |name| {
            _ = try node_shared.array_push(rt, expected, text(rt, name));
        }
        return node_shared.throw_node_error(rt, constructor, &.{ text(rt, "message"), expected, message });
    }
    if (value_module.is_boolean(options)) {
        const made = object.create_plain_object(rt);
        try node_shared.set_property(rt, made, "swallowErrors", options);
        options = made;
    }
    if (to_boolean(handle)) {
        // Departure: node wraps the message as NODE_HANDLE and sends a net.Socket,
        // net.Server or dgram.Socket over the socket pair. jsn cannot send handles, so
        // every handle is one whose type cannot be sent.
        const constructor = try node_shared.state_get(rt, shared, "ERR_INVALID_HANDLE_TYPE");
        return node_shared.throw_node_error(rt, constructor, &.{});
    }
    const target = call.this;
    const queue_value = try node_shared.property(rt, target, "_handleQueue");
    if (value_module.is_object(queue_value)) {
        var is_ack = false;
        if (value_module.is_object(message)) {
            const cmd = try node_shared.property(rt, message, "cmd");
            is_ack = is_text(rt, cmd, "NODE_HANDLE_ACK") or is_text(rt, cmd, "NODE_HANDLE_NACK");
        }
        if (!is_ack) {
            const entry = object.create_plain_object(rt);
            try node_shared.set_property(rt, entry, "callback", callback);
            try node_shared.set_property(rt, entry, "handle", null_value);
            try node_shared.set_property(rt, entry, "options", options);
            try node_shared.set_property(rt, entry, "message", message);
            const length = try node_shared.array_push(rt, queue_value, entry);
            if (length == 1) {
                return true_value;
            }
            return false_value;
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    if (is_text(rt, field(rt, record, "serialization"), "advanced")) {
        // writeChannelMessage, the advanced form: the serialized message after its length.
        try ipc_serdes.serialize(rt, try node_shared.state_get(rt, shared, "ipcSerdes"), message, &bytes);
    } else {
        // writeChannelMessage, the json form: JSONStringify(message) + '\n', in UTF-8.
        const json = try node_shared.read_global(rt, "JSON");
        const serialized = try node_shared.call_method(rt, json, "stringify", &.{message});
        if (value_module.is_string(serialized)) {
            string.append_utf8(rt, &bytes, gpa, serialized, true) catch out_of_memory(rt);
        } else {
            bytes.appendSlice(gpa, "undefined") catch out_of_memory(rt);
        }
        bytes.append(gpa, '\n') catch out_of_memory(rt);
    }
    message = undefined_value;
    const outcome = write_message(rt, record, bytes.items, callback);
    if (outcome.errno == 0) {
        if (outcome.was_async) {
            ref_counted(rt, record);
        } else if (object.is_callable(callback)) {
            try next_tick(rt, shared, &.{ callback, null_value });
        }
    } else {
        const swallow = try node_shared.property(rt, options, "swallowErrors");
        if (!to_boolean(swallow)) {
            const made = try errno_exception(rt, outcome.errno, "write");
            try report_error(rt, shared, target, callback, made);
        }
    }
    const size = field_number(rt, record, "writeQueueSize");
    if (size < write_queue_limit) {
        return true_value;
    }
    return false_value;
}

//
// What a write of one message did: the system error that stopped it, or zero, and whether
// part of it waits in the queue for the poll timer.
//
pub const WriteOutcome = struct {
    errno: i32,
    was_async: bool,
};

//
// Writes one serialized message: at once when the queue is empty, as far as the socket
// takes it, and the rest after whatever waits in the queue.
//
pub fn write_message(rt: *Runtime, record: Value, bytes: []const u8, callback: Value) WriteOutcome {
    if (field_bool(rt, record, "closed")) {
        return .{ .errno = bad_descriptor_errno(rt), .was_async = false };
    }
    const queue = field(rt, record, "writeQueue");
    const queued = node_shared.array_length(rt, queue) catch 0;
    var offset: usize = 0;
    if (queued == 0) {
        const descriptor: i64 = @intFromFloat(field_number(rt, record, "descriptor"));
        while (offset < bytes.len) {
            var written: u32 = 0;
            const errno = platform_module.file_write(&rt.platform, descriptor, bytes[offset..], -1, &written);
            if (errno != 0) {
                if (is_would_block(rt, errno)) {
                    break;
                }
                return .{ .errno = errno, .was_async = false };
            }
            if (written == 0) {
                break;
            }
            offset += written;
        }
        if (offset == bytes.len) {
            return .{ .errno = 0, .was_async = false };
        }
    }
    const entry = object.create_object(rt, null_value);
    set_field(rt, entry, "bytes", string.string_from_latin1(rt, bytes[offset..]));
    set_field_number(rt, entry, "offset", 0);
    set_field(rt, entry, "callback", callback);
    _ = node_shared.array_push(rt, queue, entry) catch out_of_memory(rt);
    const size = field_number(rt, record, "writeQueueSize");
    set_field_number(rt, record, "writeQueueSize", size + @as(f64, @floatFromInt(bytes.len - offset)));
    return .{ .errno = 0, .was_async = true };
}

//
// Writes what the queue holds, oldest first, as far as the socket takes it. A message that
// is written in full gives up its count and calls its callback with null, as the write
// request's oncomplete does. A write error drops the queue, since the other end is gone.
//
pub fn flush_writes(rt: *Runtime, record: Value) Thrown!void {
    const queue = field(rt, record, "writeQueue");
    const descriptor: i64 = @intFromFloat(field_number(rt, record, "descriptor"));
    while (try node_shared.array_length(rt, queue) > 0) {
        const entry = try node_shared.array_at(rt, queue, 0);
        const bytes_value = field(rt, entry, "bytes");
        const bytes = string.units_of(rt, bytes_value).latin1 orelse &.{};
        var offset: usize = @intFromFloat(field_number(rt, entry, "offset"));
        while (offset < bytes.len) {
            var written: u32 = 0;
            const errno = platform_module.file_write(&rt.platform, descriptor, bytes[offset..], -1, &written);
            if (errno != 0 and is_would_block(rt, errno)) {
                set_field_number(rt, entry, "offset", @floatFromInt(offset));
                return;
            }
            if (errno != 0) {
                set_field(rt, record, "writeQueue", node_shared.make_array(rt));
                set_field_number(rt, record, "writeQueueSize", 0);
                return;
            }
            if (written == 0) {
                set_field_number(rt, entry, "offset", @floatFromInt(offset));
                return;
            }
            offset += written;
            const size = field_number(rt, record, "writeQueueSize");
            set_field_number(rt, record, "writeQueueSize", size - @as(f64, @floatFromInt(written)));
        }
        _ = try node_shared.array_remove_at(rt, queue, 0);
        unref_counted(rt, record);
        const callback = field(rt, entry, "callback");
        if (object.is_callable(callback)) {
            _ = try function.call(rt, callback, undefined_value, &.{null_value});
        }
    }
}

//
// target.disconnect(): emits ERR_IPC_DISCONNECTED as an 'error' event when already
// disconnected; otherwise stops new messages and disconnects now, or once the handle queue
// drains.
//
pub fn disconnect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = define.slots_of(call.callee)[0];
    const connected = try node_shared.property(rt, call.this, "connected");
    if (!to_boolean(connected)) {
        const constructor = try node_shared.state_get(rt, shared, "ERR_IPC_DISCONNECTED");
        const made = try node_shared.make_node_error(rt, constructor, &.{});
        _ = try node_shared.call_method(rt, call.this, "emit", &.{ text(rt, "error"), made });
        return undefined_value;
    }
    try node_shared.set_property(rt, call.this, "connected", false_value);
    const queue = try node_shared.property(rt, call.this, "_handleQueue");
    if (!to_boolean(queue)) {
        _ = try node_shared.call_method(rt, call.this, "_disconnect", &.{});
    }
    return undefined_value;
}

//
// target._disconnect(): marks the channel gone, then closes it and emits 'disconnect' on
// the next tick, or after the message being read when one is half read.
//
pub fn disconnect_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const shared = define.slots_of(call.callee)[0];
    const record = define.slots_of(call.callee)[1];
    try node_shared.set_property(rt, call.this, "channel", null_value);
    const finish = make_closure(rt, finish_disconnect_body, "finish", 0, shared, record, undefined_value);
    if (field_bool(rt, record, "buffering")) {
        _ = try node_shared.call_method(rt, call.this, "once", &.{ text(rt, "message"), finish });
        _ = try node_shared.call_method(rt, call.this, "once", &.{ text(rt, "internalMessage"), finish });
        return undefined_value;
    }
    try next_tick(rt, shared, &.{finish});
    return undefined_value;
}

//
// _disconnect's finish, once: closes the channel and emits 'disconnect' on the target.
//
pub fn finish_disconnect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[1];
    if (define.slots_of(call.callee)[2] == true_value) {
        return undefined_value;
    }
    define.slots_of(call.callee)[2] = true_value;
    close_channel(rt, record);
    const target = field(rt, record, "target");
    _ = try node_shared.call_method(rt, target, "emit", &.{text(rt, "disconnect")});
    return undefined_value;
}

//
// Hands an error to `callback` on the next tick, or emits it as an 'error' event on
// `target` on the next tick when there is no callback, as send and _send report errors.
//
pub fn report_error(rt: *Runtime, shared: Value, target: Value, callback: Value, made: Value) Thrown!void {
    if (object.is_callable(callback)) {
        try next_tick(rt, shared, &.{ callback, made });
        return;
    }
    const emit_error = make_closure(rt, emit_error_body, "", 0, shared, target, made);
    try next_tick(rt, shared, &.{emit_error});
}

//
// The tick that emits a send error as an 'error' event on the target.
//
pub fn emit_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = define.slots_of(call.callee)[1];
    const made = define.slots_of(call.callee)[2];
    _ = try node_shared.call_method(rt, target, "emit", &.{ text(rt, "error"), made });
    return undefined_value;
}

//
// Makes node's ErrnoException(err, syscall): an Error whose message is the syscall and the
// error's code, with errno, code and syscall.
//
pub fn errno_exception(rt: *Runtime, errno: i32, syscall: []const u8) Thrown!Value {
    const code = errno_name(rt, errno);
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, syscall) catch out_of_memory(rt);
    message.append(gpa, ' ') catch out_of_memory(rt);
    message.appendSlice(gpa, code) catch out_of_memory(rt);
    const constructor = try node_shared.read_global(rt, "Error");
    const made = try function.construct(rt, constructor, &.{string.string_from_wtf8(rt, message.items)}, constructor);
    try node_shared.set_property(rt, made, "errno", value_module.from_number(@floatFromInt(uv_code(rt, errno))));
    try node_shared.set_property(rt, made, "code", text(rt, code));
    try node_shared.set_property(rt, made, "syscall", text(rt, syscall));
    return made;
}

//
// Returns the errno name for `errno` on this system, such as EPIPE.
//
pub fn errno_name(rt: *Runtime, errno: i32) []const u8 {
    for (node_os.errno_constants) |entry| {
        const held = switch (rt.platform.os) {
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
// Returns libuv's code for system error `errno`: the negated errno on Linux and macOS, and
// libuv's own code for the error's name on Windows.
//
pub fn uv_code(rt: *Runtime, errno: i32) i32 {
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
// Returns EBADF on this system, the error a write to a closed channel gives.
//
pub fn bad_descriptor_errno(rt: *Runtime) i32 {
    for (node_os.errno_constants) |entry| {
        if (!std.mem.eql(u8, entry.name, "EBADF")) {
            continue;
        }
        const held = switch (rt.platform.os) {
            .linux => entry.linux,
            .macos => entry.macos,
            .windows => entry.windows,
        };
        return held orelse 9;
    }
    return 9;
}

//
// Calls process.nextTick with `arguments`, the callback first.
//
pub fn next_tick(rt: *Runtime, shared: Value, arguments: []const Value) Thrown!void {
    const process = try node_shared.state_get(rt, shared, "process");
    _ = try node_shared.call_method(rt, process, "nextTick", arguments);
}

//
// Returns target.listenerCount(name).
//
pub fn listener_count(rt: *Runtime, target: Value, name: []const u8) Thrown!f64 {
    const count = try node_shared.call_method(rt, target, "listenerCount", &.{text(rt, name)});
    if (!value_module.is_number(count)) {
        return 0;
    }
    return value_module.to_number_unchecked(count);
}

//
// Copies the own enumerable properties of `source` onto `target`, as an object spread
// does; a source that is not an object copies nothing.
//
pub fn copy_own_enumerable(rt: *Runtime, target: Value, source: Value) Thrown!void {
    if (!value_module.is_object(source)) {
        return;
    }
    const object_constructor = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(rt, object_constructor, "assign", &.{ target, source });
}

//
// Returns whether `value` is truthy, for the objects, null and undefined the channel tests.
//
pub fn to_boolean(value: Value) bool {
    if (value == undefined_value or value == null_value or value == false_value) {
        return false;
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        return number == number and number != 0;
    }
    return true;
}

//
// Returns whether `value` is the string `expected`.
//
pub fn is_text(rt: *Runtime, value: Value, expected: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, expected);
}

//
// Returns a string holding `bytes`.
//
pub fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Makes a native closure holding the shared state, a record and a third value in its slots.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    shared: Value,
    record: Value,
    held: Value,
) Value {
    var name_value = text(rt, "");
    if (name.len > 0) {
        name_value = define.key_of(rt, name);
    }
    const made = define.create_function(rt, body, name_value, length);
    define.slots_of(made)[0] = shared;
    define.slots_of(made)[1] = record;
    define.slots_of(made)[2] = held;
    return made;
}

//
// The 'advanced' codec's state, which the channel's shared state holds.
//
pub fn serdes_state(rt: *Runtime, record: Value) Thrown!Value {
    return node_shared.state_get(rt, field(rt, record, "shared"), "ipcSerdes");
}

//
// Returns a field of a record, or undefined.
//
pub fn field(rt: *Runtime, record: Value, name: []const u8) Value {
    assert(value_module.is_object(record));
    return node_shared.property(rt, record, name) catch undefined_value;
}

//
// Stores a field on a record.
//
pub fn set_field(rt: *Runtime, record: Value, name: []const u8, value: Value) void {
    assert(value_module.is_object(record));
    node_shared.define_data(rt, record, name, value, attribute.default_data);
}

//
// Returns a number field of a record, or zero.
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
    set_field(rt, record, name, if (value) true_value else false_value);
}

//
// Stops the program when the runtime runs out of memory.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

test {
    _ = @import("node-ipc-channel.test.zig");
}
