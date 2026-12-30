//
// Tests the socket functions of platform-windows.zig through a stand-in imports table:
// starting Winsock, opening, binding, listening, accepting, connecting, transfers, options,
// polling, name lookups and the error translation.
//

const std = @import("std");
const platform = @import("platform.zig");
const platform_windows = @import("platform-windows.zig");
const fakes = @import("platform-fakes.test.zig");
const system = @import("platform-windows-system.test.zig");

const testing = std.testing;
const index = platform.windows_index;
const windows = platform_windows;

//
// SOCKET_ERROR, the -1 a failed Winsock call returns.
//
const socket_failure: u64 = std.math.maxInt(u64);

//
// The error WSAGetLastError reports after a stand-in fails.
//
var socket_error: u32 = 0;

fn wsa_get_last_error(_: *const fakes.Arguments) u64 {
    return socket_error;
}

//
// Writes an IPv4 address of 10.0.0.9 port 8080 into the address buffer of accept,
// getsockname or getpeername, with the length the test sets.
//
var answered_length: i32 = 16;
var answered_family: u16 = 2;

fn write_address(arguments: *const fakes.Arguments) void {
    const buffer = fakes.many(u8, arguments[1]);
    @memset(buffer[0..28], 0);
    std.mem.writeInt(u16, buffer[0..2], answered_family, .little);
    buffer[2] = 0x1f;
    buffer[3] = 0x90;
    @memcpy(buffer[4..8], &[_]u8{ 10, 0, 0, 9 });
    fakes.pointer(i32, arguments[2]).* = answered_length;
}

fn accept_socket(arguments: *const fakes.Arguments) u64 {
    write_address(arguments);
    return 321;
}

fn socket_name(arguments: *const fakes.Arguments) u64 {
    write_address(arguments);
    return 0;
}

//
// Returns the table with the socket stand-ins set and Winsock marked as not started, so the
// stand-in WSAStartup runs. Each test marks it not started again at its end, so a real socket
// test that runs after it in the same process starts the real Winsock.
//
fn sockets_table() [platform.windows_imports.len]u64 {
    const imports = system.windows_table();
    fakes.handlers[index.WSAGetLastError] = wsa_get_last_error;
    fakes.results[index.WSAStartup] = 0;
    fakes.results[index.WSASocketW] = 300;
    fakes.results[index.SetHandleInformation] = 1;
    fakes.handlers[index.accept] = accept_socket;
    fakes.handlers[index.getsockname] = socket_name;
    fakes.handlers[index.getpeername] = socket_name;
    answered_length = 16;
    answered_family = 2;
    windows.socket_library_state.store(0, .seq_cst);
    return imports;
}

fn ipv4(port: u32) platform.SocketEndpoint {
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 4;
    endpoint.port = port;
    endpoint.bytes[0] = 127;
    endpoint.bytes[3] = 1;
    return endpoint;
}

fn ipv6(port: u32) platform.SocketEndpoint {
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 6;
    endpoint.port = port;
    endpoint.bytes[15] = 1;
    return endpoint;
}

