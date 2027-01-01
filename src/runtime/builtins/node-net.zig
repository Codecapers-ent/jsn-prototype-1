//
// Implements node:net in Zig: the Server and Socket classes over node:stream's
// Duplex and node:events' EventEmitter, createServer, connect and
// createConnection, the isIP family, BlockList and SocketAddress, and the
// autoSelectFamily defaults, following node's lib/net.js from v26.15.0. The
// sockets themselves run through the platform layer in src/runtime/platform.zig,
// which is the runtime's only access to the operating system. The event loop
// calls this module's poll hook once a turn; it waits for a socket to become
// ready, accepts connections, finishes connects, reads what arrived and writes
// what is pending, in the order node's poll phase does. docs/networking.md
// explains how networking works and docs/node-modules.md how built-in modules
// work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const net_core = @import("node-net-core.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const udp_wrap = @import("node-udp-wrap.zig");
// node:http2's Http2Session consumes a socket through the hooks marked "http2 consumer"
// below, as node's session is a StreamListener of the socket's StreamBase.
const http2_binding = @import("node-http2-binding.zig");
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
// The names node:net exports besides the default export, in the order the
// default export object holds them, which is the order evaluate_net fills
// their cells in. BlockList and SocketAddress are getters on the default
// export, as node defines them.
//
pub const export_names = [_][]const u8{
    "_createServerHandle", "_normalizeArgs", "_TransferredBoundSocket",
    "BlockList",           "SocketAddress",  "BoundSocket",
    "connect",             "createConnection", "createServer",
    "isIP",                "isIPv4",         "isIPv6",
    "Server",              "Socket",         "Stream",
    "getDefaultAutoSelectFamily", "setDefaultAutoSelectFamily",
    "getDefaultAutoSelectFamilyAttemptTimeout",
    "setDefaultAutoSelectFamilyAttemptTimeout",
};

//
// Makes a record: a null-prototype object holding named fields, which is how
// this module keeps the working state of a socket or a server where
// JavaScript code cannot reach it.
//
pub fn make_record(rt: *Runtime) Value {
    const record = object.create_object(rt, null_value);
    assert(value_module.is_object(record));
    assert(object.get_prototype_of(rt, record) catch unreachable == null_value);
    return record;
}

//
// Returns field `name` of record `record`, or undefined when the record holds
// no field of that name.
//
pub fn field(rt: *Runtime, record: Value, name: []const u8) Value {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    const value = object.get_property(rt, record, define.key_of(rt, name)) catch unreachable;
    assert(value != value_module.empty_value);
    return value;
}

//
// Stores `value` in field `name` of record `record`, replacing any value held
// there.
//
pub fn set_field(rt: *Runtime, record: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    node_shared.define_data(rt, record, name, value, attribute.default_data);
    assert(field(rt, record, name) == value);
}

//
// Returns whether field `name` of record `record` holds true.
//
pub fn field_bool(rt: *Runtime, record: Value, name: []const u8) bool {
    assert(name.len > 0);
    const value = field(rt, record, name);
    assert(value == undefined_value or value_module.is_boolean(value));
    return value == true_value;
}

//
// Stores `value` as a boolean in field `name` of record `record`.
//
pub fn set_field_bool(rt: *Runtime, record: Value, name: []const u8, value: bool) void {
    assert(name.len > 0);
    var held = false_value;
    if (value) {
        held = true_value;
    }
    set_field(rt, record, name, held);
    assert(field_bool(rt, record, name) == value);
}

//
// Returns field `name` of record `record` as a number, or zero when the record
// holds no number there.
//
pub fn field_number(rt: *Runtime, record: Value, name: []const u8) f64 {
    assert(name.len > 0);
    const value = field(rt, record, name);
    if (!value_module.is_number(value)) {
        return 0;
    }
    const number = value_module.to_number_unchecked(value);
    assert(!std.math.isNan(number));
    return number;
}

//
// Stores `value` as a number in field `name` of record `record`.
//
pub fn set_field_number(rt: *Runtime, record: Value, name: []const u8, value: f64) void {
    assert(name.len > 0);
    assert(!std.math.isNan(value));
    set_field(rt, record, name, value_module.from_number(value));
    assert(field_number(rt, record, name) == value);
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    return node_shared.property(rt, target, name);
}

//
// Assigns `value` to property `name` of `target`, as an assignment in
// JavaScript does.
//
pub fn set_property(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

//
// Calls property `name` of `target` with `target` as `this` and `arguments`,
// as a method call in JavaScript does, and returns what it returns.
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
// Calls `callee` with `this` and `arguments` and returns what it returns.
//
pub fn call_value(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(callee));
    return function.call(rt, callee, this, arguments);
}

//
// Returns whether `value` is a function, as `typeof value === "function"`
// does.
//
pub fn is_function(value: Value) bool {
    assert(value != value_module.empty_value);
    if (!value_module.is_object(value)) {
        return false;
    }
    return object.is_callable(value);
}

//
// Makes a function holding `held` in its first slot, as a closure in node's
// JavaScript held its variables. It is not constructible and has no prototype,
// as an arrow function or a method is.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(value_module.is_object(held));
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = held;
    assert(define.slots_of(made)[0] == held);
    return made;
}

//
// Returns the record a closure was made with, from its first slot.
//
pub fn held_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    return held;
}

//
// Returns the shared state a module function was made with, from its first
// slot.
//
pub fn state_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    return state;
}

//
// Stops the program for want of memory, as the runtime does when an allocation
// it cannot report fails.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    assert(value_module.is_object(runtime_state.intrinsic(rt, .global_object)));
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Returns the text of a string value as UTF-8 bytes in a list the caller
// frees, with each lone surrogate replaced, as node converts a host or path
// string for the system.
//
pub fn text_bytes(rt: *Runtime, value: Value) std.ArrayList(u8) {
    assert(value_module.is_string(value));
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    string.append_utf8(rt, &bytes, gpa, value, true) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    assert(bytes.items.len > 0 or string.length_of(value) == 0);
    return bytes;
}

//
// Returns the string of UTF-8 `bytes`, replacing each invalid sequence with
// the replacement character, as node reads a path back from the system.
//
pub fn text_from_bytes(rt: *Runtime, bytes: []const u8) Value {
    assert(value_module.is_object(runtime_state.intrinsic(rt, .global_object)));
    const gpa = runtime_state.system_allocator(rt);
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(gpa);
    var index: usize = 0;
    while (index < bytes.len) {
        const first = bytes[index];
        if (first < 0x80) {
            units.append(gpa, first) catch out_of_memory(rt);
            index += 1;
            continue;
        }
        const decoded = string.decode_wtf8(bytes[index..]);
        index += decoded.byte_count;
        if (decoded.code_point < 0x10000) {
            units.append(gpa, @intCast(decoded.code_point)) catch out_of_memory(rt);
            continue;
        }
        const rest = decoded.code_point - 0x10000;
        units.append(gpa, @intCast(0xD800 + (rest >> 10))) catch out_of_memory(rt);
        units.append(gpa, @intCast(0xDC00 + (rest & 0x3FF))) catch out_of_memory(rt);
    }
    const made = string.string_from_utf16(rt, units.items);
    assert(value_module.is_string(made));
    return made;
}

//
// Throws the ERR_INVALID_ARG_TYPE error for argument `name`, which had to be
// `expected` and was `received`, through the constructor node:internal/errors
// gives, which the shared state holds.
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
// Throws the ERR_INVALID_ARG_VALUE error for argument `name` with node's
// reason text, through the constructor the shared state holds.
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
// Throws the ERR_OUT_OF_RANGE error for argument `name`, which had to be
// within the range `range` describes and was `received`.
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
// Makes an error with node's class, code and message for the errors net
// defines itself, such as ERR_SOCKET_BAD_PORT and ERR_SERVER_NOT_RUNNING,
// which node:internal/errors does not export. The class is a global error
// constructor name, such as "RangeError".
//
pub fn make_coded_error(
    rt: *Runtime,
    class_name: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown!Value {
    assert(class_name.len > 0);
    assert(code.len > 0);
    const constructor = try node_shared.read_global(rt, class_name);
    const text = node_shared.text_value(rt, message);
    const made = try function.construct(rt, constructor, &.{text}, constructor);
    assert(value_module.is_object(made));
    try set_property(rt, made, "code", node_shared.text_value(rt, code));
    return made;
}

//
// Throws a coded error as make_coded_error makes it.
//
pub fn throw_coded_error(
    rt: *Runtime,
    class_name: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown {
    assert(class_name.len > 0);
    assert(code.len > 0);
    const made = try make_coded_error(rt, class_name, code, message);
    return runtime_state.throw_value(rt, made);
}

//
// One system error name and its description, for the errors a socket
// operation gives. The numbers are the POSIX errno values Linux and macOS
// report; the platform layer gives Windows failures in the same form.
//
pub const ErrorName = struct {
    //
    // The errno value.
    //
    number: i32,

    //
    // The error name, such as "ECONNREFUSED".
    //
    name: []const u8,

    //
    // The description node writes after the name.
    //
    description: []const u8,
};

//
// The system errors socket operations give, with node's names and
// descriptions.
//
pub const error_names = [_]ErrorName{
    .{ .number = 1, .name = "EPERM", .description = "operation not permitted" },
    .{ .number = 2, .name = "ENOENT", .description = "no such file or directory" },
    .{ .number = 4, .name = "EINTR", .description = "interrupted system call" },
    .{ .number = 5, .name = "EIO", .description = "i/o error" },
    .{ .number = 9, .name = "EBADF", .description = "bad file descriptor" },
    .{ .number = 11, .name = "EAGAIN", .description = "resource temporarily unavailable" },
    .{ .number = 12, .name = "ENOMEM", .description = "not enough memory" },
    .{ .number = 13, .name = "EACCES", .description = "permission denied" },
    .{ .number = 14, .name = "EFAULT", .description = "bad address in system call argument" },
    .{ .number = 17, .name = "EEXIST", .description = "file already exists" },
    .{ .number = 19, .name = "ENODEV", .description = "no such device" },
    .{ .number = 22, .name = "EINVAL", .description = "invalid argument" },
    .{ .number = 24, .name = "EMFILE", .description = "too many open files" },
    .{ .number = 32, .name = "EPIPE", .description = "broken pipe" },
    .{ .number = 36, .name = "ENAMETOOLONG", .description = "name too long" },
    .{ .number = 39, .name = "ENOTEMPTY", .description = "directory not empty" },
    .{ .number = 61, .name = "ENODATA", .description = "no data available" },
    .{ .number = 88, .name = "ENOTSOCK", .description = "socket operation on non-socket" },
    .{ .number = 95, .name = "ENOTSUP", .description = "operation not supported on socket" },
    .{ .number = 97, .name = "EAFNOSUPPORT", .description = "address family not supported" },
    .{ .number = 98, .name = "EADDRINUSE", .description = "address already in use" },
    .{ .number = 99, .name = "EADDRNOTAVAIL", .description = "address not available" },
    .{ .number = 100, .name = "ENETDOWN", .description = "network is down" },
    .{ .number = 101, .name = "ENETUNREACH", .description = "network is unreachable" },
    .{ .number = 103, .name = "ECONNABORTED", .description = "software caused connection abort" },
    .{ .number = 104, .name = "ECONNRESET", .description = "connection reset by peer" },
    .{ .number = 105, .name = "ENOBUFS", .description = "no buffer space available" },
    .{ .number = 106, .name = "EISCONN", .description = "socket is already connected" },
    .{ .number = 107, .name = "ENOTCONN", .description = "socket is not connected" },
    .{
        .number = 108,
        .name = "ESHUTDOWN",
        .description = "cannot send after transport endpoint shutdown",
    },
    .{ .number = 110, .name = "ETIMEDOUT", .description = "connection timed out" },
    .{ .number = 111, .name = "ECONNREFUSED", .description = "connection refused" },
    .{ .number = 114, .name = "EALREADY", .description = "connection already in progress" },
    .{ .number = 115, .name = "EINPROGRESS", .description = "operation now in progress" },
};

//
// Returns the error name entry for errno `number`, or null when the table
// holds none. macOS numbers some socket errors differently from Linux, so
// the caller translates those before calling this.
//
pub fn error_name_of(number: i32) ?ErrorName {
    assert(number > 0);
    for (error_names) |entry| {
        if (entry.number == number) {
            return entry;
        }
    }
    return null;
}

//
// Translates an errno the platform layer gave into the Linux number the
// error table holds: macOS numbers the socket errors from EAGAIN, 35, to
// EHOSTUNREACH, 65, differently, EINPROGRESS being 36 there and 115 on
// Linux.
//
pub fn errno_number(rt: *Runtime, code: i32) i32 {
    assert(code > 0);
    if (rt.platform.os != .macos) {
        return code;
    }
    return switch (code) {
        35 => 11,
        36 => 115,
        37 => 114,
        38 => 88,
        39 => 89,
        40 => 90,
        41 => 91,
        42 => 92,
        43 => 93,
        44 => 94,
        45 => 95,
        46 => 96,
        47 => 97,
        48 => 98,
        49 => 99,
        50 => 100,
        51 => 101,
        52 => 102,
        53 => 103,
        54 => 104,
        55 => 105,
        56 => 106,
        57 => 107,
        58 => 108,
        59 => 109,
        60 => 110,
        61 => 111,
        62 => 40,
        63 => 36,
        64 => 112,
        65 => 113,
        else => code,
    };
}

//
// Makes node's system error for a failed socket operation: the message
// "connect ECONNREFUSED 127.0.0.1:1" in node's form, with errno, code,
// syscall and, when given, address and port or path fields. `code` is the
// positive errno the platform layer gave, negated.
//
pub fn make_socket_error(
    rt: *Runtime,
    code: i32,
    syscall: []const u8,
    address: Value,
    port: f64,
    path: Value,
) Thrown!Value {
    assert(code > 0);
    assert(syscall.len > 0);
    const number = errno_number(rt, code);
    var name: []const u8 = "UNKNOWN";
    var description: []const u8 = "unknown error";
    if (error_name_of(number)) |entry| {
        name = entry.name;
        description = entry.description;
    }
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, syscall) catch out_of_memory(rt);
    message.append(gpa, ' ') catch out_of_memory(rt);
    message.appendSlice(gpa, name) catch out_of_memory(rt);
    if (value_module.is_string(address)) {
        message.append(gpa, ' ') catch out_of_memory(rt);
        var address_bytes = text_bytes(rt, address);
        defer address_bytes.deinit(gpa);
        message.appendSlice(gpa, address_bytes.items) catch out_of_memory(rt);
        if (port >= 0) {
            var port_text: [16]u8 = undefined;
            const written = std.fmt.bufPrint(&port_text, ":{d}", .{
                @as(i64, @intFromFloat(port)),
            }) catch unreachable;
            message.appendSlice(gpa, written) catch out_of_memory(rt);
        }
    } else if (value_module.is_string(path)) {
        message.append(gpa, ' ') catch out_of_memory(rt);
        var path_bytes = text_bytes(rt, path);
        defer path_bytes.deinit(gpa);
        message.appendSlice(gpa, path_bytes.items) catch out_of_memory(rt);
    } else {
        message.appendSlice(gpa, ": ") catch out_of_memory(rt);
        message.appendSlice(gpa, description) catch out_of_memory(rt);
    }
    const constructor = try node_shared.read_global(rt, "Error");
    const text = text_from_bytes(rt, message.items);
    const made = try function.construct(rt, constructor, &.{text}, constructor);
    assert(value_module.is_object(made));
    try set_property(rt, made, "errno", value_module.from_number(@floatFromInt(-number)));
    try set_property(rt, made, "code", node_shared.text_value(rt, name));
    try set_property(rt, made, "syscall", node_shared.text_value(rt, syscall));
    if (value_module.is_string(address)) {
        try set_property(rt, made, "address", address);
        if (port >= 0) {
            try set_property(rt, made, "port", value_module.from_number(port));
        }
    }
    if (value_module.is_string(path)) {
        try set_property(rt, made, "path", path);
    }
    return made;
}

//
// Returns the endpoint the platform layer takes for an IP address and port,
// or for a unix path when family is 0.
//
pub fn endpoint_of(address: net_core.Address, port: u32) platform_module.SocketEndpoint {
    assert(port <= 65535);
    var endpoint = std.mem.zeroes(platform_module.SocketEndpoint);
    endpoint.family = @intFromEnum(address.family);
    endpoint.port = port;
    endpoint.bytes = address.bytes;
    assert(endpoint.family == 4 or endpoint.family == 6);
    return endpoint;
}

//
// Returns the endpoint for a unix socket path, or null when the path is too
// long for the platform endpoint.
//
pub fn endpoint_of_path(path: []const u8) ?platform_module.SocketEndpoint {
    assert(path.len > 0);
    if (path.len >= 108) {
        return null;
    }
    var endpoint = std.mem.zeroes(platform_module.SocketEndpoint);
    endpoint.family = 0;
    @memcpy(endpoint.path[0..path.len], path);
    endpoint.path_length = @intCast(path.len);
    assert(endpoint.path_length == path.len);
    return endpoint;
}

//
// Whether `path` names a Windows named pipe, as node's Windows pipe handles take it: a
// path that starts \\.\pipe\ or \\?\pipe\, in any case.
//
pub fn is_windows_pipe_name(path: []const u8) bool {
    if (path.len <= 9) {
        return false;
    }
    if (path[0] != '\\' or path[1] != '\\' or path[3] != '\\' or path[8] != '\\') {
        return false;
    }
    if (path[2] != '.' and path[2] != '?') {
        return false;
    }
    return std.ascii.eqlIgnoreCase(path[4..8], "pipe");
}

//
// Returns the path the platform layer binds, connects or unlinks for socket path `path`.
// On Windows node serves a path under \\.\pipe\ as a named pipe. This runtime has no
// named pipes, so it gives such a path a Unix domain socket file in the temporary
// directory, named jsn-pipe- and the pipe's name, which every program it builds finds in
// the same place. Any other path is used as it is. A departure from node: a program node
// runs cannot reach these pipes, nor these programs node's.
//
pub fn socket_path_for(rt: *Runtime, path: []const u8, buffer: []u8) []const u8 {
    assert(buffer.len >= 512);
    if (rt.platform.os != .windows or !is_windows_pipe_name(path)) {
        return path;
    }
    var directory_buffer: [256]u8 = undefined;
    const directory = platform_module.environment_variable(
        &rt.platform,
        "TEMP",
        &directory_buffer,
    ) orelse platform_module.environment_variable(
        &rt.platform,
        "TMP",
        &directory_buffer,
    ) orelse "C:\\Windows\\Temp";
    const name = path[9..];
    const made = std.fmt.bufPrint(buffer, "{s}\\jsn-pipe-", .{directory}) catch return path;
    var length = made.len;
    for (name) |byte| {
        if (length >= buffer.len) {
            return path;
        }
        // A pipe name may hold characters a file name cannot, so those become '_'.
        const safe = switch (byte) {
            '\\', '/', ':', '*', '?', '"', '<', '>', '|' => '_',
            else => byte,
        };
        buffer[length] = safe;
        length += 1;
    }
    return buffer[0..length];
}

//
// Returns the endpoint of socket path `path` as socket_path_for gives it, or null when
// the path is too long for a Unix domain socket.
//
pub fn endpoint_of_socket_path(rt: *Runtime, path: []const u8) ?platform_module.SocketEndpoint {
    var buffer: [512]u8 = undefined;
    return endpoint_of_path(socket_path_for(rt, path, &buffer));
}

//
// Unlinks the file of socket path `path`, as socket_path_for gives it.
//
pub fn unlink_socket_path(rt: *Runtime, path: []const u8) void {
    var buffer: [512]u8 = undefined;
    _ = platform_module.file_unlink(&rt.platform, socket_path_for(rt, path, &buffer));
}

//
// Stores an endpoint the platform layer gave in record `holder` under the
// field prefix `prefix`: family, address text and port fields, as the
// localAddress and remoteAddress getters read them.
//
pub fn store_endpoint(
    rt: *Runtime,
    holder: Value,
    prefix: []const u8,
    endpoint: *const platform_module.SocketEndpoint,
) void {
    assert(prefix.len > 0);
    assert(value_module.is_object(holder));
    var family_name: [32]u8 = undefined;
    var address_name: [32]u8 = undefined;
    var port_name: [32]u8 = undefined;
    const family_field = std.fmt.bufPrint(&family_name, "{s}Family", .{prefix}) catch unreachable;
    const address_field = std.fmt.bufPrint(
        &address_name,
        "{s}Address",
        .{prefix},
    ) catch unreachable;
    const port_field = std.fmt.bufPrint(&port_name, "{s}Port", .{prefix}) catch unreachable;
    set_field_number(rt, holder, family_field, @floatFromInt(endpoint.family));
    if (endpoint.family == 4 or endpoint.family == 6) {
        var family: net_core.Family = .ipv4;
        if (endpoint.family == 6) {
            family = .ipv6;
        }
        const address = net_core.Address{ .family = family, .bytes = endpoint.bytes };
        var buffer: [64]u8 = undefined;
        const text = net_core.format_address(address, &buffer);
        set_field(rt, holder, address_field, node_shared.text_value(rt, text));
        set_field_number(rt, holder, port_field, @floatFromInt(endpoint.port));
        return;
    }
    set_field(rt, holder, address_field, undefined_value);
    set_field_number(rt, holder, port_field, -1);
}

//
// Adds a socket or server holder to the module's registry, the array the poll
// hook walks each turn.
//
pub fn register_holder(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const holders = try node_shared.state_get(rt, state, "holders");
    _ = try node_shared.array_push(rt, holders, holder);
    rt.io_open = @intCast(try node_shared.array_length(rt, holders));
    assert(rt.io_open > 0);
}

//
// Takes a holder out of the registry when its socket or server has closed for
// good, and recounts what keeps the loop alive.
//
pub fn unregister_holder(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const holders = try node_shared.state_get(rt, state, "holders");
    const length = try node_shared.array_length(rt, holders);
    var index: u64 = 0;
    while (index < length) {
        if (try node_shared.array_at(rt, holders, index) == holder) {
            _ = try node_shared.array_remove_at(rt, holders, index);
            break;
        }
        index += 1;
    }
    try recount_io(rt, state);
}

//
// Recounts the referenced open sockets and listening servers into
// rt.io_referenced, which the event loop reads to stay alive, and all of
// them into rt.io_open, which it polls while anything keeps it alive.
//
pub fn recount_io(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const holders = try node_shared.state_get(rt, state, "holders");
    const length = try node_shared.array_length(rt, holders);
    var total: u32 = 0;
    var index: u64 = 0;
    while (index < length) {
        const holder = try node_shared.array_at(rt, holders, index);
        if (field_bool(rt, holder, "counted") and field_bool(rt, holder, "referenced")) {
            total += 1;
        }
        index += 1;
    }
    rt.io_referenced = total;
    rt.io_open = @intCast(length);
    assert(rt.io_referenced == total);
}

//
// Returns a Buffer holding `bytes`, as socket reads give their chunks.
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
// Returns the bytes of a Buffer or typed array chunk as a list the caller
// frees, through the chunk's latin1 text as the fs streams read theirs.
//
pub fn chunk_bytes(rt: *Runtime, chunk: Value) Thrown!std.ArrayList(u8) {
    assert(value_module.is_object(chunk));
    const text = try call_method(rt, chunk, "toString", &.{
        node_shared.text_value(rt, "latin1"),
    });
    assert(value_module.is_string(text));
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    const length = string.length_of(text);
    const units = string.units_of(rt, text);
    var index: u64 = 0;
    while (index < length) {
        const unit = string.unit_at(units, @intCast(index));
        bytes.append(gpa, @intCast(unit & 0xFF)) catch out_of_memory(rt);
        index += 1;
    }
    assert(bytes.items.len == length);
    return bytes;
}

//
// Emits event `name` on `target` with `arguments`, as node's JavaScript
// emitted it, and returns what emit returns.
//
pub fn emit(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const gpa = runtime_state.system_allocator(rt);
    var all: std.ArrayList(Value) = .empty;
    defer all.deinit(gpa);
    runtime_state.root_values(rt, &all.items);
    defer runtime_state.unroot_values(rt, &all.items);
    all.append(gpa, node_shared.text_value(rt, name)) catch out_of_memory(rt);
    for (arguments) |value| {
        all.append(gpa, value) catch out_of_memory(rt);
    }
    return call_method(rt, target, "emit", all.items);
}

//
// Queues a callback on the immediate queue, as node queues the listening and
// connect callbacks that must not run in the turn that asked for them. The
// callback is called with no arguments and `this` undefined.
//
pub fn queue_callback(rt: *Runtime, callback: Value) Thrown!void {
    assert(is_function(callback));
    const set_immediate = try node_shared.read_global(rt, "setImmediate");
    _ = try call_value(rt, set_immediate, undefined_value, &.{callback});
}

//
// Restarts a socket's idle timer when it has one, as activity on the socket
// does in node. The timer is unref'd, so it never keeps the loop alive alone.
//
pub fn reset_socket_timer(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const timeout = field_number(rt, holder, "timeout");
    const old = field(rt, holder, "timer");
    if (value_module.is_object(old)) {
        const clear_timeout = try node_shared.read_global(rt, "clearTimeout");
        _ = try call_value(rt, clear_timeout, undefined_value, &.{old});
        set_field(rt, holder, "timer", undefined_value);
    }
    if (timeout <= 0 or field_bool(rt, holder, "closed")) {
        return;
    }
    const state = field(rt, holder, "state");
    const on_timeout = make_closure(rt, socket_timeout_fired_body, "onTimeout", 0, holder);
    const set_timeout = try node_shared.read_global(rt, "setTimeout");
    const timer = try call_value(rt, set_timeout, undefined_value, &.{
        on_timeout,
        value_module.from_number(timeout),
    });
    _ = state;
    if (value_module.is_object(timer)) {
        _ = call_method(rt, timer, "unref", &.{}) catch {
            _ = promise.take_exception(rt);
        };
    }
    set_field(rt, holder, "timer", timer);
    assert(field(rt, holder, "timer") == timer);
}

//
// The idle timer of a socket firing: emits 'timeout' and calls the callback
// setTimeout was given, as node's _onTimeout does.
//
pub fn socket_timeout_fired_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    set_field(rt, holder, "timer", undefined_value);
    const socket = field(rt, holder, "socket");
    _ = try emit(rt, socket, "timeout", &.{});
    assert(value_module.is_object(socket));
    return undefined_value;
}

