//
// Tests node-udp-wrap.zig against a full runtime: the address parsing libuv's
// uv_ip4_addr and uv_ip6_addr do, the translation of error codes for each system, the
// lazy binds, the send queue that poll_ready flushes and that a close cancels, the
// referenced count the event loop reads, and the handle calls a closed handle refuses.
//

const std = @import("std");
const builtin = @import("builtin");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const udp_wrap = @import("node-udp-wrap.zig");
const net = @import("node-net.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// A full runtime with every native module evaluated and node:net's state, which the
// handles register with.
//
const Harness = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    rt: *Runtime,
    net_state: Value,
    log: Value,
    state: Value,

    fn init(self: *Harness) !void {
        self.host.init();
        self.rt = self.host.rt;
        try self.modules.init(self.rt);
        const net_default = self.modules.export_of("node:net", "default");
        self.net_state = try node_shared.property(self.rt, net_default, "_jsnState");
        self.state = node_shared.make_state(self.rt);
        self.log = node_shared.make_array(self.rt);
        node_shared.state_set(self.rt, self.state, "log", self.log);
    }

    fn deinit(self: *Harness) void {
        self.modules.deinit(self.rt);
        self.host.deinit();
    }
};

fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

fn number(held: f64) Value {
    return value_module.from_number(held);
}

fn record(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    for (call.arguments) |held| {
        _ = try node_shared.array_push(rt, log, held);
    }
    return undefined_value;
}

test "addresses parse as libuv parses them for each family" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const four = udp_wrap.parse_endpoint(rt, "10.1.2.3", 4, 70000).?;
    try testing.expectEqual(@as(u32, 4), four.family);
    try testing.expectEqual(@as(u32, 70000 & 0xffff), four.port);
    try testing.expectEqual(@as(u8, 10), four.bytes[0]);
    try testing.expect(udp_wrap.parse_endpoint(rt, "::1", 4, 0) == null);
    try testing.expect(udp_wrap.parse_endpoint(rt, "1.2.3", 4, 0) == null);
    try testing.expect(udp_wrap.parse_endpoint(rt, "10.1.2.3", 6, 0) == null);
    try testing.expect(udp_wrap.parse_endpoint(rt, "nope", 6, 0) == null);
    const six = udp_wrap.parse_endpoint(rt, "fe80::1%lo", 6, 53).?;
    try testing.expectEqual(@as(u32, 6), six.family);
    try testing.expectEqual(@as(u8, 0xfe), six.bytes[0]);
    if (builtin.os.tag == .linux) {
        try testing.expectEqual(@as(u32, 1), six.scope_id);
    }
    const plain = udp_wrap.parse_endpoint(rt, "::", 6, 0).?;
    try testing.expectEqual(@as(u32, 0), plain.scope_id);
    try testing.expect(udp_wrap.parse_endpoint(rt, "x%lo", 6, 0) == null);
    const link_local = udp_wrap.address_text(rt, &six);
    try testing.expect(value_module.is_string(link_local));
    const other = udp_wrap.address_text(rt, &plain);
    try testing.expect(value_module.is_string(other));
}

test "error codes translate to each system's libuv codes" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    //
    // Each system is set in turn, since the host the tests run on decides the first.
    //
    const saved = rt.platform.os;
    defer rt.platform.os = saved;
    rt.platform.os = .linux;
    try testing.expectEqual(@as(i32, -9), udp_wrap.uv_code(rt, -9));
    try testing.expectEqual(@as(i32, -98), udp_wrap.platform_code(rt, -98));
    rt.platform.os = .macos;
    try testing.expectEqual(@as(i32, -35), udp_wrap.uv_code(rt, udp_wrap.error_again));
    try testing.expectEqual(@as(i32, -48), udp_wrap.platform_code(rt, -48));
    try testing.expectEqual(@as(i32, -12345), udp_wrap.uv_code(rt, -12345));
    rt.platform.os = .windows;
    try testing.expectEqual(@as(i32, -4091), udp_wrap.platform_code(rt, -98));
    try testing.expectEqual(@as(i32, -4083), udp_wrap.uv_code(rt, udp_wrap.error_bad_descriptor));
}

