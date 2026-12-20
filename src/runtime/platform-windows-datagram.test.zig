//
// Tests the datagram socket functions of platform-windows.zig through a stand-in imports
// table: opening, binding with each flag, sends with and without a destination, receives
// that skip reset reports, disconnecting, the integer options, the buffer sizes and the
// multicast calls.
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
// SOCKET_ERROR, the -1 a failed Winsock call returns, and the error WSAGetLastError
// reports after a stand-in fails.
//
const socket_failure: u64 = std.math.maxInt(u64);
var socket_error: u32 = 0;

fn wsa_get_last_error(_: *const fakes.Arguments) u64 {
    return socket_error;
}

fn fail_with(code: u32) u64 {
    socket_error = code;
    return socket_failure;
}

//
// sendto and send give the length they were given, and recvfrom gives `resets` reset
// reports first, then writes a 16-byte IPv4 address of 10.0.0.9 port 8080 and gives
// three bytes.
//
var resets: u32 = 0;

fn transfer(arguments: *const fakes.Arguments) u64 {
    return arguments[2];
}

fn receive_from(arguments: *const fakes.Arguments) u64 {
    if (resets > 0) {
        resets -= 1;
        return fail_with(10054);
    }
    const address = fakes.many(u8, arguments[4]);
    @memset(address[0..16], 0);
    std.mem.writeInt(u16, address[0..2], 2, .little);
    address[2] = 0x1f;
    address[3] = 0x90;
    address[4] = 10;
    address[7] = 9;
    fakes.pointer(i32, arguments[5]).* = 16;
    return 3;
}

//
// The last option setsockopt was given and the bytes of its value.
//
var option_level: u64 = 0;
var option_name: u64 = 0;
var option_bytes: [264]u8 = undefined;
var option_length: u64 = 0;
var option_fails = false;

fn set_option(arguments: *const fakes.Arguments) u64 {
    if (option_fails) {
        return fail_with(10022);
    }
    option_level = arguments[1];
    option_name = arguments[2];
    option_length = arguments[4] & 0xffff_ffff;
    @memcpy(option_bytes[0..option_length], fakes.many(u8, arguments[3])[0..option_length]);
    return 0;
}

fn get_option(arguments: *const fakes.Arguments) u64 {
    fakes.pointer(i32, arguments[3]).* = 8192;
    return 0;
}

fn datagram_table() [platform.windows_imports.len]u64 {
    const imports = system.windows_table();
    fakes.handlers[index.WSAGetLastError] = wsa_get_last_error;
    fakes.results[index.WSAStartup] = 0;
    fakes.results[index.WSASocketW] = 300;
    fakes.handlers[index.sendto] = transfer;
    fakes.handlers[index.send] = transfer;
    fakes.handlers[index.recvfrom] = receive_from;
    fakes.handlers[index.setsockopt] = set_option;
    fakes.handlers[index.getsockopt] = get_option;
    resets = 0;
    option_fails = false;
    socket_error = 0;
    windows.socket_library_state.store(0, .seq_cst);
    return imports;
}

