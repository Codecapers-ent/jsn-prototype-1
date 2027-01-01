//
// Implements node:dgram in Zig: createSocket and the Socket class over node:events'
// EventEmitter, following node's lib/dgram.js and lib/internal/dgram.js from v26.15.0
// function by function, with their argument checks, errors, events and callbacks in
// node's order. Where node's JavaScript calls its UDP handle, the C++ class udp_wrap.cc
// makes over libuv, this module calls the handle functions of node-udp-wrap.zig, which
// do what that C++ and libuv do over the platform layer. The handle is registered with
// node:net's socket holders, so node:net's poll hook serves UDP and TCP sockets in one
// wait of the event loop. docs/dgram.md explains how node:dgram works, and
// docs/node-modules.md how built-in modules work.
//
// The departures from node, each noted where it is made:
// - Socket.prototype.sendto, which node keeps "for compatibility with dgram_legacy.js",
//   is left out as a legacy feature.
// - jsn's node:cluster shares no handles between processes, so the branches dgram.js takes
//   where cluster.isWorker is true are left out, a worker's socket binds itself, and an object
//   with a recvStart function, a handle only the cluster primary gives, is read as a bind
//   options object.
// - bind({ fd }) throws ERR_INVALID_FD_TYPE for every descriptor, naming it UNKNOWN,
//   as node does for one guessHandleType cannot tell, since jsn's runtime has no
//   guessHandleType.
// - The socket's state, node's this[kStateSymbol], and its async id, node's
//   this[async_id_symbol], are kept where JavaScript code cannot reach them, in a WeakMap
//   of the module, so util.inspect shows neither symbol property, and async hooks see no
//   UDP resources.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const net = @import("node-net.zig");
const net_core = @import("node-net-core.zig");
const node_os = @import("node-os.zig");
const node_shared = @import("node-shared.zig");
const node_uv_errors = @import("node-uv-errors.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const udp_wrap = @import("node-udp-wrap.zig");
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
// The bind and connect states node's dgram.js keeps for a socket.
//
pub const bind_state_unbound: f64 = 0;
pub const bind_state_binding: f64 = 1;
pub const bind_state_bound: f64 = 2;
pub const connect_state_disconnected: f64 = 0;
pub const connect_state_connecting: f64 = 1;
pub const connect_state_connected: f64 = 2;

//
// The bind flags libuv gives, as internalBinding('udp_wrap').constants and
// internalBinding('constants').os give them to dgram.js.
//
pub const uv_udp_ipv6only: u32 = 1;
pub const uv_udp_reuseaddr: u32 = 4;
pub const uv_udp_reuseport: u32 = 64;

//
// The names node:dgram exports besides the default export, in the order its module
// object holds them.
//
pub const export_names = [_][]const u8{ "createSocket", "Socket" };

//
// Shorthands for the record helpers node:net gives every socket module.
//
const field = net.field;
const set_field = net.set_field;
const field_number = net.field_number;
const set_field_number = net.set_field_number;
const make_record = net.make_record;
const make_closure = net.make_closure;
const held_of = net.held_of;
const is_function = net.is_function;
const call_method = net.call_method;
const call_value = net.call_value;
const property = net.property;
const set_property = net.set_property;
const text = node_shared.text_value;

//
// Returns the module state a function was made with, from its first slot.
//
fn state_of(call: *const NativeCall) Value {
    return net.state_of(call);
}

//
// Throws the TypeError reading a property of null or undefined throws, as node's
// JavaScript throws when it reads `name` from the handle of a closed socket.
//
fn throw_read_of(rt: *Runtime, holder: Value, name: []const u8) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Cannot read properties of ");
    if (holder == null_value) {
        errors.append_text(rt, &message, "null");
    } else {
        errors.append_text(rt, &message, "undefined");
    }
    errors.append_text(rt, &message, " (reading '");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, "')");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Returns the state record of a socket, node's this[kStateSymbol], throwing as reading
// a property of undefined throws when `socket` is not one of this module's sockets.
//
pub fn socket_state(rt: *Runtime, state: Value, socket: Value, reading: []const u8) Thrown!Value {
    if (value_module.is_object(socket)) {
        const states = try node_shared.state_get(rt, state, "states");
        const held = try node_shared.call_weak_map(rt, states, "get", &.{socket});
        if (value_module.is_object(held)) {
            return held;
        }
    }
    return throw_read_of(rt, undefined_value, reading);
}

//
// Returns the handle of a socket's state, throwing as reading `name` from null throws
// when the socket is closed and has none, as node's JavaScript reads a method from it.
//
pub fn handle_for(rt: *Runtime, socket_record: Value, name: []const u8) Thrown!Value {
    const handle = field(rt, socket_record, "handle");
    if (!value_module.is_object(handle)) {
        return throw_read_of(rt, handle, name);
    }
    return handle;
}

//
// Throws node's coded error `name` from node:internal/errors, constructed with
// `arguments`.
//
pub fn throw_coded(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, name);
    return node_shared.throw_node_error(rt, constructor, arguments);
}

//
// Makes node's coded error `name` without throwing it.
//
pub fn make_coded(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const constructor = try node_shared.state_get(rt, state, name);
    return node_shared.make_node_error(rt, constructor, arguments);
}

//
// Makes node's ErrnoException, new ErrnoException(err, syscall), through node:util's
// _errnoException.
//
pub fn errno_exception(rt: *Runtime, state: Value, code: i32, syscall: []const u8) Thrown!Value {
    const constructor = try node_shared.state_get(rt, state, "ErrnoException");
    return function.construct(rt, constructor, &.{
        value_module.from_number(@floatFromInt(code)),
        text(rt, syscall),
    }, constructor);
}

//
// Makes node's ExceptionWithHostPort, new ExceptionWithHostPort(err, syscall, address,
// port), through node:util's _exceptionWithHostPort.
//
pub fn exception_with_host_port(
    rt: *Runtime,
    state: Value,
    code: i32,
    syscall: []const u8,
    address: Value,
    port: Value,
) Thrown!Value {
    const constructor = try node_shared.state_get(rt, state, "ExceptionWithHostPort");
    return function.construct(rt, constructor, &.{
        value_module.from_number(@floatFromInt(code)),
        text(rt, syscall),
        address,
        port,
    }, constructor);
}

//
// Calls the validator `name` node:internal/errors gives with `arguments`, as dgram.js
// calls validateString, validateNumber, validateObject, validateFunction and
// validateAbortSignal.
//
pub fn validate(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!void {
    const validator = try node_shared.state_get(rt, state, name);
    _ = try call_value(rt, validator, undefined_value, arguments);
}

//
// Calls process.nextTick with `arguments`, as dgram.js defers its events and callbacks.
//
pub fn next_tick(rt: *Runtime, state: Value, arguments: []const Value) Thrown!void {
    const process = try node_shared.state_get(rt, state, "process");
    _ = try call_method(rt, process, "nextTick", arguments);
}

//
// Returns `value === (value | 0)`, node's isInt32.
//
pub fn is_int32(value: Value) bool {
    if (!value_module.is_number(value)) {
        return false;
    }
    const number = value_module.to_number_unchecked(value);
    if (std.math.isNan(number) or std.math.isInf(number)) {
        return false;
    }
    if (number != @trunc(number)) {
        return false;
    }
    return number >= -2147483648 and number <= 2147483647;
}

//
// Returns net.isIP(value): 4 or 6 for an IP address string and 0 for anything else.
//
pub fn is_ip(rt: *Runtime, value: Value) u32 {
    if (!value_module.is_string(value)) {
        return 0;
    }
    var bytes = net.text_bytes(rt, value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    return net_core.is_ip(bytes.items);
}

//
// node's validatePort(port, name, allowZero): a number or a non-blank numeric string
// from 0 to 65535, without 0 when allowZero is false, throwing ERR_SOCKET_BAD_PORT, and
// giving `port | 0`.
//
pub fn validate_port(rt: *Runtime, state: Value, port: Value, name: []const u8, allow_zero: bool) Thrown!f64 {
    var bad = false;
    if (!value_module.is_number(port) and !value_module.is_string(port)) {
        bad = true;
    } else {
        if (value_module.is_string(port)) {
            const string_class = try node_shared.read_global(rt, "String");
            const trim = try property(rt, try property(rt, string_class, "prototype"), "trim");
            const trimmed = try call_value(rt, trim, port, &.{});
            if (string.length_of(trimmed) == 0) {
                bad = true;
            }
        }
        if (!bad) {
            const number = try conversions.to_number(rt, port);
            const unsigned = try conversions.to_uint32(rt, value_module.from_number(number));
            if (number != @as(f64, @floatFromInt(unsigned))) {
                bad = true;
            } else if (number > 0xFFFF) {
                bad = true;
            } else if (number == 0 and !allow_zero) {
                bad = true;
            }
        }
    }
    if (bad) {
        var allow = false_value;
        if (allow_zero) {
            allow = true_value;
        }
        return throw_coded(rt, state, "ERR_SOCKET_BAD_PORT", &.{ text(rt, name), port, allow });
    }
    const truncated = try conversions.to_int32(rt, port);
    return @floatFromInt(truncated);
}

//
// node's validateUint32(value, name): a number that is an integer from 0 to 2^32 - 1,
// throwing ERR_INVALID_ARG_TYPE or ERR_OUT_OF_RANGE.
//
pub fn validate_uint32(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    if (!value_module.is_number(value)) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ text(rt, name), text(rt, "number"), value });
    }
    const number = value_module.to_number_unchecked(value);
    if (std.math.isNan(number) or std.math.isInf(number) or number != @trunc(number)) {
        return throw_coded(rt, state, "ERR_OUT_OF_RANGE", &.{ text(rt, name), text(rt, "an integer"), value });
    }
    if (number < 0 or number > 4294967295) {
        return throw_coded(rt, state, "ERR_OUT_OF_RANGE", &.{
            text(rt, name),
            text(rt, ">= 0 && <= 4294967295"),
            value,
        });
    }
}

