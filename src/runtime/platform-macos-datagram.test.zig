//
// Tests the datagram socket functions of platform-macos.zig through a stand-in imports
// table, so each wrapper's layout of the C library's arguments and its handling of the
// answers runs without macOS: opening, binding with each flag, sends with and without a
// destination, receives, disconnecting, the integer options, the buffer sizes, the
// multicast calls and interface indexes.
//

const std = @import("std");
const platform = @import("platform.zig");
const platform_macos = @import("platform-macos.zig");
const fakes = @import("platform-fakes.test.zig");
const system = @import("platform-macos-system.test.zig");

const testing = std.testing;
const index = platform.macos_index;
const macos = platform_macos;
const minus_one = system.minus_one;

fn fail_with(code: i32) u64 {
    system.errno_value = code;
    return minus_one;
}

//
// The sends and receives: sendto and send give the length they were given, after
// `interruptions` interrupted calls, and recvfrom writes a 16-byte IPv4 address of
// 10.0.0.9 port 8080 and gives three bytes.
//
var interruptions: u32 = 0;
var answered_family: u8 = 2;

fn transfer(arguments: *const fakes.Arguments) u64 {
    if (interruptions > 0) {
        interruptions -= 1;
        return fail_with(4);
    }
    return arguments[2];
}

fn receive_from(arguments: *const fakes.Arguments) u64 {
    if (interruptions > 0) {
        interruptions -= 1;
        return fail_with(4);
    }
    const address = fakes.many(u8, arguments[4]);
    @memset(address[0..16], 0);
    address[0] = 16;
    address[1] = answered_family;
    address[2] = 0x1f;
    address[3] = 0x90;
    address[4] = 10;
    address[7] = 9;
    fakes.pointer(u32, arguments[5]).* = 16;
    return 3;
}

//
// The last option setsockopt was given, its level and the bytes of its value.
//
var option_level: u64 = 0;
var option_name: u64 = 0;
var option_bytes: [264]u8 = undefined;
var option_length: u64 = 0;
var option_fails = false;

fn set_option(arguments: *const fakes.Arguments) u64 {
    if (option_fails) {
        return fail_with(22);
    }
    option_level = arguments[1];
    option_name = arguments[2];
    // socklen_t is 32 bits, and on a Windows host its stack slot's upper half is not set.
    option_length = arguments[4] & 0xffff_ffff;
    @memcpy(option_bytes[0..option_length], fakes.many(u8, arguments[3])[0..option_length]);
    return 0;
}

fn get_option(arguments: *const fakes.Arguments) u64 {
    fakes.pointer(i32, arguments[3]).* = 9216;
    return 0;
}