//
// Makes a Socket: a Duplex stream with the socket prototype, its holder
// record registered for the poll hook, and node's own properties in node's
// order. `options` is the Socket constructor's options object or undefined.
//
pub fn make_socket(rt: *Runtime, state: Value, options: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field_number(rt, holder, "handle", -1);
    set_field_bool(rt, holder, "connecting", false);
    set_field_bool(rt, holder, "connected", false);
    set_field_bool(rt, holder, "closed", false);
    set_field_bool(rt, holder, "referenced", true);
    set_field_bool(rt, holder, "counted", false);
    set_field_bool(rt, holder, "wantRead", false);
    set_field(rt, holder, "closeHadError", undefined_value);
    set_field_bool(rt, holder, "readEnded", false);
    set_field_bool(rt, holder, "writeEnded", false);
    set_field_number(rt, holder, "bytesRead", 0);
    set_field_number(rt, holder, "bytesWritten", 0);
    set_field_number(rt, holder, "timeout", -1);
    set_field_number(rt, holder, "localFamily", 0);
    set_field_number(rt, holder, "remoteFamily", 0);
    set_field_number(rt, holder, "localPort", -1);
    set_field_number(rt, holder, "remotePort", -1);
    var allow_half_open = false;
    var high_water = undefined_value;
    if (value_module.is_object(options)) {
        const given = try property(rt, options, "allowHalfOpen");
        allow_half_open = conversions.to_boolean(given);
        high_water = try property(rt, options, "highWaterMark");
        const fd_value = try property(rt, options, "fd");
        if (fd_value != undefined_value) {
            if (!value_module.is_number(fd_value)) {
                const expected = node_shared.text_value(rt, "number");
                return throw_invalid_arg_type(rt, state, "fd", expected, fd_value);
            }
            const fd_number = value_module.to_number_unchecked(fd_value);
            if (fd_number < 0 or fd_number > 2147483647) {
                return throw_out_of_range(
                    rt,
                    state,
                    "fd",
                    ">= 0 && <= 2147483647",
                    fd_value,
                );
            }
            set_field_number(rt, holder, "handle", fd_number);
            set_field_bool(rt, holder, "connected", true);
            set_field(rt, holder, "closeHadError", false_value);
            set_field_bool(rt, holder, "counted", true);
        }
    }
    set_field_bool(rt, holder, "allowHalfOpen", allow_half_open);
    const stream_options = object.create_plain_object(rt);
    const read = make_closure(rt, socket_read_body, "read", 1, holder);
    try set_property(rt, stream_options, "read", read);
    const write = make_closure(rt, socket_write_body, "write", 3, holder);
    try set_property(rt, stream_options, "write", write);
    const final = make_closure(rt, socket_final_body, "final", 1, holder);
    try set_property(rt, stream_options, "final", final);
    const destroy = make_closure(rt, socket_destroy_body, "destroy", 2, holder);
    try set_property(rt, stream_options, "destroy", destroy);
    var half_open_value = false_value;
    if (allow_half_open) {
        half_open_value = true_value;
    }
    try set_property(rt, stream_options, "allowHalfOpen", half_open_value);
    // The socket emits its own 'close' with node's hadError argument, so
    // the stream must not emit its argument-free one as well.
    try set_property(rt, stream_options, "emitClose", false_value);
    if (high_water != undefined_value) {
        try set_property(rt, stream_options, "highWaterMark", high_water);
    }
    const duplex = try node_shared.state_get(rt, state, "Duplex");
    const socket = try function.construct(rt, duplex, &.{stream_options}, duplex);
    const constructor = try node_shared.state_get(rt, state, "Socket");
    const prototype = try property(rt, constructor, "prototype");
    _ = object.set_prototype_of(rt, socket, prototype) catch {
        _ = promise.take_exception(rt);
    };
    set_field(rt, holder, "socket", socket);
    const holders = try node_shared.state_get(rt, state, "socketHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ socket, holder });
    try register_holder(rt, state, holder);
    try define_socket_properties(rt, socket, holder);
    try recount_io(rt, state);
    assert(value_module.is_object(socket));
    return socket;
}

//
// Defines a socket's own properties in node's order: connecting, _hadError,
// _parent, _host, _closeAfterHandlingError, then the stream's own, then
// allowHalfOpen, _sockname, _pendingData, _pendingEncoding, server and
// _server. The stream constructor defined _events and the state objects
// between them, so this defines the ones before and after by redefining in
// place where the order allows and adding the rest.
//
pub fn define_socket_properties(rt: *Runtime, socket: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(socket));
    assert(value_module.is_object(holder));
    node_shared.define_data(rt, socket, "connecting", false_value, attribute.default_data);
    node_shared.define_data(rt, socket, "_hadError", false_value, attribute.default_data);
    node_shared.define_data(rt, socket, "_parent", null_value, attribute.default_data);
    node_shared.define_data(rt, socket, "_host", null_value, attribute.default_data);
    node_shared.define_data(
        rt,
        socket,
        "_closeAfterHandlingError",
        false_value,
        attribute.default_data,
    );
    var half_open_value = false_value;
    if (field_bool(rt, holder, "allowHalfOpen")) {
        half_open_value = true_value;
    }
    node_shared.define_data(rt, socket, "allowHalfOpen", half_open_value, attribute.default_data);
    node_shared.define_data(rt, socket, "_sockname", null_value, attribute.default_data);
    node_shared.define_data(rt, socket, "_pendingData", null_value, attribute.default_data);
    node_shared.define_data(
        rt,
        socket,
        "_pendingEncoding",
        undefined_value,
        attribute.default_data,
    );
    node_shared.define_data(rt, socket, "server", undefined_value, attribute.default_data);
    node_shared.define_data(rt, socket, "_server", null_value, attribute.default_data);
    assert(value_module.is_object(socket));
}

//
// The read implementation of a socket: the stream wants data, so the poll
// hook reads when the socket is readable.
//
pub fn socket_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    set_field_bool(rt, holder, "wantRead", true);
    assert(field_bool(rt, holder, "wantRead"));
    return undefined_value;
}

//
// The write implementation of a socket: sends the chunk now when the socket
// is connected and nothing is pending, and holds it for the poll hook
// otherwise, calling back when every byte is sent.
//
pub fn socket_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const chunk = argument(call, 0);
    const callback = argument(call, 2);
    assert(value_module.is_object(chunk));
    set_field(rt, holder, "writeChunk", chunk);
    set_field_number(rt, holder, "writeOffset", 0);
    set_field(rt, holder, "writeCallback", callback);
    try flush_socket_write(rt, holder);
    return undefined_value;
}

//
// Sends as much of a socket's pending write as the socket takes, calling the
// write callback when it is all sent and holding the rest for the poll hook.
//
pub fn flush_socket_write(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const chunk = field(rt, holder, "writeChunk");
    if (!value_module.is_object(chunk)) {
        return;
    }
    if (!field_bool(rt, holder, "connected") or field_bool(rt, holder, "closed")) {
        return;
    }
    const state = field(rt, holder, "state");
    _ = state;
    var bytes = try chunk_bytes(rt, chunk);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const offset: usize = @intFromFloat(field_number(rt, holder, "writeOffset"));
    assert(offset <= bytes.items.len);
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (offset < bytes.items.len) {
        const sent = platform_module.socket_write(&rt.platform, handle, bytes.items[offset..]);
        if (sent < 0) {
            const code: i32 = @intCast(-sent);
            if (errno_number(rt, code) == 11) {
                return;
            }
            const callback = field(rt, holder, "writeCallback");
            set_field(rt, holder, "writeChunk", undefined_value);
            set_field(rt, holder, "writeCallback", undefined_value);
            const made = try make_socket_error(

                rt,

                code,

                "write",

                undefined_value,

                -1,

                undefined_value,

            );
            if (is_function(callback)) {
                _ = try call_value(rt, callback, field(rt, holder, "socket"), &.{made});
            }
            return;
        }
        loopback_note_written(rt, holder, @intCast(sent));
        const written = field_number(rt, holder, "bytesWritten") +
            @as(f64, @floatFromInt(sent));
        set_field_number(rt, holder, "bytesWritten", written);
        set_field_number(
            rt,
            holder,
            "writeOffset",
            @floatFromInt(offset + @as(usize, @intCast(sent))),
        );
        try reset_socket_timer(rt, holder);
        if (offset + @as(usize, @intCast(sent)) < bytes.items.len) {
            return;
        }
    }
    const callback = field(rt, holder, "writeCallback");
    set_field(rt, holder, "writeChunk", undefined_value);
    set_field(rt, holder, "writeCallback", undefined_value);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, field(rt, holder, "socket"), &.{});
    }
    try finish_socket_final(rt, holder);
}

//
// The final implementation of a socket: shuts the write side down once the
// pending write is sent, then calls back.
//
pub fn socket_final_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    set_field(rt, holder, "finalCallback", argument(call, 0));
    try finish_socket_final(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Runs a socket's final step when its pending write is sent: shutdown of the
// write side, then the final callback. A socket that never connected calls
// back at once.
//
pub fn finish_socket_final(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const callback = field(rt, holder, "finalCallback");
    if (!is_function(callback)) {
        return;
    }
    if (value_module.is_object(field(rt, holder, "writeChunk"))) {
        return;
    }
    if (field_bool(rt, holder, "connecting")) {
        return;
    }
    set_field(rt, holder, "finalCallback", undefined_value);
    set_field_bool(rt, holder, "writeEnded", true);
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0 and field_bool(rt, holder, "connected")) {
        _ = platform_module.socket_shutdown(&rt.platform, handle, false, true);
    }
    // node's _final shuts the write side down and calls back. The socket is destroyed
    // later by autoDestroy, once its readable side has emitted 'end' too.
    _ = try call_value(rt, callback, field(rt, holder, "socket"), &.{});
}

//
// The destroy implementation of a socket: closes the handle, stops the timer,
// takes the holder out of the registry and calls back with the error.
//
pub fn socket_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const failure = argument(call, 0);
    if (failure != undefined_value and failure != null_value) {
        if (field_bool(rt, holder, "connected") or field_bool(rt, holder, "connecting")) {
            set_field(rt, holder, "closeHadError", true_value);
            const socket = field(rt, holder, "socket");
            if (value_module.is_object(socket)) {
                try set_property(rt, socket, "_hadError", true_value);
            }
        }
    }
    try close_socket_handle(rt, holder);
    const server = field(rt, holder, "server");
    if (value_module.is_object(server)) {
        const connections = field_number(rt, server, "connections") - 1;
        set_field_number(rt, server, "connections", connections);
        try maybe_emit_server_close(rt, server);
    }
    try unregister_holder(rt, state, holder);
    const callback = argument(call, 1);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
    }
    // Node's _destroy closes the handle and emits 'close' from the handle's close
    // callback, which libuv calls in its close phase, after the poll and check phases,
    // with hadError: true when an error closed a connecting or connected socket, false
    // when a connected socket closed cleanly, and undefined when the socket never
    // connected. The socket waits in the state's closing list until then.
    const closing = try node_shared.state_get(rt, state, "closing");
    _ = try node_shared.array_push(rt, closing, holder);
    rt.io_closing += 1;
    assert(field_bool(rt, holder, "closed"));
    return undefined_value;
}

//
// The close hook the event loop calls in its close phase: emits the 'close' event of each
// socket in the state's closing list, the one destroyed last first, with its hadError
// value, and runs the ticks and microtasks after each, as node's MakeCallback does after a
// handle's close callback. A socket destroyed by one of these listeners waits for the next
// close phase, as libuv's does.
//
pub fn close_hook_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const closing = try node_shared.state_get(rt, state, "closing");
    const count = try node_shared.array_length(rt, closing);
    const due = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        _ = try node_shared.array_push(rt, due, try node_shared.array_at(rt, closing, index));
    }
    node_shared.state_set(rt, state, "closing", node_shared.make_array(rt));
    // libuv puts each closed handle at the front of its closing list, so the close phase
    // calls back the handle closed last first.
    index = 0;
    while (index < count) : (index += 1) {
        const holder = try node_shared.array_at(rt, due, count - 1 - index);
        assert(rt.io_closing > 0);
        rt.io_closing -= 1;
        const socket = field(rt, holder, "socket");
        assert(value_module.is_object(socket));
        _ = try emit(rt, socket, "close", &.{field(rt, holder, "closeHadError")});
        if (!try udp_wrap.after_callback(rt)) {
            // An unhandled rejection: the rest close in the next close phase, after the
            // event loop has reported it.
            const left = try node_shared.state_get(rt, state, "closing");
            // The ones not called back yet are the first count - 1 - index, kept in the
            // order they were destroyed.
            var rest: u64 = 0;
            while (rest < count - 1 - index) : (rest += 1) {
                _ = try node_shared.array_push(rt, left, try node_shared.array_at(rt, due, rest));
            }
            return undefined_value;
        }
    }
    return undefined_value;
}

//
// Closes a socket's handle and timer and marks it closed, without emitting
// anything: the stream's destroy emits error and close around this.
//
pub fn close_socket_handle(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const timer = field(rt, holder, "timer");
    if (value_module.is_object(timer)) {
        const clear_timeout = try node_shared.read_global(rt, "clearTimeout");
        _ = try call_value(rt, clear_timeout, undefined_value, &.{timer});
        set_field(rt, holder, "timer", undefined_value);
    }
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0) {
        _ = platform_module.socket_close(&rt.platform, handle);
        set_field_number(rt, holder, "handle", -1);
    }
    set_field_bool(rt, holder, "closed", true);
    // http2 consumer: a consuming session's pending write is cancelled, as libuv cancels
    // the writes of a closed handle.
    try http2_binding.socket_consumer_closed(rt, holder);
    set_field_bool(rt, holder, "connected", false);
    set_field_bool(rt, holder, "connecting", false);
    set_field_bool(rt, holder, "counted", false);
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        try set_property(rt, socket, "connecting", false_value);
    }
    assert(field_bool(rt, holder, "closed"));
}

//
// Reads what a readable socket holds and pushes it into the stream, ending
// the readable side at end of file and destroying the socket on an error, as
// node's read does.
//
pub fn read_socket(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = field(rt, holder, "state");
    const socket = field(rt, holder, "socket");
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    assert(handle >= 0);
    var buffer: [65536]u8 = undefined;
    while (field_bool(rt, holder, "wantRead") and !field_bool(rt, holder, "closed")) {
        var count: i64 = undefined;
        if (field_bool(rt, holder, "loopbackHeld")) {
            // The end of file or error loopback_fill read after the last chunk's bytes,
            // handled now, after that chunk, as the next read would have found it.
            count = @intFromFloat(field_number(rt, holder, "loopbackHeldResult"));
            set_field_bool(rt, holder, "loopbackHeld", false);
        } else {
            count = platform_module.socket_read(&rt.platform, handle, &buffer);
            if (count > 0) {
                count = @intCast(loopback_fill(rt, holder, handle, &buffer, @intCast(count)));
            }
        }
        if (count < 0) {
            const code: i32 = @intCast(-count);
            if (errno_number(rt, code) == 11) {
                if (loopback_read_more(rt, holder, handle)) {
                    continue;
                }
                return;
            }
            const made = try make_socket_error(

                rt,

                code,

                "read",

                undefined_value,

                -1,

                undefined_value,

            );
            _ = try call_method(rt, socket, "destroy", &.{made});
            return;
        }
        if (count == 0) {
            // onStreamRead at end of file: push(null) and read(0). The write side ends
            // when 'end' is emitted, for a socket that does not allow half open, and
            // autoDestroy destroys the socket once both sides are done.
            set_field_bool(rt, holder, "readEnded", true);
            set_field_bool(rt, holder, "wantRead", false);
            _ = try call_method(rt, socket, "push", &.{null_value});
            _ = try call_method(rt, socket, "read", &.{value_module.from_number(0)});
            return;
        }
        const total = field_number(rt, holder, "bytesRead") + @as(f64, @floatFromInt(count));
        set_field_number(rt, holder, "bytesRead", total);
        // http2 consumer: a consuming Http2Session takes the bytes natively and the socket
        // emits no 'data'; the end and read errors still go the socket's way below.
        if (value_module.is_object(field(rt, holder, "consumer"))) {
            try http2_binding.socket_consumer_read(rt, holder, buffer[0..@intCast(count)]);
            continue;
        }
        try reset_socket_timer(rt, holder);
        const chunk = try buffer_from_bytes(rt, state, buffer[0..@intCast(count)]);
        const wants_more = try call_method(rt, socket, "push", &.{chunk});
        if (wants_more == false_value) {
            set_field_bool(rt, holder, "wantRead", false);
            return;
        }
        // node's onStreamRead runs through MakeCallback for each chunk libuv reads, so the
        // ticks and microtasks the chunk's 'data' listeners queued run before the next read.
        if (!try udp_wrap.after_callback(rt)) {
            return;
        }
    }
}

//
// Starts a socket connecting to the endpoint its holder holds: opens the
// handle and begins the connect, which the poll hook finishes. A unix path
// connects at once or fails. Returns an errno, or zero when the connect is
// under way or done.
//
pub fn begin_connect(
    rt: *Runtime,
    holder: Value,
    endpoint: *const platform_module.SocketEndpoint,
) Thrown!i32 {
    assert(value_module.is_object(holder));
    assert(endpoint.family <= 6);
    const handle = platform_module.socket_open(&rt.platform, endpoint.family);
    if (handle < 0) {
        return @intCast(-handle);
    }
    set_field_number(rt, holder, "handle", @floatFromInt(handle));
    store_endpoint(rt, holder, "remote", endpoint);
    const local_address = field(rt, holder, "localBindAddress");
    const local_port = field_number(rt, holder, "localBindPort");
    if (value_module.is_string(local_address) or local_port > 0) {
        var local_endpoint = std.mem.zeroes(platform_module.SocketEndpoint);
        local_endpoint.family = endpoint.family;
        if (local_port > 0 and local_port < 65536) {
            local_endpoint.port = @intFromFloat(local_port);
        }
        if (value_module.is_string(local_address)) {
            var local_bytes = text_bytes(rt, local_address);
            defer local_bytes.deinit(runtime_state.system_allocator(rt));
            if (net_core.parse_address(local_bytes.items)) |parsed| {
                local_endpoint = endpoint_of(parsed, local_endpoint.port);
            }
        }
        const bind_code = platform_module.socket_bind(
            &rt.platform,
            handle,
            &local_endpoint,
            reuse_address(rt, true),
            false,
        );
        if (bind_code != 0) {
            _ = platform_module.socket_close(&rt.platform, handle);
            set_field_number(rt, holder, "handle", -1);
            set_field(rt, holder, "failSyscall", node_shared.text_value(rt, "bind"));
            return -bind_code;
        }
    }
    const code = platform_module.socket_connect(&rt.platform, handle, endpoint);
    if (code == 0 or errno_number(rt, -code) == 115) {
        loopback_note_port(rt, holder, handle);
        loopback_note_connect(rt, holder, endpoint);
    }
    if (code == 0) {
        try complete_connect(rt, holder);
        return 0;
    }
    if (errno_number(rt, -code) == 115) {
        return 0;
    }
    _ = platform_module.socket_close(&rt.platform, handle);
    set_field_number(rt, holder, "handle", -1);
    return -code;
}

//
// Finishes a socket's connect: records the local endpoint, applies noDelay
// and keepAlive, emits 'connect' and calls the connect callback, then sends
// any pending write and runs a waiting final step.
//
pub fn complete_connect(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const socket = field(rt, holder, "socket");
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    assert(handle >= 0);
    set_field_bool(rt, holder, "connecting", false);
    set_field_bool(rt, holder, "connected", true);
    set_field(rt, holder, "closeHadError", false_value);
    try set_property(rt, socket, "connecting", false_value);
    var local = std.mem.zeroes(platform_module.SocketEndpoint);
    if (platform_module.socket_local_endpoint(&rt.platform, handle, &local) == 0) {
        store_endpoint(rt, holder, "local", &local);
    }
    var remote = std.mem.zeroes(platform_module.SocketEndpoint);
    if (platform_module.socket_remote_endpoint(&rt.platform, handle, &remote) == 0) {
        store_endpoint(rt, holder, "remote", &remote);
    }
    if (field_bool(rt, holder, "noDelay")) {
        _ = platform_module.socket_set_no_delay(&rt.platform, handle, true);
    }
    if (field_bool(rt, holder, "keepAlive")) {
        const delay: u32 = @intFromFloat(field_number(rt, holder, "keepAliveDelay"));
        _ = platform_module.socket_set_keep_alive(&rt.platform, handle, true, delay);
    }
    try reset_socket_timer(rt, holder);
    _ = try emit(rt, socket, "connect", &.{});
    // The socket need not still be connected here: a 'connect' listener may destroy it,
    // and a write that fails destroys it too. node's afterConnect checks nothing after
    // the event either, and the write and the final both do nothing on a closed socket.
    try flush_socket_write(rt, holder);
    try finish_socket_final(rt, holder);
}

//
// Fails a socket's connect with a system error: destroys the socket with it,
// as node destroys a socket whose connect fails, after the 'lookup' and
// error fields node sets.
//
pub fn fail_connect(rt: *Runtime, holder: Value, code: i32) Thrown!void {
    assert(value_module.is_object(holder));
    assert(code > 0);
    const socket = field(rt, holder, "socket");
    const address = field(rt, holder, "remoteAddress");
    const port = field_number(rt, holder, "port");
    const path = field(rt, holder, "path");
    var syscall: []const u8 = "connect";
    const fail_syscall = field(rt, holder, "failSyscall");
    if (value_module.is_string(fail_syscall)) {
        syscall = "bind";
    }
    const made = try make_socket_error(rt, code, syscall, address, port, path);
    const host = field(rt, holder, "host");
    if (value_module.is_string(host)) {
        try set_property(rt, made, "hostname", host);
    }
    set_field(rt, holder, "closeHadError", true_value);
    _ = try call_method(rt, socket, "destroy", &.{made});
}

