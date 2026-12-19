//
// Tests the child process, DNS and socket functions of platform-macos.zig through a stand-in
// imports table, so each wrapper's handling of the C library's answers runs without macOS.
// The child side of a spawn, which runs after fork returns zero and ends the process, runs
// on Linux in a real forked copy of the test process, which reports through its exit code.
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
// Gives pipe and socket pair ends 20 and 21, 22 and 23, and so on, or fails when
// pair_fails is set.
//
var next_pair: i32 = 20;
var pair_fails = false;

fn make_pair(arguments: *const fakes.Arguments, pair_argument: u64) u64 {
    _ = arguments;
    if (pair_fails) {
        return fail_with(24);
    }
    const pair = fakes.many(i32, pair_argument);
    pair[0] = next_pair;
    pair[1] = next_pair + 1;
    next_pair += 2;
    return 0;
}

fn pipe(arguments: *const fakes.Arguments) u64 {
    return make_pair(arguments, arguments[0]);
}

fn socketpair(arguments: *const fakes.Arguments) u64 {
    return make_pair(arguments, arguments[3]);
}

//
// Answers fcntl: the status flags are 2, any setting succeeds, and it fails for descriptor 99 or when
// fcntl_fails is set.
//
var fcntl_fails = false;
var stage_fails = false;
var next_staged: u64 = 40;

fn fcntl(arguments: *const fakes.Arguments) u64 {
    const descriptor: i32 = @truncate(@as(i64, @bitCast(arguments[0])));
    if (fcntl_fails or descriptor == 99) {
        return fail_with(9);
    }
    if (arguments[1] == @as(u64, @intCast(macos.fcntl_get_status_flags))) {
        return 2;
    }
    if (arguments[1] == @as(u64, @intCast(macos.fcntl_duplicate_close_on_exec))) {
        if (stage_fails) {
            return fail_with(9);
        }
        next_staged += 1;
        return next_staged;
    }
    return 0;
}

//
// The four bytes the child's error pipe gives the parent: none for a started child, or an
// errno when child_error is set, or a read failure when report_fails is set.
//
var child_error: ?i32 = null;
var report_fails = false;
var report_given = false;

fn read(arguments: *const fakes.Arguments) u64 {
    if (report_fails) {
        return fail_with(5);
    }
    if (child_error) |code| {
        if (!report_given) {
            report_given = true;
            std.mem.writeInt(i32, fakes.many(u8, arguments[1])[0..4], code, .little);
            return 4;
        }
    }
    return 0;
}

fn child_table() [platform.macos_imports.len]u64 {
    const imports = system.macos_table();
    fakes.handlers[index.pipe] = pipe;
    fakes.handlers[index.socketpair] = socketpair;
    fakes.handlers[index.fcntl] = fcntl;
    fakes.handlers[index.read] = read;
    fakes.results[index.open] = 30;
    fakes.results[index.fork] = 4321;
    next_pair = 20;
    pair_fails = false;
    fcntl_fails = false;
    stage_fails = false;
    next_staged = 40;
    child_error = null;
    report_fails = false;
    report_given = false;
    return imports;
}

test "spawning sets up the streams, forks and reads the child's report" {
    var imports = child_table();
    const stdio = [_]platform.ChildStdio{
        .{ .kind = .pipe },
        .{ .kind = .pipe },
        .{ .kind = .ignore },
        .{ .kind = .pipe },
        .{ .kind = .inherit },
        .{ .kind = .descriptor, .descriptor = 7 },
    };
    const request = platform.ChildRequest{
        .file = "tool",
        .arguments = &.{ "tool", "x" },
        .environment = &.{"PATH=/bin"},
        .cwd = "/tmp",
        .stdio = &stdio,
    };
    var spawned: platform.ChildSpawned = undefined;
    try testing.expectEqual(@as(i32, 0), macos.child_spawn(&imports, &request, &spawned));
    try testing.expectEqual(@as(i64, 4321), spawned.pid);
    try testing.expectEqual(@as(i64, 21), spawned.descriptors[0]);
    try testing.expectEqual(@as(i64, 22), spawned.descriptors[1]);
    try testing.expectEqual(@as(i64, -1), spawned.descriptors[2]);
    try testing.expectEqual(@as(i64, 24), spawned.descriptors[3]);
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.socketpair]);

    child_error = 2;
    report_given = false;
    try testing.expectEqual(@as(i32, 2), macos.child_spawn(&imports, &request, &spawned));
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.waitpid]);
    child_error = null;
    report_fails = true;
    try testing.expectEqual(@as(i32, 5), macos.child_spawn(&imports, &request, &spawned));
    report_fails = false;

    var environment_entries = [_]?[*:0]const u8{ "PATH=/bin", "HOME=/Users/ada", null };
    var environment_pointer: u64 = @intFromPtr(&environment_entries);
    fakes.results[index._NSGetEnviron] = @intFromPtr(&environment_pointer);
    const inherited = platform.ChildRequest{ .file = "/bin/tool", .arguments = &.{}, .environment = null, .cwd = null, .stdio = &.{} };
    try testing.expectEqual(@as(i32, 0), macos.child_spawn(&imports, &inherited, &spawned));
    var empty_entries = [_]?[*:0]const u8{null};
    environment_pointer = @intFromPtr(&empty_entries);
    try testing.expectEqual(@as(i32, 0), macos.child_spawn(&imports, &inherited, &spawned));
}