test "Winsock starts once and its errors translate" {
    var imports = sockets_table();
    defer windows.socket_library_state.store(0, .seq_cst);
    fakes.results[index.WSAStartup] = 10091;
    try testing.expectEqual(@as(i64, -100), windows.socket_open(&imports, 4));
    fakes.results[index.WSAStartup] = 0;
    try testing.expectEqual(@as(i64, 300), windows.socket_open(&imports, 4));
    try testing.expectEqual(@as(i64, 300), windows.socket_open(&imports, 6));
    try testing.expectEqual(@as(i64, 300), windows.socket_open(&imports, 0));
    try testing.expectEqual(@as(u32, 2), fakes.calls[index.WSAStartup]);
    try testing.expectEqual(@as(i64, -97), windows.socket_open(&imports, 9));
    fakes.results[index.WSASocketW] = windows.invalid_socket;
    socket_error = 10024;
    try testing.expectEqual(@as(i64, -24), windows.socket_open(&imports, 4));
    fakes.results[index.WSASocketW] = 300;
    fakes.results[index.ioctlsocket] = socket_failure;
    socket_error = 10038;
    try testing.expectEqual(@as(i64, -88), windows.socket_open(&imports, 4));
    fakes.results[index.ioctlsocket] = 0;

    const pairs = [_][2]i32{
        .{ 10004, 4 },  .{ 10009, 9 },  .{ 10013, 13 }, .{ 10014, 14 },  .{ 10022, 22 },
        .{ 10024, 24 }, .{ 10035, 11 }, .{ 10036, 115 }, .{ 10037, 114 }, .{ 10038, 88 },
        .{ 10039, 89 }, .{ 10040, 90 }, .{ 10041, 91 },  .{ 10042, 92 },  .{ 10043, 93 },
        .{ 10092, 93 }, .{ 10044, 94 }, .{ 10045, 95 },  .{ 10046, 96 },  .{ 10047, 97 },
        .{ 10048, 98 }, .{ 10049, 99 }, .{ 10050, 100 }, .{ 10091, 100 }, .{ 10051, 101 },
        .{ 10052, 102 }, .{ 10053, 103 }, .{ 10054, 104 }, .{ 10101, 104 }, .{ 10055, 105 },
        .{ 10056, 106 }, .{ 10057, 107 }, .{ 10058, 108 }, .{ 10060, 110 }, .{ 10061, 111 },
        .{ 10062, 40 }, .{ 10063, 36 }, .{ 10064, 112 }, .{ 10065, 113 }, .{ 10066, 39 },
        .{ 10067, 11 }, .{ 10068, 87 }, .{ 10069, 122 }, .{ 10070, 116 }, .{ 10093, 22 },
        .{ 1, 5 },
    };
    for (pairs) |pair| {
        try testing.expectEqual(pair[1], windows.__socket_errno_from_wsa(pair[0]));
    }
    const windows_pairs = [_][2]i32{ .{ 2, 2 }, .{ 3, 2 }, .{ 5, 13 }, .{ 6, 9 }, .{ 8, 12 }, .{ 87, 22 }, .{ 99, 5 } };
    for (windows_pairs) |pair| {
        try testing.expectEqual(pair[1], windows.__socket_errno_from_windows(pair[0]));
    }
    const resolve_pairs = [_][2]i32{
        .{ 11001, -2 }, .{ 11002, -3 }, .{ 11003, -4 }, .{ 11004, -5 },
        .{ 8, -10 },    .{ 10055, -10 }, .{ 10022, -6 }, .{ 10047, -6 }, .{ 1, -11 },
    };
    for (resolve_pairs) |pair| {
        try testing.expectEqual(pair[1], windows.__socket_resolve_error(pair[0]));
    }
}

