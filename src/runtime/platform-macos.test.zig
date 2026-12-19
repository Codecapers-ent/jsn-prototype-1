//
// Tests platform-macos.zig.
//

const std = @import("std");
const platform_macos = @import("platform-macos.zig");
const platform = @import("platform.zig");

const testing = std.testing;

//
// Checks copy_c_string and store_c_string copy a zero-terminated string without its zero
// byte, and refuse or cut short one that does not fit.
//
test "C string copying drops the zero byte" {
    var buffer: [16]u8 = undefined;
    try testing.expectEqualStrings(
        "arm64",
        platform_macos.copy_c_string("arm64", &buffer).?,
    );
    try testing.expect(platform_macos.copy_c_string(null, &buffer) == null);
    var small: [3]u8 = undefined;
    try testing.expect(platform_macos.copy_c_string("arm64", &small) == null);
    var destination: [4]u8 = .{ 'x', 'x', 'x', 'x' };
    try testing.expectEqual(@as(u32, 4), platform_macos.store_c_string(&destination, "en0x"));
    try testing.expectEqualSlices(u8, "en0x", &destination);
    try testing.expectEqual(@as(u32, 0), platform_macos.store_c_string(&destination, null));
    try testing.expectEqualSlices(u8, "\x00\x00\x00\x00", &destination);
}

//
// Checks __c_string_in copies text with a zero byte after it and refuses text that does
// not fit with the zero byte or holds a zero byte, and __non_negative clamps a negative
// count to zero.
//
test "C string input and non-negative counts" {
    var buffer: [8]u8 = undefined;
    const text = platform_macos.__c_string_in("arm64", &buffer).?;
    try testing.expectEqualStrings("arm64", std.mem.span(text));
    try testing.expect(platform_macos.__c_string_in("01234567", &buffer) == null);
    try testing.expect(platform_macos.__c_string_in("a\x00b", &buffer) == null);
    try testing.expectEqual(@as(u64, 0), platform_macos.__non_negative(-1));
    try testing.expectEqual(@as(u64, 7), platform_macos.__non_negative(7));
}


//
// Checks the open flag translation: reading, writing and both together, every other
// bit in its macOS value with O_CLOEXEC always set, and a refusal for no access, an
// unknown bit and exclusive without create.
//
test "__file_open_flags translates the file_open bits" {
    const reading = platform_macos.__file_open_flags(platform.file_open_read).?;
    try testing.expectEqual(platform_macos.open_close_on_exec, reading);
    const writing = platform_macos.__file_open_flags(platform.file_open_write).?;
    try testing.expectEqual(
        platform_macos.open_close_on_exec | platform_macos.open_write_only,
        writing,
    );
    const every = platform_macos.__file_open_flags(platform.file_open_flags_all).?;
    const wanted = platform_macos.open_close_on_exec | platform_macos.open_read_write |
        platform_macos.open_append | platform_macos.open_create |
        platform_macos.open_truncate | platform_macos.open_exclusive |
        platform_macos.open_sync | platform_macos.open_data_sync |
        platform_macos.open_directory | platform_macos.open_nofollow;
    try testing.expectEqual(wanted, every);
    try testing.expect(platform_macos.__file_open_flags(0) == null);
    try testing.expect(platform_macos.__file_open_flags(1024) == null);
    try testing.expect(
        platform_macos.__file_open_flags(
            platform.file_open_write | platform.file_open_exclusive,
        ) == null,
    );
}