test "spawning reports the failures of each step" {
    var imports = child_table();
    var spawned: platform.ChildSpawned = undefined;
    const invalid = platform.ChildRequest{ .file = "", .arguments = &.{}, .environment = null, .cwd = null, .stdio = &.{} };
    try testing.expectEqual(@as(i32, 22), macos.child_spawn(&imports, &invalid, &spawned));
    const piped_stdio = [_]platform.ChildStdio{.{ .kind = .pipe }};
    const piped = platform.ChildRequest{ .file = "/bin/tool", .arguments = &.{}, .environment = &.{}, .cwd = null, .stdio = &piped_stdio };
    pair_fails = true;
    try testing.expectEqual(@as(i32, 24), macos.child_spawn(&imports, &piped, &spawned));
    pair_fails = false;
    fcntl_fails = true;
    try testing.expectEqual(@as(i32, 9), macos.child_spawn(&imports, &piped, &spawned));
    fcntl_fails = false;
    const ignored_stdio = [_]platform.ChildStdio{ .{ .kind = .ignore }, .{ .kind = .ignore } };
    const ignored = platform.ChildRequest{ .file = "/bin/tool", .arguments = &.{}, .environment = &.{}, .cwd = null, .stdio = &ignored_stdio };
    fakes.results[index.open] = minus_one;
    system.errno_value = 23;
    try testing.expectEqual(@as(i32, 23), macos.child_spawn(&imports, &ignored, &spawned));
    fakes.results[index.open] = 30;
    const plain = platform.ChildRequest{ .file = "/bin/tool", .arguments = &.{}, .environment = &.{}, .cwd = null, .stdio = &.{} };
    fakes.results[index.fork] = minus_one;
    system.errno_value = 35;
    try testing.expectEqual(@as(i32, 35), macos.child_spawn(&imports, &plain, &spawned));
    fakes.results[index.fork] = 4321;
    system.mmap_fails = true;
    try testing.expectEqual(@as(i32, 12), macos.child_spawn(&imports, &plain, &spawned));
    system.mmap_fails = false;
    pair_fails = true;
    try testing.expectEqual(@as(i32, 24), macos.child_spawn(&imports, &plain, &spawned));
    pair_fails = false;
    fakes.handlers[index.read] = struct {
        fn short(arguments: *const fakes.Arguments) u64 {
            if (report_given) {
                return 0;
            }
            report_given = true;
            fakes.many(u8, arguments[1])[0] = 1;
            return 1;
        }
    }.short;
    report_given = false;
    try testing.expectEqual(@as(i32, 5), macos.child_spawn(&imports, &plain, &spawned));
}

//
// Answers waitpid with an exit status of 3, or no change, or a failure, or EINTR first.
//
var wait_answer: enum { exited, running, failed, interrupted } = .exited;

fn waitpid(arguments: *const fakes.Arguments) u64 {
    switch (wait_answer) {
        .exited => {
            fakes.pointer(i32, arguments[1]).* = 3 << 8;
            return arguments[0] & 0xFFFF_FFFF;
        },
        .running => return 0,
        .failed => return fail_with(10),
        .interrupted => return fail_with(4),
    }
}

test "waiting, reaping and nonblocking descriptors" {
    var imports = child_table();
    fakes.handlers[index.waitpid] = waitpid;
    var exit: platform.ChildExit = .{ .exited = false, .code = 0, .signal = 0 };
    wait_answer = .exited;
    try testing.expectEqual(@as(i32, 0), macos.child_wait(&imports, 50, true, &exit));
    try testing.expectEqual(@as(i32, 3), exit.code);
    wait_answer = .running;
    try testing.expectEqual(@as(i32, 1), macos.child_wait(&imports, 50, false, &exit));
    wait_answer = .failed;
    try testing.expectEqual(@as(i32, 10), macos.child_wait(&imports, 50, true, &exit));
    wait_answer = .interrupted;
    try testing.expectEqual(@as(i32, 4), macos.child_wait(&imports, 50, true, &exit));
    try testing.expectEqual(@as(i32, 10), macos.child_wait(&imports, 0, true, &exit));
    macos.__child_reap(&imports, 50);
    wait_answer = .failed;
    macos.__child_reap(&imports, 50);
    wait_answer = .exited;
    macos.__child_reap(&imports, 50);

    try testing.expectEqual(@as(i32, 0), macos.child_set_nonblocking(&imports, 20, true));
    try testing.expectEqual(@as(i32, 0), macos.child_set_nonblocking(&imports, 20, false));
    try testing.expectEqual(@as(i32, 9), macos.child_set_nonblocking(&imports, 99, true));
    try testing.expectEqual(@as(i32, 9), macos.child_set_nonblocking(&imports, -1, true));
    try testing.expectEqual(@as(i32, 9), macos.__child_set_close_on_exec(&imports, 99));
    macos.__child_close_unless_target(&imports, -1, 3, 5);
    macos.__child_close_unless_target(&imports, 1, 3, 5);
    macos.__child_close_unless_target(&imports, 5, 3, 5);
    macos.__child_close_unless_target(&imports, 9, 3, 5);
}

