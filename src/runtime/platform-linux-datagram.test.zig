//
// Tests the datagram socket functions of platform-linux.zig with real sockets on the
// loopback interface, through the dispatch functions of platform.zig: opening, binding
// with each flag, sending and receiving between two sockets, connecting and
// disconnecting, the integer options, the buffer sizes, the multicast calls and the
// errors each function gives for a bad descriptor or argument.
//

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform.zig");
const platform_linux = @import("platform-linux.zig");

const testing = std.testing;

//
// Returns a Linux platform record for the dispatch functions.
//
fn linux_platform() platform.Platform {
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .linux, @ptrFromInt(@alignOf(u64)));
    return record;
}

//
// Returns the IPv4 loopback endpoint at `port`.
//
fn loopback(port: u32) platform.SocketEndpoint {
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 4;
    endpoint.port = port;
    endpoint.bytes[0] = 127;
    endpoint.bytes[3] = 1;
    return endpoint;
}

//
// Returns an IPv4 endpoint with the four address bytes given.
//
fn ipv4(a: u8, b: u8, c: u8, d: u8) platform.SocketEndpoint {
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 4;
    endpoint.bytes[0] = a;
    endpoint.bytes[1] = b;
    endpoint.bytes[2] = c;
    endpoint.bytes[3] = d;
    return endpoint;
}

//
// Opens an IPv4 datagram socket bound to an ephemeral loopback port and returns it with
// its port.
//
fn bound_socket(record: *const platform.Platform) !struct { handle: i64, port: u32 } {
    const handle = platform.datagram_open(record, 4);
    try testing.expect(handle >= 0);
    var any = loopback(0);
    try testing.expectEqual(@as(i32, 0), platform.datagram_bind(record, handle, &any, 0));
    var local: platform.SocketEndpoint = undefined;
    try testing.expectEqual(@as(i32, 0), platform.socket_local_endpoint(record, handle, &local));
    try testing.expect(local.port > 0);
    return .{ .handle = handle, .port = local.port };
}

//
// Receives one datagram, waiting for it with socket_poll first.
//
fn receive_one(
    record: *const platform.Platform,
    handle: i64,
    buffer: []u8,
    sender: *platform.SocketEndpoint,
) i64 {
    var polls = [_]platform.SocketPoll{.{ .handle = handle, .wanted = platform.socket_poll_read, .ready = 0 }};
    _ = platform.socket_poll(record, &polls, 2000);
    return platform.datagram_receive(record, handle, buffer, sender);
}

test "datagram sockets open, bind, send and receive on loopback" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const record = linux_platform();
    try testing.expectEqual(@as(i64, -97), platform.datagram_open(&record, 0));
    const six = platform.datagram_open(&record, 6);
    if (six >= 0) {
        _ = platform.socket_close(&record, six);
    }
    const server = try bound_socket(&record);
    defer _ = platform.socket_close(&record, server.handle);
    const client = try bound_socket(&record);
    defer _ = platform.socket_close(&record, client.handle);
    var buffer: [64]u8 = undefined;
    var sender: platform.SocketEndpoint = undefined;
    try testing.expectEqual(@as(i64, -11), platform.datagram_receive(&record, server.handle, &buffer, &sender));
    var destination = loopback(server.port);
    try testing.expectEqual(@as(i64, 5), platform.datagram_send(&record, client.handle, "hello", &destination));
    try testing.expectEqual(@as(i64, 5), receive_one(&record, server.handle, &buffer, &sender));
    try testing.expectEqualStrings("hello", buffer[0..5]);
    try testing.expectEqual(@as(u32, 4), sender.family);
    try testing.expectEqual(client.port, sender.port);
    try testing.expectEqual(@as(i64, 0), platform.datagram_send(&record, client.handle, "", &destination));
    try testing.expectEqual(@as(i64, 0), receive_one(&record, server.handle, &buffer, &sender));
    try testing.expectEqual(client.port, sender.port);
    var small: [2]u8 = undefined;
    try testing.expectEqual(@as(i64, 5), platform.datagram_send(&record, client.handle, "large", &destination));
    try testing.expectEqual(@as(i64, 2), receive_one(&record, server.handle, &small, &sender));
    try testing.expectEqualStrings("la", &small);

    // A send with no destination needs a connected socket, and a connected one takes it.
    try testing.expectEqual(@as(i64, -89), platform.datagram_send(&record, client.handle, "x", null));
    try testing.expectEqual(@as(i32, 0), platform.socket_connect(&record, client.handle, &destination));
    try testing.expectEqual(@as(i64, 3), platform.datagram_send(&record, client.handle, "abc", null));
    try testing.expectEqual(@as(i64, 3), receive_one(&record, server.handle, &buffer, &sender));
    var remote: platform.SocketEndpoint = undefined;
    try testing.expectEqual(@as(i32, 0), platform.socket_remote_endpoint(&record, client.handle, &remote));
    try testing.expectEqual(server.port, remote.port);
    try testing.expectEqual(@as(i32, 0), platform.datagram_disconnect(&record, client.handle));
    try testing.expectEqual(@as(i32, -107), platform.socket_remote_endpoint(&record, client.handle, &remote));
    var bad = destination;
    bad.family = 9;
    try testing.expectEqual(@as(i64, -22), platform.datagram_send(&record, client.handle, "x", &bad));
    try testing.expectEqual(@as(i64, -9), platform.datagram_send(&record, -1, "x", &destination));
    try testing.expectEqual(@as(i64, -9), platform.datagram_receive(&record, -1, &buffer, &sender));
    try testing.expectEqual(@as(i32, -9), platform.datagram_disconnect(&record, -1));
}