fn ipv4(a: u8, b: u8, c: u8, d: u8) platform.SocketEndpoint {
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 4;
    endpoint.port = 4000;
    endpoint.bytes = .{ a, b, c, d, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    return endpoint;
}

fn ipv6(last: u8, scope: u32) platform.SocketEndpoint {
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 6;
    endpoint.bytes[0] = 0xff;
    endpoint.bytes[1] = 0x3e;
    endpoint.bytes[15] = last;
    endpoint.scope_id = scope;
    return endpoint;
}

test "Windows datagram sockets open, bind and transfer" {
    var imports = datagram_table();
    defer windows.socket_library_state.store(0, .seq_cst);
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .windows, &imports);
    try testing.expectEqual(@as(i64, 300), platform.datagram_open(&record, 4));
    try testing.expectEqual(@as(u64, 2), fakes.latest[index.WSASocketW][1]);
    try testing.expectEqual(@as(u64, 17), fakes.latest[index.WSASocketW][2]);
    try testing.expectEqual(@as(i64, 300), platform.datagram_open(&record, 6));
    try testing.expectEqual(@as(i64, -97), platform.datagram_open(&record, 0));
    fakes.results[index.ioctlsocket] = socket_failure;
    socket_error = 10038;
    try testing.expectEqual(@as(i64, -88), platform.datagram_open(&record, 4));
    fakes.results[index.ioctlsocket] = 0;
    fakes.results[index.WSASocketW] = socket_failure;
    socket_error = 10024;
    try testing.expectEqual(@as(i64, -24), platform.datagram_open(&record, 4));
    fakes.results[index.WSASocketW] = 300;

    var endpoint = ipv4(127, 0, 0, 1);
    try testing.expectEqual(@as(i32, 0), platform.datagram_bind(&record, 300, &endpoint, platform.datagram_bind_reuse_address));
    try testing.expectEqual(@as(u64, @intCast(windows.option_reuse_address)), option_name);
    try testing.expectEqual(@as(i32, -95), platform.datagram_bind(&record, 300, &endpoint, platform.datagram_bind_reuse_port));
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 300, &endpoint, 2));
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 300, &endpoint, platform.datagram_bind_ipv6_only));
    try testing.expectEqual(@as(i32, -9), platform.datagram_bind(&record, -1, &endpoint, 0));
    var six = ipv6(1, 0);
    try testing.expectEqual(@as(i32, 0), platform.datagram_bind(&record, 300, &six, 0));
    try testing.expectEqual(@as(u64, @intCast(windows.option_ipv6_only)), option_name);
    try testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, option_bytes[0..4], .little));
    var bad = endpoint;
    bad.family = 9;
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 300, &bad, 0));
    option_fails = true;
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 300, &endpoint, platform.datagram_bind_reuse_address));
    option_fails = false;

    try testing.expectEqual(@as(i64, 4), platform.datagram_send(&record, 300, "data", &endpoint));
    try testing.expectEqual(@as(i64, 2), platform.datagram_send(&record, 300, "ab", null));
    try testing.expectEqual(@as(i64, -22), platform.datagram_send(&record, 300, "x", &bad));
    try testing.expectEqual(@as(i64, -9), platform.datagram_send(&record, -1, "x", null));
    fakes.handlers[index.send] = null;
    fakes.results[index.send] = socket_failure;
    socket_error = 10035;
    try testing.expectEqual(@as(i64, -11), platform.datagram_send(&record, 300, "x", null));

    var buffer: [8]u8 = undefined;
    var sender: platform.SocketEndpoint = undefined;
    resets = 2;
    try testing.expectEqual(@as(i64, 3), platform.datagram_receive(&record, 300, &buffer, &sender));
    try testing.expectEqual(@as(u32, 8080), sender.port);
    resets = 5000;
    try testing.expectEqual(@as(i64, -11), platform.datagram_receive(&record, 300, &buffer, &sender));
    resets = 0;
    try testing.expectEqual(@as(i64, -9), platform.datagram_receive(&record, -1, &buffer, &sender));
    fakes.handlers[index.recvfrom] = null;
    fakes.results[index.recvfrom] = socket_failure;
    socket_error = 10035;
    try testing.expectEqual(@as(i64, -11), platform.datagram_receive(&record, 300, &buffer, &sender));

    try testing.expectEqual(@as(i32, 0), platform.datagram_disconnect(&record, 300));
    try testing.expectEqual(@as(i32, -9), platform.datagram_disconnect(&record, -1));
    fakes.results[index.connect] = socket_failure;
    socket_error = 10057;
    try testing.expectEqual(@as(i32, -107), platform.datagram_disconnect(&record, 300));
}

