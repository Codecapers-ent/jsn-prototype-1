//
// The UDP handle node:dgram drives, in Zig: what node's src/udp_wrap.cc does over
// libuv's uv_udp_t in node v26.15.0, done here over the datagram functions of the
// platform layer in src/runtime/platform.zig. A handle is a record, a null-prototype
// object JavaScript code never sees, holding the socket's descriptor, the libuv handle
// flags node's JavaScript reads through its methods (bound, connected, IPv6) and the
// queue of sends waiting for the socket to take them. Each function below is one method
// of node's UDP class, such as bind, send or getsockname, with libuv's own checks and
// lazy binds in the same order, and gives the libuv error code node's JavaScript reads:
// zero, or a negative code in node's numbering for the system it runs on, which
// util.getSystemErrorName names.
//
// A handle is registered with node:net's list of socket holders, so the poll hook
// node:net gives the event loop waits on it with the TCP sockets and calls poll_ready
// here when it can be read or written, as libuv's one poll phase serves both. A handle
// keeps the loop alive while it receives or has sends queued and is referenced, as a
// libuv handle that is active and referenced does. docs/dgram.md explains how node:dgram
// works.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const net = @import("node-net.zig");
const net_core = @import("node-net-core.zig");
const node_buffer = @import("node-buffer.zig");
const node_shared = @import("node-shared.zig");
const node_uv_errors = @import("node-uv-errors.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const SocketEndpoint = platform_module.SocketEndpoint;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// The libuv error codes this file gives itself, in Linux's numbering, which uv_code
// turns into the numbering of the system the program runs on: EBADF for a handle with
// no socket or a closed one, EINVAL for an address that does not parse, EISCONN,
// ENOTCONN and EDESTADDRREQ for a send or connect that does not fit the connected state,
// EAGAIN for a send that must wait in the queue, and ECANCELED for a queued send a close
// cancels, and ENOTSOCK for a buffer size asked of a handle with no socket on Windows.
//
pub const error_bad_descriptor: i32 = -9;
pub const error_not_socket: i32 = -88;
pub const error_again: i32 = -11;
pub const error_invalid_argument: i32 = -22;
pub const error_destination_required: i32 = -89;
pub const error_is_connected: i32 = -106;
pub const error_not_connected: i32 = -107;
pub const error_canceled: i32 = -125;

//
// The most datagrams one poll turn reads from a handle, as libuv's uv__udp_recvmsg reads
// at most 32 before it lets the loop serve other handles.
//
pub const receive_count_max: u32 = 32;

//
// The size of the buffer one datagram is read into, as libuv suggests 64 KiB for a UDP
// read, which holds the largest datagram an IPv4 or IPv6 socket can receive.
//
pub const receive_buffer_length: u32 = 64 * 1024;

//
// Returns the libuv code for the negative `code`, which is in Linux's numbering when
// this file made it or the platform layer gave it on Windows: the same number on Linux,
// the macOS number for a code this file made on macOS, and on Windows the code libuv
// gives the error of that name there. A code the platform layer gave on macOS is
// already macOS's errno and passes through `native`.
//
pub fn uv_code(rt: *Runtime, code: i32) i32 {
    assert(code < 0);
    switch (rt.platform.os) {
        .linux => {
            return code;
        },
        .macos, .windows => {
            for (node_uv_errors.uv_errors) |entry| {
                if (entry.linux == code) {
                    return node_uv_errors.code_on(entry, rt.platform.os);
                }
            }
            return code;
        },
    }
}

//
// Returns the libuv code for a negative error the platform layer gave: its own number
// on Linux and macOS, where the platform layer gives the system's errno as libuv does,
// and on Windows, where the platform layer gives Linux's numbers, the code libuv gives
// the error of that name.
//
pub fn platform_code(rt: *Runtime, code: i64) i32 {
    assert(code < 0);
    assert(code > std.math.minInt(i32));
    const narrow: i32 = @intCast(code);
    if (rt.platform.os == .windows) {
        return uv_code(rt, narrow);
    }
    return narrow;
}

//
// Makes a UDP handle for a socket of `family`, 4 for udp4 and 6 for udp6, with no
// socket yet, as uv_udp_init leaves one until a bind, connect or send makes it, and
// registers it with node:net's socket holders through `net_state`. The handle is
// referenced and not active, so it keeps the loop alive only once it receives or sends.
//
pub fn make_handle(rt: *Runtime, net_state: Value, family: u32) Thrown!Value {
    assert(family == 4 or family == 6);
    assert(value_module.is_object(net_state));
    const holder = net.make_record(rt);
    net.set_field_bool(rt, holder, "udp", true);
    net.set_field(rt, holder, "netState", net_state);
    net.set_field_number(rt, holder, "handle", -1);
    net.set_field_number(rt, holder, "family", @floatFromInt(family));
    net.set_field_bool(rt, holder, "closed", false);
    net.set_field_bool(rt, holder, "bound", false);
    net.set_field_bool(rt, holder, "connected", false);
    net.set_field_bool(rt, holder, "ipv6", false);
    net.set_field_bool(rt, holder, "receiving", false);
    net.set_field_bool(rt, holder, "referenced", true);
    net.set_field_bool(rt, holder, "counted", false);
    net.set_field(rt, holder, "queue", node_shared.make_array(rt));
    net.set_field_number(rt, holder, "queueSize", 0);
    try net.register_holder(rt, net_state, holder);
    return holder;
}

//
// Returns the descriptor of a handle, or -1 when it has no socket yet or is closed.
//
pub fn descriptor_of(rt: *Runtime, holder: Value) i64 {
    assert(value_module.is_object(holder));
    if (net.field_bool(rt, holder, "closed")) {
        return -1;
    }
    const handle: i64 = @intFromFloat(net.field_number(rt, holder, "handle"));
    assert(handle >= -1);
    return handle;
}

//
// Recounts whether a handle keeps the loop alive: while it receives or has sends
// queued, as libuv's uv__handle_start marks a UDP handle active, and when it is
// referenced, through node:net's count the event loop reads.
//
pub fn recount(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const queue = net.field(rt, holder, "queue");
    const queued = try node_shared.array_length(rt, queue);
    const active = !net.field_bool(rt, holder, "closed") and
        (net.field_bool(rt, holder, "receiving") or queued > 0);
    net.set_field_bool(rt, holder, "counted", active);
    try net.recount_io(rt, net.field(rt, holder, "netState"));
}

//
// Reads an IP address text as libuv's uv_ip4_addr or uv_ip6_addr does for `family`,
// with `port` cut to sixteen bits as htons cuts it, into an endpoint. An IPv6 text may
// end in a % and a zone, which names the scope id as platform.interface_index reads it.
// Returns null when the text is not an address of that family, which libuv reports as
// EINVAL.
//
pub fn parse_endpoint(rt: *Runtime, text: []const u8, family: u32, port: u32) ?SocketEndpoint {
    assert(family == 4 or family == 6);
    var endpoint = std.mem.zeroes(SocketEndpoint);
    endpoint.port = port & 0xffff;
    if (family == 4) {
        const parsed = net_core.parse_address(text) orelse return null;
        if (parsed.family != .ipv4) {
            return null;
        }
        endpoint.family = 4;
        endpoint.bytes = parsed.bytes;
        return endpoint;
    }
    var address_part = text;
    var zone: []const u8 = "";
    if (std.mem.indexOfScalar(u8, text, '%')) |position| {
        address_part = text[0..position];
        zone = text[position + 1 ..];
    }
    const parsed = net_core.parse_address(address_part) orelse return null;
    if (parsed.family != .ipv6) {
        return null;
    }
    endpoint.family = 6;
    endpoint.bytes = parsed.bytes;
    endpoint.scope_id = platform_module.interface_index(&rt.platform, zone);
    return endpoint;
}

//
// Reads a JavaScript address argument as node's Utf8Value does, converting it to a
// string, and parses it as parse_endpoint does.
//
pub fn endpoint_of_value(rt: *Runtime, address: Value, family: u32, port: u32) Thrown!?SocketEndpoint {
    const text = try node_shared.to_string_value(rt, address);
    var bytes = net.text_bytes(rt, text);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    return parse_endpoint(rt, bytes.items, family, port);
}

//
// Makes the handle's socket for `family` when it has none, as libuv's uv__udp_bind and
// uv__udp_maybe_deferred_bind make it lazily. Returns zero or the libuv code that
// stopped it.
//
pub fn ensure_socket(rt: *Runtime, holder: Value, family: u32) i32 {
    assert(family == 4 or family == 6);
    if (net.field_bool(rt, holder, "closed")) {
        return uv_code(rt, error_bad_descriptor);
    }
    if (descriptor_of(rt, holder) >= 0) {
        return 0;
    }
    const opened = platform_module.datagram_open(&rt.platform, family);
    if (opened < 0) {
        return platform_code(rt, opened);
    }
    net.set_field_number(rt, holder, "handle", @floatFromInt(opened));
    return 0;
}

//
// Binds the handle to `endpoint` with `flags`, making its socket first when it has
// none, as libuv's uv__udp_bind does, and marks it bound and, for an IPv6 endpoint,
// IPv6. Returns zero or the libuv code that stopped it.
//
pub fn bind_endpoint(rt: *Runtime, holder: Value, endpoint: *const SocketEndpoint, flags: u32) i32 {
    assert(endpoint.family == 4 or endpoint.family == 6);
    if (flags & ~platform_module.datagram_bind_flags_all != 0) {
        return uv_code(rt, error_invalid_argument);
    }
    if (flags & platform_module.datagram_bind_ipv6_only != 0 and endpoint.family != 6) {
        return uv_code(rt, error_invalid_argument);
    }
    const opened = ensure_socket(rt, holder, endpoint.family);
    if (opened != 0) {
        return opened;
    }
    const code = platform_module.datagram_bind(&rt.platform, descriptor_of(rt, holder), endpoint, flags);
    if (code != 0) {
        return platform_code(rt, code);
    }
    if (endpoint.family == 6) {
        net.set_field_bool(rt, holder, "ipv6", true);
    }
    net.set_field_bool(rt, holder, "bound", true);
    return 0;
}

//
// Binds the handle to the any address of `family` with `flags` when it has no socket
// yet, as libuv's uv__udp_maybe_deferred_bind does before a connect, a send or a
// membership change, and does nothing when it has one.
//
pub fn deferred_bind(rt: *Runtime, holder: Value, family: u32, flags: u32) i32 {
    assert(family == 4 or family == 6);
    if (net.field_bool(rt, holder, "closed")) {
        return uv_code(rt, error_bad_descriptor);
    }
    if (descriptor_of(rt, holder) >= 0) {
        return 0;
    }
    var any = std.mem.zeroes(SocketEndpoint);
    any.family = family;
    return bind_endpoint(rt, holder, &any, flags);
}

//
// handle.bind(address, port, flags), and bind6 for a udp6 handle: binds to the address
// of the handle's family, as UDPWrap::DoBind and uv_udp_bind do. The port and flags are
// converted as Uint32Value converts them. An address that does not parse is EINVAL.
//
pub fn bind(rt: *Runtime, holder: Value, address: Value, port: Value, flags: Value) Thrown!i32 {
    assert(value_module.is_object(holder));
    if (net.field_bool(rt, holder, "closed")) {
        return uv_code(rt, error_bad_descriptor);
    }
    const family: u32 = @intFromFloat(net.field_number(rt, holder, "family"));
    const port_number = try conversions.to_uint32(rt, port);
    const flag_bits = try conversions.to_uint32(rt, flags);
    const endpoint = try endpoint_of_value(rt, address, family, port_number) orelse {
        return uv_code(rt, error_invalid_argument);
    };
    return bind_endpoint(rt, holder, &endpoint, flag_bits);
}

//
// handle.connect(address, port), and connect6: connects the handle to the address, as
// UDPWrap::DoConnect and uv_udp_connect do: EISCONN when it is connected already, then
// a deferred bind to the any address and the connect itself.
//
pub fn connect(rt: *Runtime, holder: Value, address: Value, port: Value) Thrown!i32 {
    assert(value_module.is_object(holder));
    if (net.field_bool(rt, holder, "closed")) {
        return uv_code(rt, error_bad_descriptor);
    }
    const family: u32 = @intFromFloat(net.field_number(rt, holder, "family"));
    const port_number = try conversions.to_uint32(rt, port);
    const endpoint = try endpoint_of_value(rt, address, family, port_number) orelse {
        return uv_code(rt, error_invalid_argument);
    };
    if (net.field_bool(rt, holder, "connected")) {
        return uv_code(rt, error_is_connected);
    }
    const bound = deferred_bind(rt, holder, family, 0);
    if (bound != 0) {
        return bound;
    }
    const code = platform_module.socket_connect(&rt.platform, descriptor_of(rt, holder), &endpoint);
    if (code != 0) {
        return platform_code(rt, code);
    }
    net.set_field_bool(rt, holder, "connected", true);
    return 0;
}

//
// handle.disconnect(): takes the default destination off, as uv_udp_connect does with no
// address: ENOTCONN when the handle is not connected.
//
pub fn disconnect(rt: *Runtime, holder: Value) i32 {
    assert(value_module.is_object(holder));
    if (net.field_bool(rt, holder, "closed")) {
        return uv_code(rt, error_bad_descriptor);
    }
    if (!net.field_bool(rt, holder, "connected")) {
        return uv_code(rt, error_not_connected);
    }
    const code = platform_module.datagram_disconnect(&rt.platform, descriptor_of(rt, holder));
    if (code != 0) {
        return platform_code(rt, code);
    }
    net.set_field_bool(rt, holder, "connected", false);
    return 0;
}

//
// Copies the bytes of every Buffer in `list`, an array of Buffers and views, into one
// list the caller frees, as libuv's sendmsg gathers its buffers into one datagram.
//
pub fn gather_bytes(rt: *Runtime, list: Value) Thrown!std.ArrayList(u8) {
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    const length = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < length) {
        const chunk = try node_shared.array_at(rt, list, index);
        index += 1;
        const view = try node_buffer.bytes_argument(rt, chunk);
        bytes.appendSlice(gpa, view) catch net.out_of_memory(rt);
    }
    return bytes;
}