//
// node's isArrayBufferView, through node:internal/util/types.
//
pub fn is_array_buffer_view(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    const check = try node_shared.state_get(rt, state, "isArrayBufferView");
    return try call_value(rt, check, undefined_value, &.{value}) == true_value;
}

//
// The list ERR_INVALID_ARG_TYPE names for a buffer argument of send.
//
pub fn buffer_types(rt: *Runtime) Thrown!Value {
    const list = node_shared.make_array(rt);
    for ([_][]const u8{ "Buffer", "TypedArray", "DataView", "string" }) |name| {
        _ = try node_shared.array_push(rt, list, text(rt, name));
    }
    return list;
}

//
// healthCheck(socket): throws ERR_SOCKET_DGRAM_NOT_RUNNING when the socket is closed.
//
pub fn health_check(rt: *Runtime, state: Value, socket_record: Value) Thrown!void {
    if (!value_module.is_object(field(rt, socket_record, "handle"))) {
        return throw_coded(rt, state, "ERR_SOCKET_DGRAM_NOT_RUNNING", &.{});
    }
}

//
// The handle's lookup, as newHandle binds lookup4 or lookup6 to it: calls the lookup
// function the socket was made with, or the default lookup, with the address or the
// family's loopback address when it is falsy, the family and the callback. The default
// lookup gives a literal IP of the family back on the next tick and asks dns.lookup for
// anything else, as internal/dgram.js's defaultLookup does.
//
pub fn handle_lookup(rt: *Runtime, state: Value, handle: Value, address: Value, callback: Value) Thrown!void {
    const family_number = field_number(rt, handle, "family");
    var host = address;
    if (!conversions.to_boolean(address)) {
        host = if (family_number == 4) text(rt, "127.0.0.1") else text(rt, "::1");
    }
    const family = value_module.from_number(family_number);
    const lookup = field(rt, handle, "lookup");
    if (lookup != undefined_value) {
        _ = try call_value(rt, lookup, undefined_value, &.{ host, family, callback });
        return;
    }
    if (@as(f64, @floatFromInt(is_ip(rt, host))) == family_number) {
        try next_tick(rt, state, &.{ callback, null_value, host, family });
        return;
    }
    const dns = try node_shared.state_get(rt, state, "dns");
    _ = try call_method(rt, dns, "lookup", &.{ host, family, callback });
}

//
// newHandle(type, lookup): makes the handle for a udp4 or udp6 socket, checking a lookup
// function first, and throws ERR_SOCKET_BAD_TYPE for any other type.
//
pub fn new_handle(rt: *Runtime, state: Value, socket_type: Value, lookup: Value) Thrown!Value {
    if (lookup != undefined_value) {
        try validate(rt, state, "validateFunction", &.{ lookup, text(rt, "lookup") });
    }
    var family: u32 = 0;
    if (value_module.is_string(socket_type)) {
        var bytes = net.text_bytes(rt, socket_type);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        if (std.mem.eql(u8, bytes.items, "udp4")) {
            family = 4;
        } else if (std.mem.eql(u8, bytes.items, "udp6")) {
            family = 6;
        }
    }
    if (family == 0) {
        return throw_coded(rt, state, "ERR_SOCKET_BAD_TYPE", &.{});
    }
    const net_state = try node_shared.state_get(rt, state, "netState");
    const handle = try udp_wrap.make_handle(rt, net_state, family);
    set_field(rt, handle, "lookup", lookup);
    return handle;
}

//
// function Socket(type, listener): makes a socket as node's constructor does: the
// EventEmitter is set up on it, the options are read and checked, the handle is made,
// the type and the message listener are set, the AbortSignal is watched, and the
// udp.socket channel is told.
//
pub fn socket_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var this = call.this;
    if (made != undefined_value) {
        this = made;
    }
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    _ = try call_value(rt, emitter, this, &.{});
    var socket_type = argument(call, 0);
    const listener = argument(call, 1);
    var lookup = undefined_value;
    var recv_buffer_size = undefined_value;
    var send_buffer_size = undefined_value;
    var receive_block_list = undefined_value;
    var send_block_list = undefined_value;
    var options = undefined_value;
    // typeof a function is 'function', not 'object', so node reads a function as a
    // type, not as options.
    if (value_module.is_object(socket_type) and !object.is_callable(socket_type)) {
        options = socket_type;
    }
    if (options != undefined_value) {
        socket_type = try property(rt, options, "type");
        lookup = try property(rt, options, "lookup");
        const recv_given = try property(rt, options, "recvBufferSize");
        if (conversions.to_boolean(recv_given)) {
            try validate_uint32(rt, state, recv_given, "options.recvBufferSize");
        }
        const send_given = try property(rt, options, "sendBufferSize");
        if (conversions.to_boolean(send_given)) {
            try validate_uint32(rt, state, send_given, "options.sendBufferSize");
        }
        recv_buffer_size = try property(rt, options, "recvBufferSize");
        send_buffer_size = try property(rt, options, "sendBufferSize");
        const block_list = try node_shared.state_get(rt, state, "BlockList");
        const receive_given = try property(rt, options, "receiveBlockList");
        if (conversions.to_boolean(receive_given)) {
            if (try call_method(rt, block_list, "isBlockList", &.{receive_given}) != true_value) {
                return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{
                    text(rt, "options.receiveBlockList"),
                    text(rt, "net.BlockList"),
                    receive_given,
                });
            }
            receive_block_list = receive_given;
        }
        const send_list_given = try property(rt, options, "sendBlockList");
        if (conversions.to_boolean(send_list_given)) {
            if (try call_method(rt, block_list, "isBlockList", &.{send_list_given}) != true_value) {
                return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{
                    text(rt, "options.sendBlockList"),
                    text(rt, "net.BlockList"),
                    send_list_given,
                });
            }
            send_block_list = send_list_given;
        }
    }
    const handle = try new_handle(rt, state, socket_type, lookup);
    set_field(rt, handle, "owner", this);
    try set_property(rt, this, "type", socket_type);
    if (is_function(listener)) {
        _ = try call_method(rt, this, "on", &.{ text(rt, "message"), listener });
    }
    const record = make_record(rt);
    set_field(rt, record, "handle", handle);
    net.set_field_bool(rt, record, "receiving", false);
    set_field_number(rt, record, "bindState", bind_state_unbound);
    set_field_number(rt, record, "connectState", connect_state_disconnected);
    set_field(rt, record, "queue", undefined_value);
    var reuse_addr = undefined_value;
    var reuse_port = undefined_value;
    var ipv6_only = undefined_value;
    if (options != undefined_value) {
        reuse_addr = try property(rt, options, "reuseAddr");
        reuse_port = try property(rt, options, "reusePort");
        ipv6_only = try property(rt, options, "ipv6Only");
    }
    set_field(rt, record, "reuseAddr", reuse_addr);
    set_field(rt, record, "reusePort", reuse_port);
    set_field(rt, record, "ipv6Only", ipv6_only);
    set_field(rt, record, "recvBufferSize", recv_buffer_size);
    set_field(rt, record, "sendBufferSize", send_buffer_size);
    set_field(rt, record, "receiveBlockList", receive_block_list);
    set_field(rt, record, "sendBlockList", send_block_list);
    const states = try node_shared.state_get(rt, state, "states");
    _ = try node_shared.call_weak_map(rt, states, "set", &.{ this, record });
    if (options != undefined_value) {
        const signal = try property(rt, options, "signal");
        if (signal != undefined_value) {
            try validate(rt, state, "validateAbortSignal", &.{ signal, text(rt, "options.signal") });
            const held = make_record(rt);
            set_field(rt, held, "socket", this);
            set_field(rt, held, "state", state);
            const on_aborted = make_closure(rt, on_aborted_body, "onAborted", 0, held);
            if (try property(rt, signal, "aborted") == true_value) {
                _ = try call_value(rt, on_aborted, undefined_value, &.{});
            } else {
                const add_abort_listener = try node_shared.state_get(rt, state, "addAbortListener");
                const disposable = try call_value(rt, add_abort_listener, undefined_value, &.{ signal, on_aborted });
                const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
                const dispose = try object.get_property(rt, disposable, dispose_key);
                _ = try call_method(rt, this, "once", &.{ text(rt, "close"), dispose });
            }
        }
    }
    const channel = try node_shared.state_get(rt, state, "udpSocketChannel");
    if (conversions.to_boolean(try property(rt, channel, "hasSubscribers"))) {
        const message = object.create_plain_object(rt);
        try set_property(rt, message, "socket", this);
        _ = try call_method(rt, channel, "publish", &.{message});
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// The onAborted arrow function of the constructor: closes the socket when it still has
// a handle.
//
pub fn on_aborted_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = held_of(call);
    const socket = field(rt, held, "socket");
    const state = field(rt, held, "state");
    const record = try socket_state(rt, state, socket, "handle");
    if (value_module.is_object(field(rt, record, "handle"))) {
        _ = try call_method(rt, socket, "close", &.{});
    }
    return undefined_value;
}

//
// createSocket(type, listener): new Socket(type, listener).
//
pub fn create_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const constructor = try node_shared.state_get(rt, state, "Socket");
    return function.construct(rt, constructor, &.{ argument(call, 0), argument(call, 1) }, constructor);
}