//
// Checks a struct stat converts into a FileStat with its birth time, the owner id
// conversion at -1 and past the uid range, and the path checks that refuse an empty
// path, a zero byte and a path past the buffer length with their errno values.
//
test "stat conversion, owner ids and path checks" {
    var raw = std.mem.zeroes(platform_macos.FileStatus);
    raw.dev = 16777220;
    raw.mode = 0o100640;
    raw.nlink = 2;
    raw.ino = 12345;
    raw.uid = 501;
    raw.gid = 20;
    raw.birthtime.seconds = 30;
    raw.birthtime.nanoseconds = 40;
    raw.mtime.seconds = 70;
    raw.mtime.nanoseconds = 80;
    raw.size = 678;
    raw.blocks = 16;
    raw.blksize = 4096;
    var status: platform.FileStat = undefined;
    platform_macos.__file_stat_from_status(&raw, &status);
    try testing.expectEqual(@as(u64, 16777220), status.dev);
    try testing.expectEqual(@as(u32, 0o100640), status.mode);
    try testing.expectEqual(@as(i64, 30_000_000_040), status.birthtime_ns);
    try testing.expect(status.has_birthtime);
    try testing.expectEqual(@as(i64, 70_000_000_080), status.mtime_ns);

    try testing.expectEqual(
        @as(?u32, std.math.maxInt(u32)),
        platform_macos.__file_owner_id(-1),
    );
    try testing.expectEqual(@as(?u32, 501), platform_macos.__file_owner_id(501));
    try testing.expect(platform_macos.__file_owner_id(-2) == null);
    try testing.expect(platform_macos.__file_owner_id(1 << 32) == null);

    var buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const text = platform_macos.__file_path("file.txt", &buffer, &path_error).?;
    try testing.expectEqualStrings("file.txt", std.mem.span(text));
    try testing.expectEqual(@as(i32, 0), path_error);
    try testing.expect(platform_macos.__file_path("", &buffer, &path_error) == null);
    try testing.expectEqual(@as(i32, 2), path_error);
    try testing.expect(platform_macos.__file_path("a\x00b", &buffer, &path_error) == null);
    try testing.expectEqual(@as(i32, 2), path_error);
    var long_path: [9000]u8 = undefined;
    @memset(&long_path, 'a');
    try testing.expect(platform_macos.__file_path(&long_path, &buffer, &path_error) == null);
    try testing.expectEqual(@as(i32, 63), path_error);
}

//
// The errno the fake libSystem functions below report, and the values they were called
// with, so the test can check the calls the file functions make through the imports
// table.
//
var fake_errno: i32 = 0;
var fake_open_flags: i32 = 0;
var fake_closed_descriptor: i32 = -1;

//
// A fake open that records its flags and returns descriptor 42.
//
fn fake_open(path: [*:0]const u8, flags: i32, ...) callconv(.c) i32 {
    _ = path;
    fake_open_flags = flags;
    return 42;
}

//
// A fake close that records its descriptor and succeeds.
//
fn fake_close(descriptor: i32) callconv(.c) i32 {
    fake_closed_descriptor = descriptor;
    return 0;
}

//
// A fake __error that returns the address of the test's errno.
//
fn fake_error() callconv(.c) *i32 {
    return &fake_errno;
}

//
// A fake stat that fills a regular file status of size 678.
//
fn fake_stat(path: [*:0]const u8, raw: *platform_macos.FileStatus) callconv(.c) i32 {
    _ = path;
    raw.* = std.mem.zeroes(platform_macos.FileStatus);
    raw.mode = 0o100644;
    raw.ino = 99;
    raw.size = 678;
    raw.blksize = 4096;
    return 0;
}

//
// Checks the file functions call through the imports table: opening a directory
// reserves its reading state and closing it gives the state back, and stating a path
// converts the status the table's stat filled.
//
test "file functions call through the imports table" {
    var imports = std.mem.zeroes([platform.macos_imports.len]u64);
    imports[platform.macos_index.open] = @intFromPtr(&fake_open);
    imports[platform.macos_index.close] = @intFromPtr(&fake_close);
    imports[platform.macos_index.__error] = @intFromPtr(&fake_error);
    imports[platform_macos.stat_index] = @intFromPtr(&fake_stat);
    var fd: i64 = -1;
    const flags = platform.file_open_read | platform.file_open_directory;
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.file_open(&imports, "directory", flags, 0o666, &fd),
    );
    try testing.expectEqual(@as(i64, 42), fd);
    try testing.expect(fake_open_flags & platform_macos.open_directory != 0);
    try testing.expect(fake_open_flags & platform_macos.open_close_on_exec != 0);
    try testing.expectEqual(@as(i32, 0), platform_macos.file_close(&imports, fd));
    try testing.expectEqual(@as(i32, 42), fake_closed_descriptor);

    var status: platform.FileStat = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.file_stat_path(&imports, "file.txt", true, &status),
    );
    try testing.expectEqual(@as(i64, 678), status.size);
    try testing.expectEqual(@as(u64, 99), status.ino);
    try testing.expectEqual(@as(i32, 9), platform_macos.file_close(&imports, -1));
}

