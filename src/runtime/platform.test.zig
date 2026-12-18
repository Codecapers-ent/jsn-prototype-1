//
// Tests platform.zig.
//

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform.zig");

const testing = std.testing;

//
// Checks format_ipv4 writes dotted decimal, zeroes included.
//
test "format_ipv4 writes dotted decimal" {
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings(
        "127.0.0.1",
        platform.format_ipv4(&.{ 127, 0, 0, 1 }, &buffer),
    );
    try testing.expectEqualStrings(
        "255.255.255.252",
        platform.format_ipv4(&.{ 255, 255, 255, 252 }, &buffer),
    );
    try testing.expectEqualStrings("0.0.0.0", platform.format_ipv4(&.{ 0, 0, 0, 0 }, &buffer));
}

//
// Checks format_ipv6 compresses the longest run of zero groups the way inet_ntop does: a
// single zero group stays, the first of two equal runs wins, and the all-zero and loopback
// addresses come out as "::" and "::1".
//
test "format_ipv6 writes colon hexadecimal with compression" {
    var buffer: [64]u8 = undefined;
    const loopback: [16]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 };
    try testing.expectEqualStrings("::1", platform.format_ipv6(&loopback, &buffer));
    const unspecified: [16]u8 = std.mem.zeroes([16]u8);
    try testing.expectEqualStrings("::", platform.format_ipv6(&unspecified, &buffer));
    const link_local: [16]u8 = .{
        0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0x70, 0xdc, 0x7c, 0xff, 0xfe, 0x34, 0x2f, 0xfd,
    };
    try testing.expectEqualStrings(
        "fe80::70dc:7cff:fe34:2ffd",
        platform.format_ipv6(&link_local, &buffer),
    );
    const single_zero: [16]u8 = .{
        0x20, 0x01, 0x0d, 0xb8, 0, 0, 0x00, 0x01, 0, 0, 0x00, 0x01, 0, 0, 0x00, 0x01,
    };
    try testing.expectEqualStrings(
        "2001:db8:0:1:0:1:0:1",
        platform.format_ipv6(&single_zero, &buffer),
    );
    const tied_runs: [16]u8 = .{
        0x20, 0x01, 0, 0, 0, 0, 0x00, 0x01, 0, 0, 0, 0, 0x00, 0x01, 0x00, 0x02,
    };
    try testing.expectEqualStrings("2001::1:0:0:1:2", platform.format_ipv6(&tied_runs, &buffer));
    const trailing: [16]u8 = .{
        0xfd, 0x8b, 0x4f, 0x84, 0x7d, 0x32, 0x00, 0x99, 0, 0, 0, 0, 0, 0, 0x00, 0x02,
    };
    try testing.expectEqualStrings(
        "fd8b:4f84:7d32:99::2",
        platform.format_ipv6(&trailing, &buffer),
    );
}

//
// Checks format_mac writes two lowercase hexadecimal digits per byte, colon separated.
//
test "format_mac writes colon hexadecimal" {
    var buffer: [18]u8 = undefined;
    try testing.expectEqualStrings(
        "72:dc:7c:34:2f:fd",
        platform.format_mac(&.{ 0x72, 0xdc, 0x7c, 0x34, 0x2f, 0xfd }, &buffer),
    );
    try testing.expectEqualStrings(
        "00:00:00:00:00:00",
        platform.format_mac(&.{ 0, 0, 0, 0, 0, 0 }, &buffer),
    );
}

//
// Checks netmask_bytes fills the prefix bits with ones for IPv4 and IPv6 lengths, the ends
// included.
//
test "netmask_bytes fills the prefix bits" {
    var mask_four: [4]u8 = undefined;
    platform.netmask_bytes(30, &mask_four);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255, 252 }, &mask_four);
    platform.netmask_bytes(0, &mask_four);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, &mask_four);
    var mask_sixteen: [16]u8 = undefined;
    platform.netmask_bytes(64, &mask_sixteen);
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings(
        "ffff:ffff:ffff:ffff::",
        platform.format_ipv6(&mask_sixteen, &buffer),
    );
    platform.netmask_bytes(128, &mask_sixteen);
    try testing.expectEqualStrings(
        "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff",
        platform.format_ipv6(&mask_sixteen, &buffer),
    );
}

//
// Checks store_string copies what fits, cuts a longer string short and zeroes the rest of
// the destination.
//
test "store_string copies, cuts short and zeroes the rest" {
    var destination: [8]u8 = .{ 'x', 'x', 'x', 'x', 'x', 'x', 'x', 'x' };
    try testing.expectEqual(@as(u32, 3), platform.store_string(&destination, "eth"));
    try testing.expectEqualSlices(u8, "eth\x00\x00\x00\x00\x00", &destination);
    try testing.expectEqual(@as(u32, 8), platform.store_string(&destination, "0123456789"));
    try testing.expectEqualSlices(u8, "01234567", &destination);
}

//
// Checks the string table helpers count and copy the entries of a zero-ended table of
// string addresses, and refuse a zero table, an index past the end and an entry that
// does not fit.
//
test "string table helpers count and copy entries" {
    const first: [*:0]const u8 = "one";
    const second: [*:0]const u8 = "two";
    const table = [_]u64{ @intFromPtr(first), @intFromPtr(second), 0 };
    const address = @intFromPtr(&table);
    try testing.expectEqual(@as(u32, 2), platform.count_string_table(address));
    try testing.expectEqual(@as(u32, 0), platform.count_string_table(0));
    var buffer: [16]u8 = undefined;
    try testing.expectEqualStrings(
        "two",
        platform.copy_string_table_entry(address, 1, &buffer).?,
    );
    try testing.expect(platform.copy_string_table_entry(address, 2, &buffer) == null);
    var small: [2]u8 = undefined;
    try testing.expect(platform.copy_string_table_entry(address, 0, &small) == null);
    try testing.expectEqualStrings("one", platform.string_table_entry(address, 0).?);
    try testing.expect(platform.string_table_entry(0, 0) == null);
}

//
// Checks recording a signal sets its bit in the pending mask, taking the mask returns
// and clears it, and a signal of 64 and above is not recorded. The mask is taken first,
// because it is shared by the test process.
//
test "pending signals are recorded and taken" {
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .linux, @ptrFromInt(@alignOf(u64)));
    _ = platform.take_pending_signals(&record);
    platform.record_pending_signal(2);
    platform.record_pending_signal(15);
    platform.record_pending_signal(64);
    const pending = platform.take_pending_signals(&record);
    try testing.expectEqual((@as(u64, 1) << 2) | (@as(u64, 1) << 15), pending);
    try testing.expectEqual(@as(u64, 0), platform.take_pending_signals(&record));
}