//
// handle.send(req, list, count, port, address, hasCallback), and send6, or
// handle.send(req, list, count, hasCallback) for a connected handle: sends the Buffers
// in `list` as one datagram, as UDPWrap::Send does. It first tries to send at once, as
// uv_udp_try_send does, and gives the datagram's length plus one when that sent it, so
// the caller can tell a send that finished from one that waits. A send the socket cannot
// take now, or one behind others in the queue, is queued, and its request's oncomplete
// runs once poll_ready has sent it or failed to; zero is given then. Any other failure
// is its negative libuv code.
//
pub fn send(
    rt: *Runtime,
    holder: Value,
    request: Value,
    list: Value,
    port: ?Value,
    address: ?Value,
    has_callback: bool,
) Thrown!i64 {
    assert(value_module.is_object(holder));
    assert(value_module.is_object(request));
    if (net.field_bool(rt, holder, "closed")) {
        return uv_code(rt, error_bad_descriptor);
    }
    const family: u32 = @intFromFloat(net.field_number(rt, holder, "family"));
    var destination: ?SocketEndpoint = null;
    if (port) |port_value| {
        const port_number = try conversions.to_uint32(rt, port_value);
        destination = try endpoint_of_value(rt, address.?, family, port_number) orelse {
            return uv_code(rt, error_invalid_argument);
        };
    }
    const connected = net.field_bool(rt, holder, "connected");
    if (destination != null and connected) {
        return uv_code(rt, error_is_connected);
    }
    if (destination == null and !connected) {
        return uv_code(rt, error_destination_required);
    }
    var bytes = try gather_bytes(rt, list);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const queue = net.field(rt, holder, "queue");
    if (try node_shared.array_length(rt, queue) == 0) {
        if (destination) |*endpoint| {
            const bound = deferred_bind(rt, holder, endpoint.family, 0);
            if (bound != 0) {
                return bound;
            }
        }
        var target: ?*const SocketEndpoint = null;
        if (destination) |*endpoint| {
            target = endpoint;
        }
        const sent = platform_module.datagram_send(&rt.platform, descriptor_of(rt, holder), bytes.items, target);
        if (sent >= 0) {
            assert(@as(u64, @intCast(sent)) == bytes.items.len);
            return sent + 1;
        }
        const code = platform_code(rt, sent);
        if (code != uv_code(rt, error_again)) {
            return code;
        }
    }
    if (destination) |*endpoint| {
        const bound = deferred_bind(rt, holder, endpoint.family, 0);
        if (bound != 0) {
            return bound;
        }
    }
    const entry = net.make_record(rt);
    net.set_field(rt, entry, "request", request);
    net.set_field(rt, entry, "list", list);
    net.set_field_bool(rt, entry, "hasCallback", has_callback);
    net.set_field_number(rt, entry, "size", @floatFromInt(bytes.items.len));
    net.set_field_bool(rt, entry, "addressed", destination != null);
    if (destination) |*endpoint| {
        store_destination(rt, entry, endpoint);
    }
    _ = try node_shared.array_push(rt, queue, entry);
    const size = net.field_number(rt, holder, "queueSize");
    net.set_field_number(rt, holder, "queueSize", size + @as(f64, @floatFromInt(bytes.items.len)));
    try recount(rt, holder);
    return 0;
}