//
// bufferSize(self, size, buffer): checks the size is a 32-bit unsigned integer, then
// reads or sets the buffer size through the handle, throwing ERR_SOCKET_BUFFER_SIZE with
// the context node collects when the handle fails.
//
pub fn buffer_size(rt: *Runtime, state: Value, socket: Value, size: Value, receive: bool) Thrown!Value {
    const unsigned = try conversions.to_uint32(rt, size);
    if (!value_module.is_number(size) or @as(f64, @floatFromInt(unsigned)) != value_module.to_number_unchecked(size)) {
        return throw_coded(rt, state, "ERR_SOCKET_BAD_BUFFER_SIZE", &.{});
    }
    const record = try socket_state(rt, state, socket, "handle");
    const handle = try handle_for(rt, record, "bufferSize");
    const result = udp_wrap.buffer_size(rt, handle, unsigned, receive);
    if (result.code != 0) {
        var syscall: []const u8 = "uv_send_buffer_size";
        if (receive) {
            syscall = "uv_recv_buffer_size";
        }
        return runtime_state.throw_value(rt, try make_buffer_size_error(rt, result.code, syscall));
    }
    return value_module.from_number(@floatFromInt(result.size));
}

//
// Makes node's ERR_SOCKET_BUFFER_SIZE, a SystemError over the context
// CollectUVExceptionInfo fills: an Error named SystemError whose message names the
// libuv call and its error, with code ERR_SOCKET_BUFFER_SIZE, the context as its info
// and errno and syscall accessors reading the context, as node's SystemError makes it.
// The context is a plain object of errno, code, message and syscall, as node's ctx is.
//
pub fn make_buffer_size_error(rt: *Runtime, code: i32, syscall: []const u8) Thrown!Value {
    var name: []const u8 = "UNKNOWN";
    var description: []const u8 = "unknown error";
    if (node_uv_errors.find_by_code(code, rt.platform.os)) |entry| {
        name = entry.name;
        description = entry.message;
    }
    const context = object.create_plain_object(rt);
    try set_property(rt, context, "errno", value_module.from_number(@floatFromInt(code)));
    try set_property(rt, context, "code", text(rt, name));
    try set_property(rt, context, "message", text(rt, description));
    try set_property(rt, context, "syscall", text(rt, syscall));
    var buffer: [256]u8 = undefined;
    const message = std.fmt.bufPrint(
        &buffer,
        "Could not get or set buffer size: {s} returned {s} ({s})",
        .{ syscall, name, description },
    ) catch unreachable;
    const error_constructor = try node_shared.read_global(rt, "Error");
    const made = try function.construct(rt, error_constructor, &.{}, error_constructor);
    node_shared.define_data(rt, made, "code", text(rt, "ERR_SOCKET_BUFFER_SIZE"), attribute.default_data);
    const name_attributes = attribute.writable | attribute.configurable;
    node_shared.define_data(rt, made, "name", text(rt, "SystemError"), name_attributes);
    node_shared.define_data(rt, made, "message", text(rt, message), name_attributes);
    node_shared.define_data(rt, made, "info", context, attribute.enumerable | attribute.configurable);
    node_os.define_info_accessor(
        rt,
        made,
        "errno",
        node_os.system_error_errno_getter,
        node_os.system_error_errno_setter,
    );
    node_os.define_info_accessor(
        rt,
        made,
        "syscall",
        node_os.system_error_syscall_getter,
        node_os.system_error_syscall_setter,
    );
    return made;
}

//
// startReceiving(socket): hands the handle its message and error callbacks, starts it
// reading, marks the socket bound and sets the buffer sizes the options asked for.
//
pub fn start_receiving(rt: *Runtime, state: Value, socket: Value) Thrown!void {
    const record = try socket_state(rt, state, socket, "handle");
    const handle = try handle_for(rt, record, "onmessage");
    set_field(rt, handle, "onmessage", try node_shared.state_get(rt, state, "onMessage"));
    set_field(rt, handle, "onerror", try node_shared.state_get(rt, state, "onError"));
    _ = try udp_wrap.recv_start(rt, handle);
    net.set_field_bool(rt, record, "receiving", true);
    set_field_number(rt, record, "bindState", bind_state_bound);
    const recv_size = field(rt, record, "recvBufferSize");
    if (conversions.to_boolean(recv_size)) {
        _ = try buffer_size(rt, state, socket, recv_size, true);
    }
    const send_size = field(rt, record, "sendBufferSize");
    if (conversions.to_boolean(send_size)) {
        _ = try buffer_size(rt, state, socket, send_size, false);
    }
}

//
// startListening(socket): startReceiving, then the 'listening' event.
//
pub fn start_listening(rt: *Runtime, state: Value, socket: Value) Thrown!void {
    try start_receiving(rt, state, socket);
    _ = try net.emit(rt, socket, "listening", &.{});
}

//
// emitListeningNT(socket) and emitConnectNT(socket): emit the event on the next tick
// unless the socket was closed in between.
//
pub fn emit_listening_nt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const socket = argument(call, 0);
    const record = try socket_state(rt, state, socket, "handle");
    if (value_module.is_object(field(rt, record, "handle"))) {
        _ = try net.emit(rt, socket, "listening", &.{});
    }
    return undefined_value;
}

pub fn emit_connect_nt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const socket = argument(call, 0);
    const record = try socket_state(rt, state, socket, "handle");
    if (value_module.is_object(field(rt, record, "handle"))) {
        _ = try net.emit(rt, socket, "connect", &.{});
    }
    return undefined_value;
}

//
// The removeListeners function bind adds for its callback: takes itself and
// onListening off the socket it is called on.
//
pub fn bind_remove_listeners_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = held_of(call);
    const state = field(rt, held, "state");
    const error_monitor = try node_shared.state_get(rt, state, "errorMonitor");
    _ = try call_method(rt, call.this, "removeListener", &.{ error_monitor, field(rt, held, "removeListeners") });
    _ = try call_method(rt, call.this, "removeListener", &.{ text(rt, "listening"), field(rt, held, "onListening") });
    return undefined_value;
}

//
// The onListening function bind adds for its callback: removes both listeners, then
// calls the callback on the socket.
//
pub fn bind_on_listening_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = held_of(call);
    _ = try call_value(rt, field(rt, held, "removeListeners"), call.this, &.{});
    _ = try call_value(rt, field(rt, held, "cb"), call.this, &.{});
    return undefined_value;
}

//
// Socket.prototype.bind(port_, address_ /* , callback */): binds the socket after its
// address is looked up, emitting 'listening', or 'error' when the lookup or the bind
// fails. The callback is the last argument when it is a function.
//
pub fn bind_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const this = call.this;
    var port = argument(call, 0);
    const address_given = argument(call, 1);
    const record = try socket_state(rt, state, this, "handle");
    try health_check(rt, state, record);
    if (field_number(rt, record, "bindState") != bind_state_unbound) {
        return throw_coded(rt, state, "ERR_SOCKET_ALREADY_BOUND", &.{});
    }
    set_field_number(rt, record, "bindState", bind_state_binding);
    var cb = false_value;
    if (call.arguments.len > 0) {
        cb = call.arguments[call.arguments.len - 1];
    }
    if (is_function(cb)) {
        const held = make_record(rt);
        set_field(rt, held, "state", state);
        set_field(rt, held, "cb", cb);
        const remove_listeners = make_closure(rt, bind_remove_listeners_body, "removeListeners", 0, held);
        const on_listening = make_closure(rt, bind_on_listening_body, "onListening", 0, held);
        set_field(rt, held, "removeListeners", remove_listeners);
        set_field(rt, held, "onListening", on_listening);
        const error_monitor = try node_shared.state_get(rt, state, "errorMonitor");
        _ = try call_method(rt, this, "on", &.{ error_monitor, remove_listeners });
        _ = try call_method(rt, this, "on", &.{ text(rt, "listening"), on_listening });
    }
    // A handle object the cluster primary gives, recognized by its recvStart function,
    // replaces the socket's handle in node; jsn's node:cluster shares no handles, so such an
    // object is read as an options object below.
    if (port != null_value and value_module.is_object(port)) {
        _ = try property(rt, port, "recvStart");
        const fd = try property(rt, port, "fd");
        if (is_int32(fd) and value_module.to_number_unchecked(fd) > 0) {
            // node asks guessHandleType for the descriptor's type and binds to it when
            // it is a UDP socket; jsn's runtime has no guessHandleType yet, so every
            // descriptor is UNKNOWN, as node names one it cannot use.
            _ = try property(rt, port, "exclusive");
            return throw_coded(rt, state, "ERR_INVALID_FD_TYPE", &.{text(rt, "UNKNOWN")});
        }
    }
    var address = undefined_value;
    var exclusive = false;
    if (port != null_value and value_module.is_object(port)) {
        const given = try property(rt, port, "address");
        address = given;
        if (!conversions.to_boolean(given)) {
            address = text(rt, "");
        }
        exclusive = conversions.to_boolean(try property(rt, port, "exclusive"));
        port = try property(rt, port, "port");
    } else {
        address = address_given;
        if (is_function(address_given)) {
            address = text(rt, "");
        }
    }
    if (!conversions.to_boolean(address)) {
        const socket_type = try property(rt, this, "type");
        address = text(rt, "::");
        if (value_module.is_string(socket_type)) {
            var bytes = net.text_bytes(rt, socket_type);
            defer bytes.deinit(runtime_state.system_allocator(rt));
            if (std.mem.eql(u8, bytes.items, "udp4")) {
                address = text(rt, "0.0.0.0");
            }
        }
    }
    const held = make_record(rt);
    set_field(rt, held, "state", state);
    set_field(rt, held, "socket", this);
    set_field(rt, held, "port", port);
    net.set_field_bool(rt, held, "exclusive", exclusive);
    const callback = make_closure(rt, bind_lookup_done_body, "", 2, held);
    try handle_lookup(rt, state, field(rt, record, "handle"), address, callback);
    return this;
}