//
// Checks the argument and environment functions over a Linux platform record made by
// hand with argument and environment tables: the arguments are counted and read, the
// environment is counted and read with the overlay applied, and the process operations
// answer for the test process. The platform is Linux whatever the host is, because the
// tables are read the Linux way; the process operations that make system calls are only
// checked on a Linux host.
//
test "arguments and environment over hand-made tables" {
    const argument_zero: [*:0]const u8 = "/bin/prog";
    const argument_one: [*:0]const u8 = "--flag";
    const arguments = [_]u64{
        @intFromPtr(argument_zero),
        @intFromPtr(argument_one),
        0,
    };
    const entry: [*:0]const u8 = "JSN_PLATFORM_TABLE=here";
    const environment = [_]u64{ @intFromPtr(entry), 0 };
    var record: platform.Platform = undefined;
    platform.init_platform_start(
        &record,
        .linux,
        @ptrFromInt(@alignOf(u64)),
        0,
        0,
    );
    record.arguments = @intFromPtr(&arguments);
    record.environment = @intFromPtr(&environment);
    var buffer: [256]u8 = undefined;
    try testing.expectEqual(@as(u32, 2), platform.argument_count(&record));
    try testing.expectEqualStrings(
        "--flag",
        platform.argument_at(&record, 1, &buffer).?,
    );
    try testing.expect(platform.argument_at(&record, 2, &buffer) == null);

    const before = platform.environment_count(&record);
    try testing.expectEqualStrings(
        "here",
        platform.environment_variable(&record, "JSN_PLATFORM_TABLE", &buffer).?,
    );
    //
    // Setting a variable in the Linux record runs the Linux overlay, whose raw system
    // calls only a Linux host can run, so this part runs there alone, as the Linux
    // platform tests do.
    //
    if (builtin.os.tag == .linux) {
        try testing.expect(platform.set_environment(&record, "JSN_PLATFORM_SET", "yes"));
        try testing.expectEqual(before + 1, platform.environment_count(&record));
        try testing.expectEqualStrings(
            "JSN_PLATFORM_SET=yes",
            platform.environment_at(&record, before, &buffer).?,
        );
        try testing.expect(platform.set_environment(&record, "JSN_PLATFORM_SET", null));
        try testing.expectEqual(before, platform.environment_count(&record));
    }

    if (builtin.os.tag == .linux) {
        const path = platform.executable_path(&record, &buffer).?;
        try testing.expectEqual(@as(u8, '/'), path[0]);
        _ = platform.parent_process_id(&record);
        const ids = platform.process_ids(&record).?;
        try testing.expectEqual(platform.process_id(&record), platform.process_id(&record));
        _ = ids;
        try testing.expect(
            platform.kill_process(&record, platform.process_id(&record), 0) == null,
        );
        const usage = platform.resource_usage(&record);
        try testing.expect(usage.max_rss_kilobytes > 0);
        const cpu = platform.cpu_usage(&record);
        // A second reading, so the times have moved on or stayed, never gone back.
        try testing.expect(cpu.user_microseconds >= usage.user_microseconds);
        try testing.expect(cpu.system_microseconds >= usage.system_microseconds);
        const previous = platform.file_mode_mask(&record, 0o027);
        try testing.expectEqual(
            @as(u32, 0o027),
            platform.file_mode_mask(&record, previous),
        );
        try testing.expect(platform.change_directory(&record, ".") == null);
        _ = platform.stream_is_tty(&record, .standard_input);
        _ = platform.stream_is_tty(&record, .standard_output);
        _ = platform.stream_is_tty(&record, .standard_error);
        _ = platform.fd_is_tty(&record, 0);
        try testing.expect(!platform.fd_is_tty(&record, 99));
        var columns: u32 = 0;
        var rows: u32 = 0;
        try testing.expect(platform.terminal_size(&record, 99, &columns, &rows) < 0);
        var saved: [72]u8 = std.mem.zeroes([72]u8);
        var saved_valid = false;
        try testing.expectEqual(
            @as(i32, 0),
            platform.terminal_set_mode(&record, 99, 0, &saved, &saved_valid),
        );
        try testing.expect(
            platform.terminal_set_mode(&record, 99, 3, &saved, &saved_valid) < 0,
        );
        var status: platform.FileStat = undefined;
        try testing.expect(platform.fd_stat(&record, 99, &status) != 0);
        var read_buffer: [4]u8 = undefined;
        var count: u32 = 0;
        try testing.expect(platform.fd_read(&record, 99, &read_buffer, &count) != 0);
        try testing.expectEqual(@as(u32, 0), count);
        try testing.expect(platform.fd_write(&record, 99, "x", &count) != 0);
        try testing.expectEqual(@as(u32, 0), count);
    }
}

//
// Checks init_platform_start derives the tables from a Linux initial stack and keeps the
// macOS tables it is given, and that a Windows platform starts with no tables.
//
test "init_platform_start records the tables" {
    const words = [_]u64{ 1, 0x1000, 0, 0x2000, 0 };
    var linux_record: platform.Platform = undefined;
    platform.init_platform_start(
        &linux_record,
        .linux,
        @ptrFromInt(@alignOf(u64)),
        @intFromPtr(&words),
        0,
    );
    try testing.expectEqual(@as(u64, @intFromPtr(&words) + 8), linux_record.arguments);
    try testing.expectEqual(@as(u64, @intFromPtr(&words) + 24), linux_record.environment);

    var macos_record: platform.Platform = undefined;
    platform.init_platform_start(
        &macos_record,
        .macos,
        @ptrFromInt(@alignOf(u64)),
        0x1000,
        0x2000,
    );
    try testing.expectEqual(@as(u64, 0x1000), macos_record.arguments);
    try testing.expectEqual(@as(u64, 0x2000), macos_record.environment);
    try testing.expectEqual(@as(u64, 0), macos_record.standard_input);
}

//
// Checks the file flag bits are the values node:fs translates its flag strings into,
// and that the time helpers split and join nanoseconds at the epoch, before it and at
// the ends of the range an i64 of nanoseconds holds.
//
test "file flags and time helpers" {
    try testing.expectEqual(@as(u32, 1), platform.file_open_read);
    try testing.expectEqual(@as(u32, 2), platform.file_open_write);
    try testing.expectEqual(@as(u32, 4), platform.file_open_append);
    try testing.expectEqual(@as(u32, 8), platform.file_open_create);
    try testing.expectEqual(@as(u32, 16), platform.file_open_truncate);
    try testing.expectEqual(@as(u32, 32), platform.file_open_exclusive);
    try testing.expectEqual(@as(u32, 64), platform.file_open_sync);
    try testing.expectEqual(@as(u32, 128), platform.file_open_datasync);
    try testing.expectEqual(@as(u32, 256), platform.file_open_directory);
    try testing.expectEqual(@as(u32, 512), platform.file_open_nofollow);
    try testing.expectEqual(@as(u32, 1023), platform.file_open_flags_all);

    const epoch = platform.timespec_parts(0);
    try testing.expectEqual(@as(i64, 0), epoch.seconds);
    try testing.expectEqual(@as(i64, 0), epoch.nanoseconds);
    const before = platform.timespec_parts(-1);
    try testing.expectEqual(@as(i64, -1), before.seconds);
    try testing.expectEqual(@as(i64, 999_999_999), before.nanoseconds);
    const joined = platform.nanoseconds_from_timespec(1_700_000_000, 123_456_789);
    try testing.expectEqual(@as(i64, 1_700_000_000_123_456_789), joined);
    try testing.expectEqual(
        std.math.maxInt(i64),
        platform.nanoseconds_from_timespec(std.math.maxInt(i64), 0),
    );
    try testing.expectEqual(
        std.math.minInt(i64),
        platform.nanoseconds_from_timespec(std.math.minInt(i64), 0),
    );

    try testing.expectEqual(@as(u32, 0), platform.directory_type_mode(0));
    try testing.expectEqual(@as(u32, 0o010000), platform.directory_type_mode(1));
    try testing.expectEqual(@as(u32, 0o020000), platform.directory_type_mode(2));
    try testing.expectEqual(@as(u32, 0o040000), platform.directory_type_mode(4));
    try testing.expectEqual(@as(u32, 0o060000), platform.directory_type_mode(6));
    try testing.expectEqual(@as(u32, 0o100000), platform.directory_type_mode(8));
    try testing.expectEqual(@as(u32, 0o120000), platform.directory_type_mode(10));
    try testing.expectEqual(@as(u32, 0o140000), platform.directory_type_mode(12));
    try testing.expectEqual(@as(u32, 0), platform.directory_type_mode(14));
}

//
// Writes `text` into `buffer` after `prefix` and returns the whole path, for the file
// test below to name the files in its directory.
//
fn file_test_path(buffer: []u8, prefix: []const u8, name: []const u8) []u8 {
    @memcpy(buffer[0..prefix.len], prefix);
    @memcpy(buffer[prefix.len .. prefix.len + name.len], name);
    return buffer[0 .. prefix.len + name.len];
}