fn datagram_table() [platform.macos_imports.len]u64 {
    const imports = system.macos_table();
    fakes.results[index.socket] = 65;
    fakes.handlers[index.sendto] = transfer;
    fakes.handlers[index.send] = transfer;
    fakes.handlers[index.recvfrom] = receive_from;
    fakes.handlers[index.setsockopt] = set_option;
    fakes.handlers[index.getsockopt] = get_option;
    interruptions = 0;
    answered_family = 2;
    option_fails = false;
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

test "macOS datagram sockets open, bind and transfer" {
    var imports = datagram_table();
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .macos, &imports);
    try testing.expectEqual(@as(i64, 65), platform.datagram_open(&record, 4));
    try testing.expectEqual(@as(u64, @intCast(macos.address_family_ipv4)), fakes.latest[index.socket][0]);
    try testing.expectEqual(@as(u64, 2), fakes.latest[index.socket][1]);
    try testing.expectEqual(@as(i64, 65), platform.datagram_open(&record, 6));
    try testing.expectEqual(@as(i64, -47), platform.datagram_open(&record, 0));
    fakes.results[index.socket] = minus_one;
    system.errno_value = 24;
    try testing.expectEqual(@as(i64, -24), platform.datagram_open(&record, 4));
    fakes.results[index.socket] = 65;
    fakes.results[index.fcntl] = minus_one;
    system.errno_value = 9;
    try testing.expectEqual(@as(i64, -9), platform.datagram_open(&record, 4));
    fakes.results[index.fcntl] = 0;

    var endpoint = ipv4(127, 0, 0, 1);
    try testing.expectEqual(@as(i32, 0), platform.datagram_bind(&record, 65, &endpoint, platform.datagram_bind_reuse_address));
    try testing.expectEqual(@as(u64, @intCast(macos.option_reuse_port)), option_name);
    try testing.expectEqual(@as(i32, -45), platform.datagram_bind(&record, 65, &endpoint, platform.datagram_bind_reuse_port));
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 65, &endpoint, 2));
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 65, &endpoint, platform.datagram_bind_ipv6_only));
    try testing.expectEqual(@as(i32, -9), platform.datagram_bind(&record, -1, &endpoint, 0));
    var six = ipv6(1, 0);
    try testing.expectEqual(@as(i32, 0), platform.datagram_bind(&record, 65, &six, platform.datagram_bind_ipv6_only));
    try testing.expectEqual(@as(u64, @intCast(macos.option_ipv6_only)), option_name);
    var bad = endpoint;
    bad.family = 9;
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 65, &bad, 0));
    option_fails = true;
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 65, &endpoint, platform.datagram_bind_reuse_address));
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 65, &six, platform.datagram_bind_ipv6_only));
    option_fails = false;
    fakes.results[index.bind] = minus_one;
    system.errno_value = 47;
    try testing.expectEqual(@as(i32, -22), platform.datagram_bind(&record, 65, &endpoint, 0));
    system.errno_value = 48;
    try testing.expectEqual(@as(i32, -48), platform.datagram_bind(&record, 65, &endpoint, 0));
    fakes.results[index.bind] = 0;

    interruptions = 1;
    try testing.expectEqual(@as(i64, 4), platform.datagram_send(&record, 65, "data", &endpoint));
    try testing.expectEqual(@as(i64, 2), platform.datagram_send(&record, 65, "ab", null));
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.send]);
    try testing.expectEqual(@as(i64, -22), platform.datagram_send(&record, 65, "x", &bad));
    try testing.expectEqual(@as(i64, -9), platform.datagram_send(&record, -1, "x", null));
    interruptions = 5000;
    try testing.expectEqual(@as(i64, -4), platform.datagram_send(&record, 65, "x", null));
    interruptions = 0;
    fakes.handlers[index.send] = null;
    fakes.results[index.send] = minus_one;
    system.errno_value = 35;
    try testing.expectEqual(@as(i64, -35), platform.datagram_send(&record, 65, "x", null));

    var buffer: [8]u8 = undefined;
    var sender: platform.SocketEndpoint = undefined;
    interruptions = 1;
    try testing.expectEqual(@as(i64, 3), platform.datagram_receive(&record, 65, &buffer, &sender));
    try testing.expectEqual(@as(u32, 8080), sender.port);
    try testing.expectEqual(@as(u8, 10), sender.bytes[0]);
    interruptions = 5000;
    try testing.expectEqual(@as(i64, -4), platform.datagram_receive(&record, 65, &buffer, &sender));
    interruptions = 0;
    answered_family = 99;
    try testing.expectEqual(@as(i64, -47), platform.datagram_receive(&record, 65, &buffer, &sender));
    try testing.expectEqual(@as(i64, -9), platform.datagram_receive(&record, -1, &buffer, &sender));
    fakes.handlers[index.recvfrom] = null;
    fakes.results[index.recvfrom] = minus_one;
    system.errno_value = 35;
    try testing.expectEqual(@as(i64, -35), platform.datagram_receive(&record, 65, &buffer, &sender));

    try testing.expectEqual(@as(i32, 0), platform.datagram_disconnect(&record, 65));
    fakes.results[index.connect] = minus_one;
    system.errno_value = 47;
    try testing.expectEqual(@as(i32, 0), platform.datagram_disconnect(&record, 65));
    system.errno_value = 22;
    try testing.expectEqual(@as(i32, 0), platform.datagram_disconnect(&record, 65));
    system.errno_value = 9;
    try testing.expectEqual(@as(i32, -9), platform.datagram_disconnect(&record, 65));
    try testing.expectEqual(@as(i32, -9), platform.datagram_disconnect(&record, -1));
}