test "binding, listening, accepting and connecting" {
    var imports = sockets_table();
    defer windows.socket_library_state.store(0, .seq_cst);
    var endpoint = ipv4(80);
    try testing.expectEqual(@as(i32, 0), windows.socket_bind(&imports, 300, &endpoint, true, false));
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.setsockopt]);
    var six = ipv6(80);
    try testing.expectEqual(@as(i32, 0), windows.socket_bind(&imports, 300, &six, false, true));
    try testing.expectEqual(@as(u32, 2), fakes.calls[index.setsockopt]);
    // An IPv6 socket that is not IPv6-only has IPV6_V6ONLY turned off, as libuv does on Windows,
    // where it is on by default; an IPv4 one has no IPv6 option set.
    try testing.expectEqual(@as(i32, 0), windows.socket_bind(&imports, 300, &six, false, false));
    try testing.expectEqual(@as(u32, 3), fakes.calls[index.setsockopt]);
    try testing.expectEqual(@as(i32, 0), windows.socket_bind(&imports, 300, &endpoint, false, false));
    try testing.expectEqual(@as(u32, 3), fakes.calls[index.setsockopt]);
    try testing.expectEqual(@as(i32, -9), windows.socket_bind(&imports, 0, &endpoint, false, false));
    var bad = endpoint;
    bad.family = 5;
    try testing.expectEqual(@as(i32, -22), windows.socket_bind(&imports, 300, &bad, false, false));
    fakes.results[index.setsockopt] = socket_failure;
    socket_error = 10022;
    try testing.expectEqual(@as(i32, -22), windows.socket_bind(&imports, 300, &endpoint, true, false));
    // libuv ignores a failure to set IPV6_V6ONLY, so the bind goes ahead.
    try testing.expectEqual(@as(i32, 0), windows.socket_bind(&imports, 300, &six, false, true));
    fakes.results[index.setsockopt] = 0;
    fakes.results[index.bind] = socket_failure;
    socket_error = 10048;
    try testing.expectEqual(@as(i32, -98), windows.socket_bind(&imports, 300, &endpoint, false, false));
    socket_error = 0;
    try testing.expectEqual(@as(i32, -22), windows.socket_bind(&imports, 300, &endpoint, false, false));

    try testing.expectEqual(@as(i32, 0), windows.socket_listen(&imports, 300, 16));
    try testing.expectEqual(@as(i32, -9), windows.socket_listen(&imports, -1, 16));

    var accepted: platform.SocketEndpoint = undefined;
    try testing.expectEqual(@as(i64, 321), windows.socket_accept(&imports, 300, &accepted));
    try testing.expectEqual(@as(u32, 8080), accepted.port);
    try testing.expectEqual(@as(u8, 9), accepted.bytes[3]);
    try testing.expectEqual(@as(i64, -9), windows.socket_accept(&imports, 0, &accepted));
    answered_length = 500;
    try testing.expectEqual(@as(i64, -36), windows.socket_accept(&imports, 300, &accepted));
    answered_length = 8;
    try testing.expectEqual(@as(i64, -22), windows.socket_accept(&imports, 300, &accepted));
    answered_length = 16;
    fakes.results[index.ioctlsocket] = socket_failure;
    socket_error = 10038;
    try testing.expectEqual(@as(i64, -88), windows.socket_accept(&imports, 300, &accepted));
    fakes.results[index.ioctlsocket] = 0;
    fakes.results[index.SetHandleInformation] = 0;
    fakes.results[index.GetLastError] = 5;
    try testing.expectEqual(@as(i64, -13), windows.socket_accept(&imports, 300, &accepted));
    fakes.handlers[index.accept] = null;
    fakes.results[index.accept] = windows.invalid_socket;
    socket_error = 10035;
    try testing.expectEqual(@as(i64, -11), windows.socket_accept(&imports, 300, &accepted));

    try testing.expectEqual(@as(i32, 0), windows.socket_connect(&imports, 300, &endpoint));
    fakes.results[index.connect] = socket_failure;
    socket_error = 10035;
    try testing.expectEqual(@as(i32, -115), windows.socket_connect(&imports, 300, &endpoint));
    socket_error = 0;
    try testing.expectEqual(@as(i32, -22), windows.socket_connect(&imports, 300, &endpoint));
    socket_error = 10061;
    try testing.expectEqual(@as(i32, -111), windows.socket_connect(&imports, 300, &endpoint));
    try testing.expectEqual(@as(i32, -9), windows.socket_connect(&imports, 0, &endpoint));
    try testing.expectEqual(@as(i32, -22), windows.socket_connect(&imports, 300, &bad));

    fakes.handlers[index.getsockopt] = struct {
        fn option(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(i32, arguments[3]).* = 10061;
            return 0;
        }
    }.option;
    try testing.expectEqual(@as(i32, -111), windows.socket_connect_error(&imports, 300));
    fakes.handlers[index.getsockopt] = null;
    try testing.expectEqual(@as(i32, 0), windows.socket_connect_error(&imports, 300));
    fakes.results[index.getsockopt] = socket_failure;
    socket_error = 10038;
    try testing.expectEqual(@as(i32, -88), windows.socket_connect_error(&imports, 300));
    try testing.expectEqual(@as(i32, -9), windows.socket_connect_error(&imports, 0));
}

//
// Answers recv and send with transfer_result, failing with WSAEINTR the first
// interrupted_calls times.
//
var transfer_result: i64 = 4;
var interrupted_calls: u32 = 0;

fn transfer(arguments: *const fakes.Arguments) u64 {
    _ = arguments;
    if (interrupted_calls > 0) {
        interrupted_calls -= 1;
        socket_error = 10004;
        return @bitCast(@as(i64, -1));
    }
    return @bitCast(transfer_result);
}