//
// Checks the file functions on this Linux machine in a directory under tmp/: making
// directories, opening, writing and reading a file at its offset and at a position,
// stating it by path and by descriptor, access, chmod, chown to the test process's own
// ids, times, truncating, syncing, linking, symlinking, reading a link, resolving a
// path, reading a directory entry by entry, the file system status, renaming and
// removing everything again. The errors for a missing file, an existing directory, an
// exclusive open, a link read of a regular file and a path past the buffer length are
// checked with the errno each one reports.
//
test "file functions work in a temporary directory" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .linux, @ptrFromInt(@alignOf(u64)));

    // The directory is named for the test process, so a run left behind by a failure
    // does not collide with the next run of the same process id once it is removed.
    var root_buffer: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(
        &root_buffer,
        "tmp/jsn-platform-file-test-{d}",
        .{platform.process_id(&record)},
    );
    _ = platform.file_mkdir(&record, "tmp", 0o777);
    _ = platform.file_rmdir(&record, root);
    try testing.expectEqual(@as(i32, 0), platform.file_mkdir(&record, root, 0o777));
    try testing.expectEqual(@as(i32, 17), platform.file_mkdir(&record, root, 0o777));

    var path_buffer: [512]u8 = undefined;
    const file_path = file_test_path(&path_buffer, root, "/file.txt");
    var other_buffer: [512]u8 = undefined;
    const other_path = file_test_path(&other_buffer, root, "/other.txt");
    var link_buffer: [512]u8 = undefined;
    const link_path = file_test_path(&link_buffer, root, "/link.txt");
    var hard_buffer: [512]u8 = undefined;
    const hard_path = file_test_path(&hard_buffer, root, "/hard.txt");
    var sub_buffer: [512]u8 = undefined;
    const sub_path = file_test_path(&sub_buffer, root, "/sub");
    var missing_buffer: [512]u8 = undefined;
    const missing_path = file_test_path(&missing_buffer, root, "/missing.txt");

    var fd: i64 = -1;
    try testing.expectEqual(
        @as(i32, 2),
        platform.file_open(&record, missing_path, platform.file_open_read, 0o666, &fd),
    );
    const create_flags = platform.file_open_read | platform.file_open_write |
        platform.file_open_create | platform.file_open_exclusive;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_open(&record, file_path, create_flags, 0o640, &fd),
    );
    try testing.expect(fd >= 0);
    var count: u32 = 0;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_write(&record, fd, "hello world", -1, &count),
    );
    try testing.expectEqual(@as(u32, 11), count);
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_write(&record, fd, "there", 6, &count),
    );
    try testing.expectEqual(@as(u32, 5), count);

    var read_buffer: [64]u8 = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_read(&record, fd, read_buffer[0..5], 0, &count),
    );
    try testing.expectEqualStrings("hello", read_buffer[0..count]);
    // The positioned read left the offset where the first write put it, at the end.
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_read(&record, fd, &read_buffer, -1, &count),
    );
    try testing.expectEqual(@as(u32, 0), count);
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_read(&record, fd, &read_buffer, 6, &count),
    );
    try testing.expectEqualStrings("there", read_buffer[0..count]);

    var status: platform.FileStat = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_fd(&record, fd, &status),
    );
    try testing.expectEqual(@as(i64, 11), status.size);
    try testing.expectEqual(@as(u32, 0o100000), status.mode & 0o170000);
    try testing.expectEqual(@as(u32, 0o640), status.mode & 0o777);
    try testing.expect(status.ino != 0);
    try testing.expect(status.blksize > 0);
    try testing.expect(status.mtime_ns > 0);
    var path_status: platform.FileStat = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_path(&record, file_path, true, &path_status),
    );
    try testing.expectEqual(status.ino, path_status.ino);
    try testing.expectEqual(status.dev, path_status.dev);

    try testing.expectEqual(@as(i32, 0), platform.file_access(&record, file_path, 0));
    try testing.expectEqual(@as(i32, 0), platform.file_access(&record, file_path, 6));
    try testing.expectEqual(@as(i32, 2), platform.file_access(&record, missing_path, 0));
    try testing.expectEqual(@as(i32, 22), platform.file_access(&record, file_path, 8));

    try testing.expectEqual(@as(i32, 0), platform.file_fchmod(&record, fd, 0o600));
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_path(&record, file_path, true, &path_status),
    );
    try testing.expectEqual(@as(u32, 0o600), path_status.mode & 0o777);
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_chmod(&record, file_path, 0o644, true),
    );
    const ids = platform.process_ids(&record).?;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_fchown(&record, fd, ids.user, ids.group),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_chown(&record, file_path, -1, -1, true),
    );
    try testing.expectEqual(
        @as(i32, 22),
        platform.file_chown(&record, file_path, -2, -1, true),
    );

    const wanted_time: i64 = 1_700_000_000_123_456_789;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_futimes(&record, fd, wanted_time, wanted_time),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_fd(&record, fd, &status),
    );
    try testing.expectEqual(wanted_time, status.mtime_ns);
    try testing.expectEqual(wanted_time, status.atime_ns);
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_utimes(&record, file_path, wanted_time, wanted_time, true),
    );

    try testing.expectEqual(@as(i32, 0), platform.file_fsync(&record, fd, false));
    try testing.expectEqual(@as(i32, 0), platform.file_fsync(&record, fd, true));
    try testing.expectEqual(@as(i32, 0), platform.file_ftruncate(&record, fd, 5));
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_fd(&record, fd, &status),
    );
    try testing.expectEqual(@as(i64, 5), status.size);
    try testing.expectEqual(@as(i32, 22), platform.file_ftruncate(&record, fd, -1));
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, fd));
    try testing.expectEqual(@as(i32, 9), platform.file_close(&record, fd));

    try testing.expectEqual(
        @as(i32, 17),
        platform.file_open(&record, file_path, create_flags, 0o666, &fd),
    );
    try testing.expectEqual(@as(i32, 0), platform.file_truncate_path(&record, file_path, 11));
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_path(&record, file_path, true, &path_status),
    );
    try testing.expectEqual(@as(i64, 11), path_status.size);

    try testing.expectEqual(
        @as(i32, 0),
        platform.file_symlink(&record, "file.txt", link_path, false),
    );
    var target_buffer: [256]u8 = undefined;
    var target_length: u32 = 0;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_readlink(&record, link_path, &target_buffer, &target_length),
    );
    try testing.expectEqualStrings("file.txt", target_buffer[0..target_length]);
    var small_buffer: [4]u8 = undefined;
    try testing.expectEqual(
        @as(i32, 34),
        platform.file_readlink(&record, link_path, &small_buffer, &target_length),
    );
    try testing.expectEqual(@as(u32, 8), target_length);
    try testing.expectEqual(
        @as(i32, 22),
        platform.file_readlink(&record, file_path, &target_buffer, &target_length),
    );
    var link_status: platform.FileStat = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_path(&record, link_path, false, &link_status),
    );
    try testing.expectEqual(@as(u32, 0o120000), link_status.mode & 0o170000);
    try testing.expectEqual(@as(i64, 8), link_status.size);
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_path(&record, link_path, true, &link_status),
    );
    try testing.expectEqual(@as(u32, 0o100000), link_status.mode & 0o170000);
    try testing.expectEqual(
        @as(i32, 38),
        platform.file_chmod(&record, link_path, 0o777, false),
    );

    try testing.expectEqual(
        @as(i32, 0),
        platform.file_link(&record, file_path, hard_path),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_path(&record, hard_path, true, &path_status),
    );
    try testing.expectEqual(@as(u64, 2), path_status.nlink);

    var resolved_buffer: [1024]u8 = undefined;
    var resolved_length: u32 = 0;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_realpath(&record, link_path, &resolved_buffer, &resolved_length),
    );
    const resolved = resolved_buffer[0..resolved_length];
    try testing.expectEqual(@as(u8, '/'), resolved[0]);
    try testing.expect(std.mem.endsWith(u8, resolved, "/file.txt"));

    try testing.expectEqual(@as(i32, 0), platform.file_mkdir(&record, sub_path, 0o755));
    var directory_fd: i64 = -1;
    const directory_flags = platform.file_open_read | platform.file_open_directory;
    try testing.expectEqual(
        @as(i32, 20),
        platform.file_open(&record, file_path, directory_flags, 0o666, &directory_fd),
    );
    const nofollow_flags = platform.file_open_read | platform.file_open_nofollow;
    try testing.expectEqual(
        @as(i32, 40),
        platform.file_open(&record, link_path, nofollow_flags, 0o666, &directory_fd),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_open(&record, root, directory_flags, 0o666, &directory_fd),
    );
    // A name buffer too short for the first entry fails with ERANGE and the entry is
    // given to the next call with a longer buffer.
    var tiny_buffer: [2]u8 = undefined;
    var tiny_entry: platform.DirectoryEntry = undefined;
    var tiny_done = false;
    try testing.expectEqual(
        @as(i32, 34),
        platform.file_read_directory(
            &record,
            directory_fd,
            &tiny_buffer,
            &tiny_entry,
            &tiny_done,
        ),
    );
    try testing.expect(tiny_entry.name_length > tiny_buffer.len);
    try testing.expect(!tiny_done);
    var saw_file = false;
    var saw_link = false;
    var saw_hard = false;
    var saw_sub = false;
    var entries: u32 = 0;
    while (entries < 100) {
        var name_buffer: [256]u8 = undefined;
        var entry: platform.DirectoryEntry = undefined;
        var done = false;
        try testing.expectEqual(
            @as(i32, 0),
            platform.file_read_directory(&record, directory_fd, &name_buffer, &entry, &done),
        );
        if (done) {
            break;
        }
        entries += 1;
        const name = name_buffer[0..entry.name_length];
        try testing.expect(!std.mem.eql(u8, name, "."));
        try testing.expect(!std.mem.eql(u8, name, ".."));
        if (std.mem.eql(u8, name, "file.txt")) {
            saw_file = true;
            try testing.expectEqual(@as(u32, 0o100000), entry.type_mode);
        }
        if (std.mem.eql(u8, name, "link.txt")) {
            saw_link = true;
            try testing.expectEqual(@as(u32, 0o120000), entry.type_mode);
        }
        if (std.mem.eql(u8, name, "hard.txt")) {
            saw_hard = true;
        }
        if (std.mem.eql(u8, name, "sub")) {
            saw_sub = true;
            try testing.expectEqual(@as(u32, 0o040000), entry.type_mode);
        }
    }
    try testing.expect(saw_file and saw_link and saw_hard and saw_sub);
    try testing.expectEqual(@as(u32, 4), entries);
    // The end of the directory is reported again on the next call.
    var name_buffer: [256]u8 = undefined;
    var entry: platform.DirectoryEntry = undefined;
    var done = false;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_read_directory(&record, directory_fd, &name_buffer, &entry, &done),
    );
    try testing.expect(done);
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, directory_fd));

    var file_system: platform.StatFs = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_statfs(&record, root, &file_system),
    );
    try testing.expect(file_system.bsize > 0);
    try testing.expect(file_system.blocks > 0);
    try testing.expect(file_system.bavail <= file_system.bfree);
    try testing.expect(file_system.bfree <= file_system.blocks);

    var long_path: [9000]u8 = undefined;
    @memset(&long_path, 'a');
    try testing.expectEqual(
        @as(i32, 36),
        platform.file_stat_path(&record, &long_path, true, &path_status),
    );
    try testing.expectEqual(
        @as(i32, 22),
        platform.file_open(&record, file_path, 0, 0o666, &fd),
    );

    // Appending writes at the end of the file whatever position it is given.
    const append_flags = platform.file_open_write | platform.file_open_append;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_open(&record, file_path, append_flags, 0o666, &fd),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_write(&record, fd, "!", 0, &count),
    );
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, fd));
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_stat_path(&record, file_path, true, &path_status),
    );
    try testing.expectEqual(@as(i64, 12), path_status.size);

    try testing.expectEqual(
        @as(i32, 0),
        platform.file_rename(&record, file_path, other_path),
    );
    try testing.expectEqual(@as(i32, 2), platform.file_access(&record, file_path, 0));
    try testing.expectEqual(@as(i32, 0), platform.file_access(&record, other_path, 0));

    try testing.expectEqual(@as(i32, 0), platform.file_unlink(&record, other_path));
    try testing.expectEqual(@as(i32, 0), platform.file_unlink(&record, link_path));
    try testing.expectEqual(@as(i32, 0), platform.file_unlink(&record, hard_path));
    try testing.expectEqual(@as(i32, 0), platform.file_rmdir(&record, sub_path));
    try testing.expectEqual(@as(i32, 0), platform.file_rmdir(&record, root));
}