//
// Checks the six file functions whose name differs by processor read the unsuffixed
// entries on aarch64 and the $INODE64 entries on x86_64, and that the two entries name
// the same function apart from the suffix.
//
test "the stat and directory indexes follow the processor" {
    const builtin = @import("builtin");
    const index = platform.macos_index;
    const pairs = [_][2]u32{
        .{ platform_macos.stat_index, index.stat_inode64 },
        .{ platform_macos.lstat_index, index.lstat_inode64 },
        .{ platform_macos.fstat_index, index.fstat_inode64 },
        .{ platform_macos.fdopendir_index, index.fdopendir_inode64 },
        .{ platform_macos.readdir_index, index.readdir_inode64 },
        .{ platform_macos.statfs_index, index.statfs_inode64 },
    };
    const unsuffixed = [_]u32{
        index.stat_aarch64,
        index.lstat_aarch64,
        index.fstat_aarch64,
        index.fdopendir_aarch64,
        index.readdir_aarch64,
        index.statfs_aarch64,
    };
    for (pairs, unsuffixed) |pair, other| {
        if (builtin.cpu.arch == .aarch64) {
            try testing.expectEqual(other, pair[0]);
        } else {
            try testing.expectEqual(pair[1], pair[0]);
        }
        const long = platform.macos_imports[pair[1]].name;
        const short = platform.macos_imports[other].name;
        try testing.expect(std.mem.endsWith(u8, long, "$INODE64"));
        try testing.expectEqualStrings(long[0 .. long.len - "$INODE64".len], short);
    }
}

//
// Checks apply_terminal_mode clears the flags node's tty modes clear with
// Darwin's values, mode 2 clearing output post-processing where mode 3
// keeps it.
//
test "terminal mode changes a Darwin termios" {
    //
    // A termios holding every flag bit gives the cleared input, local and
    // control words, with VMIN one and VTIME zero.
    //
    var settings: [72]u8 = std.mem.zeroes([72]u8);
    for (0..4) |index| {
        platform_macos.set_termios_word(&settings, @intCast(index * 8), 0xffffffffffffffff);
    }
    platform_macos.apply_terminal_mode(&settings, 3);
    try testing.expectEqual(
        @as(u64, 0xfffffffffffffc14),
        platform_macos.termios_word(&settings, 0),
    );
    try testing.expectEqual(
        @as(u64, 0xffffffffffffffff),
        platform_macos.termios_word(&settings, 8),
    );
    try testing.expectEqual(
        @as(u64, 0xffffffffffffefff),
        platform_macos.termios_word(&settings, 16),
    );
    try testing.expectEqual(
        @as(u64, 0xfffffffffffffa67),
        platform_macos.termios_word(&settings, 24),
    );
    try testing.expectEqual(@as(u8, 0), settings[32 + 17]);
    try testing.expectEqual(@as(u8, 1), settings[32 + 16]);
    platform_macos.apply_terminal_mode(&settings, 2);
    try testing.expectEqual(
        @as(u64, 0xfffffffffffffffe),
        platform_macos.termios_word(&settings, 8),
    );
}

//
// The values the fake socket functions below were called with and the counts and flags
// that steer them, so the test can check the calls dns_exchange makes through the
// imports table.
//
var fake_dns_family: i32 = 0;
var fake_dns_sent_address: [28]u8 = std.mem.zeroes([28]u8);
var fake_dns_sent_length: u32 = 0;
var fake_dns_poll_timeout: i32 = 0;
var fake_dns_poll_ready: bool = true;
var fake_dns_receive_count: u32 = 0;
var fake_dns_socket_fails: bool = false;
var fake_dns_clock_nanoseconds: u64 = 0;

//
// A fake clock_gettime that fills the test's monotonic count and moves it on by 100
// milliseconds a call, so a wait in dns_exchange runs down without real time passing.
//
fn fake_dns_clock(clock: u64, time: *platform_macos.Timespec) callconv(.c) i32 {
    _ = clock;
    time.seconds = @intCast(fake_dns_clock_nanoseconds / std.time.ns_per_s);
    time.nanoseconds = @intCast(fake_dns_clock_nanoseconds % std.time.ns_per_s);
    fake_dns_clock_nanoseconds += 100 * std.time.ns_per_ms;
    return 0;
}

//
// A fake socket that records the family and returns descriptor 43, or fails with the
// test's errno when the test sets the failure flag.
//
fn fake_dns_socket(family: i32, socket_type: i32, protocol: i32) callconv(.c) i32 {
    _ = socket_type;
    _ = protocol;
    fake_dns_family = family;
    if (fake_dns_socket_fails) {
        return -1;
    }
    return 43;
}