//
// Resolves a connecting socket's host and starts connecting to the first
// address, emitting 'lookup' as node does. The addresses are kept in the
// holder so a failed attempt can try the next when autoSelectFamily is on.
//
pub fn resolve_and_connect(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = field(rt, holder, "state");
    const socket = field(rt, holder, "socket");
    const host_value = field(rt, holder, "host");
    const port: u32 = @intFromFloat(field_number(rt, holder, "port"));
    var host_bytes = text_bytes(rt, host_value);
    defer host_bytes.deinit(runtime_state.system_allocator(rt));
    var family_hint: u32 = @intFromFloat(field_number(rt, holder, "family"));
    if (net_core.parse_address(host_bytes.items)) |parsed| {
        family_hint = @intFromEnum(parsed.family);
        const endpoint = endpoint_of(parsed, port);
        const code = try begin_connect(rt, holder, &endpoint);
        if (code != 0) {
            try fail_connect(rt, holder, code);
        }
        return;
    }
    var endpoints: [16]platform_module.SocketEndpoint = undefined;
    var count: u32 = 0;
    const code = platform_module.socket_resolve(
        &rt.platform,
        host_bytes.items,
        port,
        family_hint,
        &endpoints,
        &count,
    );
    if (code != 0 or count == 0) {
        var lookup_error = code;
        if (lookup_error == 0) {
            lookup_error = -2;
        }
        const made = try make_lookup_error(rt, -lookup_error, host_value);
        _ = try emit(rt, socket, "lookup", &.{
            made,
            undefined_value,
            undefined_value,
            host_value,
        });
        set_field(rt, holder, "closeHadError", true_value);
        _ = try call_method(rt, socket, "destroy", &.{made});
        return;
    }
    const addresses = node_shared.make_array(rt);
    var index: u32 = 0;
    while (index < count) {
        const record = make_record(rt);
        store_endpoint(rt, record, "remote", &endpoints[index]);
        set_field_number(rt, record, "family", @floatFromInt(endpoints[index].family));
        set_field_number(rt, record, "port", @floatFromInt(endpoints[index].port));
        var byte_index: u32 = 0;
        while (byte_index < 16) {
            var name_buffer: [8]u8 = undefined;
            const name = std.fmt.bufPrint(&name_buffer, "b{d}", .{byte_index}) catch unreachable;
            set_field_number(rt, record, name, @floatFromInt(endpoints[index].bytes[byte_index]));
            byte_index += 1;
        }
        _ = try node_shared.array_push(rt, addresses, record);
        index += 1;
    }
    set_field(rt, holder, "addresses", addresses);
    set_field_number(rt, holder, "addressIndex", 0);
    const first = try node_shared.array_at(rt, addresses, 0);
    const lookup_callback = field(rt, holder, "lookup");
    if (is_function(lookup_callback)) {
        const family_value = value_module.from_number(field_number(rt, first, "family"));
        _ = try call_value(rt, lookup_callback, socket, &.{
            null_value,
            field(rt, first, "remoteAddress"),
            family_value,
        });
    }
    _ = state;
    try connect_next_address(rt, holder);
}

//
// Makes node's name lookup error: getaddrinfo ENOTFOUND with the hostname,
// in the form node gives a failed connect lookup.
//
pub fn make_lookup_error(rt: *Runtime, code: i32, host: Value) Thrown!Value {
    assert(code > 0);
    assert(value_module.is_string(host));
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, "getaddrinfo ENOTFOUND ") catch out_of_memory(rt);
    var host_bytes = text_bytes(rt, host);
    defer host_bytes.deinit(gpa);
    message.appendSlice(gpa, host_bytes.items) catch out_of_memory(rt);
    const constructor = try node_shared.read_global(rt, "Error");
    const text = text_from_bytes(rt, message.items);
    const made = try function.construct(rt, constructor, &.{text}, constructor);
    assert(value_module.is_object(made));
    try set_property(rt, made, "errno", value_module.from_number(-3008));
    try set_property(rt, made, "code", node_shared.text_value(rt, "ENOTFOUND"));
    try set_property(rt, made, "syscall", node_shared.text_value(rt, "getaddrinfo"));
    try set_property(rt, made, "hostname", host);
    return made;
}

//
// Starts connecting to the next resolved address of a socket, or fails the
// connect when every address has been tried. The attempt deadline is set
// from the autoSelectFamily attempt timeout.
//
pub fn connect_next_address(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = field(rt, holder, "state");
    const addresses = field(rt, holder, "addresses");
    const index: u64 = @intFromFloat(field_number(rt, holder, "addressIndex"));
    const length = try node_shared.array_length(rt, addresses);
    if (index >= length) {
        const code: i32 = @intFromFloat(field_number(rt, holder, "lastConnectError"));
        var failure_code: i32 = 111;
        if (code > 0) {
            failure_code = code;
        }
        try fail_connect(rt, holder, failure_code);
        return;
    }
    const record = try node_shared.array_at(rt, addresses, index);
    var endpoint = std.mem.zeroes(platform_module.SocketEndpoint);
    endpoint.family = @intFromFloat(field_number(rt, record, "family"));
    endpoint.port = @intFromFloat(field_number(rt, record, "port"));
    var byte_index: u32 = 0;
    while (byte_index < 16) {
        var name_buffer: [8]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buffer, "b{d}", .{byte_index}) catch unreachable;
        endpoint.bytes[byte_index] = @intFromFloat(field_number(rt, record, name));
        byte_index += 1;
    }
    if (!is_function(field(rt, holder, "lookup"))) {
        // Node emits 'lookup' for each address it tries, in the order it
        // tries them, when the host was a name it resolved.
        const socket = field(rt, holder, "socket");
        _ = try emit(rt, socket, "lookup", &.{
            null_value,
            field(rt, record, "remoteAddress"),
            value_module.from_number(field_number(rt, record, "family")),
            field(rt, holder, "host"),
        });
    }
    const timeout = field_number(rt, state, "autoSelectFamilyAttemptTimeout");
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    const deadline = now + @as(u64, @intFromFloat(timeout)) * std.time.ns_per_ms;
    set_field_number(rt, holder, "attemptDeadline", @floatFromInt(deadline));
    const code = try begin_connect(rt, holder, &endpoint);
    if (code != 0) {
        set_field_number(rt, holder, "lastConnectError", @floatFromInt(code));
        set_field_number(rt, holder, "addressIndex", @floatFromInt(index + 1));
        if (field_bool(rt, state, "autoSelectFamily")) {
            try connect_next_address(rt, holder);
            return;
        }
        try fail_connect(rt, holder, code);
    }
}

//
// Accepts every connection a listening server holds, making a Socket for
// each, applying the server's options and emitting 'connection', as node's
// onconnection does. A blocked address is destroyed without an event.
//
pub fn accept_connections(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = field(rt, holder, "state");
    const server = field(rt, holder, "server");
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    assert(handle >= 0);
    // A 'connection' listener may close the server, which takes its handle away
    // (server_close_body sets it to -1 before the holder is marked closed), so the
    // loop stops once the handle it accepts on is no longer the server's.
    while (!field_bool(rt, holder, "closed") and
        field_number(rt, holder, "handle") == @as(f64, @floatFromInt(handle)))
    {
        var remote = std.mem.zeroes(platform_module.SocketEndpoint);
        const accepted = platform_module.socket_accept(&rt.platform, handle, &remote);
        if (accepted < 0) {
            const code: i32 = @intCast(-accepted);
            if (errno_number(rt, code) == 11) {
                return;
            }
            const made = try make_socket_error(

                rt,

                code,

                "accept",

                undefined_value,

                -1,

                undefined_value,

            );
            _ = try emit(rt, server, "error", &.{made});
            return;
        }
        const max_connections = try property(rt, server, "maxConnections");
        const connections = field_number(rt, holder, "connections");
        if (value_module.is_number(max_connections)) {
            const limit = value_module.to_number_unchecked(max_connections);
            if (limit > 0 and connections >= limit) {
                _ = platform_module.socket_close(&rt.platform, accepted);
                continue;
            }
        }
        const block_list = field(rt, holder, "blockList");
        if (value_module.is_object(block_list) and remote.family != 0) {
            var family: net_core.Family = .ipv4;
            if (remote.family == 6) {
                family = .ipv6;
            }
            const address = net_core.Address{ .family = family, .bytes = remote.bytes };
            var buffer: [64]u8 = undefined;
            const text = net_core.format_address(address, &buffer);
            var family_name: []const u8 = "ipv4";
            if (remote.family == 6) {
                family_name = "ipv6";
            }
            const blocked = try call_method(rt, block_list, "check", &.{
                node_shared.text_value(rt, text),
                node_shared.text_value(rt, family_name),
            });
            if (blocked == true_value) {
                _ = platform_module.socket_close(&rt.platform, accepted);
                continue;
            }
        }
        const options = object.create_plain_object(rt);
        var half_open_value = false_value;
        if (field_bool(rt, holder, "allowHalfOpen")) {
            half_open_value = true_value;
        }
        try set_property(rt, options, "allowHalfOpen", half_open_value);
        const high_water = field(rt, holder, "highWaterMark");
        if (high_water != undefined_value) {
            try set_property(rt, options, "highWaterMark", high_water);
        }
        const socket = try make_socket(rt, state, options);
        const socket_holder = try socket_holder_of(rt, state, socket);
        set_field_number(rt, socket_holder, "handle", @floatFromInt(accepted));
        set_field_bool(rt, socket_holder, "connected", true);
        set_field(rt, socket_holder, "closeHadError", false_value);
        set_field_bool(rt, socket_holder, "counted", true);
        set_field(rt, socket_holder, "server", holder);
        // macOS: one of the connects this program started to the listener has arrived.
        loopback_note_port(rt, socket_holder, accepted);
        const awaited = field_number(rt, holder, "loopbackConnects");
        if (awaited > 0) {
            set_field_number(rt, holder, "loopbackConnects", awaited - 1);
        }
        store_endpoint(rt, socket_holder, "remote", &remote);
        var local = std.mem.zeroes(platform_module.SocketEndpoint);
        if (platform_module.socket_local_endpoint(&rt.platform, accepted, &local) == 0) {
            store_endpoint(rt, socket_holder, "local", &local);
        }
        if (field_bool(rt, holder, "noDelay")) {
            _ = platform_module.socket_set_no_delay(&rt.platform, accepted, true);
            set_field_bool(rt, socket_holder, "noDelay", true);
        }
        if (field_bool(rt, holder, "keepAlive")) {
            const delay: u32 = @intFromFloat(field_number(rt, holder, "keepAliveInitialDelay"));
            _ = platform_module.socket_set_keep_alive(&rt.platform, accepted, true, delay);
            set_field_bool(rt, socket_holder, "keepAlive", true);
        }
        try set_property(rt, socket, "server", server);
        try set_property(rt, socket, "_server", server);
        set_field_number(rt, holder, "connections", connections + 1);
        if (!field_bool(rt, holder, "pauseOnConnect")) {
            // Node starts reading an accepted socket at once, buffering
            // what arrives until a data listener flows it, so the end of
            // the connection is seen even with no listener.
            set_field_bool(rt, socket_holder, "wantRead", true);
        }
        try recount_io(rt, state);
        if (field_bool(rt, holder, "pauseOnConnect")) {
            _ = try call_method(rt, socket, "pause", &.{});
        }
        _ = try emit(rt, server, "connection", &.{socket});
        // node calls onconnection through MakeCallback for each socket it accepts, so the
        // ticks and microtasks a 'connection' listener queued run before the next accept.
        if (!try udp_wrap.after_callback(rt)) {
            return;
        }
    }
}

//
// Returns the holder record of a socket, through the WeakMap the state
// holds.
//
pub fn socket_holder_of(rt: *Runtime, state: Value, socket: Value) Thrown!Value {
    assert(value_module.is_object(socket));
    const holders = try node_shared.state_get(rt, state, "socketHolders");
    const holder = try node_shared.call_weak_map(rt, holders, "get", &.{socket});
    assert(value_module.is_object(holder));
    return holder;
}

//
// Returns the holder record of a server, through the WeakMap the state
// holds.
//
pub fn server_holder_of(rt: *Runtime, state: Value, server: Value) Thrown!Value {
    assert(value_module.is_object(server));
    const holders = try node_shared.state_get(rt, state, "serverHolders");
    const holder = try node_shared.call_weak_map(rt, holders, "get", &.{server});
    assert(value_module.is_object(holder));
    return holder;
}

//
// Emits a server's 'close' when it has stopped listening and its last
// connection has gone, calling the close callback, as node's
// _emitCloseIfDrained does.
//
pub fn maybe_emit_server_close(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (!field_bool(rt, holder, "closing")) {
        return;
    }
    if (field_number(rt, holder, "connections") > 0) {
        return;
    }
    if (field_bool(rt, holder, "closeEmitted")) {
        return;
    }
    set_field_bool(rt, holder, "closeEmitted", true);
    const state = field(rt, holder, "state");
    const server = field(rt, holder, "server");
    try unregister_holder(rt, state, holder);
    _ = try emit(rt, server, "close", &.{});
    const callback = field(rt, holder, "closeCallback");
    set_field(rt, holder, "closeCallback", undefined_value);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, server, &.{});
    }
}

//
// Fails a server's listen with `made`: the server is not listening and no
// longer keeps the event loop alive, and 'error' is emitted, as node emits
// it for a listen that cannot start.
//
pub fn fail_listen(rt: *Runtime, holder: Value, made: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_object(made));
    const state = field(rt, holder, "state");
    const server = field(rt, holder, "server");
    set_field_bool(rt, holder, "listening", false);
    set_field_bool(rt, holder, "counted", false);
    set_field_number(rt, holder, "handle", -1);
    try recount_io(rt, state);
    _ = try emit(rt, server, "error", &.{made});
}

//
// Starts a server listening on a bound socket it adopted: the handle is
// already bound, so only listen remains, then 'listening' and the listen
// callback, as node gives for listen(boundSocket).
//
pub fn begin_listen_bound(rt: *Runtime, holder: Value, bound_holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_object(bound_holder));
    const state = field(rt, holder, "state");
    const server = field(rt, holder, "server");
    const handle: i64 = @intFromFloat(field_number(rt, bound_holder, "handle"));
    assert(handle >= 0);
    const backlog: u32 = @intFromFloat(field_number(rt, holder, "backlog"));
    const code = platform_module.socket_listen(&rt.platform, handle, backlog);
    if (code != 0) {
        _ = platform_module.socket_close(&rt.platform, handle);
        const path_value = field(rt, bound_holder, "path");
        const is_path = value_module.is_string(path_value);
        const made = try make_listen_error(
            rt,
            udp_wrap.platform_code(rt, code),
            if (is_path) path_value else field(rt, bound_holder, "localAddress"),
            if (is_path) -1 else field_number(rt, bound_holder, "localPort"),
        );
        try fail_listen(rt, holder, made);
        return;
    }
    set_field_number(rt, holder, "handle", @floatFromInt(handle));
    set_field_number(rt, holder, "family", field_number(rt, bound_holder, "family"));
    set_field(rt, holder, "path", field(rt, bound_holder, "path"));
    set_field_bool(rt, holder, "listening", true);
    set_field_bool(rt, holder, "counted", true);
    var local = std.mem.zeroes(platform_module.SocketEndpoint);
    if (platform_module.socket_local_endpoint(&rt.platform, handle, &local) == 0) {
        store_endpoint(rt, holder, "local", &local);
        set_field_number(rt, holder, "port", @floatFromInt(local.port));
    }
    try recount_io(rt, state);
    _ = try emit(rt, server, "listening", &.{});
    // A listening listener may close the server before returning.
}

//
// The error a server's 'error' event gives when listen fails with the negative libuv code
// `code`: node's UVExceptionWithHostPort, "listen EADDRINUSE: address already in use
// 127.0.0.1:80", with code, errno, syscall and address, and with port unless it is 0. For a unix
// path `address` is the path and `port` is -1, as setupListenHandle gives them.
//
pub fn make_listen_error(rt: *Runtime, code: i32, address: Value, port: f64) Thrown!Value {
    assert(code < 0);
    const made = try node_errors.make_uv_exception_with_host_port(
        rt,
        value_module.from_number(@floatFromInt(code)),
        node_shared.text_value(rt, "listen"),
        address,
        value_module.from_number(port),
    );
    assert(value_module.is_object(made));
    return made;
}

//
// What open_server_handle gives: a bound socket's handle, or the negative error the platform
// layer gave in `code`, with a handle of -1.
//
pub const ServerHandle = struct {
    //
    // The bound socket, or -1 when opening or binding it failed.
    //
    handle: i64,

    //
    // The platform layer's error, negative, or 0 when the socket is bound.
    //
    code: i64,
};

//
// Opens a socket for `endpoint` and binds it, as node's createServerHandle does with an address,
// closing the socket again when the bind fails.
//
pub fn open_server_handle(
    rt: *Runtime,
    endpoint: *const platform_module.SocketEndpoint,
    reuse: bool,
    ipv6_only: bool,
) ServerHandle {
    const handle = platform_module.socket_open(&rt.platform, endpoint.family);
    if (handle < 0) {
        return .{ .handle = -1, .code = handle };
    }
    const code = platform_module.socket_bind(&rt.platform, handle, endpoint, reuse, ipv6_only);
    if (code != 0) {
        _ = platform_module.socket_close(&rt.platform, handle);
        return .{ .handle = -1, .code = code };
    }
    return .{ .handle = handle, .code = 0 };
}

//
// Returns whether the platform layer's negative error `code` says the address is in use, which
// libuv's uv__tcp_bind keeps for listen to report instead of failing the bind.
//
pub fn is_address_in_use(rt: *Runtime, code: i64) bool {
    assert(code < 0);
    const linux_address_in_use = 98;
    return errno_number(rt, @intCast(-code)) == linux_address_in_use;
}

//
// Starts a server listening on the endpoint its holder holds: opens, binds
// and listens, emitting 'listening' and calling the listen callback, or
// emitting 'error' with the system error, as node's setupListenHandle does. A
// server given no host binds the unspecified IPv6 address, or the unspecified
// IPv4 address when that fails, as on a machine without IPv6. A unix
// path that exists is unlinked first when the server asks, as node's
// exclusive handling does for a stale socket file.
//
pub fn begin_listen(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = field(rt, holder, "state");
    const server = field(rt, holder, "server");
    const bound_holder = field(rt, holder, "boundHolder");
    if (value_module.is_object(bound_holder)) {
        try begin_listen_bound(rt, holder, bound_holder);
        return;
    }
    const family: u32 = @intFromFloat(field_number(rt, holder, "family"));
    var address_value = field(rt, holder, "address");
    const error_port = field_number(rt, holder, "port");
    var endpoint = std.mem.zeroes(platform_module.SocketEndpoint);
    endpoint.family = family;
    // A unix path's holder keeps the port -1, as node's listen does for a pipe, so the port
    // is read only for an address; the path's endpoint has none.
    if (family != 0) {
        endpoint.port = @intFromFloat(@max(error_port, 0));
    }
    // Only a server given no host tries IPv4 after IPv6.
    const is_unspecified = family == 6 and !value_module.is_string(address_value);
    if (family == 0) {
        address_value = field(rt, holder, "path");
        var path_bytes = text_bytes(rt, address_value);
        defer path_bytes.deinit(runtime_state.system_allocator(rt));
        endpoint = endpoint_of_socket_path(rt, path_bytes.items) orelse {
            // node binds a pipe with UV_PIPE_NO_TRUNCATE, so a path too long is EINVAL.
            const linux_invalid_argument = 22;
            const too_long_code = udp_wrap.uv_code(rt, -linux_invalid_argument);
            try fail_listen(rt, holder, try make_listen_error(rt, too_long_code, address_value, error_port));
            return;
        };
        if (!field_bool(rt, holder, "exclusive")) {
            unlink_socket_path(rt, path_bytes.items);
        }
    } else if (value_module.is_string(address_value)) {
        var address_bytes = text_bytes(rt, address_value);
        defer address_bytes.deinit(runtime_state.system_allocator(rt));
        if (net_core.parse_address(address_bytes.items)) |parsed| {
            endpoint = endpoint_of(parsed, endpoint.port);
        }
    } else {
        address_value = node_shared.text_value(rt, if (family == 6) "::" else "0.0.0.0");
    }
    const reuse = reuse_address(rt, !field_bool(rt, holder, "exclusive"));
    const ipv6_only = field_bool(rt, holder, "ipv6Only");
    var opened = open_server_handle(rt, &endpoint, reuse, ipv6_only);
    if (is_unspecified and opened.code != 0 and !is_address_in_use(rt, opened.code)) {
        address_value = node_shared.text_value(rt, "0.0.0.0");
        endpoint.family = 4;
        set_field_number(rt, holder, "family", 4);
        opened = open_server_handle(rt, &endpoint, reuse, ipv6_only);
    }
    const handle = opened.handle;
    var code = opened.code;
    if (code == 0) {
        const backlog: u32 = @intFromFloat(field_number(rt, holder, "backlog"));
        code = platform_module.socket_listen(&rt.platform, handle, backlog);
        if (code != 0) {
            _ = platform_module.socket_close(&rt.platform, handle);
        }
    }
    if (code != 0) {
        const linux_no_entry = 2;
        const linux_access = 13;
        // libuv turns ENOENT for a pipe into EACCES, for compatibility with Windows.
        const listen_code = if (family == 0 and errno_number(rt, @intCast(-code)) == linux_no_entry)
            udp_wrap.uv_code(rt, -linux_access)
        else
            udp_wrap.platform_code(rt, code);
        try fail_listen(rt, holder, try make_listen_error(rt, listen_code, address_value, error_port));
        return;
    }
    set_field_number(rt, holder, "handle", @floatFromInt(handle));
    set_field_bool(rt, holder, "listening", true);
    set_field_bool(rt, holder, "counted", true);
    var local = std.mem.zeroes(platform_module.SocketEndpoint);
    if (platform_module.socket_local_endpoint(&rt.platform, handle, &local) == 0) {
        store_endpoint(rt, holder, "local", &local);
        set_field_number(rt, holder, "port", @floatFromInt(local.port));
    }
    try recount_io(rt, state);
    _ = try emit(rt, server, "listening", &.{});
    // A listening listener may close the server before returning.
}

//
// Adds the nanoseconds since `started`, read before a poll wait, to the
// event loop idle time nodeTiming.idleTime and eventLoopUtilization read,
// as node's loop counts its poll wait as idle. The work servicing what
// became ready runs after the wait and is not counted.
//
pub fn record_poll_idle(rt: *Runtime, started: u64) void {
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    assert(started > 0);
    if (now > started) {
        rt.milestones.loop_idle_nanoseconds += now - started;
    }
    assert(rt.milestones.loop_idle_nanoseconds >= 0);
}

//
// macOS: loopback data and connections reach this program's other socket a moment after the
// write or the connect, where Linux delivers them before the call returns. node's events then
// come in an order that changes from run to run on macOS, and so would jsn's. So on macOS jsn
// waits for what this program sent itself, and a poll or read sees what the same program sees
// on Linux: each socket keeps the bytes this program's other end wrote to it
// (`loopbackInbound`, against its `bytesRead`), each listener the connects this program started
// to it (`loopbackConnects`), and a connecting socket whether its listener is this program's
// (`loopbackConnecting`). The local port each socket got is in `loopbackPort`, kept apart from
// the endpoint fields the socket's getters read.
//
pub fn loopback_wait(rt: *const Runtime) bool {
    return rt.platform.os == .macos;
}

//
// The longest a poll or a read waits for this program's own data to arrive, in milliseconds.
// Loopback delivery takes microseconds; the limit only keeps a miscount from stopping the loop.
//
pub const loopback_wait_milliseconds: u64 = 100;

//
// Records the local port socket `handle` got in its holder, for matching the two ends of a
// connection within this program.
//
pub fn loopback_note_port(rt: *Runtime, holder: Value, handle: i64) void {
    assert(value_module.is_object(holder));
    if (!loopback_wait(rt)) {
        return;
    }
    var local = std.mem.zeroes(platform_module.SocketEndpoint);
    if (platform_module.socket_local_endpoint(&rt.platform, handle, &local) == 0) {
        set_field_number(rt, holder, "loopbackPort", @floatFromInt(local.port));
    }
}

//
// Returns the holder of the other end of `holder`'s connection when that end is a socket of
// this program, or null.
//
pub fn loopback_peer(rt: *Runtime, holder: Value) ?Value {
    assert(value_module.is_object(holder));
    const state = field(rt, holder, "state");
    if (!value_module.is_object(state)) {
        return null;
    }
    const local_port = field_number(rt, holder, "loopbackPort");
    const remote_port = field_number(rt, holder, "remotePort");
    if (local_port == 0 or remote_port == 0) {
        return null;
    }
    const holders = node_shared.state_get(rt, state, "holders") catch return null;
    const length = node_shared.array_length(rt, holders) catch return null;
    var index: u64 = 0;
    while (index < length) {
        const peer = node_shared.array_at(rt, holders, index) catch return null;
        index += 1;
        if (peer == holder or field_bool(rt, peer, "closed") or field_bool(rt, peer, "listening")) {
            continue;
        }
        if (field_number(rt, peer, "loopbackPort") == remote_port and
            field_number(rt, peer, "remotePort") == local_port)
        {
            return peer;
        }
    }
    return null;
}

//
// After `writer` wrote `count` bytes, adds them to what the other end awaits, when that end is
// a socket of this program.
//
pub fn loopback_note_written(rt: *Runtime, writer: Value, count: usize) void {
    assert(value_module.is_object(writer));
    if (!loopback_wait(rt) or count == 0) {
        return;
    }
    const peer = loopback_peer(rt, writer) orelse return;
    const inbound = field_number(rt, peer, "loopbackInbound") + @as(f64, @floatFromInt(count));
    set_field_number(rt, peer, "loopbackInbound", inbound);
}

//
// Returns how many of the bytes this program wrote to `holder` it has not read yet.
//
pub fn loopback_pending(rt: *Runtime, holder: Value) f64 {
    assert(value_module.is_object(holder));
    const pending = field_number(rt, holder, "loopbackInbound") - field_number(rt, holder, "bytesRead");
    return @max(pending, 0);
}