//
// Checks the test binary drops the $INODE64 suffix only on aarch64, whose libSystem has
// no such forms, and keeps every other name as written.
//
test "host_import_name drops $INODE64 only on aarch64" {
    const test_runtime = @import("test-runtime.zig");
    try testing.expectEqualStrings("open", comptime test_runtime.host_import_name("open"));
    const stat_name = comptime test_runtime.host_import_name("stat$INODE64");
    if (builtin.cpu.arch == .aarch64) {
        try testing.expectEqualStrings("stat", stat_name);
    } else {
        try testing.expectEqualStrings("stat$INODE64", stat_name);
    }
}

//
// Checks parse_dns_server_address reads dotted decimal IPv4 and colon hexadecimal IPv6
// server text, with a "::" run, a dotted decimal last part, square brackets and a
// numeric scope id, and refuses a scope name, a scope on IPv4, leading zeroes, groups
// past four digits, two "::" runs, the wrong number of groups and text that is not a
// numeric address at all.
//
test "parse_dns_server_address reads numeric server text" {
    const ipv4 = platform.parse_dns_server_address("192.168.0.1").?;
    try testing.expectEqual(platform.AddressFamily.ipv4, ipv4.family);
    try testing.expectEqualSlices(u8, &.{ 192, 168, 0, 1 }, ipv4.address[0..4]);
    try testing.expectEqualSlices(u8, &std.mem.zeroes([12]u8), ipv4.address[4..]);
    try testing.expectEqual(@as(u32, 0), ipv4.scope_id);

    const loopback = platform.parse_dns_server_address("::1").?;
    try testing.expectEqual(platform.AddressFamily.ipv6, loopback.family);
    try testing.expectEqual(@as(u8, 1), loopback.address[15]);
    try testing.expectEqualSlices(u8, &std.mem.zeroes([15]u8), loopback.address[0..15]);

    const full = platform.parse_dns_server_address("2001:DB8:0:1:2:3:4:5").?;
    try testing.expectEqualSlices(
        u8,
        &.{ 0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 1, 0, 2, 0, 3, 0, 4, 0, 5 },
        &full.address,
    );
    const mapped = platform.parse_dns_server_address("::ffff:192.0.2.1").?;
    try testing.expectEqualSlices(
        u8,
        &.{ 0xff, 0xff, 192, 0, 2, 1 },
        mapped.address[10..],
    );
    const scoped = platform.parse_dns_server_address("[fe80::1%3]").?;
    try testing.expectEqual(@as(u8, 0xfe), scoped.address[0]);
    try testing.expectEqual(@as(u32, 3), scoped.scope_id);
    const unspecified = platform.parse_dns_server_address("::").?;
    try testing.expectEqualSlices(u8, &std.mem.zeroes([16]u8), &unspecified.address);

    const refused = [_][]const u8{
        "",
        "localhost",
        "192.168.0",
        "192.168.0.1.2",
        "192.168.00.1",
        "192.168.0.256",
        "192.168.0.1%3",
        "fe80::1%eth0",
        "fe80::1%",
        "fe80::1%4294967296",
        "[192.168.0.1]",
        "[::1",
        "1:2:3:4:5:6:7",
        "1:2:3:4:5:6:7:8:9",
        "1::2::3",
        "1:2:3:4:5:6:7:8::",
        "12345::",
        ":1:2:3:4:5:6:7:8",
        "1:2:3:4:5:6:7:8:",
        ":::",
        "::ffff:192.0.2.256",
        "1.2.3.4::",
        "-1.2.3.4",
        " 1.2.3.4",
    };
    for (refused) |text| {
        try testing.expect(platform.parse_dns_server_address(text) == null);
    }
}

//
// Checks build_dns_sockaddr lays out the IPv4 and IPv6 socket addresses in the Linux
// and Windows form, with the family in native byte order, and in the macOS form, with
// the length in the first byte and the family in the second, and zeroes the bytes past
// the address. dns_source_matches takes the address build_dns_sockaddr wrote and
// refuses another port, another address, another family and a shorter source, and an
// unspecified server address matches any source address of its family at the port.
//
test "build_dns_sockaddr and dns_source_matches lay out socket addresses" {
    const ipv4 = platform.parse_dns_server_address("192.0.2.53").?;
    var address: [28]u8 = [1]u8{'x'} ** 28;
    try testing.expectEqual(
        @as(u32, 16),
        platform.build_dns_sockaddr(&ipv4, 53, 2, false, &address),
    );
    try testing.expectEqualSlices(u8, &.{ 2, 0, 0, 53, 192, 0, 2, 53 }, address[0..8]);
    try testing.expectEqualSlices(u8, &std.mem.zeroes([20]u8), address[8..]);
    try testing.expect(platform.dns_source_matches(&ipv4, 53, 2, false, address[0..16]));
    try testing.expect(!platform.dns_source_matches(&ipv4, 54, 2, false, address[0..16]));
    try testing.expect(!platform.dns_source_matches(&ipv4, 53, 10, false, address[0..16]));
    try testing.expect(!platform.dns_source_matches(&ipv4, 53, 2, false, address[0..8]));
    var other = address;
    other[7] = 54;
    try testing.expect(!platform.dns_source_matches(&ipv4, 53, 2, false, other[0..16]));

    const ipv6 = platform.parse_dns_server_address("fe80::1%3").?;
    try testing.expectEqual(
        @as(u32, 28),
        platform.build_dns_sockaddr(&ipv6, 5353, 30, true, &address),
    );
    try testing.expectEqualSlices(u8, &.{ 28, 30, 0x14, 0xe9 }, address[0..4]);
    try testing.expectEqualSlices(u8, &std.mem.zeroes([4]u8), address[4..8]);
    try testing.expectEqualSlices(u8, &ipv6.address, address[8..24]);
    try testing.expectEqual(@as(u8, 3), address[24]);
    try testing.expect(platform.dns_source_matches(&ipv6, 5353, 30, true, &address));
    var other_scope = address;
    other_scope[24] = 4;
    try testing.expect(!platform.dns_source_matches(&ipv6, 5353, 30, true, &other_scope));

    const unspecified = platform.parse_dns_server_address("0.0.0.0").?;
    try testing.expect(platform.dns_source_matches(&unspecified, 53, 2, false, other[0..16]));
    try testing.expect(!platform.dns_source_matches(&unspecified, 54, 2, false, other[0..16]));
}