//
// The arrow function bind gives the lookup: binds to the address it found with the
// reuse and IPv6-only flags the options asked for, or emits the lookup's or the bind's
// error, unless the socket was closed in the meantime.
//
pub fn bind_lookup_done_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = held_of(call);
    const state = field(rt, held, "state");
    const socket = field(rt, held, "socket");
    const port = field(rt, held, "port");
    const record = try socket_state(rt, state, socket, "handle");
    if (!value_module.is_object(field(rt, record, "handle"))) {
        return undefined_value;
    }
    const lookup_error = argument(call, 0);
    const ip = argument(call, 1);
    if (conversions.to_boolean(lookup_error)) {
        set_field_number(rt, record, "bindState", bind_state_unbound);
        _ = try net.emit(rt, socket, "error", &.{lookup_error});
        return undefined_value;
    }
    // jsn's node:cluster shares no handles, so the socket binds itself in a worker too, as a
    // socket in node's primary process does.
    const flags = bind_flags(rt, record);
    var bind_port = port;
    if (!conversions.to_boolean(port)) {
        bind_port = value_module.from_number(0);
    }
    const handle = field(rt, record, "handle");
    const code = try udp_wrap.bind(rt, handle, ip, bind_port, value_module.from_number(@floatFromInt(flags)));
    if (code != 0) {
        const made = try exception_with_host_port(rt, state, code, "bind", ip, port);
        set_field_number(rt, record, "bindState", bind_state_unbound);
        _ = try net.emit(rt, socket, "error", &.{made});
        return undefined_value;
    }
    try start_listening(rt, state, socket);
    return undefined_value;
}

//
// The bind flags a socket's options ask for: UV_UDP_REUSEADDR for reuseAddr,
// UV_UDP_IPV6ONLY for ipv6Only and UV_UDP_REUSEPORT for reusePort.
//
pub fn bind_flags(rt: *Runtime, record: Value) u32 {
    var flags: u32 = 0;
    if (conversions.to_boolean(field(rt, record, "reuseAddr"))) {
        flags |= uv_udp_reuseaddr;
    }
    if (conversions.to_boolean(field(rt, record, "ipv6Only"))) {
        flags |= uv_udp_ipv6only;
    }
    if (conversions.to_boolean(field(rt, record, "reusePort"))) {
        flags |= uv_udp_reuseport;
    }
    return flags;
}

//
// Socket.prototype.bindSync(options = kEmptyObject): binds at once to a numeric IP
// address, throwing the bind's error, emits 'listening' on the next tick and gives the
// address bound.
//
pub fn bind_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const this = call.this;
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = try node_shared.state_get(rt, state, "kEmptyObject");
    }
    const record = try socket_state(rt, state, this, "handle");
    try health_check(rt, state, record);
    try validate(rt, state, "validateObject", &.{ options, text(rt, "options") });
    if (field_number(rt, record, "bindState") != bind_state_unbound) {
        return throw_coded(rt, state, "ERR_SOCKET_ALREADY_BOUND", &.{});
    }
    var port_given = try property(rt, options, "port");
    if (port_given == undefined_value or port_given == null_value) {
        port_given = value_module.from_number(0);
    }
    const port = try validate_port(rt, state, port_given, "options.port", true);
    var address = try property(rt, options, "address");
    if (!conversions.to_boolean(address)) {
        const socket_type = try property(rt, this, "type");
        address = text(rt, "::");
        if (value_module.is_string(socket_type)) {
            var bytes = net.text_bytes(rt, socket_type);
            defer bytes.deinit(runtime_state.system_allocator(rt));
            if (std.mem.eql(u8, bytes.items, "udp4")) {
                address = text(rt, "0.0.0.0");
            }
        }
    } else {
        try validate(rt, state, "validateString", &.{ address, text(rt, "options.address") });
        if (is_ip(rt, address) == 0) {
            return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{
                text(rt, "options.address"),
                address,
                text(rt, "must be a numeric IP address; bindSync does not perform DNS resolution"),
            });
        }
    }
    set_field_number(rt, record, "bindState", bind_state_binding);
    const flags = bind_flags(rt, record);
    const port_value = value_module.from_number(port);
    const handle = field(rt, record, "handle");
    const code = try udp_wrap.bind(rt, handle, address, port_value, value_module.from_number(@floatFromInt(flags)));
    if (code != 0) {
        set_field_number(rt, record, "bindState", bind_state_unbound);
        return runtime_state.throw_value(rt, try exception_with_host_port(rt, state, code, "bind", address, port_value));
    }
    try start_receiving(rt, state, this);
    try next_tick(rt, state, &.{ try node_shared.state_get(rt, state, "emitListeningNT"), this });
    return call_method(rt, this, "address", &.{});
}

//
// Socket.prototype.connect(port, address, callback): connects the socket to the address
// once it is looked up, binding it first when it is unbound and queuing the connect
// until the bind finishes.
//
pub fn connect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const this = call.this;
    const port = try validate_port(rt, state, argument(call, 0), "Port", false);
    var address = argument(call, 1);
    var callback = argument(call, 2);
    if (is_function(address)) {
        callback = address;
        address = text(rt, "");
    } else if (address == undefined_value) {
        address = text(rt, "");
    }
    try validate(rt, state, "validateString", &.{ address, text(rt, "address") });
    const record = try socket_state(rt, state, this, "connectState");
    if (field_number(rt, record, "connectState") != connect_state_disconnected) {
        return throw_coded(rt, state, "ERR_SOCKET_DGRAM_IS_CONNECTED", &.{});
    }
    set_field_number(rt, record, "connectState", connect_state_connecting);
    if (field_number(rt, record, "bindState") == bind_state_unbound) {
        try bind_any(rt, this);
    }
    const port_value = value_module.from_number(port);
    if (field_number(rt, record, "bindState") != bind_state_bound) {
        const connect_function = try node_shared.state_get(rt, state, "_connect");
        const bound = try call_method(rt, connect_function, "bind", &.{ this, port_value, address, callback });
        try enqueue(rt, state, this, bound);
        return undefined_value;
    }
    try connect_now(rt, state, this, port_value, address, callback);
    return undefined_value;
}

//
// this.bind({ port: 0, exclusive: true }, null), as connect and send bind an unbound
// socket.
//
pub fn bind_any(rt: *Runtime, socket: Value) Thrown!void {
    const options = object.create_plain_object(rt);
    try set_property(rt, options, "port", value_module.from_number(0));
    try set_property(rt, options, "exclusive", true_value);
    _ = try call_method(rt, socket, "bind", &.{ options, null_value });
}

//
// _connect(port, address, callback) as a function the queue calls with the socket as
// `this`.
//
pub fn connect_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    try connect_now(rt, state, call.this, argument(call, 0), argument(call, 1), argument(call, 2));
    return undefined_value;
}

//
// _connect(port, address, callback): adds the callback as a 'connect' listener and
// looks the address up for doConnect.
//
pub fn connect_now(rt: *Runtime, state: Value, socket: Value, port: Value, address: Value, callback: Value) Thrown!void {
    const record = try socket_state(rt, state, socket, "handle");
    if (conversions.to_boolean(callback)) {
        _ = try call_method(rt, socket, "once", &.{ text(rt, "connect"), callback });
    }
    const held = make_record(rt);
    set_field(rt, held, "state", state);
    set_field(rt, held, "socket", socket);
    set_field(rt, held, "port", port);
    set_field(rt, held, "address", address);
    set_field(rt, held, "callback", callback);
    const after_dns = make_closure(rt, connect_after_dns_body, "afterDns", 2, held);
    const handle = try handle_for(rt, record, "lookup");
    try handle_lookup(rt, state, handle, address, after_dns);
}

//
// The afterDns arrow function of _connect, running doConnect: connects to the address
// found unless the socket was closed, a send BlockList blocks it or the lookup failed,
// and reports the error to the callback or as 'error', or emits 'connect', on the next
// tick.
//
pub fn connect_after_dns_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = held_of(call);
    const state = field(rt, held, "state");
    const socket = field(rt, held, "socket");
    const port = field(rt, held, "port");
    const address = field(rt, held, "address");
    const callback = field(rt, held, "callback");
    var ex = argument(call, 0);
    const ip = argument(call, 1);
    const record = try socket_state(rt, state, socket, "handle");
    const handle = field(rt, record, "handle");
    if (!value_module.is_object(handle)) {
        return undefined_value;
    }
    if (!conversions.to_boolean(ex) and try blocked_by(rt, state, field(rt, record, "sendBlockList"), ip)) {
        ex = try make_coded(rt, state, "ERR_IP_BLOCKED", &.{ip});
    }
    if (!conversions.to_boolean(ex)) {
        const code = try udp_wrap.connect(rt, handle, ip, port);
        if (code != 0) {
            ex = try exception_with_host_port(rt, state, code, "connect", address, port);
        }
    }
    if (conversions.to_boolean(ex)) {
        set_field_number(rt, record, "connectState", connect_state_disconnected);
        const tick_held = make_record(rt);
        set_field(rt, tick_held, "socket", socket);
        set_field(rt, tick_held, "ex", ex);
        set_field(rt, tick_held, "callback", callback);
        const report = make_closure(rt, connect_error_tick_body, "", 0, tick_held);
        try next_tick(rt, state, &.{report});
        return undefined_value;
    }
    set_field_number(rt, record, "connectState", connect_state_connected);
    const emit_held = make_record(rt);
    set_field(rt, emit_held, "socket", socket);
    const emit_connect = make_closure(rt, emit_connect_tick_body, "", 0, emit_held);
    try next_tick(rt, state, &.{emit_connect});
    return undefined_value;
}