test "Windows datagram options, buffer sizes and multicast" {
    var imports = datagram_table();
    defer windows.socket_library_state.store(0, .seq_cst);
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .windows, &imports);
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 300, false, .broadcast, 1));
    try testing.expectEqual(@as(u64, @intCast(windows.option_broadcast)), option_name);
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 300, true, .ttl, 9));
    try testing.expectEqual(@as(u64, @intCast(windows.option_ipv6_hop_limit)), option_name);
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 300, false, .ttl, 9));
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 300, false, .multicast_ttl, 2));
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 300, true, .multicast_ttl, 2));
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 300, false, .multicast_loop, 0));
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 300, true, .multicast_loop, 0));
    try testing.expectEqual(@as(i32, -9), platform.datagram_set_option(&record, -1, true, .ttl, 1));

    var size: i32 = 0;
    try testing.expectEqual(@as(i32, 0), platform.datagram_buffer_size(&record, 300, true, &size));
    try testing.expectEqual(@as(i32, 8192), size);
    size = 4096;
    try testing.expectEqual(@as(i32, 0), platform.datagram_buffer_size(&record, 300, false, &size));
    try testing.expectEqual(@as(i32, -9), platform.datagram_buffer_size(&record, -1, false, &size));

    var group = ipv4(239, 1, 2, 3);
    var interface = ipv4(10, 0, 0, 2);
    try testing.expectEqual(@as(i32, 0), platform.datagram_membership(&record, 300, &group, &interface, true));
    try testing.expectEqualSlices(u8, &.{ 239, 1, 2, 3, 10, 0, 0, 2 }, option_bytes[0..8]);
    try testing.expectEqual(@as(i32, 0), platform.datagram_membership(&record, 300, &group, null, false));
    try testing.expectEqual(@as(u64, @intCast(windows.option_ip_drop_membership)), option_name);
    var group6 = ipv6(5, 0);
    var interface6 = ipv6(0, 7);
    try testing.expectEqual(@as(i32, 0), platform.datagram_membership(&record, 300, &group6, &interface6, true));
    try testing.expectEqual(@as(u32, 7), std.mem.readInt(u32, option_bytes[16..20], .little));
    try testing.expectEqual(@as(i32, 0), platform.datagram_membership(&record, 300, &group6, null, false));
    try testing.expectEqual(@as(i32, -9), platform.datagram_membership(&record, -1, &group, null, true));

    var source = ipv4(10, 9, 8, 7);
    try testing.expectEqual(@as(i32, 0), platform.datagram_source_membership(&record, 300, &group, &source, &interface, true));
    try testing.expectEqualSlices(u8, &.{ 239, 1, 2, 3, 10, 9, 8, 7, 10, 0, 0, 2 }, option_bytes[0..12]);
    try testing.expectEqual(@as(i32, 0), platform.datagram_source_membership(&record, 300, &group, &source, null, false));
    var source6 = ipv6(9, 0);
    source6.bytes[0] = 0x20;
    try testing.expectEqual(@as(i32, 0), platform.datagram_source_membership(&record, 300, &group6, &source6, &interface6, true));
    try testing.expectEqual(@as(u64, windows.group_source_request_length), option_length);
    try testing.expectEqual(@as(u16, 23), std.mem.readInt(u16, option_bytes[8..10], .little));
    try testing.expectEqual(@as(u16, 23), std.mem.readInt(u16, option_bytes[136..138], .little));
    try testing.expectEqual(@as(i32, 0), platform.datagram_source_membership(&record, 300, &group6, &source6, null, false));
    var bad = group6;
    bad.family = 9;
    try testing.expectEqual(@as(i32, -22), windows.datagram_source_membership(&imports, 300, &bad, &bad, null, true));
    try testing.expectEqual(@as(i32, -22), windows.datagram_source_membership(&imports, 300, &group6, &bad, null, true));
    try testing.expectEqual(@as(i32, -9), platform.datagram_source_membership(&record, -1, &group, &source, null, true));

    try testing.expectEqual(@as(i32, 0), platform.datagram_set_multicast_interface(&record, 300, &interface));
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_multicast_interface(&record, 300, &interface6));
    try testing.expectEqual(@as(u64, @intCast(windows.option_ipv6_multicast_interface)), option_name);
    try testing.expectEqual(@as(i32, -9), platform.datagram_set_multicast_interface(&record, -1, &interface));
    option_fails = true;
    try testing.expectEqual(@as(i32, -22), platform.datagram_set_multicast_interface(&record, 300, &interface));
    option_fails = false;
}