test "macOS datagram options, buffer sizes and multicast" {
    var imports = datagram_table();
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .macos, &imports);
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 65, false, .broadcast, 1));
    try testing.expectEqual(@as(u64, @intCast(macos.option_level_socket)), option_level);
    try testing.expectEqual(@as(u64, @intCast(macos.option_broadcast)), option_name);
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 65, false, .ttl, 9));
    try testing.expectEqual(@as(u64, @intCast(macos.option_ip_ttl)), option_name);
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 65, true, .ttl, 9));
    try testing.expectEqual(@as(u64, @intCast(macos.option_level_ipv6)), option_level);
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 65, false, .multicast_ttl, 2));
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 65, true, .multicast_ttl, 2));
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 65, false, .multicast_loop, 0));
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_option(&record, 65, true, .multicast_loop, 0));
    try testing.expectEqual(@as(i32, -9), platform.datagram_set_option(&record, -1, true, .ttl, 1));

    var size: i32 = 0;
    try testing.expectEqual(@as(i32, 0), platform.datagram_buffer_size(&record, 65, true, &size));
    try testing.expectEqual(@as(i32, 9216), size);
    size = 4096;
    try testing.expectEqual(@as(i32, 0), platform.datagram_buffer_size(&record, 65, false, &size));
    try testing.expectEqual(@as(u64, @intCast(macos.option_send_buffer)), option_name);
    try testing.expectEqual(@as(i32, -9), platform.datagram_buffer_size(&record, -1, false, &size));

    var group = ipv4(239, 1, 2, 3);
    var interface = ipv4(10, 0, 0, 2);
    try testing.expectEqual(@as(i32, 0), platform.datagram_membership(&record, 65, &group, &interface, true));
    try testing.expectEqual(@as(u64, @intCast(macos.option_ip_add_membership)), option_name);
    try testing.expectEqualSlices(u8, &.{ 239, 1, 2, 3, 10, 0, 0, 2 }, option_bytes[0..8]);
    try testing.expectEqual(@as(i32, 0), platform.datagram_membership(&record, 65, &group, null, false));
    try testing.expectEqual(@as(u64, @intCast(macos.option_ip_drop_membership)), option_name);
    var group6 = ipv6(5, 0);
    var interface6 = ipv6(0, 7);
    try testing.expectEqual(@as(i32, 0), platform.datagram_membership(&record, 65, &group6, &interface6, true));
    try testing.expectEqual(@as(u64, @intCast(macos.option_ipv6_join_group)), option_name);
    try testing.expectEqual(@as(u32, 7), std.mem.readInt(u32, option_bytes[16..20], .little));
    try testing.expectEqual(@as(i32, 0), platform.datagram_membership(&record, 65, &group6, null, false));
    try testing.expectEqual(@as(u64, @intCast(macos.option_ipv6_leave_group)), option_name);
    try testing.expectEqual(@as(i32, -9), platform.datagram_membership(&record, -1, &group, null, true));

    var source = ipv4(10, 9, 8, 7);
    try testing.expectEqual(@as(i32, 0), platform.datagram_source_membership(&record, 65, &group, &source, &interface, true));
    try testing.expectEqualSlices(u8, &.{ 239, 1, 2, 3, 10, 9, 8, 7, 10, 0, 0, 2 }, option_bytes[0..12]);
    try testing.expectEqual(@as(u64, @intCast(macos.option_ip_add_source_membership)), option_name);
    try testing.expectEqual(@as(i32, 0), platform.datagram_source_membership(&record, 65, &group, &source, null, false));
    try testing.expectEqual(@as(u64, @intCast(macos.option_ip_drop_source_membership)), option_name);
    var source6 = ipv6(9, 0);
    source6.bytes[0] = 0x20;
    try testing.expectEqual(@as(i32, 0), platform.datagram_source_membership(&record, 65, &group6, &source6, &interface6, true));
    try testing.expectEqual(@as(u64, macos.group_source_request_length), option_length);
    try testing.expectEqual(@as(u32, 7), std.mem.readInt(u32, option_bytes[0..4], .little));
    try testing.expectEqual(@as(u8, 28), option_bytes[4]);
    try testing.expectEqual(@as(u8, 28), option_bytes[132]);
    try testing.expectEqual(@as(i32, 0), platform.datagram_source_membership(&record, 65, &group6, &source6, null, false));
    try testing.expectEqual(@as(u64, @intCast(macos.option_leave_source_group)), option_name);
    var bad = group6;
    bad.family = 9;
    try testing.expectEqual(@as(i32, -22), macos.datagram_source_membership(&imports, 65, &bad, &bad, null, true));
    try testing.expectEqual(@as(i32, -22), macos.datagram_source_membership(&imports, 65, &group6, &bad, null, true));
    try testing.expectEqual(@as(i32, -9), platform.datagram_source_membership(&record, -1, &group, &source, null, true));

    try testing.expectEqual(@as(i32, 0), platform.datagram_set_multicast_interface(&record, 65, &interface));
    try testing.expectEqualSlices(u8, &.{ 10, 0, 0, 2 }, option_bytes[0..4]);
    try testing.expectEqual(@as(i32, 0), platform.datagram_set_multicast_interface(&record, 65, &interface6));
    try testing.expectEqual(@as(u64, @intCast(macos.option_ipv6_multicast_interface)), option_name);
    try testing.expectEqual(@as(i32, -9), platform.datagram_set_multicast_interface(&record, -1, &interface));
    option_fails = true;
    try testing.expectEqual(@as(i32, -22), platform.datagram_set_multicast_interface(&record, 65, &interface));
    option_fails = false;

    fakes.results[index.if_nametoindex] = 4;
    try testing.expectEqual(@as(u32, 4), platform.interface_index(&record, "en0"));
    var long_name: [300]u8 = undefined;
    @memset(&long_name, 'a');
    try testing.expectEqual(@as(u32, 0), platform.interface_index(&record, &long_name));
}