test "a handle binds lazily, queues sends, flushes and cancels them" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const receiver = try udp_wrap.make_handle(rt, harness.net_state, 4);
    try testing.expectEqual(@as(i32, -9), try udp_wrap.get_name(rt, receiver, object.create_plain_object(rt), false));
    try testing.expectEqual(@as(i32, -22), try udp_wrap.bind(rt, receiver, text(rt, "nope"), number(0), number(0)));
    try testing.expectEqual(@as(i32, -22), try udp_wrap.bind(rt, receiver, text(rt, "127.0.0.1"), number(0), number(2)));
    try testing.expectEqual(@as(i32, -22), try udp_wrap.bind(rt, receiver, text(rt, "127.0.0.1"), number(0), number(1)));
    try testing.expectEqual(@as(i32, 0), try udp_wrap.bind(rt, receiver, text(rt, "127.0.0.1"), number(0), number(0)));
    const name = object.create_plain_object(rt);
    try testing.expectEqual(@as(i32, 0), try udp_wrap.get_name(rt, receiver, name, false));
    const port = try node_shared.property(rt, name, "port");
    try testing.expectEqual(@as(i32, -107), try udp_wrap.get_name(rt, receiver, name, true));
    try testing.expectEqual(@as(i32, 0), try udp_wrap.recv_start(rt, receiver));
    try testing.expectEqual(@as(i32, 0), try udp_wrap.recv_start(rt, receiver));
    try testing.expectEqual(platform_module.socket_poll_read, try udp_wrap.poll_wanted(rt, receiver));

    // A send on an unconnected handle with no destination is EDESTADDRREQ, and one to an
    // address that does not parse EINVAL.
    const sender = try udp_wrap.make_handle(rt, harness.net_state, 4);
    try testing.expectEqual(@as(u32, 0), try udp_wrap.poll_wanted(rt, sender));
    const request = object.create_plain_object(rt);
    const list = node_shared.make_array(rt);
    const buffer_class = harness.modules.export_of("node:buffer", "Buffer");
    _ = try node_shared.array_push(rt, list, try node_shared.call_method(rt, buffer_class, "from", &.{text(rt, "abc")}));
    try testing.expectEqual(@as(i64, -89), try udp_wrap.send(rt, sender, request, list, null, null, false));
    try testing.expectEqual(@as(i64, -22), try udp_wrap.send(rt, sender, request, list, port, text(rt, "x"), false));
    try testing.expectEqual(@as(i64, 4), try udp_wrap.send(rt, sender, request, list, port, text(rt, "127.0.0.1"), false));

    // A send behind another in the queue waits for poll_ready, which sends both and
    // completes each request that has a callback.
    const blocker = net.make_record(rt);
    net.set_field(rt, blocker, "request", request);
    net.set_field(rt, blocker, "list", list);
    net.set_field_bool(rt, blocker, "hasCallback", false);
    net.set_field_number(rt, blocker, "size", 3);
    net.set_field_bool(rt, blocker, "addressed", true);
    var destination = udp_wrap.parse_endpoint(rt, "127.0.0.1", 4, @intFromFloat(value_module.to_number_unchecked(port))).?;
    udp_wrap.store_destination(rt, blocker, &destination);
    _ = try node_shared.array_push(rt, net.field(rt, sender, "queue"), blocker);
    net.set_field_number(rt, sender, "queueSize", 3);
    const completed = object.create_plain_object(rt);
    try node_shared.set_property(rt, completed, "oncomplete", node_shared.make_plain_function(rt, record, "", 2, harness.state));
    try testing.expectEqual(@as(i64, 0), try udp_wrap.send(rt, sender, completed, list, port, text(rt, "127.0.0.1"), true));
    try testing.expectEqual(@as(f64, 2), try udp_wrap.send_queue_count(rt, sender));
    try testing.expectEqual(@as(f64, 6), udp_wrap.send_queue_size(rt, sender));
    try testing.expectEqual(platform_module.socket_poll_write, try udp_wrap.poll_wanted(rt, sender));
    try udp_wrap.poll_ready(rt, sender, platform_module.socket_poll_write);
    try testing.expectEqual(@as(f64, 0), try udp_wrap.send_queue_count(rt, sender));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, harness.log));
    try testing.expectEqual(number(0), try node_shared.array_at(rt, harness.log, 0));
    try testing.expectEqual(number(3), try node_shared.array_at(rt, harness.log, 1));

    // The receiver reads the three datagrams and hands each to onmessage.
    net.set_field(rt, receiver, "onmessage", node_shared.make_plain_function(rt, record, "", 4, harness.state));
    var polls = [_]platform_module.SocketPoll{.{
        .handle = udp_wrap.descriptor_of(rt, receiver),
        .wanted = platform_module.socket_poll_read,
        .ready = 0,
    }};
    _ = platform_module.socket_poll(&rt.platform, &polls, 2000);
    try udp_wrap.poll_ready(rt, receiver, platform_module.socket_poll_read);
    try testing.expect(try node_shared.array_length(rt, harness.log) >= 6);

    // A connected handle refuses a destination and a second connect, and disconnects.
    try testing.expectEqual(@as(i32, -22), try udp_wrap.connect(rt, sender, text(rt, "x"), port));
    try testing.expectEqual(@as(i32, 0), try udp_wrap.connect(rt, sender, text(rt, "127.0.0.1"), port));
    try testing.expectEqual(@as(i32, -106), try udp_wrap.connect(rt, sender, text(rt, "127.0.0.1"), port));
    try testing.expectEqual(@as(i64, -106), try udp_wrap.send(rt, sender, request, list, port, text(rt, "127.0.0.1"), false));
    try testing.expectEqual(@as(i64, 4), try udp_wrap.send(rt, sender, request, list, null, null, false));
    try testing.expectEqual(@as(i32, 0), try udp_wrap.get_name(rt, sender, object.create_plain_object(rt), true));
    try testing.expectEqual(@as(i32, 0), udp_wrap.disconnect(rt, sender));
    try testing.expectEqual(@as(i32, -107), udp_wrap.disconnect(rt, sender));

    // Referencing and unreferencing change what keeps the loop alive.
    try udp_wrap.set_referenced(rt, receiver, false);
    try testing.expect(!udp_wrap.has_ref(rt, receiver));
    try udp_wrap.set_referenced(rt, receiver, true);
    try testing.expect(udp_wrap.has_ref(rt, receiver));
    try testing.expectEqual(@as(i32, 0), try udp_wrap.recv_stop(rt, receiver));

    // A close with a send queued cancels it on a later turn with ECANCELED.
    const cancelled = net.make_record(rt);
    net.set_field(rt, cancelled, "request", completed);
    net.set_field(rt, cancelled, "list", list);
    net.set_field_bool(rt, cancelled, "hasCallback", true);
    net.set_field_number(rt, cancelled, "size", 3);
    net.set_field_bool(rt, cancelled, "addressed", false);
    _ = try node_shared.array_push(rt, net.field(rt, sender, "queue"), cancelled);
    try udp_wrap.close(rt, sender);
    try udp_wrap.close(rt, sender);
    try udp_wrap.close(rt, receiver);
    const before = try node_shared.array_length(rt, harness.log);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    try testing.expectEqual(before + 2, try node_shared.array_length(rt, harness.log));
    try testing.expectEqual(number(-125), try node_shared.array_at(rt, harness.log, before));

    // A closed handle refuses every call with EBADF.
    try testing.expect(!udp_wrap.has_ref(rt, sender));
    try udp_wrap.set_referenced(rt, sender, true);
    try testing.expectEqual(@as(i32, -9), try udp_wrap.bind(rt, sender, text(rt, "127.0.0.1"), number(0), number(0)));
    try testing.expectEqual(@as(i32, -9), try udp_wrap.connect(rt, sender, text(rt, "127.0.0.1"), port));
    try testing.expectEqual(@as(i32, -9), udp_wrap.disconnect(rt, sender));
    try testing.expectEqual(@as(i64, -9), try udp_wrap.send(rt, sender, request, list, null, null, false));
    try testing.expectEqual(@as(i32, -9), try udp_wrap.recv_start(rt, sender));
    try testing.expectEqual(@as(i32, -9), try udp_wrap.recv_stop(rt, sender));
    try testing.expectEqual(@as(i32, -9), udp_wrap.ensure_socket(rt, sender, 4));
    try testing.expectEqual(@as(i32, -9), udp_wrap.deferred_bind(rt, sender, 4, 0));
    try testing.expectEqual(@as(i32, -9), udp_wrap.set_option(rt, sender, .broadcast, 1));
    try testing.expectEqual(@as(i32, -9), udp_wrap.buffer_size(rt, sender, 0, true).code);
    try testing.expectEqual(@as(u32, 0), try udp_wrap.poll_wanted(rt, sender));
}