//
// Keeps a queued send's destination in its record, as libuv copies the address into
// its request: the family, port, scope id and the sixteen address bytes.
//
pub fn store_destination(rt: *Runtime, entry: Value, endpoint: *const SocketEndpoint) void {
    assert(endpoint.family == 4 or endpoint.family == 6);
    net.set_field_number(rt, entry, "destFamily", @floatFromInt(endpoint.family));
    net.set_field_number(rt, entry, "destPort", @floatFromInt(endpoint.port));
    net.set_field_number(rt, entry, "destScope", @floatFromInt(endpoint.scope_id));
    for (endpoint.bytes, 0..) |byte, index| {
        var name: [8]u8 = undefined;
        const field_name = std.fmt.bufPrint(&name, "b{d}", .{index}) catch unreachable;
        net.set_field_number(rt, entry, field_name, @floatFromInt(byte));
    }
}

//
// Reads back the destination store_destination kept.
//
pub fn load_destination(rt: *Runtime, entry: Value) SocketEndpoint {
    var endpoint = std.mem.zeroes(SocketEndpoint);
    endpoint.family = @intFromFloat(net.field_number(rt, entry, "destFamily"));
    endpoint.port = @intFromFloat(net.field_number(rt, entry, "destPort"));
    endpoint.scope_id = @intFromFloat(net.field_number(rt, entry, "destScope"));
    for (&endpoint.bytes, 0..) |*byte, index| {
        var name: [8]u8 = undefined;
        const field_name = std.fmt.bufPrint(&name, "b{d}", .{index}) catch unreachable;
        byte.* = @intFromFloat(net.field_number(rt, entry, field_name));
    }
    assert(endpoint.family == 4 or endpoint.family == 6);
    return endpoint;
}