//
// After a connect to `endpoint` began, counts it on the listener it goes to when that
// listener is this program's.
//
pub fn loopback_note_connect(rt: *Runtime, holder: Value, endpoint: *const platform_module.SocketEndpoint) void {
    assert(value_module.is_object(holder));
    if (!loopback_wait(rt)) {
        return;
    }
    const state = field(rt, holder, "state");
    if (!value_module.is_object(state)) {
        return;
    }
    const holders = node_shared.state_get(rt, state, "holders") catch return;
    const length = node_shared.array_length(rt, holders) catch return;
    var index: u64 = 0;
    while (index < length) {
        const listener = node_shared.array_at(rt, holders, index) catch return;
        index += 1;
        if (!field_bool(rt, listener, "listening") or field_bool(rt, listener, "closed")) {
            continue;
        }
        if (field_number(rt, listener, "localPort") != @as(f64, @floatFromInt(endpoint.port))) {
            continue;
        }
        set_field_number(rt, listener, "loopbackConnects", field_number(rt, listener, "loopbackConnects") + 1);
        set_field_bool(rt, holder, "loopbackConnecting", true);
        return;
    }
}

//
// Returns the readiness bit a poll entry for `holder` waits for from this program's own other
// end, or zero when it waits for none.
//
pub fn loopback_expected(rt: *Runtime, holder: Value) u32 {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "listening")) {
        if (field_number(rt, holder, "loopbackConnects") > 0) {
            return platform_module.socket_poll_read;
        }
        return 0;
    }
    if (field_bool(rt, holder, "connecting")) {
        if (field_bool(rt, holder, "loopbackConnecting")) {
            return platform_module.socket_poll_write;
        }
        return 0;
    }
    if (field_bool(rt, holder, "connected") and field_bool(rt, holder, "wantRead") and
        loopback_pending(rt, holder) > 0)
    {
        return platform_module.socket_poll_read;
    }
    return 0;
}

//
// Polls again, for no longer than loopback_wait_milliseconds in all, until every entry that
// awaits this program's own data or connect has it, so the poll sees what a Linux poll sees.
//
pub fn loopback_settle(rt: *Runtime, polls: []platform_module.SocketPoll, owners: []const Value) void {
    assert(polls.len == owners.len);
    if (!loopback_wait(rt)) {
        return;
    }
    const started = platform_module.monotonic_nanoseconds(&rt.platform);
    while (true) {
        var waiting = false;
        for (polls, owners) |poll, holder| {
            if (field_bool(rt, holder, "closed") or field_bool(rt, holder, "udp")) {
                continue;
            }
            const expected = loopback_expected(rt, holder);
            if (expected != 0 and poll.ready & expected == 0) {
                waiting = true;
                break;
            }
        }
        if (!waiting) {
            return;
        }
        const now = platform_module.monotonic_nanoseconds(&rt.platform);
        if (now - started > loopback_wait_milliseconds * std.time.ns_per_ms) {
            return;
        }
        _ = platform_module.socket_poll(&rt.platform, polls, 1);
    }
}

//
// After a read put `first` bytes in `buffer`, waits for no longer than
// loopback_wait_milliseconds for the rest of what this program wrote to `holder` and reads it
// into the same buffer, while there is room, and returns how many bytes the buffer holds.
// On Linux one read takes every byte the program wrote before it, so a consumer that handles
// a chunk at a time, such as an http2 session draining its ticks after each, sees them in
// one chunk; on macOS those bytes can arrive a segment at a time, and without this the rest
// would come in a later chunk, after the ticks the first chunk queued. An end of file or an
// error read here is held in the holder (`loopbackHeld`, `loopbackHeldResult`) for
// read_socket to handle after this chunk.
//
pub fn loopback_fill(rt: *Runtime, holder: Value, handle: i64, buffer: []u8, first: usize) usize {
    assert(value_module.is_object(holder));
    assert(first > 0 and first <= buffer.len);
    if (!loopback_wait(rt)) {
        return first;
    }
    return loopback_fill_from(rt, holder, handle, buffer, first);
}

//
// The wait and the reads of loopback_fill, on any system. pub so the tests can run it where
// loopback_wait is false, since a socket on Linux holds every byte it was sent at once.
//
pub fn loopback_fill_from(rt: *Runtime, holder: Value, handle: i64, buffer: []u8, first: usize) usize {
    assert(value_module.is_object(holder));
    assert(first > 0 and first <= buffer.len);
    var count = first;
    var polls = [_]platform_module.SocketPoll{.{ .handle = handle, .wanted = platform_module.socket_poll_read, .ready = 0 }};
    const started = platform_module.monotonic_nanoseconds(&rt.platform);
    while (count < buffer.len and loopback_pending(rt, holder) > @as(f64, @floatFromInt(count))) {
        _ = platform_module.socket_poll(&rt.platform, &polls, 1);
        if (polls[0].ready != 0) {
            const more = platform_module.socket_read(&rt.platform, handle, buffer[count..]);
            if (more > 0) {
                count += @intCast(more);
                continue;
            }
            if (more == 0 or errno_number(rt, @intCast(-more)) != 11) {
                set_field_bool(rt, holder, "loopbackHeld", true);
                set_field_number(rt, holder, "loopbackHeldResult", @floatFromInt(more));
                return count;
            }
        }
        const now = platform_module.monotonic_nanoseconds(&rt.platform);
        if (now - started > loopback_wait_milliseconds * std.time.ns_per_ms) {
            return count;
        }
    }
    assert(count <= buffer.len);
    return count;
}

//
// After a read found no more data, waits for no longer than loopback_wait_milliseconds for the
// rest of what this program wrote to `holder`, and returns whether more can be read.
//
pub fn loopback_read_more(rt: *Runtime, holder: Value, handle: i64) bool {
    assert(value_module.is_object(holder));
    if (!loopback_wait(rt) or loopback_pending(rt, holder) == 0) {
        return false;
    }
    var polls = [_]platform_module.SocketPoll{.{ .handle = handle, .wanted = platform_module.socket_poll_read, .ready = 0 }};
    const started = platform_module.monotonic_nanoseconds(&rt.platform);
    while (true) {
        _ = platform_module.socket_poll(&rt.platform, &polls, 1);
        if (polls[0].ready != 0) {
            return true;
        }
        const now = platform_module.monotonic_nanoseconds(&rt.platform);
        if (now - started > loopback_wait_milliseconds * std.time.ns_per_ms) {
            return false;
        }
    }
}

//
// The poll hook the event loop calls once a turn with the longest it may
// wait, in milliseconds, or -1 to wait until a socket is ready. It starts
// pending listens and connects, polls the open sockets and servers, and
// services what became ready: accepts, finished connects, reads and pending
// writes, as node's poll phase does.
//
pub fn poll_hook_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    var wait_milliseconds: i32 = -1;
    if (value_module.is_number(argument(call, 0))) {
        wait_milliseconds = @intFromFloat(value_module.to_number_unchecked(argument(call, 0)));
    }
    const started = try start_pending(rt, state);
    if (started == .stopped) {
        return undefined_value;
    }
    const waiting = try node_shared.state_get(rt, state, "pending");
    // A listen that started may have run 'listening' listeners, which can queue a timer, an
    // immediate or more work for the loop that the wait the loop asked for does not know of,
    // so this turn's poll does not wait, and the loop goes round once more first.
    if (started == .listened or try node_shared.array_length(rt, waiting) > 0) {
        // A deferred connect starts next turn, so this poll must not wait
        // for the connection it has not made yet.
        wait_milliseconds = 0;
    }
    const holders = try node_shared.state_get(rt, state, "holders");
    const length = try node_shared.array_length(rt, holders);
    const gpa = runtime_state.system_allocator(rt);
    var polls: std.ArrayList(platform_module.SocketPoll) = .empty;
    defer polls.deinit(gpa);
    var owners: std.ArrayList(Value) = .empty;
    defer owners.deinit(gpa);
    runtime_state.root_values(rt, &owners.items);
    defer runtime_state.unroot_values(rt, &owners.items);
    var index: u64 = 0;
    while (index < length) {
        const holder = try node_shared.array_at(rt, holders, index);
        index += 1;
        const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
        if (handle < 0 or field_bool(rt, holder, "closed")) {
            continue;
        }
        var wanted: u32 = 0;
        if (field_bool(rt, holder, "udp")) {
            // A node:dgram handle registered here, so one wait serves the UDP
            // and TCP sockets, as libuv's poll phase does.
            wanted = try udp_wrap.poll_wanted(rt, holder);
        }
        if (field_bool(rt, holder, "listening")) {
            wanted |= platform_module.socket_poll_read;
        }
        if (field_bool(rt, holder, "connecting")) {
            wanted |= platform_module.socket_poll_write;
        }
        if (field_bool(rt, holder, "connected") and field_bool(rt, holder, "wantRead")) {
            wanted |= platform_module.socket_poll_read;
        }
        if (value_module.is_object(field(rt, holder, "writeChunk")) and
            field_bool(rt, holder, "connected"))
        {
            wanted |= platform_module.socket_poll_write;
        }
        // http2 consumer: the rest of a consuming session's write.
        if (value_module.is_object(field(rt, holder, "consumerChunk")) and
            field_bool(rt, holder, "connected"))
        {
            wanted |= platform_module.socket_poll_write;
        }
        if (wanted == 0) {
            continue;
        }
        polls.append(gpa, .{ .handle = handle, .wanted = wanted, .ready = 0 }) catch {
            out_of_memory(rt);
        };
        owners.append(gpa, holder) catch out_of_memory(rt);
    }
    if (polls.items.len == 0) {
        if (wait_milliseconds > 0) {
            const nanoseconds = @as(u64, @intCast(wait_milliseconds)) * std.time.ns_per_ms;
            const wait_started = platform_module.monotonic_nanoseconds(&rt.platform);
            platform_module.sleep_nanoseconds(&rt.platform, nanoseconds);
            record_poll_idle(rt, wait_started);
        } else if (wait_milliseconds < 0) {
            // Referenced sockets keep the loop alive but none wants
            // reading or writing, as a paused socket does not: wait a
            // turn instead of spinning, until a timer or signal the loop
            // also waits for changes what is wanted.
            const wait_started = platform_module.monotonic_nanoseconds(&rt.platform);
            platform_module.sleep_nanoseconds(&rt.platform, 10 * std.time.ns_per_ms);
            record_poll_idle(rt, wait_started);
        }
        return undefined_value;
    }
    const wait = poll_wait_milliseconds(rt, state, wait_milliseconds);
    const poll_started = platform_module.monotonic_nanoseconds(&rt.platform);
    _ = platform_module.socket_poll(&rt.platform, polls.items, wait);
    record_poll_idle(rt, poll_started);
    loopback_settle(rt, polls.items, owners.items);
    for (polls.items, owners.items) |poll, holder| {
        if (poll.ready == 0) {
            continue;
        }
        if (field_bool(rt, holder, "closed")) {
            continue;
        }
        try __poll_hook_service(rt, holder, poll.ready);
        // libuv calls each ready socket's callback through node's MakeCallback, which runs
        // the ticks and microtasks it queued before the next socket's callback.
        if (!try udp_wrap.after_callback(rt)) {
            return undefined_value;
        }
    }
    try expire_connect_attempts(rt, state);
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Services one socket or server the poll found ready, with the readiness bits `ready`:
// accepts its connections, finishes its connect, writes what is waiting or reads, as
// node's poll phase does.
//
pub fn __poll_hook_service(rt: *Runtime, holder: Value, ready: u32) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "udp")) {
        try udp_wrap.poll_ready(rt, holder, ready);
        return;
    }
    if (field_bool(rt, holder, "listening")) {
        try accept_connections(rt, holder);
        return;
    }
    if (field_bool(rt, holder, "connecting")) {
        try finish_connect_attempt(rt, holder);
        return;
    }
    if (ready & platform_module.socket_poll_write != 0) {
        try flush_socket_write(rt, holder);
        // http2 consumer: writes the rest of a consuming session's write.
        if (!field_bool(rt, holder, "closed")) {
            try http2_binding.socket_consumer_flush(rt, holder);
        }
    }
    if (field_bool(rt, holder, "closed")) {
        return;
    }
    if (ready & (platform_module.socket_poll_read | platform_module.socket_poll_error) != 0) {
        if (field_bool(rt, holder, "wantRead")) {
            try read_socket(rt, holder);
        }
    }
}

//
// Returns how long the poll may wait: the loop's wait, shortened to the
// earliest connect attempt deadline so autoSelectFamily tries the next
// address on time.
//
pub fn poll_wait_milliseconds(rt: *Runtime, state: Value, wait_milliseconds: i32) i32 {
    assert(value_module.is_object(state));
    var wait = wait_milliseconds;
    const holders = node_shared.state_get(rt, state, "holders") catch unreachable;
    const length = node_shared.array_length(rt, holders) catch unreachable;
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    var index: u64 = 0;
    while (index < length) {
        const holder = node_shared.array_at(rt, holders, index) catch unreachable;
        index += 1;
        if (!field_bool(rt, holder, "connecting")) {
            continue;
        }
        const deadline: u64 = @intFromFloat(field_number(rt, holder, "attemptDeadline"));
        if (deadline == 0) {
            continue;
        }
        var remaining: i32 = 0;
        if (deadline > now) {
            remaining = @intCast((deadline - now) / std.time.ns_per_ms);
        }
        if (wait < 0 or remaining < wait) {
            wait = remaining;
        }
    }
    assert(wait >= -1);
    return wait;
}

//
// What start_pending did: started no listen, started one or more, or stopped after a listen's
// listeners left a promise rejection unhandled, which the event loop reports after the hook.
//
pub const PendingStart = enum { none, listened, stopped };

//
// Starts the listens and connects queued since the last turn, in the order
// they were asked for, so their events never fire in the turn that asked.
// node emits a listen's 'listening' from a tick (emitListeningNT) and runs
// the ticks and microtasks its listeners queue before the loop goes on, so
// they run here after each listen, before the poll waits.
//
pub fn start_pending(rt: *Runtime, state: Value) Thrown!PendingStart {
    assert(value_module.is_object(state));
    const pending = try node_shared.state_get(rt, state, "pending");
    const length = try node_shared.array_length(rt, pending);
    if (length == 0) {
        return .none;
    }
    var started: PendingStart = .none;
    const queued = try node_shared.array_copy(rt, pending);
    const empty = node_shared.make_array(rt);
    node_shared.state_set(rt, state, "pending", empty);
    var index: u64 = 0;
    while (index < length) {
        const holder = try node_shared.array_at(rt, queued, index);
        index += 1;
        if (field_bool(rt, holder, "closed")) {
            continue;
        }
        if (field_bool(rt, holder, "pendingListen")) {
            set_field_bool(rt, holder, "pendingListen", false);
            try begin_listen(rt, holder);
            started = .listened;
            if (!try udp_wrap.after_callback(rt)) {
                return .stopped;
            }
            continue;
        }
        if (field_bool(rt, holder, "pendingConnect")) {
            if (!field_bool(rt, holder, "connectDeferred")) {
                // Node looks the host up before connecting, on a later
                // turn than the connect call, so a connect starts one
                // poll turn after it was asked for and immediates and
                // ticks queued after it run first.
                set_field_bool(rt, holder, "connectDeferred", true);
                const waiting = try node_shared.state_get(rt, state, "pending");
                _ = try node_shared.array_push(rt, waiting, holder);
                continue;
            }
            set_field_bool(rt, holder, "pendingConnect", false);
            set_field_bool(rt, holder, "connectDeferred", false);
            if (value_module.is_string(field(rt, holder, "path"))) {
                try connect_unix(rt, holder);
            } else {
                try resolve_and_connect(rt, holder);
            }
        }
    }
    return started;
}

//
// Connects a socket to a unix path, failing the connect with the system
// error when the path cannot be reached.
//
pub fn connect_unix(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const path_value = field(rt, holder, "path");
    var path_bytes = text_bytes(rt, path_value);
    defer path_bytes.deinit(runtime_state.system_allocator(rt));
    const endpoint = endpoint_of_socket_path(rt, path_bytes.items) orelse {
        try fail_connect(rt, holder, 36);
        return;
    };
    const code = try begin_connect(rt, holder, &endpoint);
    if (code != 0) {
        try fail_connect(rt, holder, code);
    }
}

//
// Finishes a connect attempt whose socket became writable: completes the
// connect when the socket has no error, and tries the next address or fails
// when it has one.
//
pub fn finish_connect_attempt(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = field(rt, holder, "state");
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    assert(handle >= 0);
    const code = platform_module.socket_connect_error(&rt.platform, handle);
    if (code == 0) {
        try complete_connect(rt, holder);
        return;
    }
    _ = platform_module.socket_close(&rt.platform, handle);
    set_field_number(rt, holder, "handle", -1);
    set_field_number(rt, holder, "lastConnectError", @floatFromInt(-code));
    const index = field_number(rt, holder, "addressIndex");
    set_field_number(rt, holder, "addressIndex", index + 1);
    if (field_bool(rt, state, "autoSelectFamily") and
        value_module.is_object(field(rt, holder, "addresses")))
    {
        try connect_next_address(rt, holder);
        return;
    }
    try fail_connect(rt, holder, -code);
}

//
// Tries the next address of each connect attempt that has waited past its
// deadline, as autoSelectFamily does.
//
pub fn expire_connect_attempts(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (!field_bool(rt, state, "autoSelectFamily")) {
        return;
    }
    const holders = try node_shared.state_get(rt, state, "holders");
    const length = try node_shared.array_length(rt, holders);
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    var index: u64 = 0;
    while (index < length) {
        const holder = try node_shared.array_at(rt, holders, index);
        index += 1;
        if (!field_bool(rt, holder, "connecting")) {
            continue;
        }
        const deadline: u64 = @intFromFloat(field_number(rt, holder, "attemptDeadline"));
        if (deadline == 0 or now < deadline) {
            continue;
        }
        if (!value_module.is_object(field(rt, holder, "addresses"))) {
            continue;
        }
        const addresses = field(rt, holder, "addresses");
        const address_index: u64 = @intFromFloat(field_number(rt, holder, "addressIndex"));
        if (address_index + 1 >= try node_shared.array_length(rt, addresses)) {
            continue;
        }
        const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
        if (handle >= 0) {
            _ = platform_module.socket_close(&rt.platform, handle);
            set_field_number(rt, holder, "handle", -1);
        }
        set_field_number(rt, holder, "lastConnectError", 110);
        set_field_number(rt, holder, "addressIndex", @floatFromInt(address_index + 1));
        try connect_next_address(rt, holder);
    }
}

//
// Reads a port argument as node's validatePort does for net: a number or a
// numeric string from 0 to 65535, throwing ERR_SOCKET_BAD_PORT otherwise.
// `name` is the argument name node writes, "port" or "options.port".
//
pub fn read_port(rt: *Runtime, state: Value, name: []const u8, value: Value) Thrown!u32 {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    var number: f64 = -1;
    if (value_module.is_number(value)) {
        number = value_module.to_number_unchecked(value);
    } else if (value_module.is_string(value)) {
        const converted = try conversions.to_number(rt, value);
        number = converted;
    }
    if (number >= 0 and number < 65536 and number == @floor(number)) {
        return @intFromFloat(number);
    }
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, name) catch out_of_memory(rt);
    message.appendSlice(gpa, " should be >= 0 and < 65536. Received ") catch out_of_memory(rt);
    const described = try describe_received(rt, state, value);
    var described_bytes = text_bytes(rt, described);
    defer described_bytes.deinit(gpa);
    message.appendSlice(gpa, described_bytes.items) catch out_of_memory(rt);
    message.append(gpa, '.') catch out_of_memory(rt);
    const text = text_from_bytes(rt, message.items);
    const constructor = try node_shared.read_global(rt, "RangeError");
    const made = try function.construct(rt, constructor, &.{text}, constructor);
    try set_property(rt, made, "code", node_shared.text_value(rt, "ERR_SOCKET_BAD_PORT"));
    return runtime_state.throw_value(rt, made);
}

//
// Returns node's description of a received value for an error message, as
// internal/errors describeReceived gives it, through the constructor the
// state holds.
//
pub fn describe_received(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const describe = try node_shared.state_get(rt, state, "describeReceived");
    const made = try call_value(rt, describe, undefined_value, &.{value});
    assert(value_module.is_string(made));
    return made;
}

//
// Reads a family option as node does: 'ipv4' or 4, 'ipv6' or 6, undefined
// for no family, throwing ERR_INVALID_ARG_VALUE for anything else. The
// option name in the error is `name`, such as "options.family".
//
pub fn read_family(rt: *Runtime, state: Value, name: []const u8, value: Value) Thrown!u32 {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    if (value == undefined_value) {
        return 0;
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (number == 4 or number == 6) {
            return @intFromFloat(number);
        }
    }
    if (value_module.is_string(value)) {
        var bytes = text_bytes(rt, value);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        if (std.mem.eql(u8, bytes.items, "ipv4")) {
            return 4;
        }
        if (std.mem.eql(u8, bytes.items, "ipv6")) {
            return 6;
        }
    }
    return throw_invalid_arg_value(rt, state, name, "is invalid", value);
}

//
// The normalized connect and listen arguments: the options record node
// builds from the argument forms, and the callback when one was given.
//
pub const NormalizedArgs = struct {
    //
    // The options object, a plain object holding port, host, path and the
    // other options the caller gave.
    //
    options: Value,

    //
    // The callback, or undefined.
    //
    callback: Value,
};

//
// Node's normalizeArgs: turns the argument forms of connect and listen into
// one options object and a callback, in node's check order. A function last
// argument is the callback; an object first argument is the options; a
// string first argument is a path, or a port when a host follows; a number
// is a port with an optional host.
//
pub fn normalize_args(
    rt: *Runtime,
    state: Value,
    arguments: []const Value,
) Thrown!NormalizedArgs {
    assert(value_module.is_object(state));
    var count = arguments.len;
    var callback = undefined_value;
    if (count > 0 and is_function(arguments[count - 1])) {
        callback = arguments[count - 1];
        count -= 1;
    }
    const options = object.create_plain_object(rt);
    if (count == 0) {
        return .{ .options = options, .callback = callback };
    }
    const first = arguments[0];
    if (value_module.is_object(first)) {
        const keys = try call_method(
            rt,
            try node_shared.read_global(rt, "Object"),
            "keys",
            &.{first},
        );
        const length = try node_shared.array_length(rt, keys);
        var index: u64 = 0;
        while (index < length) {
            const key = try node_shared.array_at(rt, keys, index);
            index += 1;
            var key_bytes = text_bytes(rt, key);
            defer key_bytes.deinit(runtime_state.system_allocator(rt));
            const value = try property(rt, first, key_bytes.items);
            try set_property(rt, options, key_bytes.items, value);
        }
        return .{ .options = options, .callback = callback };
    }
    if (value_module.is_string(first)) {
        if (count > 1 and value_module.is_string(arguments[1])) {
            try set_property(rt, options, "port", first);
            try set_property(rt, options, "host", arguments[1]);
            return .{ .options = options, .callback = callback };
        }
        try set_property(rt, options, "path", first);
        return .{ .options = options, .callback = callback };
    }
    try set_property(rt, options, "port", first);
    if (count > 1 and value_module.is_string(arguments[1])) {
        try set_property(rt, options, "host", arguments[1]);
    }
    return .{ .options = options, .callback = callback };
}

//
// The _normalizeArgs export: normalizeArgs as node exports it, giving the
// array of options and callback with the normalizedArgs symbol set.
//
pub fn normalize_args_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const given = argument(call, 0);
    var arguments: std.ArrayList(Value) = .empty;
    defer arguments.deinit(runtime_state.system_allocator(rt));
    runtime_state.root_values(rt, &arguments.items);
    defer runtime_state.unroot_values(rt, &arguments.items);
    if (value_module.is_object(given)) {
        const length = try node_shared.array_length(rt, given);
        var index: u64 = 0;
        while (index < length) {
            const value = try node_shared.array_at(rt, given, index);
            arguments.append(runtime_state.system_allocator(rt), value) catch {
                out_of_memory(rt);
            };
            index += 1;
        }
    }
    const normalized = try normalize_args(rt, state, arguments.items);
    const made = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, made, normalized.options);
    var callback = normalized.callback;
    if (callback == undefined_value) {
        callback = null_value;
    }
    _ = try node_shared.array_push(rt, made, callback);
    const symbol = try node_shared.state_get(rt, state, "normalizedArgsSymbol");
    const descriptor = object.data_descriptor(true_value, attribute.default_data);
    object.define_property_or_throw(rt, made, symbol, &descriptor) catch {
        _ = promise.take_exception(rt);
    };
    assert(value_module.is_object(made));
    return made;
}