test "datagram binds check their flags and reuse addresses" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const record = linux_platform();
    const first = platform.datagram_open(&record, 4);
    defer _ = platform.socket_close(&record, first);
    var any = loopback(0);
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, first, &any, 2));
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, first, &any, platform.datagram_bind_ipv6_only));
    try testing.expectEqual(@as(i32, -9), platform.datagram_bind(&record, -1, &any, 0));
    var bad = any;
    bad.family = 9;
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, first, &bad, 0));
    const flags = platform.datagram_bind_reuse_address | platform.datagram_bind_reuse_port;
    try testing.expectEqual(@as(i32, 0), platform.datagram_bind(&record, first, &any, flags));
    var local: platform.SocketEndpoint = undefined;
    _ = platform.socket_local_endpoint(&record, first, &local);
    const second = platform.datagram_open(&record, 4);
    defer _ = platform.socket_close(&record, second);
    var same = loopback(local.port);
    try testing.expectEqual(@as(i32, 0), platform.datagram_bind(&record, second, &same, flags));
    const third = platform.datagram_open(&record, 4);
    defer _ = platform.socket_close(&record, third);
    try testing.expectEqual(@as(i32, -98), platform.datagram_bind(&record, third, &same, 0));
    var six = std.mem.zeroes(platform.SocketEndpoint);
    six.family = 6;
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, third, &six, 0));
    const ipv6_socket = platform.datagram_open(&record, 6);
    if (ipv6_socket >= 0) {
        defer _ = platform.socket_close(&record, ipv6_socket);
        const code = platform.datagram_bind(&record, ipv6_socket, &six, platform.datagram_bind_ipv6_only);
        try testing.expect(code <= 0);
    }
}