//
// Finishes a queued send with `status`, zero or a negative libuv code: takes its size
// off the queue's and calls its request's oncomplete with the status and the size when
// the send had a callback, as UDPWrap::OnSendDone does.
//
pub fn finish_send(rt: *Runtime, holder: Value, entry: Value, status: i32) Thrown!void {
    assert(value_module.is_object(entry));
    const size = net.field_number(rt, entry, "size");
    const total = net.field_number(rt, holder, "queueSize");
    net.set_field_number(rt, holder, "queueSize", @max(0, total - size));
    if (!net.field_bool(rt, entry, "hasCallback")) {
        return;
    }
    const request = net.field(rt, entry, "request");
    const oncomplete = try net.property(rt, request, "oncomplete");
    if (!net.is_function(oncomplete)) {
        return;
    }
    _ = try net.call_value(rt, oncomplete, request, &.{
        value_module.from_number(@floatFromInt(status)),
        value_module.from_number(size),
    });
}

//
// Sends what the handle's queue holds, oldest first, until the socket can take no more
// for now, finishing each send that went or failed, as libuv's uv__udp_sendmsg and
// uv__udp_run_completed do when the socket becomes writable.
//
pub fn flush_queue(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const queue = net.field(rt, holder, "queue");
    while (try node_shared.array_length(rt, queue) > 0) {
        if (net.field_bool(rt, holder, "closed")) {
            return;
        }
        const entry = try node_shared.array_at(rt, queue, 0);
        var bytes = try gather_bytes(rt, net.field(rt, entry, "list"));
        defer bytes.deinit(runtime_state.system_allocator(rt));
        var target: ?*const SocketEndpoint = null;
        var destination: SocketEndpoint = undefined;
        if (net.field_bool(rt, entry, "addressed")) {
            destination = load_destination(rt, entry);
            target = &destination;
        }
        const sent = platform_module.datagram_send(&rt.platform, descriptor_of(rt, holder), bytes.items, target);
        var status: i32 = 0;
        if (sent < 0) {
            status = platform_code(rt, sent);
            if (status == uv_code(rt, error_again)) {
                return;
            }
        }
        _ = try node_shared.array_remove_at(rt, queue, 0);
        try recount(rt, holder);
        try finish_send(rt, holder, entry, status);
        if (net.field_bool(rt, entry, "hasCallback") and !try after_callback(rt)) {
            return;
        }
    }
}