test "transfers, shutdown, close, endpoints and options" {
    var imports = sockets_table();
    defer windows.socket_library_state.store(0, .seq_cst);
    fakes.handlers[index.recv] = transfer;
    fakes.handlers[index.send] = transfer;
    var buffer: [8]u8 = undefined;
    transfer_result = 4;
    interrupted_calls = 2;
    try testing.expectEqual(@as(i64, 4), windows.socket_read(&imports, 300, &buffer));
    try testing.expectEqual(@as(i64, 4), windows.socket_write(&imports, 300, "data"));
    transfer_result = -1;
    socket_error = 10054;
    try testing.expectEqual(@as(i64, -104), windows.socket_read(&imports, 300, &buffer));
    socket_error = 0;
    try testing.expectEqual(@as(i64, -22), windows.socket_write(&imports, 300, "x"));
    interrupted_calls = 2000;
    try testing.expectEqual(@as(i64, -4), windows.socket_read(&imports, 300, &buffer));
    interrupted_calls = 0;
    try testing.expectEqual(@as(i64, -9), windows.socket_read(&imports, 0, &buffer));

    try testing.expectEqual(@as(i32, 0), windows.socket_shutdown(&imports, 300, true, false));
    try testing.expectEqual(@as(i32, 0), windows.socket_shutdown(&imports, 300, false, true));
    try testing.expectEqual(@as(i32, 0), windows.socket_shutdown(&imports, 300, true, true));
    try testing.expectEqual(@as(i32, -22), windows.socket_shutdown(&imports, 300, false, false));
    try testing.expectEqual(@as(i32, -9), windows.socket_shutdown(&imports, 0, true, true));
    try testing.expectEqual(@as(i32, 0), windows.socket_close(&imports, 300));
    try testing.expectEqual(@as(i32, -9), windows.socket_close(&imports, 0));

    var endpoint: platform.SocketEndpoint = undefined;
    try testing.expectEqual(@as(i32, 0), windows.socket_local_endpoint(&imports, 300, &endpoint));
    try testing.expectEqual(@as(u32, 4), endpoint.family);
    try testing.expectEqual(@as(i32, 0), windows.socket_remote_endpoint(&imports, 300, &endpoint));
    try testing.expectEqual(@as(i32, -9), windows.socket_local_endpoint(&imports, 0, &endpoint));
    answered_length = 1000;
    try testing.expectEqual(@as(i32, -36), windows.socket_local_endpoint(&imports, 300, &endpoint));
    answered_length = 16;
    answered_family = 99;
    try testing.expectEqual(@as(i32, -97), windows.socket_local_endpoint(&imports, 300, &endpoint));
    answered_family = 2;
    fakes.handlers[index.getsockname] = null;
    fakes.results[index.getsockname] = socket_failure;
    socket_error = 10038;
    try testing.expectEqual(@as(i32, -88), windows.socket_local_endpoint(&imports, 300, &endpoint));
    fakes.handlers[index.getsockname] = socket_name;

    try testing.expectEqual(@as(i32, 0), windows.socket_set_no_delay(&imports, 300, true));
    try testing.expectEqual(@as(i32, 0), windows.socket_set_no_delay(&imports, 300, false));
    try testing.expectEqual(@as(i32, -9), windows.socket_set_no_delay(&imports, 0, true));
    try testing.expectEqual(@as(i32, 0), windows.socket_set_keep_alive(&imports, 300, true, 0));
    try testing.expectEqual(@as(i32, 0), windows.socket_set_keep_alive(&imports, 300, true, 5_000_000));
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.WSAIoctl]);
    try testing.expectEqual(@as(i32, 0), windows.socket_set_keep_alive(&imports, 300, false, 30));
    try testing.expectEqual(@as(i32, -9), windows.socket_set_keep_alive(&imports, 0, true, 1));
    fakes.results[index.setsockopt] = socket_failure;
    socket_error = 10022;
    try testing.expectEqual(@as(i32, -22), windows.socket_set_keep_alive(&imports, 300, true, 1));
    fakes.results[index.setsockopt] = 0;

    try testing.expectEqual(@as(i32, 0), windows.socket_set_type_of_service(&imports, 300, 16));
    try testing.expectEqual(@as(i32, -22), windows.socket_set_type_of_service(&imports, 300, 300));
    try testing.expectEqual(@as(i32, -9), windows.socket_set_type_of_service(&imports, 0, 1));
    fakes.handlers[index.getsockopt] = struct {
        fn option(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(i32, arguments[3]).* = 400;
            return 0;
        }
    }.option;
    try testing.expectEqual(@as(i32, 255), windows.socket_type_of_service(&imports, 300));
    fakes.handlers[index.getsockopt] = struct {
        fn option(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(i32, arguments[3]).* = -3;
            return 0;
        }
    }.option;
    try testing.expectEqual(@as(i32, 0), windows.socket_type_of_service(&imports, 300));
    fakes.handlers[index.getsockopt] = null;
    fakes.results[index.getsockopt] = socket_failure;
    socket_error = 10042;
    try testing.expectEqual(@as(i32, -92), windows.socket_type_of_service(&imports, 300));
    try testing.expectEqual(@as(i32, -9), windows.socket_type_of_service(&imports, 0));
    answered_family = 23;
    answered_length = 28;
    fakes.results[index.getsockopt] = 0;
    try testing.expectEqual(@as(i32, 0), windows.socket_type_of_service(&imports, 300));
    try testing.expectEqual(@as(i32, 0), windows.socket_set_type_of_service(&imports, 300, 8));
    answered_family = 1;
    answered_length = 4;
    try testing.expectEqual(@as(i32, -95), windows.socket_type_of_service(&imports, 300));
    try testing.expectEqual(@as(i32, -95), windows.socket_set_type_of_service(&imports, 300, 8));
    fakes.handlers[index.getsockname] = null;
    fakes.results[index.getsockname] = socket_failure;
    socket_error = 10038;
    try testing.expectEqual(@as(i32, -88), windows.socket_type_of_service(&imports, 300));
    try testing.expectEqual(@as(i32, -88), windows.socket_set_type_of_service(&imports, 300, 8));
}