//
// The DNS exchange stand-ins: the clock advances a millisecond a call, sendto sends the whole
// query, poll and recvfrom answer as the scenario says.
//
var clock_ticks: i64 = 0;
var dns_scenario: enum { answer, short_send, send_fails, poll_times_out, poll_fails, bad_events, receive_fails, refused_then_answer, wrong_source_then_answer, socket_fails } = .answer;
var dns_receives: u32 = 0;

fn dns_clock(arguments: *const fakes.Arguments) u64 {
    clock_ticks += 1;
    const time = fakes.pointer(macos.Timespec, arguments[1]);
    time.seconds = 1000;
    time.nanoseconds = clock_ticks * 1_000_000;
    return 0;
}

fn dns_socket(_: *const fakes.Arguments) u64 {
    if (dns_scenario == .socket_fails) {
        return fail_with(1);
    }
    return 60;
}

fn dns_sendto(arguments: *const fakes.Arguments) u64 {
    if (dns_scenario == .send_fails) {
        return fail_with(51);
    }
    if (dns_scenario == .short_send) {
        return arguments[2] - 1;
    }
    return arguments[2];
}

fn dns_poll(arguments: *const fakes.Arguments) u64 {
    const record = fakes.pointer(macos.PollDescriptor, arguments[0]);
    switch (dns_scenario) {
        .poll_times_out => return 0,
        .poll_fails => return fail_with(22),
        .bad_events => {
            record.returned_events = 0x20;
            return 1;
        },
        else => {
            record.returned_events = macos.poll_input;
            return 1;
        },
    }
}

fn dns_recvfrom(arguments: *const fakes.Arguments) u64 {
    dns_receives += 1;
    if (dns_scenario == .receive_fails) {
        return fail_with(57);
    }
    if (dns_scenario == .refused_then_answer and dns_receives == 1) {
        return fail_with(macos.error_connection_refused);
    }
    const source = fakes.many(u8, arguments[4]);
    @memset(source[0..16], 0);
    source[0] = 16;
    source[1] = 2;
    source[2] = 0;
    source[3] = 53;
    @memcpy(source[4..8], &[_]u8{ 9, 9, 9, 9 });
    if (dns_scenario == .wrong_source_then_answer and dns_receives == 1) {
        source[7] = 8;
    }
    fakes.pointer(u32, arguments[5]).* = 16;
    @memcpy(fakes.many(u8, arguments[1])[0..3], "dns");
    return 3;
}

test "a DNS exchange sends a query and takes the answer from the server" {
    var imports = system.macos_table();
    fakes.handlers[index.clock_gettime] = dns_clock;
    fakes.handlers[index.socket] = dns_socket;
    fakes.handlers[index.sendto] = dns_sendto;
    fakes.handlers[index.poll] = dns_poll;
    fakes.handlers[index.recvfrom] = dns_recvfrom;
    var server = platform.DnsServerAddress{
        .family = .ipv4,
        .address = .{ 9, 9, 9, 9 } ++ .{0} ** 12,
        .scope_id = 0,
    };
    var response: [512]u8 = undefined;
    const outcomes = [_]struct { scenario: @TypeOf(dns_scenario), result: i64 }{
        .{ .scenario = .answer, .result = 3 },
        .{ .scenario = .short_send, .result = -40 },
        .{ .scenario = .send_fails, .result = -51 },
        .{ .scenario = .poll_times_out, .result = -1 },
        .{ .scenario = .poll_fails, .result = -22 },
        .{ .scenario = .bad_events, .result = -9 },
        .{ .scenario = .receive_fails, .result = -57 },
        .{ .scenario = .refused_then_answer, .result = 3 },
        .{ .scenario = .wrong_source_then_answer, .result = 3 },
        .{ .scenario = .socket_fails, .result = -13 },
    };
    for (outcomes) |outcome| {
        dns_scenario = outcome.scenario;
        dns_receives = 0;
        try testing.expectEqual(outcome.result, macos.dns_exchange(&imports, &server, 53, "query", &response, 1000));
    }
    server.family = .ipv6;
    try testing.expectEqual(@as(i32, 30), macos.__dns_family_value(&server));
}