//
// handle.recvStart(): starts reading datagrams, as UDPWrap::RecvStart and
// uv_udp_recv_start do, binding to the IPv4 any address first when the handle has no
// socket, as libuv does. Starting again is no error.
//
pub fn recv_start(rt: *Runtime, holder: Value) Thrown!i32 {
    assert(value_module.is_object(holder));
    if (net.field_bool(rt, holder, "closed")) {
        return uv_code(rt, error_bad_descriptor);
    }
    if (net.field_bool(rt, holder, "receiving")) {
        return 0;
    }
    const bound = deferred_bind(rt, holder, 4, 0);
    if (bound != 0) {
        return bound;
    }
    net.set_field_bool(rt, holder, "receiving", true);
    try recount(rt, holder);
    return 0;
}

//
// handle.recvStop(): stops reading datagrams, as uv_udp_recv_stop does.
//
pub fn recv_stop(rt: *Runtime, holder: Value) Thrown!i32 {
    assert(value_module.is_object(holder));
    if (net.field_bool(rt, holder, "closed")) {
        return uv_code(rt, error_bad_descriptor);
    }
    net.set_field_bool(rt, holder, "receiving", false);
    try recount(rt, holder);
    return 0;
}

//
// The function close queues to cancel the sends left in a closed handle's queue: calls
// each one's oncomplete with ECANCELED, as libuv's uv__udp_finish_close does when the
// handle's close completes.
//
pub fn cancel_queue_body(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const held = net.held_of(call);
    const holder = net.field(rt, held, "holder");
    const queue = net.field(rt, held, "queue");
    const length = try node_shared.array_length(rt, queue);
    var index: u64 = 0;
    while (index < length) {
        const entry = try node_shared.array_at(rt, queue, index);
        index += 1;
        try finish_send(rt, holder, entry, uv_code(rt, error_canceled));
    }
    return undefined_value;
}

//
// handle.close(): closes the socket and takes the handle off node:net's holders, as
// HandleWrap::Close and uv_close do. Sends still queued are cancelled when the close
// completes, on a later turn, as libuv cancels them in its close phase. Closing again
// does nothing.
//
pub fn close(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (net.field_bool(rt, holder, "closed")) {
        return;
    }
    const handle = descriptor_of(rt, holder);
    if (handle >= 0) {
        _ = platform_module.socket_close(&rt.platform, handle);
    }
    net.set_field_bool(rt, holder, "closed", true);
    net.set_field_bool(rt, holder, "receiving", false);
    net.set_field_number(rt, holder, "handle", -1);
    const queue = net.field(rt, holder, "queue");
    net.set_field(rt, holder, "queue", node_shared.make_array(rt));
    try net.unregister_holder(rt, net.field(rt, holder, "netState"), holder);
    try recount(rt, holder);
    if (try node_shared.array_length(rt, queue) > 0) {
        const held = net.make_record(rt);
        net.set_field(rt, held, "holder", holder);
        net.set_field(rt, held, "queue", queue);
        const cancel = net.make_closure(rt, cancel_queue_body, "cancel", 0, held);
        try net.queue_callback(rt, cancel);
    }
}

//
// handle.ref(), handle.unref() and handle.hasRef(): whether the handle keeps the loop
// alive while it is active, as uv_ref, uv_unref and uv_has_ref do. A closed handle is
// neither changed nor referenced.
//
pub fn set_referenced(rt: *Runtime, holder: Value, referenced: bool) Thrown!void {
    assert(value_module.is_object(holder));
    if (net.field_bool(rt, holder, "closed")) {
        return;
    }
    net.set_field_bool(rt, holder, "referenced", referenced);
    try recount(rt, holder);
}

pub fn has_ref(rt: *Runtime, holder: Value) bool {
    assert(value_module.is_object(holder));
    if (net.field_bool(rt, holder, "closed")) {
        return false;
    }
    return net.field_bool(rt, holder, "referenced");
}

//
// Writes the address text of `endpoint` as node's AddressToJS writes it: the address in
// its usual form, with a % and the scope id after a link-local IPv6 address that has
// one.
//
pub fn address_text(rt: *Runtime, endpoint: *const SocketEndpoint) Value {
    assert(endpoint.family == 4 or endpoint.family == 6);
    var family: net_core.Family = .ipv4;
    if (endpoint.family == 6) {
        family = .ipv6;
    }
    const address = net_core.Address{ .family = family, .bytes = endpoint.bytes };
    var buffer: [96]u8 = undefined;
    const text = net_core.format_address(address, &buffer);
    const link_local = endpoint.family == 6 and endpoint.bytes[0] == 0xfe and
        endpoint.bytes[1] & 0xc0 == 0x80;
    if (link_local and endpoint.scope_id > 0) {
        var longer: [128]u8 = undefined;
        const joined = std.fmt.bufPrint(&longer, "{s}%{d}", .{ text, endpoint.scope_id }) catch unreachable;
        return node_shared.text_value(rt, joined);
    }
    return node_shared.text_value(rt, text);
}