//
// The Socket constructor: a Duplex stream with node's socket options,
// connected at once when the options hold a handle or a descriptor. Calling
// it without new gives a socket too, as node's Socket does.
//
pub fn socket_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    var options = argument(call, 0);
    if (value_module.is_number(options)) {
        // A number is taken as a file descriptor, and one that is not a
        // socket, file or terminal node can use gives this error.
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_FD_TYPE",
            "Unsupported fd type: UNKNOWN",
        );
    }
    if (!value_module.is_object(options)) {
        options = undefined_value;
    }
    const socket = try make_socket(rt, state, options);
    if (call.new_target != undefined_value and call.new_target != call.callee) {
        const prototype = try node_shared.prototype_from_new_target(
            rt,
            call,
            try property(rt, call.callee, "prototype"),
        );
        _ = object.set_prototype_of(rt, socket, prototype) catch {
            _ = promise.take_exception(rt);
        };
    }
    assert(value_module.is_object(socket));
    return socket;
}

//
// Socket.prototype.connect: connects the socket to the host and port or the
// unix path the arguments name, in node's argument forms, and returns the
// socket. The connect itself starts on the next turn of the loop, as node's
// does, so 'connect' and 'error' never fire in this turn.
//
pub fn socket_connect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    var arguments: [4]Value = undefined;
    var count: usize = 0;
    while (count < 4 and argument(call, @intCast(count)) != undefined_value) {
        arguments[count] = argument(call, @intCast(count));
        count += 1;
    }
    const normalized = try normalize_args(rt, state, arguments[0..count]);
    const options = normalized.options;
    const path_value = try property(rt, options, "path");
    const port_value = try property(rt, options, "port");
    if (path_value == undefined_value and port_value == undefined_value) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const name = node_shared.text_value(rt, "options\" or \"port\" or \"path");
        return node_shared.throw_node_error(rt, constructor, &.{name});
    }
    const socket = call.this;
    if (value_module.is_string(path_value)) {
        set_field(rt, holder, "path", path_value);
        set_field_number(rt, holder, "port", -1);
    } else {
        const port = try read_port(rt, state, "Port", port_value);
        set_field_number(rt, holder, "port", @floatFromInt(port));
        var host_value = try property(rt, options, "host");
        if (host_value == undefined_value) {
            host_value = node_shared.text_value(rt, "localhost");
        }
        if (!value_module.is_string(host_value)) {
            const expected = node_shared.text_value(rt, "string");
            return throw_invalid_arg_type(rt, state, "options.host", expected, host_value);
        }
        set_field(rt, holder, "host", host_value);
        try set_property(rt, socket, "_host", host_value);
        const family_value = try property(rt, options, "family");
        const family = try read_family(rt, state, "options.family", family_value);
        set_field_number(rt, holder, "family", @floatFromInt(family));
        const lookup = try property(rt, options, "lookup");
        if (is_function(lookup)) {
            set_field(rt, holder, "lookup", lookup);
        }
        const local_address = try property(rt, options, "localAddress");
        // lookupAndConnect: `if (localAddress && !isIP(localAddress))`, so a falsy
        // localAddress, such as the null a Client passes, binds nothing.
        if (conversions.to_boolean(local_address)) {
            var valid = false;
            if (value_module.is_string(local_address)) {
                var local_bytes = text_bytes(rt, local_address);
                defer local_bytes.deinit(runtime_state.system_allocator(rt));
                valid = net_core.parse_address(local_bytes.items) != null;
            }
            if (!valid) {
                var message: std.ArrayList(u8) = .empty;
                defer message.deinit(runtime_state.system_allocator(rt));
                message.appendSlice(
                    runtime_state.system_allocator(rt),
                    "Invalid IP address: ",
                ) catch out_of_memory(rt);
                if (value_module.is_string(local_address)) {
                    var local_bytes = text_bytes(rt, local_address);
                    defer local_bytes.deinit(runtime_state.system_allocator(rt));
                    message.appendSlice(
                        runtime_state.system_allocator(rt),
                        local_bytes.items,
                    ) catch out_of_memory(rt);
                }
                const text = text_from_bytes(rt, message.items);
                var text_bytes_list = text_bytes(rt, text);
                defer text_bytes_list.deinit(runtime_state.system_allocator(rt));
                return throw_coded_error(
                    rt,
                    "TypeError",
                    "ERR_INVALID_IP_ADDRESS",
                    text_bytes_list.items,
                );
            }
            set_field(rt, holder, "localBindAddress", local_address);
        }
        const local_port = try property(rt, options, "localPort");
        if (value_module.is_number(local_port)) {
            set_field_number(
                rt,
                holder,
                "localBindPort",
                value_module.to_number_unchecked(local_port),
            );
        }
    }
    const timeout = try property(rt, options, "timeout");
    if (value_module.is_number(timeout)) {
        _ = try socket_set_timeout(rt, state, holder, timeout, undefined_value);
    }
    set_field_bool(rt, holder, "connecting", true);
    // Node makes the socket's handle as connect starts, so a socket destroyed while it is
    // still connecting closes with hadError false, not undefined.
    set_field(rt, holder, "closeHadError", false_value);
    set_field_bool(rt, holder, "counted", true);
    try set_property(rt, socket, "connecting", true_value);
    if (is_function(normalized.callback)) {
        // Node registers the callback as a one-time 'connect' listener,
        // so it runs in registration order with the other listeners.
        _ = try call_method(rt, socket, "once", &.{
            node_shared.text_value(rt, "connect"),
            normalized.callback,
        });
    }
    set_field_bool(rt, holder, "pendingConnect", true);
    const pending = try node_shared.state_get(rt, state, "pending");
    _ = try node_shared.array_push(rt, pending, holder);
    try recount_io(rt, state);
    assert(value_module.is_object(socket));
    return socket;
}

//
// Sets a socket's idle timeout and its callback, as Socket.prototype
// .setTimeout does, returning the socket.
//
pub fn socket_set_timeout(
    rt: *Runtime,
    state: Value,
    holder: Value,
    timeout: Value,
    callback: Value,
) Thrown!Value {
    assert(value_module.is_object(holder));
    if (!value_module.is_number(timeout)) {
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, "msecs", expected, timeout);
    }
    const milliseconds = value_module.to_number_unchecked(timeout);
    if (!(milliseconds >= 0) or std.math.isInf(milliseconds)) {
        return throw_out_of_range(
            rt,
            state,
            "msecs",
            "a non-negative finite number",
            timeout,
        );
    }
    set_field_number(rt, holder, "timeout", milliseconds);
    const socket = field(rt, holder, "socket");
    try set_property(rt, socket, "timeout", value_module.from_number(milliseconds));
    if (is_function(callback)) {
        // Node registers the callback as a one-time 'timeout' listener,
        // so it runs in registration order with the other listeners.
        _ = try call_method(rt, socket, "once", &.{
            node_shared.text_value(rt, "timeout"),
            callback,
        });
    }
    try reset_socket_timer(rt, holder);
    assert(value_module.is_object(socket));
    return socket;
}

//
// Socket.prototype.setTimeout.
//
pub fn socket_set_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    return socket_set_timeout(rt, state, holder, argument(call, 0), argument(call, 1));
}

//
// Socket.prototype.setNoDelay: sets TCP_NODELAY now when connected and
// records it for the connect otherwise, returning the socket.
//
pub fn socket_set_no_delay_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    var enabled = true;
    if (argument(call, 0) != undefined_value) {
        enabled = conversions.to_boolean(argument(call, 0));
    }
    set_field_bool(rt, holder, "noDelay", enabled);
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0) {
        _ = platform_module.socket_set_no_delay(&rt.platform, handle, enabled);
    }
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Socket.prototype.setKeepAlive: sets SO_KEEPALIVE and its initial delay,
// returning the socket.
//
pub fn socket_set_keep_alive_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    var enabled = false;
    if (argument(call, 0) != undefined_value) {
        enabled = conversions.to_boolean(argument(call, 0));
    }
    var delay_seconds: u32 = 0;
    if (value_module.is_number(argument(call, 1))) {
        const milliseconds = value_module.to_number_unchecked(argument(call, 1));
        if (milliseconds > 0) {
            delay_seconds = @intFromFloat(@divFloor(milliseconds, 1000));
        }
    }
    set_field_bool(rt, holder, "keepAlive", enabled);
    set_field_number(rt, holder, "keepAliveDelay", @floatFromInt(delay_seconds));
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0) {
        _ = platform_module.socket_set_keep_alive(&rt.platform, handle, enabled, delay_seconds);
    }
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Socket.prototype.setTypeOfService and getTypeOfService: the IP type of
// service byte, through the platform layer when the socket has a handle.
//
pub fn socket_set_type_of_service_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    var value: u32 = 0;
    if (value_module.is_number(argument(call, 0))) {
        const number = value_module.to_number_unchecked(argument(call, 0));
        if (number >= 0 and number <= 255) {
            value = @intFromFloat(number);
        }
    }
    set_field_number(rt, holder, "typeOfService", @floatFromInt(value));
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0) {
        _ = platform_module.socket_set_type_of_service(&rt.platform, handle, value);
    }
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Socket.prototype.getTypeOfService.
//
pub fn socket_get_type_of_service_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0) {
        const value = platform_module.socket_type_of_service(&rt.platform, handle);
        if (value >= 0) {
            return value_module.from_number(@floatFromInt(value));
        }
    }
    const held = field_number(rt, holder, "typeOfService");
    assert(held >= 0);
    return value_module.from_number(held);
}

//
// Socket.prototype.address: the local address object, or an empty object
// when the socket has no local endpoint yet, as node gives.
//
pub fn socket_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const made = object.create_plain_object(rt);
    const family = field_number(rt, holder, "localFamily");
    if (family == 4 or family == 6) {
        const port_value = value_module.from_number(field_number(rt, holder, "localPort"));

        try set_property(rt, made, "port", port_value);
        var family_name: []const u8 = "IPv4";
        if (family == 6) {
            family_name = "IPv6";
        }
        try set_property(rt, made, "family", node_shared.text_value(rt, family_name));
        try set_property(rt, made, "address", field(rt, holder, "localAddress"));
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Socket.prototype.pause and resume: the Duplex methods, with the poll hook
// told to stop and start reading.
//
pub fn socket_pause_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    set_field_bool(rt, holder, "wantRead", false);
    const duplex = try node_shared.state_get(rt, state, "Duplex");
    const prototype = try property(rt, duplex, "prototype");
    const pause = try property(rt, prototype, "pause");
    _ = try call_value(rt, pause, call.this, &.{});
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Socket.prototype.resume.
//
pub fn socket_resume_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    set_field_bool(rt, holder, "wantRead", true);
    const duplex = try node_shared.state_get(rt, state, "Duplex");
    const prototype = try property(rt, duplex, "prototype");
    const resume_method = try property(rt, prototype, "resume");
    _ = try call_value(rt, resume_method, call.this, &.{});
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Socket.prototype.read: the Duplex read, asking the poll hook for more when
// the buffer is empty.
//
pub fn socket_read_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    set_field_bool(rt, holder, "wantRead", true);
    const duplex = try node_shared.state_get(rt, state, "Duplex");
    const prototype = try property(rt, duplex, "prototype");
    const read = try property(rt, prototype, "read");
    const made = try call_value(rt, read, call.this, &.{argument(call, 0)});
    assert(made != value_module.empty_value);
    return made;
}

//
// Socket.prototype.end: the Duplex end, returning the socket. Node's end
// also takes a callback as its only argument, which the stream end handles.
//
pub fn socket_end_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    _ = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const duplex = try node_shared.state_get(rt, state, "Duplex");
    const prototype = try property(rt, duplex, "prototype");
    const end = try property(rt, prototype, "end");
    _ = try call_value(rt, end, call.this, &.{
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    });
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Socket.prototype.destroySoon: ends the writable side and destroys the
// socket once it finishes, as node's does.
//
pub fn socket_destroy_soon_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    _ = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    _ = try call_method(rt, call.this, "end", &.{});
    const destroy = make_closure(
        rt,
        socket_destroy_soon_callback_body,
        "destroySoon",
        0,
        call.this,
    );
    _ = try call_method(rt, call.this, "once", &.{
        node_shared.text_value(rt, "finish"),
        destroy,
    });
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// The finish listener destroySoon registers: destroys the socket.
//
pub fn socket_destroy_soon_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const socket = held_of(call);
    _ = try call_method(rt, socket, "destroy", &.{});
    assert(value_module.is_object(socket));
    return undefined_value;
}

//
// Socket.prototype.resetAndDestroy: resets the connection and destroys the
// socket, as node's does. The reset is a shutdown of both sides here, which
// docs/networking.md records.
//
pub fn socket_reset_and_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0) {
        _ = platform_module.socket_shutdown(&rt.platform, handle, true, true);
    }
    _ = try call_method(rt, call.this, "destroy", &.{});
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Socket.prototype.ref and unref: whether the socket keeps the loop alive,
// returning the socket.
//
pub fn socket_ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    set_field_bool(rt, holder, "referenced", true);
    try recount_io(rt, state);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Socket.prototype.unref.
//
pub fn socket_unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    set_field_bool(rt, holder, "referenced", false);
    try recount_io(rt, state);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// The socket getters: pending, readyState, bufferSize, bytesRead,
// bytesWritten and the local and remote endpoint fields, as node defines
// them on Socket.prototype.
//
pub fn socket_pending_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const pending = !field_bool(rt, holder, "connected");
    assert(pending == true or pending == false);
    return value_module.from_boolean(pending);
}

//
// The readyState getter: "opening" while connecting, "open" when connected,
// "readOnly" and "writeOnly" after one side ends, and "closed" once
// destroyed, as node's readyState gives.
//
pub fn socket_ready_state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    var text: []const u8 = "open";
    if (field_bool(rt, holder, "closed")) {
        text = "closed";
    } else if (field_bool(rt, holder, "connecting")) {
        text = "opening";
    } else if (field_bool(rt, holder, "readEnded") and field_bool(rt, holder, "writeEnded")) {
        text = "closed";
    } else if (field_bool(rt, holder, "readEnded")) {
        text = "writeOnly";
    } else if (field_bool(rt, holder, "writeEnded")) {
        text = "readOnly";
    }
    assert(text.len > 0);
    return node_shared.text_value(rt, text);
}

//
// The bufferSize getter: undefined, as node gives for a socket with no
// pending data held in its own buffer.
//
pub fn socket_buffer_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    _ = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    assert(value_module.is_object(call.this));
    return undefined_value;
}

//
// The bytesRead getter.
//
pub fn socket_bytes_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const bytes = field_number(rt, holder, "bytesRead");
    assert(bytes >= 0);
    return value_module.from_number(bytes);
}

//
// The bytesWritten getter.
//
pub fn socket_bytes_written_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const bytes = field_number(rt, holder, "bytesWritten");
    assert(bytes >= 0);
    return value_module.from_number(bytes);
}

//
// Makes an endpoint field getter body value: the address text, port or
// family text of the local or remote endpoint, or undefined when the socket
// has none yet, as node's getters give.
//
pub fn endpoint_field(rt: *Runtime, holder: Value, name: []const u8) Value {
    assert(name.len > 0);
    assert(value_module.is_object(holder));
    return field(rt, holder, name);
}

//
// The remoteAddress getter.
//
pub fn socket_remote_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    return endpoint_field(rt, holder, "remoteAddress");
}

//
// The remotePort getter.
//
pub fn socket_remote_port_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const port = field_number(rt, holder, "remotePort");
    if (port < 0) {
        return undefined_value;
    }
    return value_module.from_number(port);
}

//
// The remoteFamily getter.
//
pub fn socket_remote_family_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    return family_text(rt, field_number(rt, holder, "remoteFamily"));
}

//
// The localAddress getter.
//
pub fn socket_local_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    return endpoint_field(rt, holder, "localAddress");
}

//
// The localPort getter.
//
pub fn socket_local_port_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const port = field_number(rt, holder, "localPort");
    if (port < 0) {
        return undefined_value;
    }
    return value_module.from_number(port);
}

//
// The localFamily getter.
//
pub fn socket_local_family_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    return family_text(rt, field_number(rt, holder, "localFamily"));
}

//
// Returns the family text node gives for a family number, or undefined for
// no family.
//
pub fn family_text(rt: *Runtime, family: f64) Value {
    assert(family >= 0);
    if (family == 4) {
        return node_shared.text_value(rt, "IPv4");
    }
    if (family == 6) {
        return node_shared.text_value(rt, "IPv6");
    }
    return undefined_value;
}

//
// The _handle getter: an object holding the descriptor, or null when the
// socket has no handle, as node's handle reads.
//
pub fn socket_handle_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const handle = field_number(rt, holder, "handle");
    if (handle < 0) {
        return null_value;
    }
    const made = object.create_plain_object(rt);
    try set_property(rt, made, "fd", value_module.from_number(handle));
    // http2 consumer: the handle is a StreamBase, as node's TCPWrap is, and maps to its
    // holder for Http2Session's consume(socket._handle).
    try set_property(rt, made, "isStreamBase", true_value);
    var stream_handles = try node_shared.state_get(rt, state, "streamHandleHolders");
    if (!value_module.is_object(stream_handles)) {
        stream_handles = try node_shared.make_weak_map(rt);
        node_shared.state_set(rt, state, "streamHandleHolders", stream_handles);
    }
    _ = try node_shared.call_weak_map(rt, stream_handles, "set", &.{ made, holder });
    assert(value_module.is_object(made));
    return made;
}

//
// The _handle setter: node sets the handle when it adopts one; here the
// descriptor is taken when the value holds one.
//
pub fn socket_handle_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const given = argument(call, 0);
    if (value_module.is_object(given)) {
        const fd = try property(rt, given, "fd");
        if (value_module.is_number(fd)) {
            set_field_number(rt, holder, "handle", value_module.to_number_unchecked(fd));
            set_field_bool(rt, holder, "connected", true);
            set_field_bool(rt, holder, "counted", true);
            try recount_io(rt, state);
        }
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Makes a Server: an EventEmitter with the server prototype, its holder
// registered for the poll hook, and node's own properties in node's order.
// `options` is the Server constructor's options object or undefined, and
// `connection_listener` its listener or undefined.
//
pub fn make_server(
    rt: *Runtime,
    state: Value,
    options: Value,
    connection_listener: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const server = try function.construct(rt, emitter, &.{}, emitter);
    const constructor = try node_shared.state_get(rt, state, "Server");
    const prototype = try property(rt, constructor, "prototype");
    _ = object.set_prototype_of(rt, server, prototype) catch {
        _ = promise.take_exception(rt);
    };
    try init_server(rt, state, server, options, connection_listener);
    assert(value_module.is_object(server));
    return server;
}

//
// Gives an existing emitter instance the server holder, registration and
// node's own server properties, as the Server constructor does after
// EventEmitter runs. node:http calls this on an instance that already
// holds the HTTP properties, as node's http Server constructor sets its
// fields before it calls net.Server on itself, so the own-key order
// matches node's.
//
pub fn init_server(
    rt: *Runtime,
    state: Value,
    server: Value,
    options: Value,
    connection_listener: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(server));
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field_number(rt, holder, "handle", -1);
    set_field_bool(rt, holder, "listening", false);
    set_field_bool(rt, holder, "closed", false);
    set_field_bool(rt, holder, "closing", false);
    set_field_bool(rt, holder, "referenced", true);
    set_field_bool(rt, holder, "counted", false);
    set_field_number(rt, holder, "connections", 0);
    set_field_number(rt, holder, "backlog", 511);
    set_field_number(rt, holder, "localFamily", 0);
    set_field_number(rt, holder, "localPort", -1);
    var allow_half_open = false;
    var pause_on_connect = false;
    var no_delay = false;
    var keep_alive = false;
    var keep_alive_delay: f64 = 0;
    var high_water = undefined_value;
    if (value_module.is_object(options)) {
        allow_half_open = conversions.to_boolean(try property(rt, options, "allowHalfOpen"));
        pause_on_connect = conversions.to_boolean(try property(rt, options, "pauseOnConnect"));
        no_delay = conversions.to_boolean(try property(rt, options, "noDelay"));
        keep_alive = conversions.to_boolean(try property(rt, options, "keepAlive"));
        const delay = try property(rt, options, "keepAliveInitialDelay");
        if (value_module.is_number(delay)) {
            // Node holds the delay in whole seconds on the server.
            keep_alive_delay = @floor(value_module.to_number_unchecked(delay) / 1000);
        }
        high_water = try property(rt, options, "highWaterMark");
        const block_list = try property(rt, options, "blockList");
        if (value_module.is_object(block_list)) {
            set_field(rt, holder, "blockList", block_list);
        }
    }
    set_field_bool(rt, holder, "allowHalfOpen", allow_half_open);
    set_field_bool(rt, holder, "pauseOnConnect", pause_on_connect);
    set_field_bool(rt, holder, "noDelay", no_delay);
    set_field_bool(rt, holder, "keepAlive", keep_alive);
    set_field_number(rt, holder, "keepAliveInitialDelay", keep_alive_delay);
    if (high_water == undefined_value) {
        // node's default byte high water mark: 16 KiB on Windows, 64 KiB elsewhere.
        const default_mark: f64 = if (rt.platform.os == .windows) 16384 else 65536;
        high_water = value_module.from_number(default_mark);
    }
    set_field(rt, holder, "highWaterMark", high_water);
    set_field(rt, holder, "server", server);
    const holders = try node_shared.state_get(rt, state, "serverHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ server, holder });
    try register_holder(rt, state, holder);
    try define_server_properties(rt, server, holder);
    if (is_function(connection_listener)) {
        _ = try call_method(rt, server, "on", &.{
            node_shared.text_value(rt, "connection"),
            connection_listener,
        });
    }
    assert(value_module.is_object(server));
}

//
// Defines a server's own properties in node's order after the emitter's:
// _connections, _handle, _usingWorkers, _workers, _unref, _listeningId,
// allowHalfOpen, pauseOnConnect, noDelay, keepAlive, keepAliveInitialDelay
// and highWaterMark.
//
pub fn define_server_properties(rt: *Runtime, server: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(server));
    assert(value_module.is_object(holder));
    node_shared.define_data(
        rt,
        server,
        "_connections",
        value_module.from_number(0),
        attribute.default_data,
    );
    node_shared.define_data(rt, server, "_handle", null_value, attribute.default_data);
    node_shared.define_data(rt, server, "_usingWorkers", false_value, attribute.default_data);
    node_shared.define_data(
        rt,
        server,
        "_workers",
        node_shared.make_array(rt),
        attribute.default_data,
    );
    node_shared.define_data(rt, server, "_unref", false_value, attribute.default_data);
    node_shared.define_data(
        rt,
        server,
        "_listeningId",
        value_module.from_number(1),
        attribute.default_data,
    );
    var half_open_value = false_value;
    if (field_bool(rt, holder, "allowHalfOpen")) {
        half_open_value = true_value;
    }
    node_shared.define_data(rt, server, "allowHalfOpen", half_open_value, attribute.default_data);
    var pause_value = false_value;
    if (field_bool(rt, holder, "pauseOnConnect")) {
        pause_value = true_value;
    }
    node_shared.define_data(rt, server, "pauseOnConnect", pause_value, attribute.default_data);
    var no_delay_value = false_value;
    if (field_bool(rt, holder, "noDelay")) {
        no_delay_value = true_value;
    }
    node_shared.define_data(rt, server, "noDelay", no_delay_value, attribute.default_data);
    var keep_alive_value = false_value;
    if (field_bool(rt, holder, "keepAlive")) {
        keep_alive_value = true_value;
    }
    node_shared.define_data(rt, server, "keepAlive", keep_alive_value, attribute.default_data);
    node_shared.define_data(
        rt,
        server,
        "keepAliveInitialDelay",
        value_module.from_number(field_number(rt, holder, "keepAliveInitialDelay")),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        server,
        "highWaterMark",
        field(rt, holder, "highWaterMark"),
        attribute.default_data,
    );
    assert(value_module.is_object(server));
}

//
// The Server constructor: options and an optional connection listener, in
// node's forms. Calling it without new gives a server too.
//
pub fn server_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    var options = argument(call, 0);
    var listener = argument(call, 1);
    if (is_function(options)) {
        listener = options;
        options = undefined_value;
    }
    if (options != undefined_value and !value_module.is_object(options)) {
        const expected = node_shared.text_value(rt, "object");
        return throw_invalid_arg_type(rt, state, "options", expected, options);
    }
    const server = try make_server(rt, state, options, listener);
    if (call.new_target != undefined_value and call.new_target != call.callee) {
        const prototype = try node_shared.prototype_from_new_target(
            rt,
            call,
            try property(rt, call.callee, "prototype"),
        );
        _ = object.set_prototype_of(rt, server, prototype) catch {
            _ = promise.take_exception(rt);
        };
    }
    assert(value_module.is_object(server));
    return server;
}