//
// SOCKET stand-ins: accept and getsockname give 10.0.0.9 port 8080 with the length the test
// sets, and fail with errno when told.
//
var answered_length: u32 = 16;
var answered_family: u8 = 2;

fn write_address(arguments: *const fakes.Arguments) void {
    const buffer = fakes.many(u8, arguments[1]);
    @memset(buffer[0..28], 0);
    buffer[0] = 16;
    buffer[1] = answered_family;
    buffer[2] = 0x1f;
    buffer[3] = 0x90;
    @memcpy(buffer[4..8], &[_]u8{ 10, 0, 0, 9 });
    fakes.pointer(u32, arguments[2]).* = answered_length;
}

var interrupted_accepts: u32 = 0;

fn accept(arguments: *const fakes.Arguments) u64 {
    if (interrupted_accepts > 0) {
        interrupted_accepts -= 1;
        return fail_with(4);
    }
    write_address(arguments);
    return 70;
}

fn socket_name(arguments: *const fakes.Arguments) u64 {
    write_address(arguments);
    return 0;
}

fn sockets_table() [platform.macos_imports.len]u64 {
    const imports = system.macos_table();
    fakes.handlers[index.fcntl] = fcntl;
    fakes.handlers[index.accept] = accept;
    fakes.handlers[index.getsockname] = socket_name;
    fakes.handlers[index.getpeername] = socket_name;
    fakes.results[index.socket] = 65;
    fcntl_fails = false;
    answered_length = 16;
    answered_family = 2;
    interrupted_accepts = 0;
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

test "opening, binding, accepting and connecting sockets" {
    var imports = sockets_table();
    try testing.expectEqual(@as(i64, 65), macos.socket_open(&imports, 4));
    try testing.expectEqual(@as(i64, 65), macos.socket_open(&imports, 6));
    try testing.expectEqual(@as(i64, 65), macos.socket_open(&imports, 0));
    try testing.expectEqual(@as(i64, -47), macos.socket_open(&imports, 3));
    fcntl_fails = true;
    try testing.expectEqual(@as(i64, -9), macos.socket_open(&imports, 4));
    fcntl_fails = false;
    fakes.results[index.socket] = minus_one;
    system.errno_value = 24;
    try testing.expectEqual(@as(i64, -24), macos.socket_open(&imports, 4));
    fakes.results[index.socket] = 65;

    var endpoint = ipv4(80);
    try testing.expectEqual(@as(i32, 0), macos.socket_bind(&imports, 65, &endpoint, true, false));
    var six = endpoint;
    six.family = 6;
    try testing.expectEqual(@as(i32, 0), macos.socket_bind(&imports, 65, &six, false, true));
    var unix_path = std.mem.zeroes(platform.SocketEndpoint);
    @memcpy(unix_path.path[0..9], "/tmp/sock");
    unix_path.path_length = 9;
    try testing.expectEqual(@as(i32, 0), macos.socket_bind(&imports, 65, &unix_path, false, false));
    var long_path = unix_path;
    @memset(long_path.path[0..108], 'a');
    long_path.path_length = 108;
    try testing.expectEqual(@as(i32, -63), macos.socket_bind(&imports, 65, &long_path, false, false));
    try testing.expectEqual(@as(i32, -9), macos.socket_bind(&imports, -1, &endpoint, false, false));
    fakes.results[index.setsockopt] = minus_one;
    system.errno_value = 22;
    try testing.expectEqual(@as(i32, -22), macos.socket_bind(&imports, 65, &endpoint, true, false));
    try testing.expectEqual(@as(i32, -22), macos.socket_bind(&imports, 65, &six, false, true));
    fakes.results[index.setsockopt] = 0;
    try testing.expectEqual(@as(i32, 0), macos.socket_listen(&imports, 65, 5));
    try testing.expectEqual(@as(i32, -9), macos.socket_listen(&imports, -1, 5));

    var accepted: platform.SocketEndpoint = undefined;
    interrupted_accepts = 1;
    try testing.expectEqual(@as(i64, 70), macos.socket_accept(&imports, 65, &accepted));
    try testing.expectEqual(@as(u32, 8080), accepted.port);
    interrupted_accepts = 5000;
    try testing.expectEqual(@as(i64, -4), macos.socket_accept(&imports, 65, &accepted));
    interrupted_accepts = 0;
    answered_length = 500;
    try testing.expectEqual(@as(i64, -63), macos.socket_accept(&imports, 65, &accepted));
    answered_length = 8;
    try testing.expectEqual(@as(i64, -22), macos.socket_accept(&imports, 65, &accepted));
    answered_length = 16;
    fcntl_fails = true;
    try testing.expectEqual(@as(i64, -9), macos.socket_accept(&imports, 65, &accepted));
    fcntl_fails = false;
    try testing.expectEqual(@as(i64, -9), macos.socket_accept(&imports, -1, &accepted));
    fakes.handlers[index.accept] = null;
    fakes.results[index.accept] = minus_one;
    system.errno_value = 35;
    try testing.expectEqual(@as(i64, -35), macos.socket_accept(&imports, 65, &accepted));

    try testing.expectEqual(@as(i32, 0), macos.socket_connect(&imports, 65, &endpoint));
    var bad = endpoint;
    bad.family = 9;
    try testing.expectEqual(@as(i32, -22), macos.socket_connect(&imports, 65, &bad));
    try testing.expectEqual(@as(i32, -9), macos.socket_connect(&imports, -1, &endpoint));
    fakes.handlers[index.getsockopt] = struct {
        fn option(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(i32, arguments[3]).* = 61;
            return 0;
        }
    }.option;
    try testing.expectEqual(@as(i32, -61), macos.socket_connect_error(&imports, 65));
    fakes.handlers[index.getsockopt] = null;
    fakes.results[index.getsockopt] = minus_one;
    system.errno_value = 9;
    try testing.expectEqual(@as(i32, -9), macos.socket_connect_error(&imports, 65));
    try testing.expectEqual(@as(i32, -9), macos.socket_connect_error(&imports, -1));
}

var transfer_interruptions: u32 = 0;

fn socket_transfer(arguments: *const fakes.Arguments) u64 {
    if (transfer_interruptions > 0) {
        transfer_interruptions -= 1;
        return fail_with(4);
    }
    return @min(arguments[2], 3);
}

test "socket transfers, options, endpoints and shutdown" {
    var imports = sockets_table();
    fakes.handlers[index.recv] = socket_transfer;
    fakes.handlers[index.send] = socket_transfer;
    var buffer: [8]u8 = undefined;
    transfer_interruptions = 1;
    try testing.expectEqual(@as(i64, 3), macos.socket_read(&imports, 65, &buffer));
    try testing.expectEqual(@as(i64, 3), macos.socket_write(&imports, 65, "abcd"));
    transfer_interruptions = 5000;
    try testing.expectEqual(@as(i64, -4), macos.socket_read(&imports, 65, &buffer));
    transfer_interruptions = 0;
    try testing.expectEqual(@as(i64, -9), macos.socket_read(&imports, -1, &buffer));
    fakes.handlers[index.recv] = null;
    fakes.results[index.recv] = minus_one;
    system.errno_value = 54;
    try testing.expectEqual(@as(i64, -54), macos.socket_read(&imports, 65, &buffer));

    try testing.expectEqual(@as(i32, 0), macos.socket_shutdown(&imports, 65, true, false));
    try testing.expectEqual(@as(i32, 0), macos.socket_shutdown(&imports, 65, false, true));
    try testing.expectEqual(@as(i32, 0), macos.socket_shutdown(&imports, 65, true, true));
    try testing.expectEqual(@as(i32, -22), macos.socket_shutdown(&imports, 65, false, false));
    try testing.expectEqual(@as(i32, -9), macos.socket_shutdown(&imports, -1, true, true));
    try testing.expectEqual(@as(i32, 0), macos.socket_close(&imports, 65));
    try testing.expectEqual(@as(i32, -9), macos.socket_close(&imports, -1));

    var endpoint: platform.SocketEndpoint = undefined;
    try testing.expectEqual(@as(i32, 0), macos.socket_local_endpoint(&imports, 65, &endpoint));
    try testing.expectEqual(@as(i32, 0), macos.socket_remote_endpoint(&imports, 65, &endpoint));
    try testing.expectEqual(@as(i32, -9), macos.socket_local_endpoint(&imports, -1, &endpoint));
    answered_length = 1000;
    try testing.expectEqual(@as(i32, -63), macos.socket_local_endpoint(&imports, 65, &endpoint));
    answered_length = 16;
    answered_family = 99;
    try testing.expectEqual(@as(i32, -47), macos.socket_local_endpoint(&imports, 65, &endpoint));
    answered_family = 2;

    try testing.expectEqual(@as(i32, 0), macos.socket_set_no_delay(&imports, 65, true));
    try testing.expectEqual(@as(i32, 0), macos.socket_set_no_delay(&imports, 65, false));
    try testing.expectEqual(@as(i32, -9), macos.socket_set_no_delay(&imports, -1, true));
    try testing.expectEqual(@as(i32, 0), macos.socket_set_keep_alive(&imports, 65, true, 0));
    try testing.expectEqual(@as(i32, 0), macos.socket_set_keep_alive(&imports, 65, true, std.math.maxInt(u32)));
    try testing.expectEqual(@as(i32, 0), macos.socket_set_keep_alive(&imports, 65, false, 5));
    try testing.expectEqual(@as(i32, -9), macos.socket_set_keep_alive(&imports, -1, true, 5));
    fakes.results[index.setsockopt] = minus_one;
    system.errno_value = 22;
    try testing.expectEqual(@as(i32, -22), macos.socket_set_keep_alive(&imports, 65, true, 5));
    fakes.results[index.setsockopt] = 0;

    try testing.expectEqual(@as(i32, 0), macos.socket_set_type_of_service(&imports, 65, 8));
    try testing.expectEqual(@as(i32, -22), macos.socket_set_type_of_service(&imports, 65, 300));
    try testing.expectEqual(@as(i32, -9), macos.socket_set_type_of_service(&imports, -1, 8));
    fakes.handlers[index.getsockopt] = struct {
        fn option(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(i32, arguments[3]).* = -4;
            return 0;
        }
    }.option;
    try testing.expectEqual(@as(i32, 0), macos.socket_type_of_service(&imports, 65));
    fakes.handlers[index.getsockopt] = null;
    fakes.results[index.getsockopt] = minus_one;
    system.errno_value = 42;
    try testing.expectEqual(@as(i32, -42), macos.socket_type_of_service(&imports, 65));
    try testing.expectEqual(@as(i32, -9), macos.socket_type_of_service(&imports, -1));
    answered_family = 30;
    answered_length = 28;
    fakes.results[index.getsockopt] = 0;
    try testing.expectEqual(@as(i32, 0), macos.socket_type_of_service(&imports, 65));
    try testing.expectEqual(@as(i32, 0), macos.socket_set_type_of_service(&imports, 65, 8));
    answered_family = 1;
    answered_length = 2;
    try testing.expectEqual(@as(i32, -102), macos.socket_type_of_service(&imports, 65));
    try testing.expectEqual(@as(i32, -102), macos.socket_set_type_of_service(&imports, 65, 8));
    fakes.handlers[index.getsockname] = null;
    fakes.results[index.getsockname] = minus_one;
    system.errno_value = 9;
    try testing.expectEqual(@as(i32, -9), macos.socket_type_of_service(&imports, 65));
    try testing.expectEqual(@as(i32, -9), macos.socket_set_type_of_service(&imports, 65, 8));
}

fn poll(arguments: *const fakes.Arguments) u64 {
    const records = fakes.many(macos.PollDescriptor, arguments[0]);
    if (arguments[1] > 0) {
        records[0].returned_events = macos.poll_input;
        return 1;
    }
    return 0;
}

test "polling sockets" {
    var imports = sockets_table();
    fakes.handlers[index.poll] = poll;
    var polls = [_]platform.SocketPoll{
        .{ .handle = 65, .wanted = platform.socket_poll_read, .ready = 0 },
        .{ .handle = -1, .wanted = platform.socket_poll_read, .ready = 0 },
    };
    try testing.expectEqual(@as(i32, 0), macos.socket_poll(&imports, &polls, 10));
    try testing.expectEqual(platform.socket_poll_read, polls[0].ready);
    try testing.expectEqual(platform.socket_poll_error, polls[1].ready);
    try testing.expectEqual(@as(i32, -22), macos.socket_poll(&imports, &polls, -5));
    polls[0].wanted = 99;
    try testing.expectEqual(@as(i32, -22), macos.socket_poll(&imports, &polls, 0));
    polls[0].wanted = platform.socket_poll_read;
    try testing.expectEqual(@as(i32, 0), macos.socket_poll(&imports, polls[0..0], 0));
    const many = try testing.allocator.alloc(platform.SocketPoll, 300);
    defer testing.allocator.free(many);
    for (many) |*entry| {
        entry.* = .{ .handle = 65, .wanted = platform.socket_poll_read, .ready = 0 };
    }
    try testing.expectEqual(@as(i32, 0), macos.socket_poll(&imports, many, 0));
    system.mmap_fails = true;
    try testing.expectEqual(@as(i32, -12), macos.socket_poll(&imports, many, 0));
    system.mmap_fails = false;
    fakes.handlers[index.poll] = null;
    fakes.results[index.poll] = minus_one;
    system.errno_value = 4;
    try testing.expectEqual(@as(i32, -4), macos.socket_poll(&imports, &polls, 0));
}

//
// The address list getaddrinfo answers with: an IPv6 address, an IPv4 address twice, an
// address of another family and an entry with no address.
//
var addresses: [5]macos.Addrinfo = undefined;
var address_bytes: [5][28]u8 = undefined;

fn getaddrinfo(arguments: *const fakes.Arguments) u64 {
    for (&addresses, &address_bytes, 0..) |*entry, *bytes, position| {
        entry.* = std.mem.zeroes(macos.Addrinfo);
        @memset(bytes, 0);
        entry.address = bytes;
        entry.address_length = 16;
        if (position + 1 < addresses.len) {
            entry.next = &addresses[position + 1];
        }
    }
    address_bytes[0][1] = 30;
    address_bytes[0][23] = 1;
    addresses[0].address_length = 28;
    address_bytes[1][1] = 2;
    @memcpy(address_bytes[1][4..8], &[_]u8{ 93, 184, 216, 34 });
    address_bytes[2] = address_bytes[1];
    address_bytes[3][1] = 17;
    addresses[4].address = null;
    fakes.pointer(?*macos.Addrinfo, arguments[3]).* = &addresses[0];
    return 0;
}

test "resolving names and numeric hosts" {
    var imports = sockets_table();
    fakes.handlers[index.getaddrinfo] = getaddrinfo;
    var out: [4]platform.SocketEndpoint = undefined;
    var count: u32 = 0;
    try testing.expectEqual(@as(i32, 0), macos.socket_resolve(&imports, "example.com", 443, 0, &out, &count));
    try testing.expectEqual(@as(u32, 2), count);
    try testing.expectEqual(@as(i32, 0), macos.socket_resolve(&imports, "example.com", 443, 4, &out, &count));
    try testing.expectEqual(@as(u32, 1), count);
    try testing.expectEqual(@as(i32, 0), macos.socket_resolve(&imports, "example.com", 443, 6, &out, &count));
    try testing.expectEqual(@as(i32, -2), macos.socket_resolve(&imports, "", 443, 0, &out, &count));
    try testing.expectEqual(@as(i32, -22), macos.socket_resolve(&imports, "a\x00", 443, 0, &out, &count));
    try testing.expectEqual(@as(i32, -2), macos.socket_resolve(&imports, "h" ** 2000, 443, 0, &out, &count));
    try testing.expectEqual(@as(i32, 0), macos.socket_resolve(&imports, "10.1.2.3", 80, 0, &out, &count));
    try testing.expectEqual(@as(i32, -2), macos.socket_resolve(&imports, "10.1.2.3", 80, 6, &out, &count));
    fakes.results[index.if_nametoindex] = 4;
    try testing.expectEqual(@as(i32, 0), macos.socket_resolve(&imports, "fe80::1%en0", 80, 0, &out, &count));
    try testing.expectEqual(@as(u32, 4), out[0].scope_id);
    fakes.results[index.if_nametoindex] = 0;
    try testing.expectEqual(@as(i32, -2), macos.socket_resolve(&imports, "fe80::1%en0", 80, 0, &out, &count));
    try testing.expectEqual(@as(i32, -2), macos.socket_resolve(&imports, "fe80::1%" ++ "x" ** 300, 80, 0, &out, &count));
    fakes.handlers[index.getaddrinfo] = null;
    fakes.results[index.getaddrinfo] = 8;
    try testing.expectEqual(@as(i32, -2), macos.socket_resolve(&imports, "nowhere.test", 80, 0, &out, &count));
    fakes.results[index.getaddrinfo] = 0;
    try testing.expectEqual(@as(i32, -5), macos.socket_resolve(&imports, "nowhere.test", 80, 0, &out, &count));
    const pairs = [_][2]i32{
        .{ 1, -5 }, .{ 7, -5 }, .{ 2, -3 },  .{ 5, -6 },  .{ 6, -10 }, .{ 14, -10 },
        .{ 8, -2 }, .{ 9, -8 }, .{ 10, -7 }, .{ 11, -11 }, .{ 99, -4 },
    };
    for (pairs) |pair| {
        try testing.expectEqual(pair[1], macos.__socket_resolve_error(pair[0]));
    }
}

//
// What the child side meets in a forked copy: which step fails, and how execve and the
// error pipe's write answer. The stand-in _exit ends the copy with the errno the child
// wrote to its error pipe, or 200 when it wrote none.
//
const ChildScenario = struct {
    chdir_fails: bool = false,
    setgid_fails: bool = false,
    setuid_fails: bool = false,
    stage_fails: bool = false,
    dup2_fails: bool = false,
    exec_errnos: []const i32 = &.{2},
    shell_errno: i32 = 7,
    write_mode: enum { whole, interrupted_then_short, fails } = .whole,
};

var child_scenario: ChildScenario = .{};
var exec_calls: usize = 0;
var reported: [4]u8 = .{ 0, 0, 0, 0 };
var reported_length: usize = 0;
var write_calls: usize = 0;

fn child_execve(arguments: *const fakes.Arguments) u64 {
    _ = arguments;
    const errnos = child_scenario.exec_errnos;
    if (exec_calls < errnos.len) {
        const code = errnos[exec_calls];
        exec_calls += 1;
        return fail_with(code);
    }
    exec_calls += 1;
    return fail_with(child_scenario.shell_errno);
}

fn child_write(arguments: *const fakes.Arguments) u64 {
    write_calls += 1;
    const bytes = fakes.many(u8, arguments[1]);
    var length: usize = @intCast(arguments[2]);
    switch (child_scenario.write_mode) {
        .whole => {},
        .interrupted_then_short => {
            if (write_calls == 1) {
                return fail_with(4);
            }
            if (write_calls == 2) {
                length = 1;
            }
        },
        .fails => return fail_with(5),
    }
    for (bytes[0..length]) |byte| {
        reported[reported_length] = byte;
        reported_length += 1;
    }
    return length;
}

fn child_exit(arguments: *const fakes.Arguments) u64 {
    _ = arguments;
    var code: i32 = 200;
    if (reported_length == 4) {
        code = std.mem.readInt(i32, &reported, .little);
    }
    std.os.linux.exit_group(code);
}

fn fail_when(condition: bool, code: i32) u64 {
    if (condition) {
        return fail_with(code);
    }
    return 0;
}

//
// Forks the test process; the copy runs child_spawn with fork answering zero, so the
// child side runs, and the parent returns the copy's exit code.
//
fn run_child_side(scenario: ChildScenario, request: *const platform.ChildRequest) !u32 {
    const linux = std.os.linux;
    const pid_word = linux.fork();
    if (linux.errno(pid_word) != .SUCCESS) {
        return error.SkipZigTest;
    }
    const pid: i32 = @intCast(pid_word);
    if (pid == 0) {
        var imports = child_table();
        child_scenario = scenario;
        stage_fails = scenario.stage_fails;
        fakes.results[index.fork] = 0;
        fakes.handlers[index.execve] = child_execve;
        fakes.handlers[index.write] = child_write;
        fakes.handlers[index._exit] = child_exit;
        fakes.handlers[index.chdir] = struct {
            fn answer(arguments: *const fakes.Arguments) u64 {
                _ = arguments;
                return fail_when(child_scenario.chdir_fails, 20);
            }
        }.answer;
        fakes.handlers[index.setgid] = struct {
            fn answer(arguments: *const fakes.Arguments) u64 {
                _ = arguments;
                return fail_when(child_scenario.setgid_fails, 1);
            }
        }.answer;
        fakes.handlers[index.setuid] = struct {
            fn answer(arguments: *const fakes.Arguments) u64 {
                _ = arguments;
                return fail_when(child_scenario.setuid_fails, 3);
            }
        }.answer;
        fakes.handlers[index.dup2] = struct {
            fn answer(arguments: *const fakes.Arguments) u64 {
                _ = arguments;
                return fail_when(child_scenario.dup2_fails, 24);
            }
        }.answer;
        var spawned: platform.ChildSpawned = undefined;
        _ = macos.child_spawn(&imports, request, &spawned);
        linux.exit_group(250);
    }
    var status: u32 = 0;
    while (true) {
        const waited = linux.waitpid(pid, &status, 0);
        if (linux.errno(waited) != .INTR) {
            break;
        }
    }
    try testing.expect(linux.W.IFEXITED(status));
    return linux.W.EXITSTATUS(status);
}

test "the child side reports each failure through the error pipe" {
    if (@import("builtin").os.tag != .linux) {
        return error.SkipZigTest;
    }
    const stdio = [_]platform.ChildStdio{ .{ .kind = .pipe }, .{ .kind = .ignore }, .{ .kind = .descriptor, .descriptor = 7 } };
    const full = platform.ChildRequest{
        .file = "tool",
        .arguments = &.{"tool"},
        .environment = &.{"PATH=/a:/b:/c"},
        .cwd = "/tmp",
        .stdio = &stdio,
        .detached = true,
        .uid = 501,
        .gid = 20,
    };
    try testing.expectEqual(@as(u32, 2), try run_child_side(.{ .exec_errnos = &.{ 2, 2, 2 } }, &full));
    try testing.expectEqual(@as(u32, 13), try run_child_side(.{ .exec_errnos = &.{ 13, 20, 2 } }, &full));
    try testing.expectEqual(@as(u32, 62), try run_child_side(.{ .exec_errnos = &.{ 13, 63, 62 } }, &full));
    try testing.expectEqual(@as(u32, 14), try run_child_side(.{ .exec_errnos = &.{ 2, 14 } }, &full));
    try testing.expectEqual(@as(u32, 7), try run_child_side(.{ .exec_errnos = &.{8}, .shell_errno = 7 }, &full));
    try testing.expectEqual(@as(u32, 20), try run_child_side(.{ .chdir_fails = true }, &full));
    try testing.expectEqual(@as(u32, 1), try run_child_side(.{ .setgid_fails = true }, &full));
    try testing.expectEqual(@as(u32, 3), try run_child_side(.{ .setuid_fails = true }, &full));
    try testing.expectEqual(@as(u32, 9), try run_child_side(.{ .stage_fails = true }, &full));
    try testing.expectEqual(@as(u32, 24), try run_child_side(.{ .dup2_fails = true }, &full));
    try testing.expectEqual(@as(u32, 2), try run_child_side(.{ .exec_errnos = &.{ 2, 2, 2 }, .write_mode = .interrupted_then_short }, &full));
    try testing.expectEqual(@as(u32, 200), try run_child_side(.{ .write_mode = .fails }, &full));
    const plain = platform.ChildRequest{ .file = "/bin/tool", .arguments = &.{}, .environment = &.{}, .cwd = null, .stdio = &.{} };
    try testing.expectEqual(@as(u32, 2), try run_child_side(.{}, &plain));
}