//
// Fills `out` with the address, family and port of `endpoint`, in that order, as node's
// AddressToJS fills the object it is given.
//
pub fn store_address(rt: *Runtime, out: Value, endpoint: *const SocketEndpoint) Thrown!void {
    assert(value_module.is_object(out));
    try net.set_property(rt, out, "address", address_text(rt, endpoint));
    var family: []const u8 = "IPv4";
    if (endpoint.family == 6) {
        family = "IPv6";
    }
    try net.set_property(rt, out, "family", node_shared.text_value(rt, family));
    try net.set_property(rt, out, "port", value_module.from_number(@floatFromInt(endpoint.port)));
}

//
// handle.getsockname(out) and handle.getpeername(out): fill `out` with the local or the
// remote address, as uv_udp_getsockname and uv_udp_getpeername do: EBADF for a handle
// with no socket, as uv_fileno gives, and ENOTCONN for the peer of one not connected.
//
pub fn get_name(rt: *Runtime, holder: Value, out: Value, remote: bool) Thrown!i32 {
    assert(value_module.is_object(holder));
    const handle = descriptor_of(rt, holder);
    if (handle < 0) {
        return uv_code(rt, error_bad_descriptor);
    }
    var endpoint = std.mem.zeroes(SocketEndpoint);
    var code: i32 = 0;
    if (remote) {
        code = platform_module.socket_remote_endpoint(&rt.platform, handle, &endpoint);
    } else {
        code = platform_module.socket_local_endpoint(&rt.platform, handle, &endpoint);
    }
    if (code != 0) {
        return platform_code(rt, code);
    }
    if (endpoint.family != 4 and endpoint.family != 6) {
        return uv_code(rt, error_invalid_argument);
    }
    try store_address(rt, out, &endpoint);
    return 0;
}

//
// handle.setBroadcast, setTTL, setMulticastTTL and setMulticastLoopback: set one integer
// option, at the IPv6 level when the handle was bound in IPv6, as libuv's
// uv_udp_set_broadcast, uv_udp_set_ttl, uv_udp_set_multicast_ttl and
// uv_udp_set_multicast_loop do, with their range checks: 1 to 255 for the TTL, 0 to 255
// for the multicast TTL and loop flag on Linux and macOS, -1 to 255 for the multicast
// TTL on Windows, which takes any loop flag. A handle with no socket is EBADF.
//
pub fn set_option(rt: *Runtime, holder: Value, option: platform_module.DatagramOption, value: i32) i32 {
    assert(value_module.is_object(holder));
    const windows = rt.platform.os == .windows;
    switch (option) {
        .broadcast => {},
        .ttl => {
            if (value < 1 or value > 255) {
                return uv_code(rt, error_invalid_argument);
            }
        },
        .multicast_ttl => {
            var low: i32 = 0;
            if (windows) {
                low = -1;
            }
            if (value < low or value > 255) {
                return uv_code(rt, error_invalid_argument);
            }
        },
        .multicast_loop => {
            if (!windows and (value < 0 or value > 255)) {
                return uv_code(rt, error_invalid_argument);
            }
        },
    }
    const handle = descriptor_of(rt, holder);
    if (handle < 0) {
        return uv_code(rt, error_bad_descriptor);
    }
    const ipv6 = net.field_bool(rt, holder, "ipv6");
    const code = platform_module.datagram_set_option(&rt.platform, handle, ipv6, option, value);
    if (code != 0) {
        return platform_code(rt, code);
    }
    return 0;
}

//
// handle.setMulticastInterface(interfaceAddress): picks the interface multicast
// datagrams leave from, as uv_udp_set_multicast_interface does: the text is read as an
// IPv4 address, then as an IPv6 address with a zone, and anything else is EINVAL.
//
pub fn set_multicast_interface(rt: *Runtime, holder: Value, interface: Value) Thrown!i32 {
    assert(value_module.is_object(holder));
    const text = try node_shared.to_string_value(rt, interface);
    var bytes = net.text_bytes(rt, text);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const endpoint = parse_endpoint(rt, bytes.items, 4, 0) orelse
        parse_endpoint(rt, bytes.items, 6, 0) orelse return uv_code(rt, error_invalid_argument);
    const handle = descriptor_of(rt, holder);
    if (handle < 0) {
        return uv_code(rt, error_bad_descriptor);
    }
    const code = platform_module.datagram_set_multicast_interface(&rt.platform, handle, &endpoint);
    if (code != 0) {
        return platform_code(rt, code);
    }
    return 0;
}

//
// Reads an interface argument of a membership change as node does: null for undefined
// or null, which leaves the interface to the system, and otherwise its string read as
// an address of `family`, which must parse, as uv_inet_pton and uv_ip6_addr require.
// Gives the libuv error for one that does not.
//
pub const Interface = struct {
    //
    // Whether an interface was given.
    //
    given: bool,

    //
    // The interface's address, when it was given and parsed.
    //
    endpoint: SocketEndpoint,

    //
    // Zero, or EINVAL when the interface was given and did not parse.
    //
    code: i32,
};