//
// Throws ERR_SERVER_ALREADY_LISTEN when the server has a handle, as Server.prototype.listen does
// before it reads its arguments' endpoint. node makes the handle in the listen call itself, except
// for a host, which it looks up first, so a second listen before the lookup answers replaces the
// first instead.
//
pub fn check_not_listening(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const has_host = field_number(rt, holder, "family") != 0 and
        value_module.is_string(field(rt, holder, "address"));
    const is_pending = field_bool(rt, holder, "pendingListen") and !has_host;
    if (is_pending or field_bool(rt, holder, "listening")) {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_SERVER_ALREADY_LISTEN",
            "Listen method has been called more than once without closing.",
        );
    }
}

//
// Makes a server ready to listen, the first time or again after it closed: node makes a new
// handle for each listen, so nothing of the listen before is kept, not its endpoint and not that
// it closed. A server whose 'close' was emitted left the module's registry, so it goes back in.
//
pub fn reopen_server(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    set_field(rt, holder, "address", undefined_value);
    set_field(rt, holder, "path", undefined_value);
    set_field(rt, holder, "boundHolder", undefined_value);
    set_field_bool(rt, holder, "closing", false);
    if (field_bool(rt, holder, "closeEmitted")) {
        set_field_bool(rt, holder, "closeEmitted", false);
        try register_holder(rt, state, holder);
    }
    assert(!field_bool(rt, holder, "closing"));
}

//
// Server.prototype.listen: starts listening on the port and host or the
// unix path the arguments name, in node's argument forms, and returns the
// server. Listening starts on the next turn, so 'listening' and 'error'
// never fire in this turn.
//
pub fn server_listen_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    try check_not_listening(rt, holder);
    const first_argument = argument(call, 0);
    if (value_module.is_object(first_argument)) {
        const bound_holders = try node_shared.state_get(rt, state, "boundSocketHolders");
        const bound_holder = try node_shared.call_weak_map(
            rt,
            bound_holders,
            "get",
            &.{first_argument},
        );
        if (value_module.is_object(bound_holder)) {
            if (field_bool(rt, bound_holder, "adopted")) {
                return throw_coded_error(
                    rt,
                    "Error",
                    "ERR_SOCKET_HANDLE_ADOPTED",
                    "The bound socket has already been adopted by a server or socket",
                );
            }
            set_field_bool(rt, bound_holder, "adopted", true);
            try reopen_server(rt, state, holder);
            set_field(rt, holder, "boundHolder", bound_holder);
            if (is_function(argument(call, 1))) {
                _ = try call_method(rt, call.this, "once", &.{
                    node_shared.text_value(rt, "listening"),
                    argument(call, 1),
                });
            }
            set_field_bool(rt, holder, "pendingListen", true);
            set_field_bool(rt, holder, "counted", true);
            const pending = try node_shared.state_get(rt, state, "pending");
            _ = try node_shared.array_push(rt, pending, holder);
            try recount_io(rt, state);
            assert(value_module.is_object(call.this));
            return call.this;
        }
        const given_port = try property(rt, first_argument, "port");
        const given_path = try property(rt, first_argument, "path");
        if (given_port == undefined_value and given_path == undefined_value) {
            return throw_invalid_arg_value(
                rt,
                state,
                "options",
                "must have the property \"port\" or \"path\"",
                first_argument,
            );
        }
    }
    var arguments: [4]Value = undefined;
    var count: usize = 0;
    while (count < 4 and argument(call, @intCast(count)) != undefined_value) {
        arguments[count] = argument(call, @intCast(count));
        count += 1;
    }
    const normalized = try normalize_args(rt, state, arguments[0..count]);
    const options = normalized.options;
    if (is_function(normalized.callback)) {
        // Node registers the callback as a one-time 'listening' listener,
        // so it runs in registration order with the other listeners.
        _ = try call_method(rt, call.this, "once", &.{
            node_shared.text_value(rt, "listening"),
            normalized.callback,
        });
    }
    try reopen_server(rt, state, holder);
    const path_value = try property(rt, options, "path");
    if (value_module.is_string(path_value)) {
        set_field(rt, holder, "path", path_value);
        set_field_number(rt, holder, "family", 0);
        set_field_number(rt, holder, "port", -1);
    } else {
        var port_value = try property(rt, options, "port");
        if (port_value == undefined_value) {
            port_value = value_module.from_number(0);
        }
        const port = try read_port(rt, state, "options.port", port_value);
        set_field_number(rt, holder, "port", @floatFromInt(port));
        const host_value = try property(rt, options, "host");
        var family: u32 = 6;
        if (value_module.is_string(host_value)) {
            set_field(rt, holder, "address", host_value);
            var host_bytes = text_bytes(rt, host_value);
            defer host_bytes.deinit(runtime_state.system_allocator(rt));
            if (net_core.parse_address(host_bytes.items)) |parsed| {
                family = @intFromEnum(parsed.family);
            } else {
                var endpoints: [4]platform_module.SocketEndpoint = undefined;
                var found: u32 = 0;
                const code = platform_module.socket_resolve(
                    &rt.platform,
                    host_bytes.items,
                    port,
                    0,
                    &endpoints,
                    &found,
                );
                if (code == 0 and found > 0) {
                    family = endpoints[0].family;
                    store_endpoint(rt, holder, "bind", &endpoints[0]);
                    set_field(rt, holder, "address", field(rt, holder, "bindAddress"));
                }
            }
        }
        const given_family = try read_family(
            rt,
            state,
            "options.family",
            try property(rt, options, "family"),
        );
        if (given_family != 0) {
            family = given_family;
        }
        set_field_number(rt, holder, "family", @floatFromInt(family));
        const ipv6_only = try property(rt, options, "ipv6Only");
        set_field_bool(rt, holder, "ipv6Only", conversions.to_boolean(ipv6_only));
    }
    const backlog = try property(rt, options, "backlog");
    if (value_module.is_number(backlog)) {
        const number = value_module.to_number_unchecked(backlog);
        if (number > 0) {
            set_field_number(rt, holder, "backlog", number);
        }
    }
    const exclusive = try property(rt, options, "exclusive");
    set_field_bool(rt, holder, "exclusive", conversions.to_boolean(exclusive));
    set_field_bool(rt, holder, "pendingListen", true);
    set_field_bool(rt, holder, "counted", true);
    const pending = try node_shared.state_get(rt, state, "pending");
    _ = try node_shared.array_push(rt, pending, holder);
    try recount_io(rt, state);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Server.prototype.address: the bound address object, the unix path, or
// null when the server is not listening, as node gives.
//
pub fn server_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    if (!field_bool(rt, holder, "listening")) {
        return null_value;
    }
    if (field_number(rt, holder, "family") == 0) {
        return field(rt, holder, "path");
    }
    const made = object.create_plain_object(rt);
    try set_property(rt, made, "address", field(rt, holder, "localAddress"));
    try set_property(rt, made, "family", family_text(rt, field_number(rt, holder, "localFamily")));
    const port_value = value_module.from_number(field_number(rt, holder, "localPort"));

    try set_property(rt, made, "port", port_value);
    assert(value_module.is_object(made));
    return made;
}

//
// The listening getter of Server.prototype.
//
pub fn server_listening_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    const listening = field_bool(rt, holder, "listening");
    assert(listening == true or listening == false);
    return value_module.from_boolean(listening);
}

//
// Server.prototype.getConnections: calls back with the connection count.
//
pub fn server_get_connections_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    const callback = argument(call, 0);
    if (is_function(callback)) {
        const count = value_module.from_number(field_number(rt, holder, "connections"));
        _ = try call_value(rt, callback, call.this, &.{ null_value, count });
    }
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Server.prototype.close: stops listening and emits 'close' once the last
// connection goes, calling back then. Closing a server that is not running
// calls back with ERR_SERVER_NOT_RUNNING, as node does.
//
pub fn server_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    const callback = argument(call, 0);
    if (!field_bool(rt, holder, "listening") and !field_bool(rt, holder, "pendingListen")) {
        if (is_function(callback)) {
            const made = try make_coded_error(
                rt,
                "Error",
                "ERR_SERVER_NOT_RUNNING",
                "Server is not running.",
            );
            const record = make_record(rt);
            set_field(rt, record, "callback", callback);
            set_field(rt, record, "error", made);
            set_field(rt, record, "server", call.this);
            const queued_with_record = make_closure(
                rt,
                server_close_error_body,
                "close",
                0,
                record,
            );
            try queue_callback(rt, queued_with_record);
            return call.this;
        }
        return call.this;
    }
    set_field(rt, holder, "closeCallback", callback);
    set_field_bool(rt, holder, "closing", true);
    set_field_bool(rt, holder, "listening", false);
    set_field_bool(rt, holder, "pendingListen", false);
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0) {
        _ = platform_module.socket_close(&rt.platform, handle);
        set_field_number(rt, holder, "handle", -1);
    }
    if (field_number(rt, holder, "family") == 0) {
        const path_value = field(rt, holder, "path");
        if (value_module.is_string(path_value)) {
            var path_bytes = text_bytes(rt, path_value);
            defer path_bytes.deinit(runtime_state.system_allocator(rt));
            unlink_socket_path(rt, path_bytes.items);
        }
    }
    set_field_bool(rt, holder, "counted", field_number(rt, holder, "connections") > 0);
    try recount_io(rt, state);
    try maybe_emit_server_close(rt, holder);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// The queued callback of closing a server that was not running.
//
pub fn server_close_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const record = held_of(call);
    const callback = field(rt, record, "callback");
    _ = try call_value(rt, callback, field(rt, record, "server"), &.{field(rt, record, "error")});
    assert(value_module.is_object(record));
    return undefined_value;
}

//
// Server.prototype.ref and unref.
//
pub fn server_ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    set_field_bool(rt, holder, "referenced", true);
    try set_property(rt, call.this, "_unref", false_value);
    try recount_io(rt, state);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Server.prototype.unref.
//
pub fn server_unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    set_field_bool(rt, holder, "referenced", false);
    try set_property(rt, call.this, "_unref", true_value);
    try recount_io(rt, state);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// createServer: a Server with the options and connection listener given.
//
pub fn create_server_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const constructor = try node_shared.state_get(rt, state, "Server");
    const made = try function.construct(
        rt,
        constructor,
        &.{ argument(call, 0), argument(call, 1) },
        constructor,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// connect and createConnection: a Socket connecting to the arguments given,
// with the callback called on 'connect'.
//
pub fn connect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const constructor = try node_shared.state_get(rt, state, "Socket");
    const socket = try function.construct(rt, constructor, &.{undefined_value}, constructor);
    const connect = try property(rt, socket, "connect");
    _ = try call_value(rt, connect, socket, &.{
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
    });
    assert(value_module.is_object(socket));
    return socket;
}

//
// isIP, isIPv4 and isIPv6: the address family of a string, as node gives.
//
pub fn is_ip_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const given = argument(call, 0);
    if (!value_module.is_string(given)) {
        return value_module.from_number(0);
    }
    var bytes = text_bytes(rt, given);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const family = net_core.is_ip(bytes.items);
    assert(family <= 6);
    return value_module.from_number(@floatFromInt(family));
}

//
// isIPv4.
//
pub fn is_ipv4_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try is_ip_body(rt, call);
    const is_four = value_module.to_number_unchecked(made) == 4;
    assert(is_four == true or is_four == false);
    return value_module.from_boolean(is_four);
}

//
// isIPv6.
//
pub fn is_ipv6_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try is_ip_body(rt, call);
    const is_six = value_module.to_number_unchecked(made) == 6;
    assert(is_six == true or is_six == false);
    return value_module.from_boolean(is_six);
}

//
// getDefaultAutoSelectFamily and its setter, with node's validation.
//
pub fn get_auto_select_family_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const enabled = field_bool(rt, state, "autoSelectFamily");
    assert(enabled == true or enabled == false);
    return value_module.from_boolean(enabled);
}

//
// setDefaultAutoSelectFamily.
//
pub fn set_auto_select_family_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const given = argument(call, 0);
    if (!value_module.is_boolean(given)) {
        const expected = node_shared.text_value(rt, "boolean");
        return throw_invalid_arg_type(rt, state, "value", expected, given);
    }
    set_field_bool(rt, state, "autoSelectFamily", given == true_value);
    assert(field_bool(rt, state, "autoSelectFamily") == (given == true_value));
    return undefined_value;
}

//
// getDefaultAutoSelectFamilyAttemptTimeout and its setter.
//
pub fn get_auto_select_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const timeout = field_number(rt, state, "autoSelectFamilyAttemptTimeout");
    assert(timeout >= 1);
    return value_module.from_number(timeout);
}

//
// setDefaultAutoSelectFamilyAttemptTimeout, with node's range check.
//
pub fn set_auto_select_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const given = argument(call, 0);
    var number: f64 = -1;
    if (value_module.is_number(given)) {
        number = value_module.to_number_unchecked(given);
    }
    if (number < 1 or number > 2147483647) {
        return throw_out_of_range(rt, state, "value", ">= 1 && <= 2147483647", given);
    }
    set_field_number(rt, state, "autoSelectFamilyAttemptTimeout", number);
    assert(field_number(rt, state, "autoSelectFamilyAttemptTimeout") == number);
    return undefined_value;
}

//
// Reads an address argument as BlockList and SocketAddress do: a string or
// a SocketAddress, with an optional family name, throwing
// ERR_INVALID_ADDRESS or ERR_INVALID_ARG_VALUE as node does. Returns the
// parsed address.
//
pub fn read_address_argument(
    rt: *Runtime,
    state: Value,
    value: Value,
    family_value: Value,
) Thrown!net_core.Address {
    assert(value_module.is_object(state));
    var family = try read_family(rt, state, "options.family", family_value);
    var text_value = value;
    if (value_module.is_object(value)) {
        const address = property(rt, value, "address") catch {
            _ = promise.take_exception(rt);
            return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
        };
        const given_family = property(rt, value, "family") catch {
            _ = promise.take_exception(rt);
            return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
        };
        if (value_module.is_string(address)) {
            text_value = address;
            if (family == 0) {
                family = try read_family(rt, state, "options.family", given_family);
            }
        }
    }
    if (!value_module.is_string(text_value)) {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    }
    var bytes = text_bytes(rt, text_value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const parsed = net_core.parse_address(bytes.items) orelse {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    };
    if (family != 0 and @intFromEnum(parsed.family) != family) {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    }
    assert(@intFromEnum(parsed.family) == 4 or @intFromEnum(parsed.family) == 6);
    return parsed;
}

//
// The SocketAddress constructor: address, port, family and flowlabel from
// the options, with node's defaults and validation.
//
pub fn socket_address_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    try node_shared.require_new(rt, call, "SocketAddress");
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    if (!value_module.is_object(options)) {
        const expected = node_shared.text_value(rt, "object");
        return throw_invalid_arg_type(rt, state, "options", expected, options);
    }
    var address_value = try property(rt, options, "address");
    if (address_value == undefined_value) {
        address_value = node_shared.text_value(rt, "127.0.0.1");
    }
    const family_value = try property(rt, options, "family");
    const parsed = try read_address_argument(rt, state, address_value, family_value);
    var port: u32 = 0;
    const port_value = try property(rt, options, "port");
    if (port_value != undefined_value) {
        port = try read_port(rt, state, "options.port", port_value);
    }
    var flowlabel: f64 = 0;
    const flowlabel_value = try property(rt, options, "flowlabel");
    if (value_module.is_number(flowlabel_value)) {
        flowlabel = value_module.to_number_unchecked(flowlabel_value);
        if (flowlabel < 0 or flowlabel > 0xFFFFF) {
            return throw_out_of_range(
                rt,
                state,
                "options.flowlabel",
                ">= 0 && <= 1048575",
                flowlabel_value,
            );
        }
    }
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    var buffer: [64]u8 = undefined;
    const text = net_core.format_address(parsed, &buffer);
    set_field(rt, holder, "address", node_shared.text_value(rt, text));
    set_field_number(rt, holder, "port", @floatFromInt(port));
    set_field_number(rt, holder, "family", @floatFromInt(@intFromEnum(parsed.family)));
    set_field_number(rt, holder, "flowlabel", flowlabel);
    const prototype = try node_shared.prototype_from_new_target(
        rt,
        call,
        try property(rt, call.callee, "prototype"),
    );
    const made = object.create_object(rt, prototype);
    const holders = try node_shared.state_get(rt, state, "socketAddressHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, holder });
    assert(value_module.is_object(made));
    return made;
}

//
// The SocketAddress getters and toJSON.
//
pub fn socket_address_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "socketAddressHolders",
        call.this,
        "SocketAddress",
    );
    return field(rt, holder, "address");
}

//
// The port getter of SocketAddress.
//
pub fn socket_address_port_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "socketAddressHolders",
        call.this,
        "SocketAddress",
    );
    const port = field_number(rt, holder, "port");
    assert(port >= 0);
    return value_module.from_number(port);
}

//
// The family getter of SocketAddress: "ipv4" or "ipv6".
//
pub fn socket_address_family_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "socketAddressHolders",
        call.this,
        "SocketAddress",
    );
    var text: []const u8 = "ipv4";
    if (field_number(rt, holder, "family") == 6) {
        text = "ipv6";
    }
    assert(text.len == 4);
    return node_shared.text_value(rt, text);
}

//
// The flowlabel getter of SocketAddress.
//
pub fn socket_address_flowlabel_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "socketAddressHolders",
        call.this,
        "SocketAddress",
    );
    const flowlabel = field_number(rt, holder, "flowlabel");
    assert(flowlabel >= 0);
    return value_module.from_number(flowlabel);
}

//
// SocketAddress.prototype.toJSON.
//
pub fn socket_address_to_json_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "socketAddressHolders",
        call.this,
        "SocketAddress",
    );
    const made = object.create_plain_object(rt);
    try set_property(rt, made, "address", field(rt, holder, "address"));
    const port_value = value_module.from_number(field_number(rt, holder, "port"));

    try set_property(rt, made, "port", port_value);
    var text: []const u8 = "ipv4";
    if (field_number(rt, holder, "family") == 6) {
        text = "ipv6";
    }
    try set_property(rt, made, "family", node_shared.text_value(rt, text));
    try set_property(
        rt,
        made,
        "flowlabel",
        value_module.from_number(field_number(rt, holder, "flowlabel")),
    );
    assert(value_module.is_object(made));
    return made;
}

//
// The BlockList constructor: an empty rule list.
//
pub fn block_list_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    try node_shared.require_new(rt, call, "BlockList");
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "rules", node_shared.make_array(rt));
    const prototype = try node_shared.prototype_from_new_target(
        rt,
        call,
        try property(rt, call.callee, "prototype"),
    );
    const made = object.create_object(rt, prototype);
    const holders = try node_shared.state_get(rt, state, "blockListHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, holder });
    assert(value_module.is_object(made));
    return made;
}

//
// Stores a rule in a BlockList holder's rule array as a record the check
// and rules getters read.
//
pub fn store_rule(rt: *Runtime, holder: Value, rule: net_core.Rule) Thrown!void {
    assert(value_module.is_object(holder));
    const record = make_record(rt);
    set_field_number(rt, record, "kind", @floatFromInt(@intFromEnum(rule.kind)));
    set_field_number(rt, record, "family", @floatFromInt(@intFromEnum(rule.family)));
    set_field_number(rt, record, "prefix", @floatFromInt(rule.prefix));
    var index: u32 = 0;
    while (index < 16) {
        var name_buffer: [8]u8 = undefined;
        const first_name = std.fmt.bufPrint(&name_buffer, "f{d}", .{index}) catch unreachable;
        set_field_number(rt, record, first_name, @floatFromInt(rule.first[index]));
        var second_buffer: [8]u8 = undefined;
        const second_name = std.fmt.bufPrint(&second_buffer, "s{d}", .{index}) catch unreachable;
        set_field_number(rt, record, second_name, @floatFromInt(rule.second[index]));
        index += 1;
    }
    const rules = field(rt, holder, "rules");
    _ = try node_shared.array_push(rt, rules, record);
    assert(try node_shared.array_length(rt, rules) > 0);
}

//
// Reads a rule record back into a net_core.Rule.
//
pub fn rule_of_record(rt: *Runtime, record: Value) net_core.Rule {
    assert(value_module.is_object(record));
    var rule = net_core.Rule{
        .kind = .address,
        .family = .ipv4,
        .first = std.mem.zeroes([16]u8),
        .second = std.mem.zeroes([16]u8),
        .prefix = 0,
    };
    rule.kind = @enumFromInt(@as(u32, @intFromFloat(field_number(rt, record, "kind"))));
    rule.family = @enumFromInt(@as(u32, @intFromFloat(field_number(rt, record, "family"))));
    rule.prefix = @intFromFloat(field_number(rt, record, "prefix"));
    var index: u32 = 0;
    while (index < 16) {
        var name_buffer: [8]u8 = undefined;
        const first_name = std.fmt.bufPrint(&name_buffer, "f{d}", .{index}) catch unreachable;
        rule.first[index] = @intFromFloat(field_number(rt, record, first_name));
        var second_buffer: [8]u8 = undefined;
        const second_name = std.fmt.bufPrint(&second_buffer, "s{d}", .{index}) catch unreachable;
        rule.second[index] = @intFromFloat(field_number(rt, record, second_name));
        index += 1;
    }
    assert(@intFromEnum(rule.family) == 4 or @intFromEnum(rule.family) == 6);
    return rule;
}