//
// The arrow function doConnect defers for a failed connect: hands the error to the
// callback, taking it off the 'connect' listeners first, or emits it as 'error'.
//
pub fn connect_error_tick_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = held_of(call);
    const socket = field(rt, held, "socket");
    const ex = field(rt, held, "ex");
    const callback = field(rt, held, "callback");
    if (conversions.to_boolean(callback)) {
        _ = try call_method(rt, socket, "removeListener", &.{ text(rt, "connect"), callback });
        _ = try call_value(rt, callback, undefined_value, &.{ex});
    } else {
        _ = try net.emit(rt, socket, "error", &.{ex});
    }
    return undefined_value;
}

//
// The arrow function doConnect defers for a connect that worked: emits 'connect'.
//
pub fn emit_connect_tick_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = held_of(call);
    _ = try net.emit(rt, field(rt, held, "socket"), "connect", &.{});
    return undefined_value;
}

//
// Returns whether a send or receive BlockList blocks `ip`, as
// state.sendBlockList?.check(ip, `ipv${isIP(ip)}`) reads it: false with no list.
//
pub fn blocked_by(rt: *Runtime, state: Value, block_list: Value, ip: Value) Thrown!bool {
    _ = state;
    if (block_list == undefined_value or block_list == null_value) {
        return false;
    }
    var family: [8]u8 = undefined;
    const family_text = std.fmt.bufPrint(&family, "ipv{d}", .{is_ip(rt, ip)}) catch unreachable;
    const result = try call_method(rt, block_list, "check", &.{ ip, text(rt, family_text) });
    return conversions.to_boolean(result);
}

//
// Socket.prototype.connectSync(port, address): connects at once to a numeric IP
// address, binding with bindSync first when the socket is unbound, and emits 'connect'
// on the next tick.
//
pub fn connect_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const this = call.this;
    const record = try socket_state(rt, state, this, "handle");
    try health_check(rt, state, record);
    const port = try validate_port(rt, state, argument(call, 0), "Port", false);
    if (field_number(rt, record, "connectState") != connect_state_disconnected) {
        return throw_coded(rt, state, "ERR_SOCKET_DGRAM_IS_CONNECTED", &.{});
    }
    var address = argument(call, 1);
    const is_empty = value_module.is_string(address) and string.length_of(address) == 0;
    if (address == undefined_value or address == null_value or is_empty) {
        const socket_type = try property(rt, this, "type");
        address = text(rt, "::1");
        if (value_module.is_string(socket_type)) {
            var bytes = net.text_bytes(rt, socket_type);
            defer bytes.deinit(runtime_state.system_allocator(rt));
            if (std.mem.eql(u8, bytes.items, "udp4")) {
                address = text(rt, "127.0.0.1");
            }
        }
    } else {
        try validate(rt, state, "validateString", &.{ address, text(rt, "address") });
        if (is_ip(rt, address) == 0) {
            return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{
                text(rt, "address"),
                address,
                text(rt, "must be a numeric IP address; connectSync does not perform DNS resolution"),
            });
        }
    }
    const bind_state = field_number(rt, record, "bindState");
    if (bind_state == bind_state_unbound) {
        _ = try call_method(rt, this, "bindSync", &.{});
    } else if (bind_state != bind_state_bound) {
        return throw_coded(rt, state, "ERR_SOCKET_ALREADY_BOUND", &.{});
    }
    set_field_number(rt, record, "connectState", connect_state_connecting);
    if (try blocked_by(rt, state, field(rt, record, "sendBlockList"), address)) {
        set_field_number(rt, record, "connectState", connect_state_disconnected);
        return throw_coded(rt, state, "ERR_IP_BLOCKED", &.{address});
    }
    const port_value = value_module.from_number(port);
    const handle = try handle_for(rt, record, "connect");
    const code = try udp_wrap.connect(rt, handle, address, port_value);
    if (code != 0) {
        set_field_number(rt, record, "connectState", connect_state_disconnected);
        return runtime_state.throw_value(rt, try exception_with_host_port(rt, state, code, "connect", address, port_value));
    }
    set_field_number(rt, record, "connectState", connect_state_connected);
    try next_tick(rt, state, &.{ try node_shared.state_get(rt, state, "emitConnectNT"), this });
    return undefined_value;
}

//
// Socket.prototype.disconnect(): takes the default destination off a connected socket,
// throwing ERR_SOCKET_DGRAM_NOT_CONNECTED when it is not connected.
//
pub fn disconnect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "connectState");
    if (field_number(rt, record, "connectState") != connect_state_connected) {
        return throw_coded(rt, state, "ERR_SOCKET_DGRAM_NOT_CONNECTED", &.{});
    }
    const handle = try handle_for(rt, record, "disconnect");
    const code = udp_wrap.disconnect(rt, handle);
    if (code != 0) {
        return runtime_state.throw_value(rt, try errno_exception(rt, state, code, "connect"));
    }
    set_field_number(rt, record, "connectState", connect_state_disconnected);
    return undefined_value;
}

//
// sliceBuffer(buffer, offset, length): a Buffer over `length` bytes of `buffer` from
// `offset`, a string read as UTF-8 first, throwing ERR_INVALID_ARG_TYPE for anything
// that is not a view and ERR_BUFFER_OUT_OF_BOUNDS for a range past its end.
//
pub fn slice_buffer(rt: *Runtime, state: Value, buffer_given: Value, offset_given: Value, length_given: Value) Thrown!Value {
    var buffer = buffer_given;
    const buffer_class = try node_shared.state_get(rt, state, "Buffer");
    if (value_module.is_string(buffer)) {
        buffer = try call_method(rt, buffer_class, "from", &.{buffer});
    } else if (!try is_array_buffer_view(rt, state, buffer)) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "buffer"), try buffer_types(rt), buffer });
    }
    const offset = try conversions.to_uint32(rt, offset_given);
    const length = try conversions.to_uint32(rt, length_given);
    const byte_length = try conversions.to_number(rt, try property(rt, buffer, "byteLength"));
    if (@as(f64, @floatFromInt(offset)) > byte_length) {
        return throw_coded(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", &.{text(rt, "offset")});
    }
    if (@as(f64, @floatFromInt(offset)) + @as(f64, @floatFromInt(length)) > byte_length) {
        return throw_coded(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", &.{text(rt, "length")});
    }
    const byte_offset = try conversions.to_number(rt, try property(rt, buffer, "byteOffset"));
    return call_method(rt, buffer_class, "from", &.{
        try property(rt, buffer, "buffer"),
        value_module.from_number(byte_offset + @as(f64, @floatFromInt(offset))),
        value_module.from_number(@floatFromInt(length)),
    });
}

//
// fixBufferList(list): a new array of Buffers for the strings, Buffers and views in
// `list`, or null when one of them is none of those.
//
pub fn fix_buffer_list(rt: *Runtime, state: Value, list: Value) Thrown!Value {
    const buffer_class = try node_shared.state_get(rt, state, "Buffer");
    const length = try node_shared.array_length(rt, list);
    const made = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < length) {
        const buf = try node_shared.array_at(rt, list, index);
        index += 1;
        if (value_module.is_string(buf)) {
            _ = try node_shared.array_push(rt, made, try call_method(rt, buffer_class, "from", &.{buf}));
        } else if (try call_method(rt, buffer_class, "isBuffer", &.{buf}) == true_value) {
            _ = try node_shared.array_push(rt, made, buf);
        } else if (!try is_array_buffer_view(rt, state, buf)) {
            return null_value;
        } else {
            _ = try node_shared.array_push(rt, made, try call_method(rt, buffer_class, "from", &.{
                try property(rt, buf, "buffer"),
                try property(rt, buf, "byteOffset"),
                try property(rt, buf, "byteLength"),
            }));
        }
    }
    return made;
}

//
// enqueue(self, toEnqueue): adds a bound call to the socket's queue, making the queue
// and the listeners that flush or drop it after the bind the first time.
//
pub fn enqueue(rt: *Runtime, state: Value, socket: Value, entry: Value) Thrown!void {
    const record = try socket_state(rt, state, socket, "queue");
    if (field(rt, record, "queue") == undefined_value) {
        set_field(rt, record, "queue", node_shared.make_array(rt));
        const error_monitor = try node_shared.state_get(rt, state, "errorMonitor");
        _ = try call_method(rt, socket, "once", &.{ error_monitor, try node_shared.state_get(rt, state, "onListenError") });
        _ = try call_method(rt, socket, "once", &.{ text(rt, "listening"), try node_shared.state_get(rt, state, "onListenSuccess") });
    }
    _ = try node_shared.array_push(rt, field(rt, record, "queue"), entry);
}