//
// Checks the dns_exchange wait helpers: the deadline is the start plus the timeout in
// nanoseconds, held at the largest u64, and the remaining time runs down to zero at
// the deadline and stays there.
//
test "dns deadline and remaining helpers measure the wait" {
    try testing.expectEqual(
        @as(u64, 1_500_000_000),
        platform.dns_deadline_nanoseconds(1_000_000_000, 500),
    );
    try testing.expectEqual(
        @as(u64, 7),
        platform.dns_deadline_nanoseconds(7, 0),
    );
    try testing.expectEqual(
        std.math.maxInt(u64),
        platform.dns_deadline_nanoseconds(std.math.maxInt(u64) - 1, 500),
    );
    try testing.expectEqual(
        @as(u64, 250),
        platform.dns_remaining_nanoseconds(1000, 750),
    );
    try testing.expectEqual(@as(u64, 0), platform.dns_remaining_nanoseconds(1000, 1000));
    try testing.expectEqual(@as(u64, 0), platform.dns_remaining_nanoseconds(1000, 1001));
}

//
// Checks dns_exchange refuses server text that is not a numeric address, an empty
// query and an empty response buffer with the invalid argument error, -22, on a Linux
// platform record, without sending anything.
//
test "dns_exchange refuses invalid arguments" {
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .linux, @ptrFromInt(@alignOf(u64)));
    var response: [64]u8 = undefined;
    try testing.expectEqual(
        @as(i64, -22),
        platform.dns_exchange(&record, "localhost", 53, "query", &response, 100),
    );
    try testing.expectEqual(
        @as(i64, -22),
        platform.dns_exchange(&record, "127.0.0.1", 53, "", &response, 100),
    );
    try testing.expectEqual(
        @as(i64, -22),
        platform.dns_exchange(&record, "127.0.0.1", 53, "query", response[0..0], 100),
    );
}

//
// Checks the child request helpers: which requests are valid, the PATH value of an
// environment, the candidate paths the file lookup tries with a slash in the name, a
// PATH list, an empty PATH element, an empty PATH and no PATH at all, the packed form
// execve is given and the wait status decoding for an exit and a signal.
//
test "child request helpers" {
    const stdio = [_]platform.ChildStdio{
        .{
            .kind = .pipe,
        },
        .{
            .kind = .pipe,
        },
        .{
            .kind = .ignore,
        },
    };
    const request: platform.ChildRequest = .{
        .file = "echo",
        .arguments = &.{ "echo", "hello" },
        .environment = &.{"PATH=/bin:/usr/bin"},
        .cwd = "/tmp",
        .stdio = &stdio,
    };
    try testing.expect(platform.__child_request_valid(&request));
    try testing.expectEqual(@as(u32, 2), platform.__child_argument_count(&request));
    try testing.expectEqualStrings(
        "/bin:/usr/bin",
        platform.__child_path_value(request.environment.?).?,
    );
    try testing.expect(platform.__child_path_value(&.{"PATHX=/bin"}) == null);
    try testing.expect(platform.__child_path_value(&.{}) == null);

    var invalid = request;
    invalid.file = "";
    try testing.expect(!platform.__child_request_valid(&invalid));
    invalid = request;
    invalid.arguments = &.{"a\x00b"};
    try testing.expect(!platform.__child_request_valid(&invalid));
    const many_stdio = [_]platform.ChildStdio{.{
        .kind = .ignore,
    }} ** 65;
    invalid = request;
    invalid.stdio = &many_stdio;
    try testing.expect(!platform.__child_request_valid(&invalid));
    const bad_descriptor = [_]platform.ChildStdio{.{
        .kind = .descriptor,
    }};
    invalid = request;
    invalid.stdio = &bad_descriptor;
    try testing.expect(!platform.__child_request_valid(&invalid));

    var buffer: [256]u8 = undefined;
    try testing.expectEqual(
        @as(u32, 1),
        platform.__child_candidate_count("/bin/echo", "/usr/bin"),
    );
    try testing.expectEqualStrings(
        "/bin/echo",
        platform.__child_candidate("/bin/echo", "/usr/bin", 0, &buffer).?,
    );
    try testing.expect(platform.__child_candidate("/bin/echo", "/usr/bin", 1, &buffer) == null);
    try testing.expectEqual(
        @as(u32, 3),
        platform.__child_candidate_count("echo", "/bin::/usr/bin"),
    );
    try testing.expectEqualStrings(
        "/bin/echo",
        platform.__child_candidate("echo", "/bin::/usr/bin", 0, &buffer).?,
    );
    try testing.expectEqualStrings(
        "echo",
        platform.__child_candidate("echo", "/bin::/usr/bin", 1, &buffer).?,
    );
    try testing.expectEqualStrings(
        "/usr/bin/echo",
        platform.__child_candidate("echo", "/bin::/usr/bin", 2, &buffer).?,
    );
    try testing.expect(platform.__child_candidate("echo", "/bin", 1, &buffer) == null);
    try testing.expectEqual(@as(u32, 1), platform.__child_candidate_count("echo", ""));
    try testing.expectEqualStrings(
        "echo",
        platform.__child_candidate("echo", "", 0, &buffer).?,
    );
    try testing.expectEqual(@as(u32, 2), platform.__child_candidate_count("echo", null));
    try testing.expectEqualStrings(
        "/bin/echo",
        platform.__child_candidate("echo", null, 0, &buffer).?,
    );
    try testing.expectEqualStrings(
        "/usr/bin/echo",
        platform.__child_candidate("echo", null, 1, &buffer).?,
    );

    var memory: [4096]u8 align(8) = undefined;
    const entries = request.environment.?;
    try testing.expect(platform.__child_packed_length(&request, entries) <= memory.len);
    var packed_request: platform.ChildPacked = undefined;
    platform.__child_pack(&memory, &request, entries, &packed_request);
    try testing.expectEqualStrings("echo", std.mem.span(packed_request.file));
    try testing.expectEqualStrings("echo", std.mem.span(packed_request.arguments[0].?));
    try testing.expectEqualStrings("hello", std.mem.span(packed_request.arguments[1].?));
    try testing.expect(packed_request.arguments[2] == null);
    try testing.expectEqualStrings("/bin/sh", std.mem.span(packed_request.shell_arguments[0].?));
    try testing.expect(packed_request.shell_arguments[1] == null);
    try testing.expectEqualStrings("hello", std.mem.span(packed_request.shell_arguments[2].?));
    try testing.expectEqualStrings(
        "PATH=/bin:/usr/bin",
        std.mem.span(packed_request.environment[0].?),
    );
    try testing.expect(packed_request.environment[1] == null);
    try testing.expectEqualStrings("/tmp", std.mem.span(packed_request.cwd.?));
    try testing.expectEqualStrings("/bin:/usr/bin", packed_request.path_value.?);
    try testing.expect(packed_request.candidate_capacity > "/usr/bin/echo".len);

    var exit: platform.ChildExit = undefined;
    platform.__child_exit_from_status(3 << 8, &exit);
    try testing.expect(exit.exited);
    try testing.expectEqual(@as(i32, 3), exit.code);
    try testing.expectEqual(@as(u32, 0), exit.signal);
    platform.__child_exit_from_status(9, &exit);
    try testing.expect(!exit.exited);
    try testing.expectEqual(@as(i32, 0), exit.code);
    try testing.expectEqual(@as(u32, 9), exit.signal);
    platform.__child_exit_from_status(0, &exit);
    try testing.expect(exit.exited);
    try testing.expectEqual(@as(i32, 0), exit.code);
}

//
// Reads descriptor `fd` of `record` until the end of the pipe and returns the bytes
// read into `buffer`, for the child process test below.
//
fn child_test_read_all(record: *platform.Platform, fd: i64, buffer: []u8) []u8 {
    var length: u32 = 0;
    while (length < buffer.len) {
        var count: u32 = 0;
        const result = platform.file_read(record, fd, buffer[length..], -1, &count);
        if (result != 0 or count == 0) {
            break;
        }
        length += count;
    }
    return buffer[0..length];
}