pub fn read_interface(rt: *Runtime, interface: Value, family: u32) Thrown!Interface {
    var result = Interface{ .given = false, .endpoint = std.mem.zeroes(SocketEndpoint), .code = 0 };
    if (interface == undefined_value or interface == null_value) {
        return result;
    }
    result.given = true;
    const parsed = try endpoint_of_value(rt, interface, family, 0);
    if (parsed) |endpoint| {
        result.endpoint = endpoint;
        return result;
    }
    result.code = uv_code(rt, error_invalid_argument);
    return result;
}

//
// handle.addMembership and handle.dropMembership: join or leave the multicast group the
// address names, as uv_udp_set_membership does: the group is read as an IPv4 address
// and then an IPv6 one, the handle is bound to that family's any address with the
// reuse-address flag when it has no socket, and the interface must parse.
//
pub fn set_membership(rt: *Runtime, holder: Value, group: Value, interface: Value, join: bool) Thrown!i32 {
    assert(value_module.is_object(holder));
    const text = try node_shared.to_string_value(rt, group);
    var bytes = net.text_bytes(rt, text);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const endpoint = parse_endpoint(rt, bytes.items, 4, 0) orelse
        parse_endpoint(rt, bytes.items, 6, 0) orelse return uv_code(rt, error_invalid_argument);
    const bound = deferred_bind(rt, holder, endpoint.family, platform_module.datagram_bind_reuse_address);
    if (bound != 0) {
        return bound;
    }
    const chosen = try read_interface(rt, interface, endpoint.family);
    if (chosen.code != 0) {
        return chosen.code;
    }
    var target: ?*const SocketEndpoint = null;
    if (chosen.given) {
        target = &chosen.endpoint;
    }
    const code = platform_module.datagram_membership(&rt.platform, descriptor_of(rt, holder), &endpoint, target, join);
    if (code != 0) {
        return platform_code(rt, code);
    }
    return 0;
}

//
// handle.addSourceSpecificMembership and dropSourceSpecificMembership: join or leave a
// source-specific group, as uv_udp_set_source_membership does: the group is read as an
// IPv4 address and then an IPv6 one, the source must be of the same family, the handle
// is bound with the reuse-address flag when it has no socket, and the interface must
// parse.
//
pub fn set_source_membership(
    rt: *Runtime,
    holder: Value,
    source: Value,
    group: Value,
    interface: Value,
    join: bool,
) Thrown!i32 {
    assert(value_module.is_object(holder));
    const group_text = try node_shared.to_string_value(rt, group);
    var group_bytes = net.text_bytes(rt, group_text);
    defer group_bytes.deinit(runtime_state.system_allocator(rt));
    const source_text = try node_shared.to_string_value(rt, source);
    var source_bytes = net.text_bytes(rt, source_text);
    defer source_bytes.deinit(runtime_state.system_allocator(rt));
    var family: u32 = 4;
    var group_endpoint = parse_endpoint(rt, group_bytes.items, 4, 0);
    if (group_endpoint == null) {
        family = 6;
        group_endpoint = parse_endpoint(rt, group_bytes.items, 6, 0);
        if (group_endpoint == null) {
            return uv_code(rt, error_invalid_argument);
        }
    }
    const source_endpoint = parse_endpoint(rt, source_bytes.items, family, 0) orelse {
        return uv_code(rt, error_invalid_argument);
    };
    const bound = deferred_bind(rt, holder, family, platform_module.datagram_bind_reuse_address);
    if (bound != 0) {
        return bound;
    }
    const chosen = try read_interface(rt, interface, family);
    if (chosen.code != 0) {
        return chosen.code;
    }
    var target: ?*const SocketEndpoint = null;
    if (chosen.given) {
        target = &chosen.endpoint;
    }
    const code = platform_module.datagram_source_membership(
        &rt.platform,
        descriptor_of(rt, holder),
        &group_endpoint.?,
        &source_endpoint,
        target,
        join,
    );
    if (code != 0) {
        return platform_code(rt, code);
    }
    return 0;
}

//
// What handle.bufferSize gives: the size, or the libuv code that stopped the call and
// the name of the libuv function node reports for it.
//
pub const BufferSize = struct {
    //
    // The size read or set, when code is zero.
    //
    size: i32,

    //
    // Zero, or the negative libuv code that stopped the call.
    //
    code: i32,
};

//
// handle.bufferSize(size, isReceive, ctx): reads the buffer size when `size` is zero and
// sets it otherwise, as UDPWrap::BufferSize does: a size past the largest 32-bit signed
// integer is EINVAL before any call, and a handle with no socket EBADF, as getsockopt on
// libuv's -1 descriptor gives, or on Windows ENOTSOCK, as getsockopt on libuv's
// INVALID_SOCKET gives there.
//
pub fn buffer_size(rt: *Runtime, holder: Value, size: u32, receive: bool) BufferSize {
    assert(value_module.is_object(holder));
    if (size > std.math.maxInt(i32)) {
        return .{ .size = 0, .code = uv_code(rt, error_invalid_argument) };
    }
    const handle = descriptor_of(rt, holder);
    if (handle < 0) {
        const no_socket = if (rt.platform.os == .windows) error_not_socket else error_bad_descriptor;
        return .{ .size = 0, .code = uv_code(rt, no_socket) };
    }
    var value: i32 = @intCast(size);
    const code = platform_module.datagram_buffer_size(&rt.platform, handle, receive, &value);
    if (code != 0) {
        return .{ .size = 0, .code = platform_code(rt, code) };
    }
    return .{ .size = value, .code = 0 };
}