//
// onListenSuccess(): drops the error listener and flushes the queue, calling each
// queued call in order.
//
pub fn on_listen_success_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const error_monitor = try node_shared.state_get(rt, state, "errorMonitor");
    _ = try call_method(rt, call.this, "removeListener", &.{ error_monitor, try node_shared.state_get(rt, state, "onListenError") });
    const record = try socket_state(rt, state, call.this, "queue");
    const queue = field(rt, record, "queue");
    set_field(rt, record, "queue", undefined_value);
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    const make_iterator = try object.get_property(rt, queue, iterator_key);
    const iterator = try call_value(rt, make_iterator, queue, &.{});
    while (true) {
        const step = try call_method(rt, iterator, "next", &.{});
        if (conversions.to_boolean(try property(rt, step, "done"))) {
            break;
        }
        const entry = try property(rt, step, "value");
        _ = try call_value(rt, entry, undefined_value, &.{});
    }
    return undefined_value;
}

//
// onListenError(err): drops the listening listener and the queue.
//
pub fn on_listen_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    _ = try call_method(rt, call.this, "removeListener", &.{ text(rt, "listening"), try node_shared.state_get(rt, state, "onListenSuccess") });
    const record = try socket_state(rt, state, call.this, "queue");
    set_field(rt, record, "queue", undefined_value);
    return undefined_value;
}

//
// Socket.prototype.send(buffer, offset, length, port, address, callback): sends a
// datagram in any of node's argument forms, binding an unbound socket first and queuing
// the send until the bind finishes, then looking the address up for doSend.
//
pub fn send_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const this = call.this;
    var buffer = argument(call, 0);
    const offset = argument(call, 1);
    const length = argument(call, 2);
    var port = argument(call, 3);
    var address = argument(call, 4);
    var callback = argument(call, 5);
    const record = try socket_state(rt, state, this, "connectState");
    const connected = field_number(rt, record, "connectState") == connect_state_connected;
    if (!connected) {
        if (conversions.to_boolean(address) or (conversions.to_boolean(port) and !is_function(port))) {
            buffer = try slice_buffer(rt, state, buffer, offset, length);
        } else {
            callback = port;
            port = offset;
            address = length;
        }
    } else {
        if (value_module.is_number(length)) {
            buffer = try slice_buffer(rt, state, buffer, offset, length);
            if (is_function(port)) {
                callback = port;
                port = null_value;
            }
        } else {
            callback = offset;
        }
        if (conversions.to_boolean(port) or conversions.to_boolean(address)) {
            return throw_coded(rt, state, "ERR_SOCKET_DGRAM_IS_CONNECTED", &.{});
        }
    }
    var list = undefined_value;
    if (!object.is_array(buffer)) {
        if (value_module.is_string(buffer)) {
            list = node_shared.make_array(rt);
            const buffer_class = try node_shared.state_get(rt, state, "Buffer");
            _ = try node_shared.array_push(rt, list, try call_method(rt, buffer_class, "from", &.{buffer}));
        } else if (!try is_array_buffer_view(rt, state, buffer)) {
            return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "buffer"), try buffer_types(rt), buffer });
        } else {
            list = node_shared.make_array(rt);
            _ = try node_shared.array_push(rt, list, buffer);
        }
    } else {
        list = try fix_buffer_list(rt, state, buffer);
        if (list == null_value) {
            return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{
                text(rt, "buffer list arguments"),
                try buffer_types(rt),
                buffer,
            });
        }
    }
    if (!connected) {
        port = value_module.from_number(try validate_port(rt, state, port, "Port", false));
    }
    if (!is_function(callback)) {
        callback = undefined_value;
    }
    if (is_function(address)) {
        callback = address;
        address = undefined_value;
    } else if (address != undefined_value and address != null_value) {
        try validate(rt, state, "validateString", &.{ address, text(rt, "address") });
    }
    try health_check(rt, state, record);
    if (field_number(rt, record, "bindState") == bind_state_unbound) {
        try bind_any(rt, this);
    }
    if (try node_shared.array_length(rt, list) == 0) {
        const fast_buffer = try node_shared.state_get(rt, state, "FastBuffer");
        _ = try node_shared.array_push(rt, list, try function.construct(rt, fast_buffer, &.{}, fast_buffer));
    }
    if (field_number(rt, record, "bindState") != bind_state_bound) {
        const send_function = try property(rt, this, "send");
        const bound = try call_method(rt, send_function, "bind", &.{ this, list, port, address, callback });
        try enqueue(rt, state, this, bound);
        return undefined_value;
    }
    const held = make_record(rt);
    set_field(rt, held, "state", state);
    set_field(rt, held, "socket", this);
    set_field(rt, held, "list", list);
    set_field(rt, held, "address", address);
    set_field(rt, held, "port", port);
    set_field(rt, held, "callback", callback);
    const after_dns = make_closure(rt, send_after_dns_body, "afterDns", 2, held);
    if (!connected) {
        const handle = try handle_for(rt, record, "lookup");
        try handle_lookup(rt, state, handle, address, after_dns);
    } else {
        _ = try call_value(rt, after_dns, undefined_value, &.{ null_value, null_value });
    }
    return undefined_value;
}

//
// The afterDns arrow function of send, running doSend: reports a failed lookup, drops
// the send when the socket was closed, refuses an address the send BlockList blocks,
// and otherwise sends through the handle, calling the callback on the next tick with
// the bytes sent when the send finished at once or with the error when it failed.
//
pub fn send_after_dns_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = held_of(call);
    const state = field(rt, held, "state");
    const socket = field(rt, held, "socket");
    const list = field(rt, held, "list");
    const address = field(rt, held, "address");
    const port = field(rt, held, "port");
    const callback = field(rt, held, "callback");
    const ex = argument(call, 0);
    const ip = argument(call, 1);
    const record = try socket_state(rt, state, socket, "handle");
    if (conversions.to_boolean(ex)) {
        if (is_function(callback)) {
            try next_tick(rt, state, &.{ callback, ex });
            return undefined_value;
        }
        const tick_held = make_record(rt);
        set_field(rt, tick_held, "socket", socket);
        set_field(rt, tick_held, "ex", ex);
        set_field(rt, tick_held, "callback", undefined_value);
        const report = make_closure(rt, connect_error_tick_body, "", 0, tick_held);
        try next_tick(rt, state, &.{report});
        return undefined_value;
    }
    const handle = field(rt, record, "handle");
    if (!value_module.is_object(handle)) {
        return undefined_value;
    }
    if (conversions.to_boolean(ip) and try blocked_by(rt, state, field(rt, record, "sendBlockList"), ip)) {
        if (conversions.to_boolean(callback)) {
            try next_tick(rt, state, &.{ callback, try make_coded(rt, state, "ERR_IP_BLOCKED", &.{ip}) });
        }
        return undefined_value;
    }
    // new SendWrap(): the request object the handle's send keeps and completes, a plain
    // object here, with the list, address and port, and the callback and afterSend as its
    // oncomplete when there is a callback.
    const request = object.create_plain_object(rt);
    try set_property(rt, request, "list", list);
    try set_property(rt, request, "address", address);
    try set_property(rt, request, "port", port);
    if (conversions.to_boolean(callback)) {
        try set_property(rt, request, "callback", callback);
        try set_property(rt, request, "oncomplete", try node_shared.state_get(rt, state, "afterSend"));
    }
    const has_callback = conversions.to_boolean(callback);
    var result: i64 = 0;
    if (conversions.to_boolean(port)) {
        result = try udp_wrap.send(rt, handle, request, list, port, ip, has_callback);
    } else {
        result = try udp_wrap.send(rt, handle, request, list, null, null, has_callback);
    }
    if (result >= 1) {
        if (conversions.to_boolean(callback)) {
            try next_tick(rt, state, &.{ callback, null_value, value_module.from_number(@floatFromInt(result - 1)) });
        }
        return undefined_value;
    }
    if (result != 0 and conversions.to_boolean(callback)) {
        // Not emitted as an error, as node keeps dgram_legacy.js's behaviour here.
        const made = try exception_with_host_port(rt, state, @intCast(result), "send", address, port);
        try next_tick(rt, state, &.{ callback, made });
    }
    return undefined_value;
}

//
// afterSend(err, sent): the oncomplete of a queued send's request, calling the
// callback with null or the send's error and the bytes sent.
//
pub fn after_send_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const request = call.this;
    var err = argument(call, 0);
    if (conversions.to_boolean(err)) {
        const code = try conversions.to_int32(rt, err);
        err = try exception_with_host_port(
            rt,
            state,
            code,
            "send",
            try property(rt, request, "address"),
            try property(rt, request, "port"),
        );
    } else {
        err = null_value;
    }
    _ = try call_method(rt, request, "callback", &.{ err, argument(call, 1) });
    return undefined_value;
}

//
// Socket.prototype.close(callback): closes the socket and emits 'close' on the next
// tick, adding the callback as a 'close' listener, or queues the close behind the sends
// waiting for a bind.
//
pub fn close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const this = call.this;
    const record = try socket_state(rt, state, this, "queue");
    const queue = field(rt, record, "queue");
    const callback = argument(call, 0);
    if (is_function(callback)) {
        _ = try call_method(rt, this, "on", &.{ text(rt, "close"), callback });
    }
    if (queue != undefined_value) {
        const close_function = try property(rt, this, "close");
        const bound = try call_method(rt, close_function, "bind", &.{this});
        _ = try node_shared.array_push(rt, queue, bound);
        return this;
    }
    try health_check(rt, state, record);
    try stop_receiving(rt, record);
    try udp_wrap.close(rt, field(rt, record, "handle"));
    set_field(rt, record, "handle", null_value);
    try next_tick(rt, state, &.{ try node_shared.state_get(rt, state, "socketCloseNT"), this });
    return this;
}