//
// Checks child_spawn, child_wait and child_set_nonblocking on this Linux machine:
// running /bin/echo with a pipe for its output, looking a program up in the PATH of
// the environment given, passing an environment entry and an exit code back, reporting
// a missing program and a missing working directory from child_spawn itself, writing
// to a child's standard input and to an extra descriptor, a nonblocking pipe read with
// no data ready reporting EAGAIN, ending a child with a signal, writing to a
// descriptor given as a standard stream and running a detached child.
//
test "child process functions work on Linux" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .linux, @ptrFromInt(@alignOf(u64)));
    const pipes = [_]platform.ChildStdio{
        .{
            .kind = .pipe,
        },
        .{
            .kind = .pipe,
        },
        .{
            .kind = .pipe,
        },
    };
    var spawned: platform.ChildSpawned = undefined;
    var exit: platform.ChildExit = undefined;
    var buffer: [256]u8 = undefined;

    const echo_request: platform.ChildRequest = .{
        .file = "/bin/echo",
        .arguments = &.{ "/bin/echo", "a b" },
        .environment = null,
        .cwd = null,
        .stdio = &pipes,
    };
    try testing.expectEqual(@as(i32, 0), platform.child_spawn(&record, &echo_request, &spawned));
    try testing.expect(spawned.pid > 0);
    try testing.expect(spawned.descriptors[0] >= 0);
    try testing.expect(spawned.descriptors[1] >= 0);
    try testing.expectEqual(@as(i64, -1), spawned.descriptors[3]);
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[0]));
    try testing.expectEqualStrings(
        "a b\n",
        child_test_read_all(&record, spawned.descriptors[1], &buffer),
    );
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[1]));
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[2]));
    try testing.expectEqual(@as(i32, 0), platform.child_wait(&record, spawned.pid, true, &exit));
    try testing.expect(exit.exited);
    try testing.expectEqual(@as(i32, 0), exit.code);
    try testing.expectEqual(
        @as(i32, 10),
        platform.child_wait(&record, spawned.pid, true, &exit),
    );

    const shell_request: platform.ChildRequest = .{
        .file = "sh",
        .arguments = &.{ "sh", "-c", "echo $JSN_CHILD_TEST; exit 3" },
        .environment = &.{ "PATH=/bin:/usr/bin", "JSN_CHILD_TEST=from-env" },
        .cwd = "/tmp",
        .stdio = &pipes,
    };
    try testing.expectEqual(@as(i32, 0), platform.child_spawn(&record, &shell_request, &spawned));
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[0]));
    try testing.expectEqualStrings(
        "from-env\n",
        child_test_read_all(&record, spawned.descriptors[1], &buffer),
    );
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[1]));
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[2]));
    try testing.expectEqual(@as(i32, 0), platform.child_wait(&record, spawned.pid, true, &exit));
    try testing.expect(exit.exited);
    try testing.expectEqual(@as(i32, 3), exit.code);

    const missing_request: platform.ChildRequest = .{
        .file = "/no-such-program-xyz",
        .arguments = &.{"/no-such-program-xyz"},
        .environment = null,
        .cwd = null,
        .stdio = &pipes,
    };
    try testing.expectEqual(
        @as(i32, 2),
        platform.child_spawn(&record, &missing_request, &spawned),
    );
    try testing.expectEqual(@as(i64, 0), spawned.pid);
    try testing.expectEqual(@as(i64, -1), spawned.descriptors[1]);
    const missing_path_request: platform.ChildRequest = .{
        .file = "no-such-program-xyz",
        .arguments = &.{"no-such-program-xyz"},
        .environment = &.{"PATH=/bin:/usr/bin"},
        .cwd = null,
        .stdio = &pipes,
    };
    try testing.expectEqual(
        @as(i32, 2),
        platform.child_spawn(&record, &missing_path_request, &spawned),
    );
    try testing.expectEqual(@as(i64, 0), spawned.pid);
    const bad_cwd_request: platform.ChildRequest = .{
        .file = "/bin/true",
        .arguments = &.{"/bin/true"},
        .environment = null,
        .cwd = "/no-such-directory-xyz",
        .stdio = &pipes,
    };
    try testing.expectEqual(
        @as(i32, 2),
        platform.child_spawn(&record, &bad_cwd_request, &spawned),
    );
    try testing.expectEqual(@as(i64, 0), spawned.pid);

    const extra_pipes = [_]platform.ChildStdio{
        .{
            .kind = .pipe,
        },
        .{
            .kind = .pipe,
        },
        .{
            .kind = .ignore,
        },
        .{
            .kind = .pipe,
        },
    };
    const extra_request: platform.ChildRequest = .{
        .file = "/bin/sh",
        .arguments = &.{ "/bin/sh", "-c", "read line <&3; echo got:$line" },
        .environment = null,
        .cwd = null,
        .stdio = &extra_pipes,
    };
    try testing.expectEqual(@as(i32, 0), platform.child_spawn(&record, &extra_request, &spawned));
    var count: u32 = 0;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_write(&record, spawned.descriptors[3], "hi\n", -1, &count),
    );
    try testing.expectEqual(@as(u32, 3), count);
    try testing.expectEqualStrings(
        "got:hi\n",
        child_test_read_all(&record, spawned.descriptors[1], &buffer),
    );
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[0]));
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[1]));
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[3]));
    try testing.expectEqual(@as(i32, 0), platform.child_wait(&record, spawned.pid, true, &exit));
    try testing.expect(exit.exited);
    try testing.expectEqual(@as(i32, 0), exit.code);

    const cat_request: platform.ChildRequest = .{
        .file = "/bin/cat",
        .arguments = &.{"/bin/cat"},
        .environment = null,
        .cwd = null,
        .stdio = &pipes,
    };
    try testing.expectEqual(@as(i32, 0), platform.child_spawn(&record, &cat_request, &spawned));
    try testing.expectEqual(
        @as(i32, 1),
        platform.child_wait(&record, spawned.pid, false, &exit),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.child_set_nonblocking(&record, spawned.descriptors[1], true),
    );
    try testing.expectEqual(
        @as(i32, 11),
        platform.file_read(&record, spawned.descriptors[1], &buffer, -1, &count),
    );
    try testing.expectEqual(@as(u32, 0), count);
    try testing.expectEqual(
        @as(i32, 0),
        platform.child_set_nonblocking(&record, spawned.descriptors[1], false),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_write(&record, spawned.descriptors[0], "x\n", -1, &count),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_read(&record, spawned.descriptors[1], buffer[0..2], -1, &count),
    );
    try testing.expectEqualStrings("x\n", buffer[0..count]);
    try testing.expect(platform.kill_process(&record, spawned.pid, 9) == null);
    try testing.expectEqual(@as(i32, 0), platform.child_wait(&record, spawned.pid, true, &exit));
    try testing.expect(!exit.exited);
    try testing.expectEqual(@as(u32, 9), exit.signal);
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[0]));
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[1]));
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, spawned.descriptors[2]));

    var path_buffer: [256]u8 = undefined;
    const file_path = try std.fmt.bufPrint(
        &path_buffer,
        "tmp/jsn-platform-child-test-{d}.txt",
        .{platform.process_id(&record)},
    );
    _ = platform.file_mkdir(&record, "tmp", 0o777);
    _ = platform.file_unlink(&record, file_path);
    var file_fd: i64 = -1;
    const create_flags = platform.file_open_read | platform.file_open_write |
        platform.file_open_create | platform.file_open_exclusive;
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_open(&record, file_path, create_flags, 0o644, &file_fd),
    );
    const descriptor_stdio = [_]platform.ChildStdio{
        .{
            .kind = .ignore,
        },
        .{
            .kind = .descriptor,
            .descriptor = file_fd,
        },
        .{
            .kind = .ignore,
        },
    };
    const descriptor_request: platform.ChildRequest = .{
        .file = "/bin/echo",
        .arguments = &.{ "/bin/echo", "to-file" },
        .environment = null,
        .cwd = null,
        .stdio = &descriptor_stdio,
        .detached = true,
    };
    try testing.expectEqual(
        @as(i32, 0),
        platform.child_spawn(&record, &descriptor_request, &spawned),
    );
    try testing.expectEqual(@as(i64, -1), spawned.descriptors[1]);
    try testing.expectEqual(@as(i32, 0), platform.child_wait(&record, spawned.pid, true, &exit));
    try testing.expect(exit.exited);
    try testing.expectEqual(
        @as(i32, 0),
        platform.file_read(&record, file_fd, &buffer, 0, &count),
    );
    try testing.expectEqualStrings("to-file\n", buffer[0..count]);
    try testing.expectEqual(@as(i32, 0), platform.file_close(&record, file_fd));
    try testing.expectEqual(@as(i32, 0), platform.file_unlink(&record, file_path));
}