//
// Marks the first poll record readable and writable, and the second as hung up.
//
fn wsa_poll(arguments: *const fakes.Arguments) u64 {
    const records = fakes.many(windows.PollRecord, arguments[0]);
    records[0].revents = 0x0100 | 0x0010;
    if (arguments[1] > 1) {
        records[1].revents = 0x0002;
    }
    return 1;
}

test "polling sockets and sleeping without any" {
    var imports = sockets_table();
    defer windows.socket_library_state.store(0, .seq_cst);
    fakes.handlers[index.WSAPoll] = wsa_poll;
    var polls = [_]platform.SocketPoll{
        .{ .handle = 300, .wanted = platform.socket_poll_read | platform.socket_poll_write, .ready = 0 },
        .{ .handle = 301, .wanted = platform.socket_poll_read, .ready = 0 },
        .{ .handle = -1, .wanted = platform.socket_poll_read, .ready = 0 },
    };
    try testing.expectEqual(@as(i32, 0), windows.socket_poll(&imports, &polls, 10));
    try testing.expectEqual(platform.socket_poll_read | platform.socket_poll_write, polls[0].ready);
    try testing.expectEqual(platform.socket_poll_read | platform.socket_poll_error, polls[1].ready);
    try testing.expectEqual(platform.socket_poll_error, polls[2].ready);
    try testing.expectEqual(@as(i32, -22), windows.socket_poll(&imports, &polls, -2));
    polls[0].wanted = 64;
    try testing.expectEqual(@as(i32, -22), windows.socket_poll(&imports, &polls, 0));
    polls[0].wanted = platform.socket_poll_read;
    fakes.handlers[index.WSAPoll] = null;
    fakes.results[index.WSAPoll] = @bitCast(@as(i64, -1));
    socket_error = 10038;
    try testing.expectEqual(@as(i32, -88), windows.socket_poll(&imports, &polls, 0));

    var none = [_]platform.SocketPoll{.{ .handle = -1, .wanted = platform.socket_poll_read, .ready = 0 }};
    try testing.expectEqual(@as(i32, 0), windows.socket_poll(&imports, &none, 5));
    try testing.expectEqual(platform.socket_poll_error, none[0].ready);
    platform.record_pending_signal(2);
    try testing.expectEqual(@as(i32, -4), windows.socket_poll(&imports, &none, -1));
    _ = platform.take_pending_signals(undefined);

    const many = try testing.allocator.alloc(platform.SocketPoll, 300);
    defer testing.allocator.free(many);
    for (many) |*entry| {
        entry.* = .{ .handle = 300, .wanted = platform.socket_poll_read, .ready = 0 };
    }
    fakes.handlers[index.WSAPoll] = wsa_poll;
    try testing.expectEqual(@as(i32, 0), windows.socket_poll(&imports, many, 0));
    try testing.expectEqual(platform.socket_poll_read | platform.socket_poll_write, many[0].ready);
    try testing.expectEqual(@as(u32, 0), many[299].ready);
}

//
// The address list the GetAddrInfoW stand-in answers with: an IPv6 address, an IPv4
// address twice, an address of another family and an entry with no address.
//
var addresses: [5]windows.Addrinfo = undefined;
var address_bytes: [5][28]u8 = undefined;

fn get_addr_info(arguments: *const fakes.Arguments) u64 {
    for (&addresses, &address_bytes, 0..) |*entry, *bytes, position| {
        entry.* = std.mem.zeroes(windows.Addrinfo);
        @memset(bytes, 0);
        entry.address = bytes;
        entry.address_length = 16;
        if (position + 1 < addresses.len) {
            entry.next = &addresses[position + 1];
        }
    }
    std.mem.writeInt(u16, address_bytes[0][0..2], 23, .little);
    address_bytes[0][23] = 1;
    addresses[0].address_length = 28;
    std.mem.writeInt(u16, address_bytes[1][0..2], 2, .little);
    @memcpy(address_bytes[1][4..8], &[_]u8{ 93, 184, 216, 34 });
    address_bytes[2] = address_bytes[1];
    std.mem.writeInt(u16, address_bytes[3][0..2], 17, .little);
    addresses[4].address = null;
    fakes.pointer(?*windows.Addrinfo, arguments[3]).* = &addresses[0];
    return 0;
}