//
// socketCloseNT(self): emits 'close'.
//
pub fn socket_close_nt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try net.emit(rt, argument(call, 0), "close", &.{});
    return undefined_value;
}

//
// Socket.prototype[Symbol.asyncDispose](): an async function that closes the socket
// when it still has a handle, through promisify(this.close), and gives undefined.
//
pub fn async_dispose_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const promise_constructor = try node_shared.read_global(rt, "Promise");
    const record = socket_state(rt, state, call.this, "handle") catch {
        const thrown = @import("../promise.zig").take_exception(rt);
        return call_method(rt, promise_constructor, "reject", &.{thrown});
    };
    if (!value_module.is_object(field(rt, record, "handle"))) {
        return call_method(rt, promise_constructor, "resolve", &.{undefined_value});
    }
    const promisify = try node_shared.state_get(rt, state, "promisify");
    const close_function = try property(rt, call.this, "close");
    const promised = call_value(rt, promisify, undefined_value, &.{close_function}) catch {
        const thrown = @import("../promise.zig").take_exception(rt);
        return call_method(rt, promise_constructor, "reject", &.{thrown});
    };
    const pending = try call_method(rt, promised, "call", &.{call.this});
    const settled = try node_shared.state_get(rt, state, "returnUndefined");
    return call_method(rt, pending, "then", &.{settled});
}

//
// The function the async dispose's promise settles through, giving undefined, as an
// async function that awaits gives.
//
pub fn return_undefined_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Socket.prototype.address(): the address the socket is bound to, throwing the
// getsockname error.
//
pub fn address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "handle");
    try health_check(rt, state, record);
    const out = object.create_plain_object(rt);
    const code = try udp_wrap.get_name(rt, field(rt, record, "handle"), out, false);
    if (code != 0) {
        return runtime_state.throw_value(rt, try errno_exception(rt, state, code, "getsockname"));
    }
    return out;
}

//
// Socket.prototype.remoteAddress(): the address a connected socket sends to, throwing
// ERR_SOCKET_DGRAM_NOT_CONNECTED when it is not connected and the getpeername error.
//
pub fn remote_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "handle");
    try health_check(rt, state, record);
    if (field_number(rt, record, "connectState") != connect_state_connected) {
        return throw_coded(rt, state, "ERR_SOCKET_DGRAM_NOT_CONNECTED", &.{});
    }
    const out = object.create_plain_object(rt);
    const code = try udp_wrap.get_name(rt, field(rt, record, "handle"), out, true);
    if (code != 0) {
        return runtime_state.throw_value(rt, try errno_exception(rt, state, code, "getpeername"));
    }
    return out;
}

//
// Sets an integer option through the handle, throwing ErrnoException for `syscall` when
// it fails, for setBroadcast, setTTL, setMulticastTTL and setMulticastLoopback.
//
pub fn set_option(
    rt: *Runtime,
    state: Value,
    socket: Value,
    option: @import("../platform.zig").DatagramOption,
    value: Value,
    syscall: []const u8,
) Thrown!void {
    const record = try socket_state(rt, state, socket, "handle");
    const handle = try handle_for(rt, record, syscall);
    const number = try conversions.to_int32(rt, value);
    const code = udp_wrap.set_option(rt, handle, option, number);
    if (code != 0) {
        return runtime_state.throw_value(rt, try errno_exception(rt, state, code, syscall));
    }
}

//
// Socket.prototype.setBroadcast(arg).
//
pub fn set_broadcast_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const flag = value_module.from_number(if (conversions.to_boolean(argument(call, 0))) 1 else 0);
    try set_option(rt, state, call.this, .broadcast, flag, "setBroadcast");
    return undefined_value;
}

//
// Socket.prototype.setTTL(ttl): checks ttl is a number and gives it back.
//
pub fn set_ttl_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const ttl = argument(call, 0);
    try validate(rt, state, "validateNumber", &.{ ttl, text(rt, "ttl") });
    try set_option(rt, state, call.this, .ttl, ttl, "setTTL");
    return ttl;
}

//
// Socket.prototype.setMulticastTTL(ttl): checks ttl is a number and gives it back.
//
pub fn set_multicast_ttl_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const ttl = argument(call, 0);
    try validate(rt, state, "validateNumber", &.{ ttl, text(rt, "ttl") });
    try set_option(rt, state, call.this, .multicast_ttl, ttl, "setMulticastTTL");
    return ttl;
}

//
// Socket.prototype.setMulticastLoopback(arg): gives arg back, for node 0.4's sake.
//
pub fn set_multicast_loopback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const arg = argument(call, 0);
    const flag = value_module.from_number(if (conversions.to_boolean(arg)) 1 else 0);
    try set_option(rt, state, call.this, .multicast_loop, flag, "setMulticastLoopback");
    return arg;
}

//
// Socket.prototype.setMulticastInterface(interfaceAddress).
//
pub fn set_multicast_interface_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "handle");
    try health_check(rt, state, record);
    const interface = argument(call, 0);
    try validate(rt, state, "validateString", &.{ interface, text(rt, "interfaceAddress") });
    const code = try udp_wrap.set_multicast_interface(rt, field(rt, record, "handle"), interface);
    if (code != 0) {
        return runtime_state.throw_value(rt, try errno_exception(rt, state, code, "setMulticastInterface"));
    }
    return undefined_value;
}

//
// addMembership and dropMembership: join or leave a group, throwing ERR_MISSING_ARGS for
// a falsy group and the handle's error.
//
pub fn membership(rt: *Runtime, call: *const NativeCall, join: bool) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "handle");
    try health_check(rt, state, record);
    const group = argument(call, 0);
    if (!conversions.to_boolean(group)) {
        return throw_coded(rt, state, "ERR_MISSING_ARGS", &.{text(rt, "multicastAddress")});
    }
    const code = try udp_wrap.set_membership(rt, field(rt, record, "handle"), group, argument(call, 1), join);
    if (code != 0) {
        const syscall: []const u8 = if (join) "addMembership" else "dropMembership";
        return runtime_state.throw_value(rt, try errno_exception(rt, state, code, syscall));
    }
    return undefined_value;
}

pub fn add_membership_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return membership(rt, call, true);
}

pub fn drop_membership_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return membership(rt, call, false);
}

//
// addSourceSpecificMembership and dropSourceSpecificMembership: check the source and
// group are strings, then join or leave, throwing the handle's error.
//
pub fn source_membership(rt: *Runtime, call: *const NativeCall, join: bool) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "handle");
    try health_check(rt, state, record);
    const source = argument(call, 0);
    const group = argument(call, 1);
    try validate(rt, state, "validateString", &.{ source, text(rt, "sourceAddress") });
    try validate(rt, state, "validateString", &.{ group, text(rt, "groupAddress") });
    const code = try udp_wrap.set_source_membership(rt, field(rt, record, "handle"), source, group, argument(call, 2), join);
    if (code != 0) {
        const syscall: []const u8 = if (join) "addSourceSpecificMembership" else "dropSourceSpecificMembership";
        return runtime_state.throw_value(rt, try errno_exception(rt, state, code, syscall));
    }
    return undefined_value;
}

pub fn add_source_membership_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return source_membership(rt, call, true);
}

pub fn drop_source_membership_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return source_membership(rt, call, false);
}

//
// stopReceiving(socket): stops the handle reading when it reads.
//
pub fn stop_receiving(rt: *Runtime, record: Value) Thrown!void {
    if (!net.field_bool(rt, record, "receiving")) {
        return;
    }
    _ = try udp_wrap.recv_stop(rt, field(rt, record, "handle"));
    net.set_field_bool(rt, record, "receiving", false);
}

//
// onMessage(nread, handle, buf, rinfo): emits 'error' for a failed read, drops a
// datagram the receive BlockList blocks, and otherwise emits 'message' with the Buffer
// and the sender's address, family, port and size.
//
pub fn on_message_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const nread = argument(call, 0);
    const handle = argument(call, 1);
    const buf = argument(call, 2);
    const rinfo = argument(call, 3);
    const socket = field(rt, handle, "owner");
    if (value_module.to_number_unchecked(nread) < 0) {
        const code = try conversions.to_int32(rt, nread);
        _ = try net.emit(rt, socket, "error", &.{try errno_exception(rt, state, code, "recvmsg")});
        return undefined_value;
    }
    const states = try node_shared.state_get(rt, state, "states");
    const record = try node_shared.call_weak_map(rt, states, "get", &.{socket});
    if (value_module.is_object(record)) {
        const block_list = field(rt, record, "receiveBlockList");
        if (block_list != undefined_value and block_list != null_value) {
            const family = try property(rt, rinfo, "family");
            var lower = undefined_value;
            if (family != undefined_value and family != null_value) {
                // rinfo.family is a string, which net's call_method, made for objects, refuses.
                lower = try node_shared.call_method(rt, family, "toLocaleLowerCase", &.{});
            }
            const result = try call_method(rt, block_list, "check", &.{ try property(rt, rinfo, "address"), lower });
            if (conversions.to_boolean(result)) {
                return undefined_value;
            }
        }
    }
    try set_property(rt, rinfo, "size", try property(rt, buf, "length"));
    _ = try net.emit(rt, socket, "message", &.{ buf, rinfo });
    return undefined_value;
}

//
// onError(nread, handle, error): emits 'error'.
//
pub fn on_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = argument(call, 1);
    _ = try net.emit(rt, field(rt, handle, "owner"), "error", &.{argument(call, 2)});
    return undefined_value;
}