//
// Checks __socket_parse_numeric reads the numeric host forms getaddrinfo accepts: dotted
// decimal, the short inet_aton forms, octal and hexadecimal parts, IPv6 with compression
// and a dotted tail, and a zone as a number or an interface name, and refuses a name, a
// part past its range, a second compression and a zone on an IPv4 address.
//
test "__socket_parse_numeric reads numeric hosts" {
    const dotted = platform.__socket_parse_numeric("127.0.0.1", 80).?;
    try testing.expectEqual(@as(u32, 4), dotted.endpoint.family);
    try testing.expectEqual(@as(u32, 80), dotted.endpoint.port);
    try testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, dotted.endpoint.bytes[0..4]);
    try testing.expectEqualStrings("", dotted.scope_name);
    const short = platform.__socket_parse_numeric("127.1", 0).?;
    try testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, short.endpoint.bytes[0..4]);
    const whole = platform.__socket_parse_numeric("2130706433", 0).?;
    try testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, whole.endpoint.bytes[0..4]);
    const hexadecimal = platform.__socket_parse_numeric("0x7f.1", 0).?;
    try testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, hexadecimal.endpoint.bytes[0..4]);
    const octal = platform.__socket_parse_numeric("0177.0.0.01", 0).?;
    try testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, octal.endpoint.bytes[0..4]);
    const loopback = platform.__socket_parse_numeric("::1", 443).?;
    try testing.expectEqual(@as(u32, 6), loopback.endpoint.family);
    try testing.expectEqual(@as(u8, 1), loopback.endpoint.bytes[15]);
    const mapped = platform.__socket_parse_numeric("::ffff:192.0.2.1", 0).?;
    try testing.expectEqualSlices(
        u8,
        &.{ 0xff, 0xff, 192, 0, 2, 1 },
        mapped.endpoint.bytes[10..16],
    );
    const zoned = platform.__socket_parse_numeric("fe80::1%3", 0).?;
    try testing.expectEqual(@as(u32, 3), zoned.endpoint.scope_id);
    const named_zone = platform.__socket_parse_numeric("fe80::1%lo", 0).?;
    try testing.expectEqualStrings("lo", named_zone.scope_name);
    try testing.expect(platform.__socket_parse_numeric("example.com", 0) == null);
    try testing.expect(platform.__socket_parse_numeric("999.1.1.1", 0) == null);
    try testing.expect(platform.__socket_parse_numeric("1.2.3.4.5", 0) == null);
    try testing.expect(platform.__socket_parse_numeric("1::2::3", 0) == null);
    try testing.expect(platform.__socket_parse_numeric("12345::", 0) == null);
    try testing.expect(platform.__socket_parse_numeric("127.0.0.1%lo", 0) == null);
    try testing.expect(platform.__socket_parse_numeric("fe80::1%", 0) == null);
}

//
// Checks __socket_endpoint_valid accepts the endpoints of each family and refuses a
// family it does not know, a port and flow label past their fields, an empty path where
// one is needed, a path past the field and a zero byte inside a path, while allowing
// the empty path of a socket with no name and a leading zero byte of an abstract path.
//
test "__socket_endpoint_valid checks each family" {
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 4;
    endpoint.port = 65535;
    try testing.expect(platform.__socket_endpoint_valid(&endpoint, false));
    endpoint.port = 65536;
    try testing.expect(!platform.__socket_endpoint_valid(&endpoint, false));
    endpoint.family = 6;
    endpoint.port = 80;
    endpoint.flowlabel = 0x000f_ffff;
    try testing.expect(platform.__socket_endpoint_valid(&endpoint, false));
    endpoint.flowlabel += 1;
    try testing.expect(!platform.__socket_endpoint_valid(&endpoint, false));
    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    try testing.expect(!platform.__socket_endpoint_valid(&endpoint, false));
    try testing.expect(platform.__socket_endpoint_valid(&endpoint, true));
    @memcpy(endpoint.path[0..4], "/tmp");
    endpoint.path_length = 4;
    try testing.expect(platform.__socket_endpoint_valid(&endpoint, false));
    endpoint.path[2] = 0;
    try testing.expect(!platform.__socket_endpoint_valid(&endpoint, false));
    endpoint.path[0] = 0;
    endpoint.path[2] = 'x';
    try testing.expect(platform.__socket_endpoint_valid(&endpoint, false));
    endpoint.path_length = 109;
    try testing.expect(!platform.__socket_endpoint_valid(&endpoint, false));
    endpoint.family = 5;
    endpoint.path_length = 0;
    try testing.expect(!platform.__socket_endpoint_valid(&endpoint, true));
}

//
// Checks the host name helpers: __socket_name_valid takes labels of letters, digits,
// hyphens and underscores with one trailing dot, and refuses an empty label, a label
// starting or ending with a hyphen, a byte past ASCII and a name past 253 bytes;
// __socket_name_equal ignores case and one trailing dot on either side.
//
test "host name validation and comparison" {
    try testing.expect(platform.__socket_name_valid("example.com"));
    try testing.expect(platform.__socket_name_valid("a-b_c.example."));
    try testing.expect(platform.__socket_name_valid("localhost"));
    try testing.expect(!platform.__socket_name_valid(""));
    try testing.expect(!platform.__socket_name_valid(".example.com"));
    try testing.expect(!platform.__socket_name_valid("example..com"));
    try testing.expect(!platform.__socket_name_valid("-example.com"));
    try testing.expect(!platform.__socket_name_valid("example-.com"));
    try testing.expect(!platform.__socket_name_valid("exam ple.com"));
    try testing.expect(!platform.__socket_name_valid("caf\xc3\xa9.example"));
    var long_name: [254]u8 = [_]u8{'a'} ** 254;
    long_name[63] = '.';
    long_name[127] = '.';
    long_name[191] = '.';
    try testing.expect(!platform.__socket_name_valid(&long_name));
    try testing.expect(platform.__socket_name_equal("Example.COM.", "example.com"));
    try testing.expect(platform.__socket_name_equal("localhost", "LOCALHOST."));
    try testing.expect(!platform.__socket_name_equal("example.com", "example.org"));
    try testing.expect(!platform.__socket_name_equal("example.com", "ample.com"));
}

//
// Checks __socket_resolve_arguments gives the documented EAI error for an empty host, a
// port past 65535, a family hint it does not take and no room for an endpoint, and zero
// for arguments a lookup can use.
//
test "__socket_resolve_arguments checks the lookup arguments" {
    try testing.expectEqual(@as(i32, 0), platform.__socket_resolve_arguments("a", 80, 0, 1));
    try testing.expectEqual(@as(i32, -2), platform.__socket_resolve_arguments("", 80, 0, 1));
    try testing.expectEqual(@as(i32, -8), platform.__socket_resolve_arguments("a", 65536, 0, 1));
    try testing.expectEqual(@as(i32, -6), platform.__socket_resolve_arguments("a", 80, 5, 1));
    try testing.expectEqual(@as(i32, -22), platform.__socket_resolve_arguments("a", 80, 0, 0));
}

//
// Checks the poll translation of Linux and macOS: wanted bits become POLLIN and POLLOUT,
// and revents become the ready bits, with a hangup both readable and in error and an
// invalid descriptor in error alone.
//
test "socket poll events and readiness translate" {
    try testing.expectEqual(@as(i16, 0), platform.__socket_poll_events(0));
    try testing.expectEqual(
        @as(i16, 0x0001),
        platform.__socket_poll_events(platform.socket_poll_read),
    );
    try testing.expectEqual(
        @as(i16, 0x0005),
        platform.__socket_poll_events(
            platform.socket_poll_read | platform.socket_poll_write,
        ),
    );
    try testing.expectEqual(
        @as(i16, 0),
        platform.__socket_poll_events(platform.socket_poll_error),
    );
    try testing.expectEqual(@as(u32, 0), platform.__socket_poll_ready(0));
    try testing.expectEqual(
        platform.socket_poll_read,
        platform.__socket_poll_ready(0x0001),
    );
    try testing.expectEqual(
        platform.socket_poll_write,
        platform.__socket_poll_ready(0x0004),
    );
    try testing.expectEqual(
        platform.socket_poll_read | platform.socket_poll_error,
        platform.__socket_poll_ready(0x0010),
    );
    try testing.expectEqual(
        platform.socket_poll_error,
        platform.__socket_poll_ready(0x0020),
    );
    try testing.expectEqual(
        platform.socket_poll_read | platform.socket_poll_write |
            platform.socket_poll_error,
        platform.__socket_poll_ready(0x0001 | 0x0004 | 0x0008),
    );
}

//
// Checks __socket_endpoint_add adds an endpoint once, refuses a second copy of it and
// drops an endpoint past the room given.
//
test "__socket_endpoint_add adds each endpoint once" {
    var out: [2]platform.SocketEndpoint = undefined;
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 4;
    endpoint.port = 80;
    endpoint.bytes[0] = 127;
    endpoint.bytes[3] = 1;
    var count = platform.__socket_endpoint_add(&out, 0, &endpoint);
    try testing.expectEqual(@as(u32, 1), count);
    count = platform.__socket_endpoint_add(&out, count, &endpoint);
    try testing.expectEqual(@as(u32, 1), count);
    endpoint.bytes[3] = 2;
    count = platform.__socket_endpoint_add(&out, count, &endpoint);
    try testing.expectEqual(@as(u32, 2), count);
    endpoint.bytes[3] = 3;
    count = platform.__socket_endpoint_add(&out, count, &endpoint);
    try testing.expectEqual(@as(u32, 2), count);
    try testing.expectEqual(@as(u8, 2), out[1].bytes[3]);
}