//
// BlockList.prototype.addAddress and removeAddress: one address rule.
//
pub fn block_list_add_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const parsed = try read_address_argument(rt, state, argument(call, 0), argument(call, 1));
    try store_rule(rt, holder, .{
        .kind = .address,
        .family = parsed.family,
        .first = parsed.bytes,
        .second = std.mem.zeroes([16]u8),
        .prefix = 0,
    });
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// BlockList.prototype.addAddresses: an array of addresses.
//
pub fn block_list_add_addresses_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const given = argument(call, 0);
    if (!value_module.is_object(given)) {
        const expected = node_shared.text_value(rt, "Array");
        return throw_invalid_arg_type(rt, state, "addresses", expected, given);
    }
    const length = try node_shared.array_length(rt, given);
    var index: u64 = 0;
    while (index < length) {
        const value = try node_shared.array_at(rt, given, index);
        index += 1;
        const parsed = try read_address_argument(rt, state, value, undefined_value);
        try store_rule(rt, holder, .{
            .kind = .address,
            .family = parsed.family,
            .first = parsed.bytes,
            .second = std.mem.zeroes([16]u8),
            .prefix = 0,
        });
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// BlockList.prototype.addRange: an inclusive address range, with node's
// check that the start comes before the end.
//
pub fn block_list_add_range_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const start = try read_address_argument(rt, state, argument(call, 0), argument(call, 2));
    const end = try read_address_argument(rt, state, argument(call, 1), argument(call, 2));
    if (start.family != end.family) {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    }
    if (net_core.compare_address(start, end) > 0) {
        const constructor = try node_shared.state_get(rt, state, "SocketAddress");
        const options = object.create_plain_object(rt);
        var buffer: [64]u8 = undefined;
        const text = net_core.format_address(start, &buffer);
        try set_property(rt, options, "address", node_shared.text_value(rt, text));
        const made = try function.construct(rt, constructor, &.{options}, constructor);
        return throw_invalid_arg_value(rt, state, "start", "must come before end", made);
    }
    try store_rule(rt, holder, .{
        .kind = .range,
        .family = start.family,
        .first = start.bytes,
        .second = end.bytes,
        .prefix = 0,
    });
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// BlockList.prototype.addSubnet: a network address and prefix length, with
// node's prefix range check.
//
pub fn block_list_add_subnet_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const parsed = try read_address_argument(rt, state, argument(call, 0), argument(call, 2));
    const prefix_value = argument(call, 1);
    var prefix: f64 = -1;
    if (value_module.is_number(prefix_value)) {
        prefix = value_module.to_number_unchecked(prefix_value);
    }
    var limit: f64 = 32;
    if (parsed.family == .ipv6) {
        limit = 128;
    }
    if (prefix < 0 or prefix > limit) {
        var range_buffer: [32]u8 = undefined;
        const range = std.fmt.bufPrint(&range_buffer, ">= 0 && <= {d}", .{
            @as(i64, @intFromFloat(limit)),
        }) catch unreachable;
        return throw_out_of_range(rt, state, "prefix", range, prefix_value);
    }
    try store_rule(rt, holder, .{
        .kind = .subnet,
        .family = parsed.family,
        .first = parsed.bytes,
        .second = std.mem.zeroes([16]u8),
        .prefix = @intFromFloat(prefix),
    });
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// BlockList.prototype.addCIDR and addCIDRs: subnet rules from CIDR text.
//
pub fn block_list_add_cidr_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    try add_cidr_text(rt, state, holder, argument(call, 0));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Adds one CIDR rule from text, with node's errors for a bad address or
// prefix.
//
pub fn add_cidr_text(rt: *Runtime, state: Value, holder: Value, value: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (!value_module.is_string(value)) {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    }
    var bytes = text_bytes(rt, value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const slash = std.mem.indexOfScalar(u8, bytes.items, '/') orelse {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    };
    const parsed = net_core.parse_address(bytes.items[0..slash]) orelse {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    };
    const prefix_text = bytes.items[slash + 1 ..];
    const prefix = std.fmt.parseInt(u32, prefix_text, 10) catch {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    };
    var limit: u32 = 32;
    if (parsed.family == .ipv6) {
        limit = 128;
    }
    if (prefix > limit) {
        var range_buffer: [32]u8 = undefined;
        const range = std.fmt.bufPrint(&range_buffer, ">= 0 && <= {d}", .{limit}) catch unreachable;
        return throw_out_of_range(
            rt,
            state,
            "prefix",
            range,
            value_module.from_number(@floatFromInt(prefix)),
        );
    }
    try store_rule(rt, holder, .{
        .kind = .subnet,
        .family = parsed.family,
        .first = parsed.bytes,
        .second = std.mem.zeroes([16]u8),
        .prefix = prefix,
    });
}

//
// BlockList.prototype.addCIDRs.
//
pub fn block_list_add_cidrs_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const given = argument(call, 0);
    if (!value_module.is_object(given)) {
        const expected = node_shared.text_value(rt, "Array");
        return throw_invalid_arg_type(rt, state, "cidrs", expected, given);
    }
    const length = try node_shared.array_length(rt, given);
    var index: u64 = 0;
    while (index < length) {
        const value = try node_shared.array_at(rt, given, index);
        index += 1;
        try add_cidr_text(rt, state, holder, value);
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Removes the first rule of a BlockList that equals `rule`, as node's
// remove methods do.
//
pub fn remove_rule(rt: *Runtime, holder: Value, rule: net_core.Rule) Thrown!void {
    assert(value_module.is_object(holder));
    const rules = field(rt, holder, "rules");
    const length = try node_shared.array_length(rt, rules);
    var index: u64 = 0;
    while (index < length) {
        const held = rule_of_record(rt, try node_shared.array_at(rt, rules, index));
        if (held.kind == rule.kind and held.family == rule.family and
            held.prefix == rule.prefix and
            std.mem.eql(u8, &held.first, &rule.first) and
            std.mem.eql(u8, &held.second, &rule.second))
        {
            _ = try node_shared.array_remove_at(rt, rules, index);
            return;
        }
        index += 1;
    }
}

//
// BlockList.prototype.removeAddress.
//
pub fn block_list_remove_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const parsed = try read_address_argument(rt, state, argument(call, 0), argument(call, 1));
    try remove_rule(rt, holder, .{
        .kind = .address,
        .family = parsed.family,
        .first = parsed.bytes,
        .second = std.mem.zeroes([16]u8),
        .prefix = 0,
    });
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// BlockList.prototype.removeRange.
//
pub fn block_list_remove_range_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const start = try read_address_argument(rt, state, argument(call, 0), argument(call, 2));
    const end = try read_address_argument(rt, state, argument(call, 1), argument(call, 2));
    try remove_rule(rt, holder, .{
        .kind = .range,
        .family = start.family,
        .first = start.bytes,
        .second = end.bytes,
        .prefix = 0,
    });
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// BlockList.prototype.removeSubnet.
//
pub fn block_list_remove_subnet_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const parsed = try read_address_argument(rt, state, argument(call, 0), argument(call, 2));
    var prefix: u32 = 0;
    if (value_module.is_number(argument(call, 1))) {
        const number = value_module.to_number_unchecked(argument(call, 1));
        if (number > 0) {
            prefix = @intFromFloat(number);
        }
    }
    try remove_rule(rt, holder, .{
        .kind = .subnet,
        .family = parsed.family,
        .first = parsed.bytes,
        .second = std.mem.zeroes([16]u8),
        .prefix = prefix,
    });
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// BlockList.prototype.removeCIDR.
//
pub fn block_list_remove_cidr_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const given = argument(call, 0);
    if (!value_module.is_string(given)) {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    }
    var bytes = text_bytes(rt, given);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const rule = net_core.parse_cidr(bytes.items) orelse {
        return throw_coded_error(rt, "Error", "ERR_INVALID_ADDRESS", "Invalid socket address");
    };
    try remove_rule(rt, holder, rule);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// BlockList.prototype.check: whether an address is blocked, false for an
// address that does not parse, as node gives.
//
pub fn block_list_check_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const parsed = read_address_argument(rt, state, argument(call, 0), argument(call, 1)) catch {
        _ = promise.take_exception(rt);
        return false_value;
    };
    const rules = field(rt, holder, "rules");
    const length = try node_shared.array_length(rt, rules);
    var index: u64 = 0;
    while (index < length) {
        const rule = rule_of_record(rt, try node_shared.array_at(rt, rules, index));
        index += 1;
        if (net_core.rule_matches(rule, parsed)) {
            return true_value;
        }
    }
    assert(value_module.is_object(holder));
    return false_value;
}

//
// BlockList.prototype.clear.
//
pub fn block_list_clear_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    set_field(rt, holder, "rules", node_shared.make_array(rt));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// The rules getter of BlockList: the rule texts in node's order, IPv6 rules
// before IPv4 as node's two lists give them.
//
pub fn block_list_rules_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const made = node_shared.make_array(rt);
    const rules = field(rt, holder, "rules");
    const length = try node_shared.array_length(rt, rules);
    // Node lists the rules by kind, addresses then subnets then ranges,
    // with the IPv6 rules of each kind before the IPv4 ones, because its
    // internal lists hold them that way.
    const kinds = [_]net_core.RuleKind{ .address, .subnet, .range };
    const families = [_]net_core.Family{ .ipv6, .ipv4 };
    for (kinds) |kind| {
        for (families) |family| {
            var index: u64 = 0;
            while (index < length) {
                const rule = rule_of_record(rt, try node_shared.array_at(rt, rules, index));
                index += 1;
                if (rule.kind != kind) {
                    continue;
                }
                if (rule.family != family) {
                    continue;
                }
                var buffer: [160]u8 = undefined;
                const text = net_core.rule_text(rule, &buffer);
                _ = try node_shared.array_push(rt, made, node_shared.text_value(rt, text));
            }
        }
    }
    assert(value_module.is_object(made));
    return made;
}

//
// The size getter of BlockList.
//
pub fn block_list_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const rules = field(rt, holder, "rules");
    const length = try node_shared.array_length(rt, rules);
    assert(length >= 0);
    return value_module.from_number(@floatFromInt(length));
}

//
// BlockList.prototype.toJSON: the rules array, as node gives.
//
pub fn block_list_to_json_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return block_list_rules_body(rt, call);
}

//
// BlockList.prototype.fromJSON: reads rule texts back into the list, as
// node gives. It is a prototype method in node, not a static one.
//
pub fn block_list_from_json_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "blockListHolders",
        call.this,
        "BlockList",
    );
    const given = argument(call, 0);
    if (!value_module.is_object(given)) {
        const expected = node_shared.text_value(rt, "Array");
        return throw_invalid_arg_type(rt, state, "rules", expected, given);
    }
    set_field(rt, holder, "rules", node_shared.make_array(rt));
    const length = try node_shared.array_length(rt, given);
    var index: u64 = 0;
    while (index < length) {
        const value = try node_shared.array_at(rt, given, index);
        index += 1;
        if (!value_module.is_string(value)) {
            continue;
        }
        var bytes = text_bytes(rt, value);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        try add_rule_text(rt, state, holder, bytes.items);
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Adds a rule from its text form, as fromJSON reads them: "Address: IPv4
// 127.0.0.1", "Range: IPv4 10.0.0.1-10.0.0.9" and "Subnet: IPv4
// 10.0.0.0/8".
//
pub fn add_rule_text(rt: *Runtime, state: Value, holder: Value, text: []const u8) Thrown!void {
    assert(text.len > 0);
    assert(value_module.is_object(holder));
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return;
    const kind_text = text[0..colon];
    var rest = std.mem.trim(u8, text[colon + 1 ..], " ");
    if (std.mem.startsWith(u8, rest, "IPv4 ")) {
        rest = rest[5..];
    } else if (std.mem.startsWith(u8, rest, "IPv6 ")) {
        rest = rest[5..];
    }
    if (std.mem.eql(u8, kind_text, "Address")) {
        const parsed = net_core.parse_address(rest) orelse return;
        try store_rule(rt, holder, .{
            .kind = .address,
            .family = parsed.family,
            .first = parsed.bytes,
            .second = std.mem.zeroes([16]u8),
            .prefix = 0,
        });
        return;
    }
    if (std.mem.eql(u8, kind_text, "Subnet")) {
        const rule = net_core.parse_cidr(rest) orelse return;
        try store_rule(rt, holder, rule);
        return;
    }
    if (std.mem.eql(u8, kind_text, "Range")) {
        const dash = std.mem.lastIndexOfScalar(u8, rest, '-') orelse return;
        const start = net_core.parse_address(rest[0..dash]) orelse return;
        const end = net_core.parse_address(rest[dash + 1 ..]) orelse return;
        try store_rule(rt, holder, .{
            .kind = .range,
            .family = start.family,
            .first = start.bytes,
            .second = end.bytes,
            .prefix = 0,
        });
        return;
    }
    _ = state;
}

//
// The BoundSocket constructor and its methods. A bound socket binds at
// once, in the constructor, to the host and port or the unix path its
// options name, as node's BoundSocket does. A server adopts it with
// listen(boundSocket), after which the bound socket's own methods throw
// ERR_SOCKET_HANDLE_ADOPTED, as they do after close.
//
pub fn bound_socket_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    try node_shared.require_new(rt, call, "BoundSocket");
    const options = argument(call, 0);
    if (options != undefined_value) {
        if (!value_module.is_object(options) or object.is_array(options)) {
            const expected = node_shared.text_value(rt, "object");
            return throw_invalid_arg_type(rt, state, "options", expected, options);
        }
    }
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field_number(rt, holder, "handle", -1);
    set_field_bool(rt, holder, "adopted", false);
    try bind_bound_socket(rt, state, holder, options);
    const prototype = try property(rt, call.callee, "prototype");
    const made = object.create_object(rt, prototype);
    set_field(rt, holder, "socket", made);
    const holders = try node_shared.state_get(rt, state, "boundSocketHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, holder });
    assert(value_module.is_object(made));
    return made;
}

//
// Binds the bound socket `holder` records to the endpoint `options` names:
// a unix path, or a numeric host and port, with no name resolution, as
// node's BoundSocket binds. A failure throws the system error.
//
pub fn bind_bound_socket(
    rt: *Runtime,
    state: Value,
    holder: Value,
    options: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    var path_value = undefined_value;
    var host_value = undefined_value;
    var port_value = undefined_value;
    var ipv6_only = false;
    var exclusive = false;
    if (options != undefined_value) {
        path_value = try property(rt, options, "path");
        host_value = try property(rt, options, "host");
        port_value = try property(rt, options, "port");
        ipv6_only = conversions.to_boolean(try property(rt, options, "ipv6Only"));
        exclusive = conversions.to_boolean(try property(rt, options, "exclusive"));
        const reuse_port = try property(rt, options, "reusePort");
        if (path_value != undefined_value) {
            if (!value_module.is_string(path_value)) {
                const expected = node_shared.text_value(rt, "string");
                return throw_invalid_arg_type(
                    rt,
                    state,
                    "options.path",
                    expected,
                    path_value,
                );
            }
            if (host_value != undefined_value or port_value != undefined_value or
                ipv6_only or conversions.to_boolean(reuse_port))
            {
                return throw_invalid_arg_value(
                    rt,
                    state,
                    "options",
                    "path is mutually exclusive with host, port, ipv6Only, and reusePort",
                    options,
                );
            }
        }
    }
    var endpoint = std.mem.zeroes(platform_module.SocketEndpoint);
    if (value_module.is_string(path_value)) {
        var path_bytes = text_bytes(rt, path_value);
        defer path_bytes.deinit(runtime_state.system_allocator(rt));
        endpoint = endpoint_of_socket_path(rt, path_bytes.items) orelse {
            const made = try make_socket_error(rt, 36, "bind", undefined_value, -1, path_value);
            return runtime_state.throw_value(rt, made);
        };
        set_field(rt, holder, "path", path_value);
        set_field_number(rt, holder, "family", 0);
    } else {
        var port: u32 = 0;
        if (port_value != undefined_value) {
            port = try read_port(rt, state, "options.port", port_value);
        }
        endpoint.family = 4;
        if (ipv6_only) {
            endpoint.family = 6;
        }
        if (host_value != undefined_value) {
            if (!value_module.is_string(host_value)) {
                const expected = node_shared.text_value(rt, "string");
                return throw_invalid_arg_type(rt, state, "options.host", expected, host_value);
            }
            var host_bytes = text_bytes(rt, host_value);
            defer host_bytes.deinit(runtime_state.system_allocator(rt));
            const parsed = net_core.parse_address(host_bytes.items) orelse {
                return throw_invalid_arg_value(
                    rt,
                    state,
                    "options.host",
                    "must be a numeric IP address; " ++
                        "net.BoundSocket does not perform DNS resolution",
                    host_value,
                );
            };
            endpoint = endpoint_of(parsed, port);
        } else {
            endpoint.port = port;
        }
        set_field_number(rt, holder, "family", @floatFromInt(endpoint.family));
    }
    const handle = platform_module.socket_open(&rt.platform, endpoint.family);
    if (handle < 0) {
        const made = try make_socket_error(
            rt,
            @intCast(-handle),
            "bind",
            host_value,
            @floatFromInt(endpoint.port),
            path_value,
        );
        return runtime_state.throw_value(rt, made);
    }
    const code = platform_module.socket_bind(
        &rt.platform,
        handle,
        &endpoint,
        reuse_address(rt, !exclusive),
        ipv6_only,
    );
    if (code != 0) {
        _ = platform_module.socket_close(&rt.platform, handle);
        var address_value = host_value;
        if (!value_module.is_string(address_value) and endpoint.family != 0) {
            var family: net_core.Family = .ipv4;
            if (endpoint.family == 6) {
                family = .ipv6;
            }
            const address = net_core.Address{ .family = family, .bytes = endpoint.bytes };
            var buffer: [64]u8 = undefined;
            const text = net_core.format_address(address, &buffer);
            address_value = node_shared.text_value(rt, text);
        }
        const made = try make_socket_error(
            rt,
            -code,
            "bind",
            address_value,
            @floatFromInt(endpoint.port),
            path_value,
        );
        return runtime_state.throw_value(rt, made);
    }
    set_field_number(rt, holder, "handle", @floatFromInt(handle));
    var local = std.mem.zeroes(platform_module.SocketEndpoint);
    if (platform_module.socket_local_endpoint(&rt.platform, handle, &local) == 0) {
        store_endpoint(rt, holder, "local", &local);
    }
    assert(field_number(rt, holder, "handle") >= 0);
}

//
// Returns the holder of a bound socket, throwing node's adopted error when
// a server has adopted it or it has closed, as every BoundSocket method
// does then.
//
// Whether a TCP bind sets SO_REUSEADDR, as libuv binds: where `wanted` on Linux and macOS,
// and never on Windows, where the option lets a second socket take an address already in
// use, so a listen there gives EADDRINUSE as node's does.
//
pub fn reuse_address(rt: *Runtime, wanted: bool) bool {
    return wanted and rt.platform.os != .windows;
}

//
pub fn bound_socket_holder(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = try node_shared.instance_state(
        rt,
        state,
        "boundSocketHolders",
        target,
        "BoundSocket",
    );
    if (field_bool(rt, holder, "adopted")) {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_SOCKET_HANDLE_ADOPTED",
            "The bound socket has already been adopted by a server or socket",
        );
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// BoundSocket.prototype.address: the bound address object, or the unix
// path for a pipe, as node gives.
//
pub fn bound_socket_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try bound_socket_holder(rt, state, call.this);
    if (field_number(rt, holder, "family") == 0) {
        return field(rt, holder, "path");
    }
    const made = object.create_plain_object(rt);
    try set_property(rt, made, "address", field(rt, holder, "localAddress"));
    try set_property(rt, made, "family", family_text(rt, field_number(rt, holder, "localFamily")));
    const port_value = value_module.from_number(field_number(rt, holder, "localPort"));
    try set_property(rt, made, "port", port_value);
    assert(value_module.is_object(made));
    return made;
}

//
// BoundSocket.prototype.fd: the descriptor of the bound socket, as a
// method, as node gives it: -1 on Windows, where a socket has none.
//
pub fn bound_socket_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try bound_socket_holder(rt, state, call.this);
    const handle = field_number(rt, holder, "handle");
    assert(handle >= 0);
    if (rt.platform.os == .windows) {
        // A Windows socket is a handle and no file descriptor, and libuv gives -1.
        return value_module.from_number(-1);
    }
    return value_module.from_number(handle);
}

//
// BoundSocket.prototype.close: closes the bound socket. A later call
// throws the adopted error, as node throws it.
//
pub fn bound_socket_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try bound_socket_holder(rt, state, call.this);
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0) {
        _ = platform_module.socket_close(&rt.platform, handle);
        set_field_number(rt, holder, "handle", -1);
    }
    set_field_bool(rt, holder, "adopted", true);
    assert(field_bool(rt, holder, "adopted"));
    return undefined_value;
}

//
// The isPipe getter of BoundSocket.prototype: whether the bound socket is
// a unix socket or named pipe.
//
pub fn bound_socket_is_pipe_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try bound_socket_holder(rt, state, call.this);
    const is_pipe = field_number(rt, holder, "family") == 0;
    assert(is_pipe == true or is_pipe == false);
    return value_module.from_boolean(is_pipe);
}

//
// _createServerHandle: node's internal handle maker. It gives a handle
// object with reading and onconnection fields and bind, listen, close and
// getsockname methods over a real socket, as node's TCP and Pipe handles
// give. The server itself does not use it; programs that call it get the
// same form node gives.
//
pub fn create_server_handle_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const address_type = argument(call, 2);
    var is_pipe = false;
    if (value_module.is_number(address_type)) {
        is_pipe = value_module.to_number_unchecked(address_type) == -1;
    }
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field_number(rt, holder, "handle", -1);
    set_field_bool(rt, holder, "isPipe", is_pipe);
    const prototype = object.create_plain_object(rt);
    var constructor_name: []const u8 = "TCP";
    if (is_pipe) {
        constructor_name = "Pipe";
    }
    const constructor = make_closure(
        rt,
        server_handle_constructor_body,
        constructor_name,
        0,
        holder,
    );
    node_shared.define_data(rt, prototype, "constructor", constructor, attribute.default_data);
    const methods = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{ .name = "bind", .body = server_handle_bind_body, .length = 2 },
        .{ .name = "bind6", .body = server_handle_bind_body, .length = 2 },
        .{ .name = "listen", .body = server_handle_listen_body, .length = 1 },
        .{ .name = "close", .body = server_handle_close_body, .length = 1 },
        .{ .name = "getsockname", .body = server_handle_getsockname_body, .length = 1 },
        .{ .name = "getpeername", .body = server_handle_getpeername_body, .length = 1 },
        .{ .name = "connect", .body = server_handle_connect_body, .length = 2 },
        .{ .name = "connect6", .body = server_handle_connect_body, .length = 2 },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(
            rt,
            prototype,
            method.name,
            method.body,
            method.length,
            holder,
            false,
        );
    }
    const made = object.create_object(rt, prototype);
    node_shared.define_data(rt, made, "reading", false_value, attribute.default_data);
    node_shared.define_data(rt, made, "onconnection", null_value, attribute.default_data);
    set_field(rt, holder, "handleObject", made);
    assert(value_module.is_object(made));
    return made;
}

//
// The constructor function of a server handle's prototype, named TCP or
// Pipe as node's handle classes are.
//
pub fn server_handle_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    _ = rt;
    return undefined_value;
}

//
// A server handle's bind: opens and binds the socket, giving zero or the
// negative errno, as node's handle bind gives.
//
pub fn server_handle_bind_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const address_value = argument(call, 0);
    var endpoint = std.mem.zeroes(platform_module.SocketEndpoint);
    if (field_bool(rt, holder, "isPipe")) {
        if (!value_module.is_string(address_value)) {
            return value_module.from_number(-22);
        }
        var path_bytes = text_bytes(rt, address_value);
        defer path_bytes.deinit(runtime_state.system_allocator(rt));
        endpoint = endpoint_of_socket_path(rt, path_bytes.items) orelse {
            return value_module.from_number(-36);
        };
        set_field(rt, holder, "path", address_value);
    } else {
        endpoint.family = 4;
        if (value_module.is_string(address_value)) {
            var address_bytes = text_bytes(rt, address_value);
            defer address_bytes.deinit(runtime_state.system_allocator(rt));
            if (net_core.parse_address(address_bytes.items)) |parsed| {
                endpoint = endpoint_of(parsed, 0);
            }
        }
        const port_value = argument(call, 1);
        if (value_module.is_number(port_value)) {
            const port = value_module.to_number_unchecked(port_value);
            if (port >= 0 and port < 65536) {
                endpoint.port = @intFromFloat(port);
            }
        }
    }
    const handle = platform_module.socket_open(&rt.platform, endpoint.family);
    if (handle < 0) {
        return value_module.from_number(@floatFromInt(handle));
    }
    const code = platform_module.socket_bind(&rt.platform, handle, &endpoint, reuse_address(rt, true), false);
    if (code != 0) {
        _ = platform_module.socket_close(&rt.platform, handle);
        return value_module.from_number(@floatFromInt(code));
    }
    set_field_number(rt, holder, "handle", @floatFromInt(handle));
    assert(field_number(rt, holder, "handle") >= 0);
    return value_module.from_number(0);
}

//
// A server handle's listen: starts listening with the backlog given,
// giving zero or the negative errno.
//
pub fn server_handle_listen_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle < 0) {
        return value_module.from_number(-9);
    }
    var backlog: u32 = 511;
    const backlog_value = argument(call, 0);
    if (value_module.is_number(backlog_value)) {
        const given = value_module.to_number_unchecked(backlog_value);
        if (given > 0 and given < 65536) {
            backlog = @intFromFloat(given);
        }
    }
    const code = platform_module.socket_listen(&rt.platform, handle, backlog);
    assert(code <= 0);
    return value_module.from_number(@floatFromInt(code));
}

//
// A server handle's close: closes the socket and calls back on the tick
// queue when a callback was given, as node's handle close does.
//
pub fn server_handle_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle >= 0) {
        _ = platform_module.socket_close(&rt.platform, handle);
        set_field_number(rt, holder, "handle", -1);
    }
    const callback = argument(call, 0);
    if (is_function(callback)) {
        const state = field(rt, holder, "state");
        const process = try node_shared.state_get(rt, state, "process");
        _ = try call_method(rt, process, "nextTick", &.{callback});
    }
    assert(field_number(rt, holder, "handle") == -1);
    return undefined_value;
}

//
// A server handle's getsockname: fills the object given with address,
// family and port, giving zero or the negative errno, as node's does.
//
pub fn server_handle_getsockname_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle < 0) {
        return value_module.from_number(-9);
    }
    var local = std.mem.zeroes(platform_module.SocketEndpoint);
    const code = platform_module.socket_local_endpoint(&rt.platform, handle, &local);
    if (code != 0) {
        return value_module.from_number(@floatFromInt(code));
    }
    const out = argument(call, 0);
    if (value_module.is_object(out)) {
        store_endpoint(rt, holder, "local", &local);
        try set_property(rt, out, "address", field(rt, holder, "localAddress"));
        try set_property(rt, out, "family", family_text(rt, @floatFromInt(local.family)));
        try set_property(rt, out, "port", value_module.from_number(@floatFromInt(local.port)));
    }
    assert(local.family <= 6);
    return value_module.from_number(0);
}

//
// A server handle's getpeername: fills the object given with the peer's
// address, family and port, giving zero or the negative errno, as node's
// does; a handle that is not connected gives ENOTCONN.
//
pub fn server_handle_getpeername_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const handle: i64 = @intFromFloat(field_number(rt, holder, "handle"));
    if (handle < 0) {
        return value_module.from_number(-9);
    }
    var remote = std.mem.zeroes(platform_module.SocketEndpoint);
    const code = platform_module.socket_remote_endpoint(&rt.platform, handle, &remote);
    if (code != 0) {
        return value_module.from_number(@floatFromInt(code));
    }
    const out = argument(call, 0);
    if (value_module.is_object(out)) {
        store_endpoint(rt, holder, "remote", &remote);
        try set_property(rt, out, "address", field(rt, holder, "remoteAddress"));
        try set_property(rt, out, "family", family_text(rt, @floatFromInt(remote.family)));
        try set_property(rt, out, "port", value_module.from_number(@floatFromInt(remote.port)));
    }
    assert(remote.family <= 6);
    return value_module.from_number(0);
}