//
// A fake sendto that records the destination socket address and its length and reports
// the whole query sent.
//
fn fake_dns_sendto(
    descriptor: i32,
    bytes: [*]const u8,
    length: u64,
    flags: i32,
    address: [*]const u8,
    address_length: u32,
) callconv(.c) i64 {
    _ = descriptor;
    _ = bytes;
    _ = flags;
    @memcpy(fake_dns_sent_address[0..address_length], address[0..address_length]);
    fake_dns_sent_length = address_length;
    return @intCast(length);
}

//
// A fake poll that records its timeout and reports the descriptor ready to read, or
// reports no descriptor ready when the test clears the ready flag.
//
fn fake_dns_poll(
    descriptor: *platform_macos.PollDescriptor,
    count: u32,
    timeout: i32,
) callconv(.c) i32 {
    _ = count;
    fake_dns_poll_timeout = timeout;
    if (!fake_dns_poll_ready) {
        return 0;
    }
    descriptor.returned_events = platform_macos.poll_input;
    return 1;
}

//
// A fake recvfrom that first returns a datagram from another port and then the
// response from the address the query was sent to, so the test can check dns_exchange
// waits past the first datagram.
//
fn fake_dns_recvfrom(
    descriptor: i32,
    bytes: [*]u8,
    length: u64,
    flags: i32,
    address: [*]u8,
    address_length: *u32,
) callconv(.c) i64 {
    _ = descriptor;
    _ = length;
    _ = flags;
    fake_dns_receive_count += 1;
    @memcpy(address[0..fake_dns_sent_length], fake_dns_sent_address[0..fake_dns_sent_length]);
    address_length.* = fake_dns_sent_length;
    if (fake_dns_receive_count == 1) {
        address[3] += 1;
        @memcpy(bytes[0..5], "stray");
        return 5;
    }
    @memcpy(bytes[0..6], "answer");
    return 6;
}

//
// Checks dns_exchange calls through the imports table: an IPv6 server is reached with
// family 30 and a socket address whose first byte is its length, a datagram from
// another port is waited past, the response is returned and the socket is closed. A
// poll that reports no descriptor ready is the timeout return, -1, and a socket that
// fails with EPERM returns -13, the access denied error it is reported as, so -1 means
// only the timeout.
//
test "dns_exchange calls through the imports table" {
    var imports = std.mem.zeroes([platform.macos_imports.len]u64);
    imports[platform.macos_index.clock_gettime] = @intFromPtr(&fake_dns_clock);
    imports[platform.macos_index.close] = @intFromPtr(&fake_close);
    imports[platform.macos_index.__error] = @intFromPtr(&fake_error);
    imports[platform.macos_index.socket] = @intFromPtr(&fake_dns_socket);
    imports[platform.macos_index.sendto] = @intFromPtr(&fake_dns_sendto);
    imports[platform.macos_index.recvfrom] = @intFromPtr(&fake_dns_recvfrom);
    imports[platform.macos_index.poll] = @intFromPtr(&fake_dns_poll);

    fake_dns_clock_nanoseconds = 0;
    fake_dns_poll_ready = true;
    fake_dns_receive_count = 0;
    fake_dns_socket_fails = false;
    const ipv6 = platform.parse_dns_server_address("fe80::1%3").?;
    var response: [64]u8 = undefined;
    const count = platform_macos.dns_exchange(
        &imports,
        &ipv6,
        53,
        "query",
        &response,
        5000,
    );
    try testing.expectEqual(@as(i64, 6), count);
    try testing.expectEqualStrings("answer", response[0..6]);
    try testing.expectEqual(@as(i32, 30), fake_dns_family);
    try testing.expectEqual(@as(u32, 28), fake_dns_sent_length);
    try testing.expectEqualSlices(u8, &.{ 28, 30, 0, 53 }, fake_dns_sent_address[0..4]);
    try testing.expectEqual(@as(u8, 3), fake_dns_sent_address[24]);
    try testing.expectEqual(@as(u32, 2), fake_dns_receive_count);
    try testing.expectEqual(@as(i32, 43), fake_closed_descriptor);
    try testing.expect(fake_dns_poll_timeout > 0);
    try testing.expect(fake_dns_poll_timeout <= 5000);

    fake_dns_poll_ready = false;
    fake_dns_receive_count = 0;
    const ipv4 = platform.parse_dns_server_address("192.0.2.53").?;
    try testing.expectEqual(
        @as(i64, -1),
        platform_macos.dns_exchange(&imports, &ipv4, 53, "query", &response, 250),
    );
    try testing.expectEqual(@as(i32, 2), fake_dns_family);
    try testing.expectEqual(@as(u32, 16), fake_dns_sent_length);
    try testing.expectEqualSlices(u8, &.{ 16, 2, 0, 53 }, fake_dns_sent_address[0..4]);
    try testing.expectEqual(@as(u32, 0), fake_dns_receive_count);

    fake_dns_socket_fails = true;
    fake_errno = 1;
    try testing.expectEqual(
        @as(i64, -13),
        platform_macos.dns_exchange(&imports, &ipv4, 53, "query", &response, 250),
    );
    fake_dns_socket_fails = false;
}