//
// Checks the socket functions on this Linux machine over loopback TCP and a Unix domain
// socket: binding to port 0 and reading the chosen port back, connecting, accepting,
// writing and reading both ways, the local and remote endpoints, the socket options,
// shutdown giving the other end the end of the stream, poll reporting readiness and a
// timeout with no readiness, and socket_resolve answering a numeric host and localhost
// without a name server. The Unix domain socket is bound in tmp/ and removed after.
//
test "socket functions work over loopback and a unix socket" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .linux, @ptrFromInt(@alignOf(u64)));

    const listener = platform.socket_open(&record, 4);
    try testing.expect(listener >= 0);
    defer _ = platform.socket_close(&record, listener);
    var bind_endpoint = std.mem.zeroes(platform.SocketEndpoint);
    bind_endpoint.family = 4;
    bind_endpoint.bytes[0] = 127;
    bind_endpoint.bytes[3] = 1;
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_bind(&record, listener, &bind_endpoint, true, false),
    );
    try testing.expectEqual(@as(i32, 0), platform.socket_listen(&record, listener, 16));
    var local: platform.SocketEndpoint = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_local_endpoint(&record, listener, &local),
    );
    try testing.expect(local.port > 0);
    try testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, local.bytes[0..4]);

    var accepted_endpoint: platform.SocketEndpoint = undefined;
    try testing.expectEqual(
        @as(i64, -11),
        platform.socket_accept(&record, listener, &accepted_endpoint),
    );

    const client = platform.socket_open(&record, 4);
    try testing.expect(client >= 0);
    defer _ = platform.socket_close(&record, client);
    const connect_result = platform.socket_connect(&record, client, &local);
    try testing.expect(connect_result == 0 or connect_result == -115);
    if (connect_result == -115) {
        var polls: [1]platform.SocketPoll = .{.{
            .handle = client,
            .wanted = platform.socket_poll_write,
            .ready = 0,
        }};
        try testing.expectEqual(@as(i32, 0), platform.socket_poll(&record, &polls, 5000));
        try testing.expect(polls[0].ready & platform.socket_poll_write != 0);
        try testing.expectEqual(@as(i32, 0), platform.socket_connect_error(&record, client));
    }
    var listener_polls: [1]platform.SocketPoll = .{.{
        .handle = listener,
        .wanted = platform.socket_poll_read,
        .ready = 0,
    }};
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_poll(&record, &listener_polls, 5000),
    );
    try testing.expect(listener_polls[0].ready & platform.socket_poll_read != 0);
    const server = platform.socket_accept(&record, listener, &accepted_endpoint);
    try testing.expect(server >= 0);
    defer _ = platform.socket_close(&record, server);
    try testing.expectEqual(@as(u32, 4), accepted_endpoint.family);
    var remote: platform.SocketEndpoint = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_remote_endpoint(&record, client, &remote),
    );
    try testing.expectEqual(local.port, remote.port);

    try testing.expectEqual(@as(i32, 0), platform.socket_set_no_delay(&record, client, true));
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_set_keep_alive(&record, client, true, 60),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_set_type_of_service(&record, client, 0x10),
    );
    try testing.expectEqual(@as(i32, 0x10), platform.socket_type_of_service(&record, client));

    try testing.expectEqual(@as(i64, 5), platform.socket_write(&record, client, "hello"));
    var server_polls: [1]platform.SocketPoll = .{.{
        .handle = server,
        .wanted = platform.socket_poll_read,
        .ready = 0,
    }};
    try testing.expectEqual(@as(i32, 0), platform.socket_poll(&record, &server_polls, 5000));
    try testing.expect(server_polls[0].ready & platform.socket_poll_read != 0);
    var read_buffer: [64]u8 = undefined;
    try testing.expectEqual(
        @as(i64, 5),
        platform.socket_read(&record, server, &read_buffer),
    );
    try testing.expectEqualStrings("hello", read_buffer[0..5]);
    try testing.expectEqual(@as(i64, -11), platform.socket_read(&record, server, &read_buffer));

    var timeout_polls: [1]platform.SocketPoll = .{.{
        .handle = server,
        .wanted = platform.socket_poll_read,
        .ready = 99,
    }};
    try testing.expectEqual(@as(i32, 0), platform.socket_poll(&record, &timeout_polls, 10));
    try testing.expectEqual(@as(u32, 0), timeout_polls[0].ready);

    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_shutdown(&record, client, false, true),
    );
    try testing.expectEqual(@as(i32, 0), platform.socket_poll(&record, &server_polls, 5000));
    try testing.expectEqual(
        @as(i64, 0),
        platform.socket_read(&record, server, &read_buffer),
    );

    var resolved: [4]platform.SocketEndpoint = undefined;
    var resolved_count: u32 = 0;
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_resolve(&record, "127.0.0.1", 8080, 0, &resolved, &resolved_count),
    );
    try testing.expectEqual(@as(u32, 1), resolved_count);
    try testing.expectEqual(@as(u32, 8080), resolved[0].port);
    try testing.expectEqual(
        @as(i32, -2),
        platform.socket_resolve(&record, "127.0.0.1", 80, 6, &resolved, &resolved_count),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_resolve(&record, "localhost", 80, 4, &resolved, &resolved_count),
    );
    try testing.expect(resolved_count >= 1);
    try testing.expectEqual(@as(u32, 4), resolved[0].family);

    _ = platform.file_mkdir(&record, "tmp", 0o777);
    var path_buffer: [256]u8 = undefined;
    const socket_path = try std.fmt.bufPrint(
        &path_buffer,
        "tmp/jsn-platform-socket-test-{d}.sock",
        .{platform.process_id(&record)},
    );
    _ = platform.file_unlink(&record, socket_path);
    const unix_listener = platform.socket_open(&record, 0);
    try testing.expect(unix_listener >= 0);
    defer _ = platform.socket_close(&record, unix_listener);
    var unix_endpoint = std.mem.zeroes(platform.SocketEndpoint);
    unix_endpoint.family = 0;
    @memcpy(unix_endpoint.path[0..socket_path.len], socket_path);
    unix_endpoint.path_length = @intCast(socket_path.len);
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_bind(&record, unix_listener, &unix_endpoint, false, false),
    );
    try testing.expectEqual(@as(i32, 0), platform.socket_listen(&record, unix_listener, 4));
    const unix_client = platform.socket_open(&record, 0);
    try testing.expect(unix_client >= 0);
    defer _ = platform.socket_close(&record, unix_client);
    const unix_connect = platform.socket_connect(&record, unix_client, &unix_endpoint);
    try testing.expect(unix_connect == 0 or unix_connect == -115);
    var unix_accepted_endpoint: platform.SocketEndpoint = undefined;
    var unix_server: i64 = -11;
    var accept_attempts: u32 = 0;
    while (unix_server == -11 and accept_attempts < 100) {
        var polls: [1]platform.SocketPoll = .{.{
            .handle = unix_listener,
            .wanted = platform.socket_poll_read,
            .ready = 0,
        }};
        try testing.expectEqual(@as(i32, 0), platform.socket_poll(&record, &polls, 100));
        unix_server = platform.socket_accept(
            &record,
            unix_listener,
            &unix_accepted_endpoint,
        );
        accept_attempts += 1;
    }
    try testing.expect(unix_server >= 0);
    defer _ = platform.socket_close(&record, unix_server);
    try testing.expectEqual(@as(i64, 4), platform.socket_write(&record, unix_client, "ping"));
    var unix_polls: [1]platform.SocketPoll = .{.{
        .handle = unix_server,
        .wanted = platform.socket_poll_read,
        .ready = 0,
    }};
    try testing.expectEqual(@as(i32, 0), platform.socket_poll(&record, &unix_polls, 5000));
    try testing.expectEqual(
        @as(i64, 4),
        platform.socket_read(&record, unix_server, &read_buffer),
    );
    try testing.expectEqualStrings("ping", read_buffer[0..4]);
    var unix_local: platform.SocketEndpoint = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform.socket_local_endpoint(&record, unix_listener, &unix_local),
    );
    try testing.expectEqualStrings(socket_path, unix_local.path[0..unix_local.path_length]);
    try testing.expectEqual(@as(i32, 0), platform.file_unlink(&record, socket_path));
}