//
// A server handle's connect: not used by the server path; gives the
// invalid argument errno node gives a handle in the wrong state.
//
pub fn server_handle_connect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    _ = rt;
    const holder = held_of(call);
    assert(value_module.is_object(holder));
    return value_module.from_number(-22);
}

//
// Socket.prototype._destroy: the stream destroy implementation under node's
// name.
//
pub fn socket_prototype_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const destroy = make_closure(rt, socket_destroy_body, "destroy", 2, holder);
    return call_value(rt, destroy, call.this, &.{ argument(call, 0), argument(call, 1) });
}

//
// Socket.prototype._write and _writev and _writeGeneric: the write
// implementation under node's names. _writev writes each chunk in turn.
//
pub fn socket_prototype_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const write = make_closure(rt, socket_write_body, "write", 3, holder);
    return call_value(rt, write, call.this, &.{
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    });
}

//
// Socket.prototype._writev.
//
pub fn socket_writev_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const chunks = argument(call, 0);
    const callback = argument(call, 1);
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const parts = node_shared.make_array(rt);
    if (value_module.is_object(chunks)) {
        const length = try node_shared.array_length(rt, chunks);
        var index: u64 = 0;
        while (index < length) {
            const entry = try node_shared.array_at(rt, chunks, index);
            index += 1;
            const chunk = try property(rt, entry, "chunk");
            _ = try node_shared.array_push(rt, parts, chunk);
        }
    }
    const joined = try call_method(rt, buffer, "concat", &.{parts});
    const write = make_closure(rt, socket_write_body, "write", 3, holder);
    return call_value(rt, write, call.this, &.{ joined, undefined_value, callback });
}

//
// Socket.prototype._getpeername and _getsockname: the endpoint objects.
//
pub fn socket_getpeername_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const made = object.create_plain_object(rt);
    const family = field_number(rt, holder, "remoteFamily");
    if (family == 4 or family == 6) {
        try set_property(rt, made, "address", field(rt, holder, "remoteAddress"));
        try set_property(rt, made, "family", family_text(rt, family));
        const port_value = value_module.from_number(field_number(rt, holder, "remotePort"));

        try set_property(rt, made, "port", port_value);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Socket.prototype._getsockname.
//
pub fn socket_getsockname_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return socket_address_body(rt, call);
}

//
// Socket.prototype._reset, _unrefTimer and _onTimeout: node's internal
// steps under their names.
//
pub fn socket_reset_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    set_field_bool(rt, holder, "wantRead", false);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Socket.prototype._unrefTimer.
//
pub fn socket_unref_timer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const timer = field(rt, holder, "timer");
    if (value_module.is_object(timer)) {
        _ = call_method(rt, timer, "unref", &.{}) catch {
            _ = promise.take_exception(rt);
        };
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Socket.prototype._onTimeout.
//
pub fn socket_on_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    _ = try emit(rt, call.this, "timeout", &.{});
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// The _connecting getter of Socket.prototype.
//
pub fn socket_connecting_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const connecting = field_bool(rt, holder, "connecting");
    assert(connecting == true or connecting == false);
    return value_module.from_boolean(connecting);
}

//
// The timeout accessor of Socket.prototype.
//
pub fn socket_timeout_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const timeout = field_number(rt, holder, "timeout");
    if (timeout < 0) {
        return undefined_value;
    }
    return value_module.from_number(timeout);
}

//
// The timeout setter of Socket.prototype.
//
pub fn socket_timeout_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    _ = try socket_set_timeout(rt, state, holder, argument(call, 0), undefined_value);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Server.prototype._listen2, _emitCloseIfDrained and _setupWorker: node's
// internal steps under their names. _listen2 starts listening on the
// address, port and family it is given.
//
pub fn server_listen2_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    const address = argument(call, 0);
    const port = argument(call, 1);
    if (value_module.is_string(address)) {
        set_field(rt, holder, "address", address);
        var bytes = text_bytes(rt, address);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        if (net_core.parse_address(bytes.items)) |parsed| {
            set_field_number(rt, holder, "family", @floatFromInt(@intFromEnum(parsed.family)));
        }
    }
    if (value_module.is_number(port)) {
        set_field_number(rt, holder, "port", value_module.to_number_unchecked(port));
    }
    set_field_bool(rt, holder, "pendingListen", true);
    set_field_bool(rt, holder, "counted", true);
    const pending = try node_shared.state_get(rt, state, "pending");
    _ = try node_shared.array_push(rt, pending, holder);
    try recount_io(rt, state);
    assert(value_module.is_object(call.this));
    return undefined_value;
}

//
// Server.prototype._emitCloseIfDrained.
//
pub fn server_emit_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    try maybe_emit_server_close(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Server.prototype._setupWorker: node's cluster step, which does nothing
// outside a worker, as here.
//
pub fn server_setup_worker_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    _ = try node_shared.instance_state(rt, state, "serverHolders", call.this, "Server");
    assert(value_module.is_object(call.this));
    return undefined_value;
}

//
// Makes the Socket class over Duplex, with node's prototype methods in
// node's order, enumerable as node defines them.
//
pub fn create_socket_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const duplex = try node_shared.state_get(rt, state, "Duplex");
    const duplex_prototype = try property(rt, duplex, "prototype");
    const prototype = object.create_object(rt, duplex_prototype);
    const constructor = node_shared.create_class(
        rt,
        socket_constructor_body,
        "Socket",
        1,
        prototype,
        duplex,
        state,
    );
    const methods = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{ .name = "_unrefTimer", .body = socket_unref_timer_body, .length = 0 },
        .{ .name = "_final", .body = socket_final_method_body, .length = 1 },
        .{ .name = "setTimeout", .body = socket_set_timeout_body, .length = 2 },
        .{ .name = "_onTimeout", .body = socket_on_timeout_body, .length = 0 },
        .{ .name = "setNoDelay", .body = socket_set_no_delay_body, .length = 1 },
        .{ .name = "setKeepAlive", .body = socket_set_keep_alive_body, .length = 4 },
        .{ .name = "setTypeOfService", .body = socket_set_type_of_service_body, .length = 1 },
        .{ .name = "getTypeOfService", .body = socket_get_type_of_service_body, .length = 0 },
        .{ .name = "address", .body = socket_address_body, .length = 0 },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(
            rt,
            prototype,
            method.name,
            method.body,
            method.length,
            state,
            true,
        );
    }
    define_accessor(rt, prototype, "_connecting", socket_connecting_body, null, state, false);
    define_accessor(rt, prototype, "pending", socket_pending_body, null, state, false);
    define_accessor(rt, prototype, "readyState", socket_ready_state_body, null, state, false);
    define_accessor(rt, prototype, "bufferSize", socket_buffer_size_body, null, state, false);
    const more = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{ .name = "_read", .body = socket_read_method_body, .length = 1 },
        .{ .name = "end", .body = socket_end_body, .length = 3 },
        .{ .name = "resetAndDestroy", .body = socket_reset_and_destroy_body, .length = 0 },
        .{ .name = "pause", .body = socket_pause_body, .length = 0 },
        .{ .name = "resume", .body = socket_resume_body, .length = 0 },
        .{ .name = "read", .body = socket_read_method_body, .length = 1 },
        .{ .name = "destroySoon", .body = socket_destroy_soon_body, .length = 0 },
        .{ .name = "_destroy", .body = socket_prototype_destroy_body, .length = 2 },
        .{ .name = "_reset", .body = socket_reset_body, .length = 0 },
        .{ .name = "_getpeername", .body = socket_getpeername_body, .length = 0 },
    };
    inline for (more) |method| {
        _ = node_shared.define_method_on(
            rt,
            prototype,
            method.name,
            method.body,
            method.length,
            state,
            true,
        );
    }
    define_accessor(rt, prototype, "bytesRead", socket_bytes_read_body, null, state, true);
    define_accessor(rt, prototype, "remoteAddress", socket_remote_address_body, null, state, true);
    define_accessor(rt, prototype, "remoteFamily", socket_remote_family_body, null, state, true);
    define_accessor(rt, prototype, "remotePort", socket_remote_port_body, null, state, true);
    node_shared.define_kept_method(rt, prototype, "_getsockname", socket_getsockname_body, 0, state, true, @src());
    define_accessor(rt, prototype, "localAddress", socket_local_address_body, null, state, true);
    define_accessor(rt, prototype, "localPort", socket_local_port_body, null, state, true);
    define_accessor(rt, prototype, "localFamily", socket_local_family_body, null, state, true);
    node_shared.define_kept_method(rt, prototype, "_writeGeneric", socket_prototype_write_body, 4, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "_writev", socket_writev_body, 2, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "_write", socket_prototype_write_body, 3, state, true, @src());
    define_accessor(
        rt,
        prototype,
        "_bytesDispatched",
        socket_bytes_written_body,
        null,
        state,
        true,
    );
    define_accessor(rt, prototype, "bytesWritten", socket_bytes_written_body, null, state, true);
    node_shared.define_kept_method(rt, prototype, "connect", socket_connect_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "ref", socket_ref_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "unref", socket_unref_body, 0, state, true, @src());
    define_accessor(
        rt,
        prototype,
        "_handle",
        socket_handle_body,
        socket_handle_set_body,
        state,
        false,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Socket.prototype._final under its prototype name.
//
pub fn socket_final_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(rt, state, "socketHolders", call.this, "Socket");
    const final = make_closure(rt, socket_final_body, "final", 1, holder);
    return call_value(rt, final, call.this, &.{argument(call, 0)});
}

//
// Defines an accessor on a prototype with node's attributes: configurable,
// enumerable when asked, with a getter and an optional setter.
//
pub fn define_accessor(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
    comptime setter: ?define.NativeBody,
    state: Value,
    enumerable: bool,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    node_shared.define_accessor_on(rt, prototype, name, getter, setter, state, enumerable);
}

//
// BlockList.isBlockList: whether a value is a BlockList this module made,
// as node checks its internal brand.
//
pub fn block_list_is_block_list_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const given = argument(call, 0);
    if (!value_module.is_object(given)) {
        return false_value;
    }
    const holders = try node_shared.state_get(rt, state, "blockListHolders");
    const held = try node_shared.call_weak_map(rt, holders, "has", &.{given});
    assert(held == true_value or held == false_value);
    return held;
}

//
// SocketAddress.isSocketAddress: whether a value is a SocketAddress this
// module made, as node checks its internal brand.
//
pub fn socket_address_is_socket_address_body(
    rt: *Runtime,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const given = argument(call, 0);
    if (!value_module.is_object(given)) {
        return false_value;
    }
    const holders = try node_shared.state_get(rt, state, "socketAddressHolders");
    const held = try node_shared.call_weak_map(rt, holders, "has", &.{given});
    assert(held == true_value or held == false_value);
    return held;
}

//
// SocketAddress.parse: a SocketAddress from address text, with an optional
// port after a colon and brackets around an IPv6 address, or undefined
// when the text names no address, as node gives.
//
pub fn socket_address_parse_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const given = argument(call, 0);
    if (!value_module.is_string(given)) {
        const expected = node_shared.text_value(rt, "string");
        return throw_invalid_arg_type(rt, state, "input", expected, given);
    }
    var bytes = text_bytes(rt, given);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const text = bytes.items;
    var address_text = text;
    var port: u32 = 0;
    if (text.len > 0 and text[0] == '[') {
        const close = std.mem.indexOfScalar(u8, text, ']') orelse return undefined_value;
        address_text = text[1..close];
        if (close + 1 < text.len) {
            if (text[close + 1] != ':') {
                return undefined_value;
            }
            port = parse_port_text(text[close + 2 ..]) orelse return undefined_value;
        }
    } else if (std.mem.indexOfScalar(u8, text, ':') != null) {
        // Without brackets only the IPv4 form with a port parses; a bare
        // IPv6 address gives undefined, as node's parse gives.
        const colon = std.mem.lastIndexOfScalar(u8, text, ':') orelse return undefined_value;
        port = parse_port_text(text[colon + 1 ..]) orelse return undefined_value;
        address_text = text[0..colon];
        const parsed_v4 = net_core.parse_address(address_text) orelse return undefined_value;
        if (parsed_v4.family != .ipv4) {
            return undefined_value;
        }
    }
    if (port == 80) {
        // Node's parse goes through URL parsing, which drops the default
        // http port, so a port of 80 reads back as no port.
        port = 0;
    }
    const parsed = net_core.parse_address(address_text) orelse return undefined_value;
    const options = object.create_plain_object(rt);
    try set_property(rt, options, "address", node_shared.text_value(rt, address_text));
    try set_property(rt, options, "port", value_module.from_number(@floatFromInt(port)));
    _ = parsed;
    const constructor = try node_shared.state_get(rt, state, "SocketAddress");
    const made = try function.construct(rt, constructor, &.{options}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the port a decimal text names, or null when it names none in
// range, for SocketAddress.parse.
//
pub fn parse_port_text(text: []const u8) ?u32 {
    assert(text.len <= 64);
    if (text.len == 0 or text.len > 5) {
        return null;
    }
    var port: u32 = 0;
    for (text) |byte| {
        if (byte < '0' or byte > '9') {
            return null;
        }
        port = port * 10 + (byte - '0');
    }
    if (port > 65535) {
        return null;
    }
    assert(port <= 65535);
    return port;
}

//
// Makes the Server class over EventEmitter, with node's prototype methods
// in node's order.
//
pub fn create_server_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const emitter_prototype = try property(rt, emitter, "prototype");
    const prototype = object.create_object(rt, emitter_prototype);
    const constructor = node_shared.create_class(
        rt,
        server_constructor_body,
        "Server",
        2,
        prototype,
        emitter,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "_listen2", server_listen2_body, 6, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "listen", server_listen_body, 0, state, true, @src());
    define_accessor(rt, prototype, "listening", server_listening_body, null, state, true);
    node_shared.define_kept_method(rt, prototype, "address", server_address_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "getConnections", server_get_connections_body, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "close", server_close_body, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "_emitCloseIfDrained", server_emit_close_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "_setupWorker", server_setup_worker_body, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "ref", server_ref_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "unref", server_unref_body, 0, state, true, @src());
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the BlockList class, with node's prototype methods in node's order,
// not enumerable as a class defines them.
//
pub fn create_block_list_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        block_list_constructor_body,
        "BlockList",
        0,
        prototype,
        0,
        state,
    );
    const methods = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{ .name = "addAddress", .body = block_list_add_address_body, .length = 1 },
        .{ .name = "addAddresses", .body = block_list_add_addresses_body, .length = 1 },
        .{ .name = "addRange", .body = block_list_add_range_body, .length = 2 },
        .{ .name = "addSubnet", .body = block_list_add_subnet_body, .length = 2 },
        .{ .name = "addCIDR", .body = block_list_add_cidr_body, .length = 1 },
        .{ .name = "addCIDRs", .body = block_list_add_cidrs_body, .length = 1 },
        .{ .name = "removeAddress", .body = block_list_remove_address_body, .length = 1 },
        .{ .name = "removeRange", .body = block_list_remove_range_body, .length = 2 },
        .{ .name = "removeSubnet", .body = block_list_remove_subnet_body, .length = 2 },
        .{ .name = "removeCIDR", .body = block_list_remove_cidr_body, .length = 1 },
        .{ .name = "check", .body = block_list_check_body, .length = 1 },
        .{ .name = "clear", .body = block_list_clear_body, .length = 0 },
        .{ .name = "toJSON", .body = block_list_to_json_body, .length = 0 },
        .{ .name = "fromJSON", .body = block_list_from_json_body, .length = 1 },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(
            rt,
            prototype,
            method.name,
            method.body,
            method.length,
            state,
            false,
        );
    }
    define_accessor(rt, prototype, "rules", block_list_rules_body, null, state, false);
    define_accessor(rt, prototype, "size", block_list_size_body, null, state, false);
    node_shared.define_kept_method(rt, constructor, "isBlockList", block_list_is_block_list_body, 1, state, false, @src());
    const private_ranges = node_shared.make_array(rt);
    const range_texts = [_][]const u8{
        "10.0.0.0/8",    "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8",
        "::1/128",       "169.254.0.0/16", "fe80::/10",    "fc00::/7",
    };
    for (range_texts) |range_text| {
        _ = try node_shared.array_push(rt, private_ranges, node_shared.text_value(rt, range_text));
    }
    node_shared.define_data(
        rt,
        constructor,
        "PRIVATE_RANGES",
        private_ranges,
        attribute.default_data,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the SocketAddress class.
//
pub fn create_socket_address_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        socket_address_constructor_body,
        "SocketAddress",
        0,
        prototype,
        0,
        state,
    );
    define_accessor(rt, prototype, "address", socket_address_address_body, null, state, false);
    define_accessor(rt, prototype, "port", socket_address_port_body, null, state, false);
    define_accessor(rt, prototype, "family", socket_address_family_body, null, state, false);
    define_accessor(rt, prototype, "flowlabel", socket_address_flowlabel_body, null, state, false);
    node_shared.define_kept_method(rt, prototype, "toJSON", socket_address_to_json_body, 0, state, false, @src());
    node_shared.define_kept_method(rt, constructor, "isSocketAddress", socket_address_is_socket_address_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, constructor, "parse", socket_address_parse_body, 1, state, false, @src());
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the BoundSocket class.
//
pub fn create_bound_socket_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        bound_socket_constructor_body,
        "BoundSocket",
        0,
        prototype,
        0,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "address", bound_socket_address_body, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "fd", bound_socket_fd_body, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "close", bound_socket_close_body, 0, state, false, @src());
    define_accessor(rt, prototype, "isPipe", bound_socket_is_pipe_body, null, state, false);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Evaluates node:net: takes its dependencies' exports, makes the classes
// and functions, sets the event loop's poll hook and fills the export cells
// in node's order. The dependencies are node:internal/errors, node:events,
// node:buffer and node:stream, in the order the module table lists them.
//
pub fn evaluate_net(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const error_export_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_OUT_OF_RANGE",
        "ERR_MISSING_ARGS",     "ERR_INVALID_THIS",      "describeReceived",
    };
    for (error_export_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const emitter = try node_modules.dependency_export(rt, index, 1, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    const buffer = try node_modules.dependency_export(rt, index, 2, "Buffer");
    node_shared.state_set(rt, state, "Buffer", buffer);
    const duplex = try node_modules.dependency_export(rt, index, 3, "Duplex");
    node_shared.state_set(rt, state, "Duplex", duplex);
    const process = try node_modules.dependency_export(rt, index, 4, "default");
    node_shared.state_set(rt, state, "process", process);
    const holder_names = [_][]const u8{
        "socketHolders", "serverHolders", "blockListHolders",
        "socketAddressHolders", "boundSocketHolders",
    };
    for (holder_names) |name| {
        node_shared.state_set(rt, state, name, try node_shared.make_weak_map(rt));
    }
    node_shared.state_set(rt, state, "holders", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "pending", node_shared.make_array(rt));
    set_field_bool(rt, state, "autoSelectFamily", true);
    set_field_number(rt, state, "autoSelectFamilyAttemptTimeout", 500);
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const symbol = try call_value(rt, symbol_constructor, undefined_value, &.{
        node_shared.text_value(rt, "normalizedArgs"),
    });
    node_shared.state_set(rt, state, "normalizedArgsSymbol", symbol);
    const socket_class = try create_socket_class(rt, state);
    node_shared.state_set(rt, state, "Socket", socket_class);
    const server_class = try create_server_class(rt, state);
    node_shared.state_set(rt, state, "Server", server_class);
    const block_list_class = try create_block_list_class(rt, state);
    node_shared.state_set(rt, state, "BlockList", block_list_class);
    const socket_address_class = try create_socket_address_class(rt, state);
    node_shared.state_set(rt, state, "SocketAddress", socket_address_class);
    const bound_socket_class = try create_bound_socket_class(rt, state);
    node_shared.state_set(rt, state, "BoundSocket", bound_socket_class);
    const bound_prototype = try property(rt, bound_socket_class, "prototype");
    const transferred_prototype = object.create_object(rt, bound_prototype);
    const transferred = node_shared.create_class(
        rt,
        bound_socket_constructor_body,
        "_TransferredBoundSocket",
        0,
        transferred_prototype,
        bound_socket_class,
        state,
    );
    node_shared.state_set(rt, state, "_TransferredBoundSocket", transferred);
    const hook = make_closure(rt, poll_hook_body, "pollSockets", 1, state);
    rt.io_hook = hook;
    node_shared.state_set(rt, state, "closing", node_shared.make_array(rt));
    rt.io_close_hook = make_closure(rt, close_hook_body, "closeSockets", 0, state);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "_jsnState", state, 0);
    const functions = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{ .name = "_createServerHandle", .body = create_server_handle_body, .length = 5 },
        .{ .name = "_normalizeArgs", .body = normalize_args_body, .length = 1 },
        .{ .name = "connect", .body = connect_body, .length = 0 },
        .{ .name = "createConnection", .body = connect_body, .length = 0 },
        .{ .name = "createServer", .body = create_server_body, .length = 2 },
        .{ .name = "isIP", .body = is_ip_body, .length = 1 },
        .{ .name = "isIPv4", .body = is_ipv4_body, .length = 1 },
        .{ .name = "isIPv6", .body = is_ipv6_body, .length = 1 },
        .{ .name = "getDefaultAutoSelectFamily", .body = get_auto_select_family_body, .length = 0 },
        .{ .name = "setDefaultAutoSelectFamily", .body = set_auto_select_family_body, .length = 1 },
        .{
            .name = "getDefaultAutoSelectFamilyAttemptTimeout",
            .body = get_auto_select_timeout_body,
            .length = 0,
        },
        .{
            .name = "setDefaultAutoSelectFamilyAttemptTimeout",
            .body = set_auto_select_timeout_body,
            .length = 1,
        },
    };
    var made_functions: [functions.len]Value = undefined;
    inline for (functions, 0..) |entry, position| {
        var function_name = entry.name;
        if (position == 0) {
            function_name = "createServerHandle";
        }
        if (position == 1) {
            function_name = "normalizeArgs";
        }
        made_functions[position] = make_closure(rt, entry.body, function_name, entry.length, state);
    }
    const connect_function = made_functions[2];
    node_shared.define_data(
        rt,
        made,
        "_createServerHandle",
        made_functions[0],
        attribute.default_data,
    );
    node_shared.define_data(rt, made, "_normalizeArgs", made_functions[1], attribute.default_data);
    node_shared.define_data(
        rt,
        made,
        "_TransferredBoundSocket",
        transferred,
        attribute.default_data,
    );
    define_lazy_getter(rt, made, "BlockList", block_list_class, state);
    define_lazy_getter(rt, made, "SocketAddress", socket_address_class, state);
    node_shared.define_data(rt, made, "BoundSocket", bound_socket_class, attribute.default_data);
    node_shared.define_data(rt, made, "connect", connect_function, attribute.default_data);
    node_shared.define_data(rt, made, "createConnection", connect_function, attribute.default_data);
    node_shared.define_data(rt, made, "createServer", made_functions[4], attribute.default_data);
    node_shared.define_data(rt, made, "isIP", made_functions[5], attribute.default_data);
    node_shared.define_data(rt, made, "isIPv4", made_functions[6], attribute.default_data);
    node_shared.define_data(rt, made, "isIPv6", made_functions[7], attribute.default_data);
    node_shared.define_data(rt, made, "Server", server_class, attribute.default_data);
    node_shared.define_data(rt, made, "Socket", socket_class, attribute.default_data);
    node_shared.define_data(rt, made, "Stream", socket_class, attribute.default_data);
    node_shared.define_data(
        rt,
        made,
        "getDefaultAutoSelectFamily",
        made_functions[8],
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "setDefaultAutoSelectFamily",
        made_functions[9],
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "getDefaultAutoSelectFamilyAttemptTimeout",
        made_functions[10],
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "setDefaultAutoSelectFamilyAttemptTimeout",
        made_functions[11],
        attribute.default_data,
    );
    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        const value = try property(rt, made, name);
        try node_modules.set_export(rt, index, name, value);
    }
    assert(value_module.is_object(made));
}

//
// Defines a getter on the module object giving `value`, enumerable and
// configurable with no setter, as node defines BlockList and SocketAddress.
//
pub fn define_lazy_getter(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    value: Value,
    state: Value,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const holder = make_record(rt);
    set_field(rt, holder, "value", value);
    _ = state;
    const getter = make_closure(rt, lazy_getter_body, name, 0, holder);
    object.define_accessor_with_attributes(
        rt,
        target,
        define.key_of(rt, name),
        getter,
        undefined_value,
        attribute.enumerable | attribute.configurable,
    );
}

//
// The getter define_lazy_getter makes.
//
pub fn lazy_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const value = field(rt, holder, "value");
    assert(value_module.is_object(value));
    return value;
}

test {
    _ = @import("node-net.test.zig");
}