//
// A fake waitpid that reports the child exited with code 3, and records the options it
// was given.
//
var fake_waitpid_options: i32 = -1;

fn fake_waitpid(pid: i32, status: *i32, options: i32) callconv(.c) i32 {
    fake_waitpid_options = options;
    status.* = 3 << 8;
    return pid;
}

//
// A fake fcntl that reports status flags with no O_NONBLOCK bit for F_GETFL and records
// the flags F_SETFL is given. The third argument is read only for F_SETFL, because a
// F_GETFL call passes none.
//
var fake_fcntl_flags: i32 = -1;

//
// Whether Zig allows @cVaStart on the target: not on Windows, and not on aarch64 away
// from Apple's systems, where its LLVM backend turns it off.
//
const has_c_va_start = blk: {
    const target = @import("builtin").target;
    if (target.os.tag == .windows) break :blk false;
    if (target.cpu.arch == .aarch64 and !target.os.tag.isDarwin()) break :blk false;
    break :blk true;
};

fn fake_fcntl(descriptor: i32, command: i32, ...) callconv(.c) i32 {
    _ = descriptor;
    if (command == platform_macos.fcntl_get_status_flags) {
        return 0x0002;
    }
    if (comptime !has_c_va_start) {
        // Zig disables @cVaStart on Windows and on aarch64 away from Apple's
        // systems, and there the variadic third argument arrives where a fixed
        // third parameter reads it, so the fixed fake below is the one the test
        // installs there.
        unreachable;
    }
    var arguments = @cVaStart();
    defer @cVaEnd(&arguments);
    fake_fcntl_flags = @cVaArg(&arguments, i32);
    return 0;
}

//
// The form of fake_fcntl with the flags as a fixed third parameter, for the targets
// where Zig has no @cVaStart.
//
fn fake_fcntl_windows(descriptor: i32, command: i32, flags: i32) callconv(.c) i32 {
    _ = descriptor;
    if (command == platform_macos.fcntl_get_status_flags) {
        return 0x0002;
    }
    fake_fcntl_flags = flags;
    return 0;
}

//
// Checks the child process functions call through the imports table: waiting reports
// the exit code the table's waitpid filled with the options a blocking and a
// nonblocking wait pass, setting a descriptor nonblocking writes the status flags back
// with O_NONBLOCK set, and the imports the child functions need are at the indexes the
// table gives them.
//
test "child process functions call through the imports table" {
    var imports = std.mem.zeroes([platform.macos_imports.len]u64);
    imports[platform.macos_index.waitpid] = @intFromPtr(&fake_waitpid);
    if (comptime !has_c_va_start) {
        imports[platform.macos_index.fcntl] = @intFromPtr(&fake_fcntl_windows);
    } else {
        imports[platform.macos_index.fcntl] = @intFromPtr(&fake_fcntl);
    }
    imports[platform.macos_index.__error] = @intFromPtr(&fake_error);
    var exit: platform.ChildExit = .{
        .exited = false,
        .code = 0,
        .signal = 0,
    };
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.child_wait(&imports, 4242, true, &exit),
    );
    try testing.expect(exit.exited);
    try testing.expectEqual(@as(i32, 3), exit.code);
    try testing.expectEqual(@as(i32, 0), fake_waitpid_options);
    exit.exited = false;
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.child_wait(&imports, 4242, false, &exit),
    );
    try testing.expectEqual(platform_macos.wait_no_hang, fake_waitpid_options);
    try testing.expectEqual(
        @as(i32, 10),
        platform_macos.child_wait(&imports, -1, true, &exit),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.child_set_nonblocking(&imports, 7, true),
    );
    try testing.expectEqual(
        @as(i32, 0x0002 | platform_macos.open_nonblocking),
        fake_fcntl_flags,
    );
    try testing.expectEqualStrings("fork", platform.macos_imports[platform.macos_index.fork].name);
    try testing.expectEqualStrings(
        "execve",
        platform.macos_imports[platform.macos_index.execve].name,
    );
    try testing.expectEqualStrings(
        "_exit",
        platform.macos_imports[platform.macos_index._exit].name,
    );
    try testing.expectEqualStrings(
        "sigprocmask",
        platform.macos_imports[platform.macos_index.sigprocmask].name,
    );
}