//
// handle.getSendQueueSize() and getSendQueueCount(): the bytes and the sends waiting in
// the queue, as uv_udp_get_send_queue_size and uv_udp_get_send_queue_count give them.
//
pub fn send_queue_size(rt: *Runtime, holder: Value) f64 {
    assert(value_module.is_object(holder));
    return net.field_number(rt, holder, "queueSize");
}

pub fn send_queue_count(rt: *Runtime, holder: Value) Thrown!f64 {
    assert(value_module.is_object(holder));
    const queue = net.field(rt, holder, "queue");
    return @floatFromInt(try node_shared.array_length(rt, queue));
}

//
// The poll bits node:net's poll hook waits on for a handle: reading while it receives,
// and writing while sends are queued, as libuv starts POLLIN and POLLOUT.
//
pub fn poll_wanted(rt: *Runtime, holder: Value) Thrown!u32 {
    assert(value_module.is_object(holder));
    if (descriptor_of(rt, holder) < 0) {
        return 0;
    }
    var wanted: u32 = 0;
    if (net.field_bool(rt, holder, "receiving")) {
        wanted |= platform_module.socket_poll_read;
    }
    const queue = net.field(rt, holder, "queue");
    if (try node_shared.array_length(rt, queue) > 0) {
        wanted |= platform_module.socket_poll_write;
    }
    return wanted;
}

//
// Serves a handle node:net's poll found ready: sends what is queued when it is
// writable, then reads datagrams while it receives, as libuv's uv__udp_io does.
//
pub fn poll_ready(rt: *Runtime, holder: Value, ready: u32) Thrown!void {
    assert(value_module.is_object(holder));
    if (ready & platform_module.socket_poll_write != 0) {
        try flush_queue(rt, holder);
    }
    if (ready & (platform_module.socket_poll_read | platform_module.socket_poll_error) != 0) {
        try receive_datagrams(rt, holder);
    }
}

//
// Runs the tick queue and the microtasks after a callback the poll phase made, as
// node's MakeCallback runs them after each callback it makes from libuv, so a promise
// a 'message' listener settles resumes before the next datagram is delivered. An
// uncaught exception is thrown on to the poll hook; an unhandled rejection gives false,
// so the caller stops and the event loop reports it after the hook.
//
pub fn after_callback(rt: *Runtime) Thrown!bool {
    switch (event_loop.drain_microtasks(rt)) {
        .completed => return true,
        .uncaught => |thrown| return runtime_state.throw_value(rt, thrown),
        .unhandled_rejection => return false,
    }
}

//
// Calls the handle's onmessage with `arguments`, when it has one, as UDPWrap::OnRecv
// calls it through MakeCallback.
//
pub fn call_onmessage(rt: *Runtime, holder: Value, arguments: []const Value) Thrown!void {
    const onmessage = net.field(rt, holder, "onmessage");
    if (!net.is_function(onmessage)) {
        return;
    }
    _ = try net.call_value(rt, onmessage, holder, arguments);
}

//
// Reads up to receive_count_max datagrams from a handle while it receives, calling its
// onmessage with each one's length, the handle, a Buffer of its bytes and its sender's
// address, family and port, as uv__udp_recvmsg and UDPWrap::OnRecv do. A failed read
// calls onmessage with its negative code and nothing else, and ends the turn's reads.
//
pub fn receive_datagrams(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const gpa = runtime_state.system_allocator(rt);
    const buffer = gpa.alloc(u8, receive_buffer_length) catch net.out_of_memory(rt);
    defer gpa.free(buffer);
    var count: u32 = 0;
    while (count < receive_count_max) {
        count += 1;
        if (!net.field_bool(rt, holder, "receiving")) {
            return;
        }
        var sender = std.mem.zeroes(SocketEndpoint);
        const received = platform_module.datagram_receive(&rt.platform, descriptor_of(rt, holder), buffer, &sender);
        if (received < 0) {
            const code = platform_code(rt, received);
            if (code == uv_code(rt, error_again)) {
                return;
            }
            try call_onmessage(rt, holder, &.{
                value_module.from_number(@floatFromInt(code)),
                holder,
                undefined_value,
                undefined_value,
            });
            return;
        }
        if (sender.family != 4 and sender.family != 6) {
            continue;
        }
        const length: usize = @intCast(received);
        const net_state = net.field(rt, holder, "netState");
        const buffer_class = try node_shared.state_get(rt, net_state, "Buffer");
        const made = try net.call_method(rt, buffer_class, "allocUnsafeSlow", &.{
            value_module.from_number(@floatFromInt(length)),
        });
        const target = try node_buffer.bytes_argument(rt, made);
        assert(target.len == length);
        @memcpy(target, buffer[0..length]);
        const rinfo = object.create_plain_object(rt);
        try store_address(rt, rinfo, &sender);
        try call_onmessage(rt, holder, &.{
            value_module.from_number(@floatFromInt(length)),
            holder,
            made,
            rinfo,
        });
        if (!try after_callback(rt)) {
            return;
        }
    }
}

test {
    _ = @import("node-udp-wrap.test.zig");
}