test "datagram options, buffer sizes and multicast calls" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const record = linux_platform();
    const socket = try bound_socket(&record);
    defer _ = platform.socket_close(&record, socket.handle);
    const handle = socket.handle;
    const options = [_]platform.DatagramOption{ .broadcast, .ttl, .multicast_ttl, .multicast_loop };
    for (options) |option| {
        try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, handle, false, option, 1));
        try testing.expectEqual(@as(i32, -9), platform.datagram_set_option(&record, -1, false, option, 1));
        _ = platform.datagram_set_option(&record, handle, true, option, 1);
    }
    var size: i32 = 0;
    try testing.expectEqual(@as(i32, 0), platform.datagram_buffer_size(&record, handle, true, &size));
    try testing.expect(size > 0);
    size = 65536;
    try testing.expectEqual(@as(i32, 0), platform.datagram_buffer_size(&record, handle, false, &size));
    size = 0;
    try testing.expectEqual(@as(i32, 0), platform.datagram_buffer_size(&record, handle, false, &size));
    try testing.expect(size >= 65536);
    try testing.expectEqual(@as(i32, -9), platform.datagram_buffer_size(&record, -1, true, &size));
    size = 4096;
    try testing.expectEqual(@as(i32, -9), platform.datagram_buffer_size(&record, -1, true, &size));

    var interface = loopback(0);
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_multicast_interface(&record, handle, &interface));
    try testing.expectEqual(@as(i32, -9), platform.datagram_set_multicast_interface(&record, -1, &interface));
    var six = std.mem.zeroes(platform.SocketEndpoint);
    six.family = 6;
    try testing.expect(platform.datagram_set_multicast_interface(&record, handle, &six) < 0);

    // Joining a group may fail where the machine has no multicast route, so the result
    // is only checked to be zero or an error, and leaving a group not joined fails.
    var group = ipv4(239, 255, 0, 1);
    const joined = platform.datagram_membership(&record, handle, &group, &interface, true);
    try testing.expect(joined <= 0);
    if (joined == 0) {
        try testing.expectEqual(@as(i32, 0), platform.datagram_membership(&record, handle, &group, &interface, false));
    }
    try testing.expect(platform.datagram_membership(&record, handle, &group, null, false) < 0);
    try testing.expectEqual(@as(i32, -9), platform.datagram_membership(&record, -1, &group, null, true));
    var group6 = std.mem.zeroes(platform.SocketEndpoint);
    group6.family = 6;
    group6.bytes[0] = 0xff;
    group6.bytes[1] = 0x02;
    group6.bytes[15] = 1;
    try testing.expect(platform.datagram_membership(&record, handle, &group6, &six, true) < 0);
    try testing.expect(platform.datagram_membership(&record, handle, &group6, null, false) < 0);

    var source_group = ipv4(232, 1, 1, 1);
    var source = loopback(0);
    const source_joined = platform.datagram_source_membership(&record, handle, &source_group, &source, &interface, true);
    try testing.expect(source_joined <= 0);
    if (source_joined == 0) {
        try testing.expectEqual(
            @as(i32, 0),
            platform.datagram_source_membership(&record, handle, &source_group, &source, &interface, false),
        );
    }
    try testing.expect(platform.datagram_source_membership(&record, handle, &source_group, &source, null, false) < 0);
    try testing.expectEqual(
        @as(i32, -9),
        platform.datagram_source_membership(&record, -1, &source_group, &source, null, true),
    );
    var source6 = std.mem.zeroes(platform.SocketEndpoint);
    source6.family = 6;
    source6.bytes[15] = 1;
    var ssm6 = group6;
    ssm6.bytes[1] = 0x3e;
    try testing.expect(platform.datagram_source_membership(&record, handle, &ssm6, &source6, &six, true) < 0);
    try testing.expect(platform.datagram_source_membership(&record, handle, &ssm6, &source6, null, false) < 0);
    var bad = ssm6;
    bad.family = 9;
    var bad_source = source6;
    bad_source.family = 9;
    try testing.expectEqual(
        @as(i32, -22),
        platform_linux.datagram_source_membership(handle, &bad, &bad, null, true),
    );
    try testing.expectEqual(
        @as(i32, -22),
        platform_linux.datagram_source_membership(handle, &ssm6, &bad_source, null, true),
    );
}

test "interface indexes read a zone as each system reads it" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var record = linux_platform();
    try testing.expectEqual(@as(u32, 0), platform.interface_index(&record, ""));
    try testing.expectEqual(@as(u32, 1), platform.interface_index(&record, "lo"));
    try testing.expectEqual(@as(u32, 0), platform.interface_index(&record, "no-such-interface"));
    record.os = .windows;
    try testing.expectEqual(@as(u32, 12), platform.interface_index(&record, "12abc"));
    try testing.expectEqual(@as(u32, 0), platform.interface_index(&record, "eth0"));
    try testing.expectEqual(@as(u32, std.math.maxInt(u32)), platform.interface_index(&record, "99999999999"));
}