//
// Checks the socket address conversion: IPv4, IPv6 with the family macOS numbers 30, a
// Unix domain path with the length byte macOS lays first, a refusal for an abstract
// path and a path past 103 bytes, and an address of a family the interface does not
// report.
//
test "__socket_address and __socket_endpoint_from round-trip" {
    var buffer: [platform_macos.socket_address_length]u8 = undefined;
    var length: u32 = 0;
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 4;
    endpoint.port = 8080;
    @memcpy(endpoint.bytes[0..4], &[_]u8{ 192, 0, 2, 1 });
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 16), length);
    try testing.expectEqual(@as(u8, 16), buffer[0]);
    try testing.expectEqual(@as(u8, 2), buffer[1]);
    var read_back: platform.SocketEndpoint = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.__socket_endpoint_from(&buffer, length, &read_back),
    );
    try testing.expectEqual(@as(u32, 8080), read_back.port);
    try testing.expectEqualSlices(u8, &.{ 192, 0, 2, 1 }, read_back.bytes[0..4]);

    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 6;
    endpoint.port = 443;
    endpoint.flowlabel = 0xabcde;
    endpoint.scope_id = 7;
    endpoint.bytes[0] = 0xfe;
    endpoint.bytes[1] = 0x80;
    endpoint.bytes[15] = 1;
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 28), length);
    try testing.expectEqual(@as(u8, 30), buffer[1]);
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.__socket_endpoint_from(&buffer, length, &read_back),
    );
    try testing.expectEqual(@as(u32, 6), read_back.family);
    try testing.expectEqual(@as(u32, 7), read_back.scope_id);

    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    @memcpy(endpoint.path[0..9], "/tmp/a.so");
    endpoint.path_length = 9;
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 12), length);
    try testing.expectEqual(@as(u8, 12), buffer[0]);
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.__socket_endpoint_from(&buffer, length, &read_back),
    );
    try testing.expectEqualStrings("/tmp/a.so", read_back.path[0..read_back.path_length]);

    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.path[1] = 'a';
    endpoint.path_length = 2;
    try testing.expectEqual(
        platform_macos.error_invalid_argument,
        platform_macos.__socket_address(&endpoint, &buffer, &length),
    );
    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    @memset(&endpoint.path, 'a');
    endpoint.path_length = 104;
    try testing.expectEqual(
        platform_macos.error_name_too_long,
        platform_macos.__socket_address(&endpoint, &buffer, &length),
    );
    @memset(&buffer, 0);
    buffer[1] = 99;
    try testing.expectEqual(
        platform_macos.error_family_not_supported,
        platform_macos.__socket_endpoint_from(&buffer, 16, &read_back),
    );
}

//
// Checks __socket_resolve_error translates the EAI codes of macOS getaddrinfo into the
// negative EAI codes socket_resolve returns on every operating system.
//
test "__socket_resolve_error translates EAI codes" {
    try testing.expectEqual(@as(i32, -5), platform_macos.__socket_resolve_error(1));
    try testing.expectEqual(@as(i32, -3), platform_macos.__socket_resolve_error(2));
    try testing.expectEqual(@as(i32, -4), platform_macos.__socket_resolve_error(4));
    try testing.expectEqual(@as(i32, -6), platform_macos.__socket_resolve_error(5));
    try testing.expectEqual(@as(i32, -10), platform_macos.__socket_resolve_error(6));
    try testing.expectEqual(@as(i32, -5), platform_macos.__socket_resolve_error(7));
    try testing.expectEqual(@as(i32, -2), platform_macos.__socket_resolve_error(8));
    try testing.expectEqual(@as(i32, -8), platform_macos.__socket_resolve_error(9));
    try testing.expectEqual(@as(i32, -7), platform_macos.__socket_resolve_error(10));
    try testing.expectEqual(@as(i32, -11), platform_macos.__socket_resolve_error(11));
    try testing.expectEqual(@as(i32, -4), platform_macos.__socket_resolve_error(99));
}