test "options, buffer sizes and memberships follow libuv's checks" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const handle = try udp_wrap.make_handle(rt, harness.net_state, 4);
    try testing.expectEqual(@as(i32, -22), udp_wrap.set_option(rt, handle, .ttl, 0));
    try testing.expectEqual(@as(i32, -9), udp_wrap.set_option(rt, handle, .ttl, 5));
    try testing.expectEqual(@as(i32, -22), udp_wrap.set_option(rt, handle, .multicast_ttl, -1));
    try testing.expectEqual(@as(i32, -22), udp_wrap.set_option(rt, handle, .multicast_loop, 256));
    try testing.expectEqual(@as(i32, -9), try udp_wrap.set_multicast_interface(rt, handle, text(rt, "127.0.0.1")));
    try testing.expectEqual(@as(i32, -22), udp_wrap.buffer_size(rt, handle, 1 << 31, true).code);
    // A membership change binds an unbound handle to the any address first.
    const joined = try udp_wrap.set_membership(rt, handle, text(rt, "239.255.0.1"), text(rt, "127.0.0.1"), true);
    try testing.expect(joined <= 0);
    try testing.expect(udp_wrap.descriptor_of(rt, handle) >= 0);
    try testing.expectEqual(@as(i32, -22), try udp_wrap.set_membership(rt, handle, text(rt, "239.255.0.1"), text(rt, "x"), true));
    try testing.expectEqual(@as(i32, -22), try udp_wrap.set_membership(rt, handle, text(rt, "x"), undefined_value, true));
    try testing.expect(try udp_wrap.set_membership(rt, handle, text(rt, "239.255.0.9"), null_value, false) < 0);
    try testing.expectEqual(@as(i32, -22), try udp_wrap.set_source_membership(rt, handle, text(rt, "x"), text(rt, "232.1.1.1"), undefined_value, true));
    try testing.expectEqual(@as(i32, -22), try udp_wrap.set_source_membership(rt, handle, text(rt, "10.0.0.1"), text(rt, "x"), undefined_value, true));
    try testing.expectEqual(@as(i32, -22), try udp_wrap.set_source_membership(rt, handle, text(rt, "10.0.0.1"), text(rt, "232.1.1.1"), text(rt, "x"), true));
    try testing.expect(try udp_wrap.set_source_membership(rt, handle, text(rt, "10.0.0.1"), text(rt, "232.1.1.1"), null_value, false) < 0);
    try testing.expect(try udp_wrap.set_source_membership(rt, handle, text(rt, "::1"), text(rt, "ff3e::1"), null_value, true) < 0);
    try testing.expectEqual(@as(i32, 0), udp_wrap.set_option(rt, handle, .ttl, 64));
    try testing.expectEqual(@as(i32, 0), udp_wrap.set_option(rt, handle, .multicast_loop, 1));
    try testing.expectEqual(@as(i32, 0), try udp_wrap.set_multicast_interface(rt, handle, text(rt, "127.0.0.1")));
    try testing.expect(try udp_wrap.set_multicast_interface(rt, handle, text(rt, "::1")) < 0);
    const size = udp_wrap.buffer_size(rt, handle, 0, false);
    try testing.expectEqual(@as(i32, 0), size.code);
    try testing.expect(size.size > 0);
    try testing.expectEqual(@as(i32, 8192), udp_wrap.buffer_size(rt, handle, 8192, true).size);
    try udp_wrap.close(rt, handle);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
}
