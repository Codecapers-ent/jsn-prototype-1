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