test "resolving names and numeric hosts" {
    var imports = sockets_table();
    defer windows.socket_library_state.store(0, .seq_cst);
    fakes.handlers[index.GetAddrInfoW] = get_addr_info;
    var out: [4]platform.SocketEndpoint = undefined;
    var count: u32 = 0;
    try testing.expectEqual(@as(i32, 0), windows.socket_resolve(&imports, "example.com", 443, 0, &out, &count));
    try testing.expectEqual(@as(u32, 2), count);
    try testing.expectEqual(@as(u32, 6), out[0].family);
    try testing.expectEqual(@as(u32, 443), out[1].port);
    try testing.expectEqual(@as(i32, 0), windows.socket_resolve(&imports, "example.com", 80, 4, &out, &count));
    try testing.expectEqual(@as(u32, 1), count);
    try testing.expectEqual(@as(i32, 0), windows.socket_resolve(&imports, "example.com", 80, 6, &out, &count));
    try testing.expectEqual(@as(i32, -2), windows.socket_resolve(&imports, "", 80, 0, &out, &count));
    try testing.expectEqual(@as(i32, -22), windows.socket_resolve(&imports, "a\x00b", 80, 0, &out, &count));
    try testing.expectEqual(@as(i32, -2), windows.socket_resolve(&imports, "\xff", 80, 0, &out, &count));
    try testing.expectEqual(@as(i32, 0), windows.socket_resolve(&imports, "10.1.2.3", 80, 0, &out, &count));
    try testing.expectEqual(@as(u8, 3), out[0].bytes[3]);
    try testing.expectEqual(@as(i32, -2), windows.socket_resolve(&imports, "10.1.2.3", 80, 6, &out, &count));
    fakes.results[index.if_nametoindex] = 7;
    try testing.expectEqual(@as(i32, 0), windows.socket_resolve(&imports, "fe80::1%eth0", 80, 0, &out, &count));
    try testing.expectEqual(@as(u32, 7), out[0].scope_id);
    fakes.results[index.if_nametoindex] = 0;
    try testing.expectEqual(@as(i32, -2), windows.socket_resolve(&imports, "fe80::1%eth0", 80, 0, &out, &count));
    const long_scope = "fe80::1%" ++ "x" ** 300;
    try testing.expectEqual(@as(i32, -2), windows.socket_resolve(&imports, long_scope, 80, 0, &out, &count));
    fakes.handlers[index.GetAddrInfoW] = null;
    fakes.results[index.GetAddrInfoW] = 11001;
    try testing.expectEqual(@as(i32, -2), windows.socket_resolve(&imports, "nowhere.test", 80, 0, &out, &count));
    fakes.results[index.GetAddrInfoW] = 0;
    try testing.expectEqual(@as(i32, -5), windows.socket_resolve(&imports, "nowhere.test", 80, 0, &out, &count));
    windows.socket_library_state.store(0, .seq_cst);
    fakes.results[index.WSAStartup] = 10091;
    try testing.expectEqual(@as(i32, -11), windows.socket_resolve(&imports, "a.test", 80, 0, &out, &count));
    var endpoint = ipv4(80);
    var name_buffer: [64]u8 = undefined;
    try testing.expect(windows.socket_name_info(&imports, &endpoint, &name_buffer) == null);
    fakes.results[index.WSAStartup] = 0;
    fakes.handlers[index.GetNameInfoW] = struct {
        fn name(arguments: *const fakes.Arguments) u64 {
            _ = fakes.store_wide(arguments[2], "localhost");
            return 0;
        }
    }.name;
    try testing.expectEqualStrings("localhost", windows.socket_name_info(&imports, &endpoint, &name_buffer).?);
    var bad = endpoint;
    bad.family = 5;
    try testing.expect(windows.socket_name_info(&imports, &bad, &name_buffer) == null);
    fakes.handlers[index.GetNameInfoW] = null;
    fakes.results[index.GetNameInfoW] = 11001;
    try testing.expect(windows.socket_name_info(&imports, &endpoint, &name_buffer) == null);
}