//
// Socket.prototype.ref() and unref(): reference or unreference the handle when the
// socket has one, giving the socket.
//
pub fn ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "handle");
    const handle = field(rt, record, "handle");
    if (value_module.is_object(handle)) {
        try udp_wrap.set_referenced(rt, handle, true);
    }
    return call.this;
}

pub fn unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "handle");
    const handle = field(rt, record, "handle");
    if (value_module.is_object(handle)) {
        try udp_wrap.set_referenced(rt, handle, false);
    }
    return call.this;
}

//
// The buffer size methods: setRecvBufferSize(size), setSendBufferSize(size),
// getRecvBufferSize() and getSendBufferSize().
//
pub fn set_recv_buffer_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try buffer_size(rt, state_of(call), call.this, argument(call, 0), true);
    return undefined_value;
}

pub fn set_send_buffer_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try buffer_size(rt, state_of(call), call.this, argument(call, 0), false);
    return undefined_value;
}

pub fn get_recv_buffer_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return buffer_size(rt, state_of(call), call.this, value_module.from_number(0), true);
}

pub fn get_send_buffer_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return buffer_size(rt, state_of(call), call.this, value_module.from_number(0), false);
}

//
// getSendQueueSize() and getSendQueueCount(): the bytes and the sends the handle's
// queue holds.
//
pub fn get_send_queue_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "handle");
    const handle = try handle_for(rt, record, "getSendQueueSize");
    return value_module.from_number(udp_wrap.send_queue_size(rt, handle));
}

pub fn get_send_queue_count_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try socket_state(rt, state, call.this, "handle");
    const handle = try handle_for(rt, record, "getSendQueueCount");
    return value_module.from_number(try udp_wrap.send_queue_count(rt, handle));
}

//
// Defines a method of Socket.prototype as node's assignment of a function expression
// defines it: an anonymous plain function, enumerable, writable and configurable.
//
fn define_method(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) void {
    const made = node_shared.make_plain_function(rt, body, "", length, state);
    node_shared.define_data(rt, prototype, name, made, attribute.default_data);
}

//
// Evaluates node:dgram: reads its dependencies, makes the module's internal functions,
// the Socket class with node's prototype methods in node's order, and createSocket, and
// fills the module object and the named exports.
//
pub fn evaluate_dgram(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE",           "ERR_INVALID_ARG_VALUE",          "ERR_OUT_OF_RANGE",
        "ERR_MISSING_ARGS",               "ERR_BUFFER_OUT_OF_BOUNDS",       "ERR_SOCKET_ALREADY_BOUND",
        "ERR_SOCKET_BAD_BUFFER_SIZE",     "ERR_SOCKET_BAD_PORT",            "ERR_SOCKET_BAD_TYPE",
        "ERR_SOCKET_DGRAM_IS_CONNECTED",  "ERR_SOCKET_DGRAM_NOT_CONNECTED", "ERR_SOCKET_DGRAM_NOT_RUNNING",
        "ERR_IP_BLOCKED",                 "ERR_INVALID_FD_TYPE",            "validateFunction",
        "validateObject",                 "validateString",                 "validateNumber",
        "validateAbortSignal",
    };
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    const emitter = try node_modules.dependency_export(rt, index, 1, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    node_shared.state_set(rt, state, "errorMonitor", try node_modules.dependency_export(rt, index, 1, "errorMonitor"));
    node_shared.state_set(rt, state, "addAbortListener", try node_modules.dependency_export(rt, index, 1, "addAbortListener"));
    node_shared.state_set(rt, state, "Buffer", try node_modules.dependency_export(rt, index, 2, "Buffer"));
    node_shared.state_set(rt, state, "FastBuffer", try node_modules.dependency_export(rt, index, 3, "FastBuffer"));
    node_shared.state_set(rt, state, "isArrayBufferView", try node_modules.dependency_export(rt, index, 4, "isArrayBufferView"));
    node_shared.state_set(rt, state, "process", try node_modules.dependency_export(rt, index, 5, "default"));
    const net_default = try node_modules.dependency_export(rt, index, 6, "default");
    node_shared.state_set(rt, state, "netState", try property(rt, net_default, "_jsnState"));
    node_shared.state_set(rt, state, "BlockList", try property(rt, net_default, "BlockList"));
    node_shared.state_set(rt, state, "dns", try node_modules.dependency_export(rt, index, 7, "default"));
    node_shared.state_set(rt, state, "ErrnoException", try node_modules.dependency_export(rt, index, 8, "_errnoException"));
    node_shared.state_set(rt, state, "ExceptionWithHostPort", try node_modules.dependency_export(rt, index, 8, "_exceptionWithHostPort"));
    node_shared.state_set(rt, state, "promisify", try node_modules.dependency_export(rt, index, 8, "promisify"));
    const channel_function = try node_modules.dependency_export(rt, index, 9, "channel");
    const udp_socket_channel = try call_value(rt, channel_function, undefined_value, &.{text(rt, "udp.socket")});
    node_shared.state_set(rt, state, "udpSocketChannel", udp_socket_channel);
    const empty = object.create_object(rt, null_value);
    _ = try object.set_integrity_level(rt, empty, true);
    node_shared.state_set(rt, state, "kEmptyObject", empty);
    node_shared.state_set(rt, state, "states", try node_shared.make_weak_map(rt));
    const internal = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "onMessage", .body = on_message_body, .length = 4 },
        .{ .name = "onError", .body = on_error_body, .length = 3 },
        .{ .name = "onListenSuccess", .body = on_listen_success_body, .length = 0 },
        .{ .name = "onListenError", .body = on_listen_error_body, .length = 1 },
        .{ .name = "emitListeningNT", .body = emit_listening_nt_body, .length = 1 },
        .{ .name = "emitConnectNT", .body = emit_connect_nt_body, .length = 1 },
        .{ .name = "socketCloseNT", .body = socket_close_nt_body, .length = 1 },
        .{ .name = "afterSend", .body = after_send_body, .length = 2 },
        .{ .name = "_connect", .body = connect_internal_body, .length = 3 },
        .{ .name = "returnUndefined", .body = return_undefined_body, .length = 0 },
    };
    inline for (internal) |entry| {
        node_shared.state_set(rt, state, entry.name, node_shared.make_plain_function(rt, entry.body, entry.name, entry.length, state));
    }
    const emitter_prototype = try property(rt, emitter, "prototype");
    const socket_class = node_shared.make_plain_function(rt, socket_constructor_body, "Socket", 2, state);
    const prototype = try property(rt, socket_class, "prototype");
    _ = try object.set_prototype_of(rt, prototype, emitter_prototype);
    _ = try object.set_prototype_of(rt, socket_class, emitter);
    node_shared.state_set(rt, state, "Socket", socket_class);
    const methods = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "bind", .body = bind_body, .length = 2 },
        .{ .name = "bindSync", .body = bind_sync_body, .length = 0 },
        .{ .name = "connect", .body = connect_body, .length = 3 },
        .{ .name = "connectSync", .body = connect_sync_body, .length = 2 },
        .{ .name = "disconnect", .body = disconnect_body, .length = 0 },
        .{ .name = "send", .body = send_body, .length = 6 },
        .{ .name = "close", .body = close_body, .length = 1 },
        .{ .name = "address", .body = address_body, .length = 0 },
        .{ .name = "remoteAddress", .body = remote_address_body, .length = 0 },
        .{ .name = "setBroadcast", .body = set_broadcast_body, .length = 1 },
        .{ .name = "setTTL", .body = set_ttl_body, .length = 1 },
        .{ .name = "setMulticastTTL", .body = set_multicast_ttl_body, .length = 1 },
        .{ .name = "setMulticastLoopback", .body = set_multicast_loopback_body, .length = 1 },
        .{ .name = "setMulticastInterface", .body = set_multicast_interface_body, .length = 1 },
        .{ .name = "addMembership", .body = add_membership_body, .length = 2 },
        .{ .name = "dropMembership", .body = drop_membership_body, .length = 2 },
        .{ .name = "addSourceSpecificMembership", .body = add_source_membership_body, .length = 3 },
        .{ .name = "dropSourceSpecificMembership", .body = drop_source_membership_body, .length = 3 },
        .{ .name = "ref", .body = ref_body, .length = 0 },
        .{ .name = "unref", .body = unref_body, .length = 0 },
        .{ .name = "setRecvBufferSize", .body = set_recv_buffer_size_body, .length = 1 },
        .{ .name = "setSendBufferSize", .body = set_send_buffer_size_body, .length = 1 },
        .{ .name = "getRecvBufferSize", .body = get_recv_buffer_size_body, .length = 0 },
        .{ .name = "getSendBufferSize", .body = get_send_buffer_size_body, .length = 0 },
        .{ .name = "getSendQueueSize", .body = get_send_queue_size_body, .length = 0 },
        .{ .name = "getSendQueueCount", .body = get_send_queue_count_body, .length = 0 },
    };
    inline for (methods) |method| {
        define_method(rt, prototype, method.name, method.body, method.length, state);
    }
    const dispose = make_closure(rt, async_dispose_body, "", 0, state);
    object.define_property_with_attributes(
        rt,
        prototype,
        runtime_state.well_known_symbol(rt, .async_dispose),
        dispose,
        attribute.default_data,
    );
    const create_socket = node_shared.make_plain_function(rt, create_socket_body, "createSocket", 2, state);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "createSocket", create_socket, attribute.default_data);
    node_shared.define_data(rt, made, "Socket", socket_class, attribute.default_data);
    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        try node_modules.set_export(rt, index, name, try property(rt, made, name));
    }
    assert(value_module.is_object(made));
}

test {
    _ = @import("node-dgram.test.zig");
}
