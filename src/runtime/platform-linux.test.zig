//
// Tests platform-linux.zig.
//

const std = @import("std");
const builtin = @import("builtin");
const platform_linux = @import("platform-linux.zig");

//
// Checks process_id gives the id the test process has.
//
test "process_id gives the process's id" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    try std.testing.expectEqual(@as(u32, @intCast(std.os.linux.getpid())), platform_linux.process_id());
}

const platform = @import("platform.zig");

const testing = std.testing;

//
// Checks find_environment_value matches whole names in /proc/self/environ text, takes the
// first match and gives an empty value for "NAME=".
//
test "find_environment_value matches whole names" {
    const text = "PATH=/usr/bin\x00HOME=/root\x00EMPTY=\x00HOME=/other\x00";
    try testing.expectEqualStrings(
        "/usr/bin",
        platform_linux.find_environment_value(text, "PATH").?,
    );
    try testing.expectEqualStrings("/root", platform_linux.find_environment_value(text, "HOME").?);
    try testing.expectEqualStrings("", platform_linux.find_environment_value(text, "EMPTY").?);
    try testing.expect(platform_linux.find_environment_value(text, "HOM") == null);
    try testing.expect(platform_linux.find_environment_value(text, "MISSING") == null);
}

//
// Checks parse_decimal and parse_load_average read the numbers of /proc/uptime and
// /proc/loadavg, and give up on text without a number.
//
test "parse_decimal and parse_load_average read proc numbers" {
    try testing.expectEqual(@as(f64, 9074.03), platform_linux.parse_decimal("9074.03 24991.89").?);
    try testing.expectEqual(@as(f64, 42), platform_linux.parse_decimal("  42").?);
    try testing.expect(platform_linux.parse_decimal("none") == null);
    const averages = platform_linux.parse_load_average("1.37 1.38 1.95 4/447 459738");
    try testing.expectEqual(@as(f64, 1.37), averages[0]);
    try testing.expectEqual(@as(f64, 1.38), averages[1]);
    try testing.expectEqual(@as(f64, 1.95), averages[2]);
    const missing = platform_linux.parse_load_average("");
    try testing.expectEqual(@as(f64, 0), missing[0]);
}

//
// Checks meminfo_value_kibibytes reads the named line of /proc/meminfo text only.
//
test "meminfo_value_kibibytes reads the named line" {
    const text = "MemTotal:        8189820 kB\nMemFree:          126016 kB\n" ++
        "MemAvailable:     833892 kB\n";
    try testing.expectEqual(
        @as(u64, 8189820),
        platform_linux.meminfo_value_kibibytes(text, "MemTotal:").?,
    );
    try testing.expectEqual(
        @as(u64, 833892),
        platform_linux.meminfo_value_kibibytes(text, "MemAvailable:").?,
    );
    try testing.expect(platform_linux.meminfo_value_kibibytes(text, "SwapTotal:") == null);
}

//
// Checks parse_cpu_times converts a /proc/stat processor line's ticks to milliseconds and
// rejects the total line and short lines.
//
test "parse_cpu_times converts ticks to milliseconds" {
    const line = "cpu0 204135 57 62429 627751 6386 0 6366 4453 0 0";
    const times = platform_linux.parse_cpu_times(line, 100).?;
    try testing.expectEqual(@as(u64, 2041350), times.user);
    try testing.expectEqual(@as(u64, 570), times.nice);
    try testing.expectEqual(@as(u64, 624290), times.system);
    try testing.expectEqual(@as(u64, 6277510), times.idle);
    try testing.expectEqual(@as(u64, 0), times.interrupt);
    try testing.expect(platform_linux.parse_cpu_times("cpu  1 2 3 4 5 6 7", 100) == null);
    try testing.expect(platform_linux.parse_cpu_times("cpu0 1 2 3", 100) == null);
    try testing.expectEqual(@as(u32, 12), platform_linux.processor_index_of_stat_line("cpu12 1").?);
    try testing.expect(platform_linux.processor_index_of_stat_line("intr 123") == null);
}

//
// Checks parse_if_inet6_line reads the address, prefix and scope of a /proc/net/if_inet6
// line, giving the interface index as the scope id of a link-local address only.
//
test "parse_if_inet6_line reads address, prefix and scope" {
    var entry: platform.NetworkAddress = undefined;
    const name = platform_linux.parse_if_inet6_line(
        "fe8000000000000070dc7cfffe342ffd 02 40 20 80       host0",
        &entry,
    ).?;
    try testing.expectEqualStrings("host0", name);
    try testing.expectEqualStrings(
        "fe80::70dc:7cff:fe34:2ffd",
        entry.address[0..entry.address_length],
    );
    try testing.expectEqualStrings("ffff:ffff:ffff:ffff::", entry.netmask[0..entry.netmask_length]);
    try testing.expectEqual(@as(u32, 2), entry.scope_id);
    try testing.expectEqual(platform.AddressFamily.ipv6, entry.family);
    const loopback_name = platform_linux.parse_if_inet6_line(
        "00000000000000000000000000000001 01 80 10 80       lo",
        &entry,
    ).?;
    try testing.expectEqualStrings("lo", loopback_name);
    try testing.expectEqualStrings("::1", entry.address[0..entry.address_length]);
    try testing.expectEqual(@as(u32, 0), entry.scope_id);
    try testing.expect(platform_linux.parse_if_inet6_line("nonsense", &entry) == null);
}

//
// Checks parse_passwd_entry finds the line with the user id and reads its fields.
//
test "parse_passwd_entry finds the user id" {
    const text = "root:x:0:0:root:/root:/bin/bash\n" ++
        "daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin\n" ++
        "ashley:x:1000:1000:Ashley:/home/ashley:/bin/zsh\n";
    const entry = platform_linux.parse_passwd_entry(text, 1000).?;
    try testing.expectEqualStrings("ashley", entry.name);
    try testing.expectEqual(@as(u64, 1000), entry.group_id);
    try testing.expectEqualStrings("/home/ashley", entry.home_directory);
    try testing.expectEqualStrings("/bin/zsh", entry.shell);
    try testing.expect(platform_linux.parse_passwd_entry(text, 4242) == null);
}

//
// Checks the live calls on this Linux machine give values of the right kind: names are
// present, memory and uptime are positive, processors and addresses are listed with a
// loopback address among them, the user is named and the priority reads back. The values
// themselves change from machine to machine, so only their kind is checked.
//
test "live platform calls give values of the right kind" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var buffer: [1024]u8 = undefined;
    try testing.expect(platform_linux.host_name(&buffer) != null);
    try testing.expect(platform_linux.system_release(&buffer).?.len > 0);
    try testing.expect(platform_linux.system_version(&buffer).?.len > 0);
    try testing.expect(platform_linux.machine_name(&buffer).?.len > 0);
    try testing.expect(platform_linux.total_memory() > 0);
    try testing.expect(platform_linux.free_memory() > 0);
    try testing.expect(platform_linux.free_memory() <= platform_linux.total_memory());
    try testing.expect(platform_linux.uptime_seconds() > 0);
    const averages = platform_linux.load_average();
    try testing.expect(averages[0] >= 0);
    try testing.expect(platform_linux.available_parallelism() >= 1);
    var cpus: [256]platform.CpuInfo = undefined;
    const cpu_count = platform_linux.cpu_infos(&cpus);
    try testing.expect(cpu_count >= 1);
    try testing.expect(cpus[0].model_length > 0);
    var addresses: [128]platform.NetworkAddress = undefined;
    const address_count = platform_linux.network_addresses(&addresses);
    try testing.expect(address_count >= 1);
    var saw_loopback = false;
    for (addresses[0..address_count]) |*address| {
        try testing.expect(address.interface_name_length > 0);
        try testing.expect(address.address_length > 0);
        try testing.expect(address.netmask_length > 0);
        if (address.internal) {
            saw_loopback = true;
        }
    }
    try testing.expect(saw_loopback);
    var user: platform.UserInfo = undefined;
    if (platform_linux.user_info(&user)) {
        try testing.expect(user.username_length > 0);
        try testing.expect(user.uid >= 0);
    }
    switch (platform_linux.priority_of(0)) {
        .value => |value| {
            try testing.expect(value >= -20);
            try testing.expect(value <= 19);
        },
        .system_error => {
            return error.TestUnexpectedResult;
        },
    }
    try testing.expectEqual(@as(?i32, 22), platform_linux.set_priority(0, 20));
    try testing.expect(platform_linux.environment_variable("PATH", &buffer) != null);
    try testing.expect(
        platform_linux.environment_variable("JSN_NO_SUCH_VARIABLE_4242", &buffer) == null,
    );
}

//
// Checks the argument and environment tables are derived from the initial stack: the
// count first, then the argument pointers, a zero, then the environment pointers. A stack
// whose count is past the limit, or whose argument table is not zero-ended where the
// count says, gives zero addresses.
//
test "initial_stack_pointers derives the tables from the stack" {
    const words = [_]u64{ 2, 0x1000, 0x2000, 0, 0x3000, 0 };
    const pointers = platform_linux.initial_stack_pointers(@intFromPtr(&words));
    try testing.expectEqual(@as(u64, @intFromPtr(&words) + 8), pointers.arguments);
    try testing.expectEqual(@as(u64, @intFromPtr(&words) + 32), pointers.environment);

    const no_arguments = [_]u64{ 0, 0, 0x3000, 0 };
    const empty = platform_linux.initial_stack_pointers(@intFromPtr(&no_arguments));
    try testing.expectEqual(@as(u64, @intFromPtr(&no_arguments) + 8), empty.arguments);
    try testing.expectEqual(@as(u64, @intFromPtr(&no_arguments) + 16), empty.environment);

    const bad_count = [_]u64{ 2_000_000, 0, 0 };
    const refused = platform_linux.initial_stack_pointers(@intFromPtr(&bad_count));
    try testing.expectEqual(@as(u64, 0), refused.arguments);
    try testing.expectEqual(@as(u64, 0), refused.environment);

    const unterminated = [_]u64{ 1, 0x1000, 0x2000, 0 };
    const refused_two = platform_linux.initial_stack_pointers(@intFromPtr(&unterminated));
    try testing.expectEqual(@as(u64, 0), refused_two.arguments);
}

//
// Checks the environment overlay over a starting table: a set variable is read back, an
// added variable follows the starting ones in the count and the entries, a replaced
// variable keeps its starting position with the new value, and a removed variable is
// hidden from the value read, the count and the entries. Counts are checked against the
// count before the test's changes, because the overlay is shared by the test process and
// other tests may have set variables of their own. The names are the test's own, and the
// last state leaves the starting variable present with a value, so no later test reading
// the real environment is affected.
//
test "the environment overlay sets, replaces and removes variables" {
    // The overlay grows its arena with mmap, a Linux system call.
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const first: [*:0]const u8 = "JSN_OVERLAY_FIRST=one";
    const second: [*:0]const u8 = "JSN_OVERLAY_SECOND=two";
    const duplicate: [*:0]const u8 = "JSN_OVERLAY_FIRST=later";
    const table = [_]u64{
        @intFromPtr(first),
        @intFromPtr(second),
        @intFromPtr(duplicate),
        0,
    };
    const environment = @intFromPtr(&table);
    var buffer: [256]u8 = undefined;

    // The duplicate starting entry is hidden: two variables, not three, over whatever
    // the overlay already holds for other names.
    const before = platform_linux.environment_count(environment);
    try testing.expectEqualStrings(
        "one",
        platform_linux.environment_variable_from(
            environment,
            "JSN_OVERLAY_FIRST",
            &buffer,
        ).?,
    );

    // Adding a variable the starting table does not hold.
    try testing.expect(platform_linux.set_environment("JSN_OVERLAY_ADDED", "three"));
    try testing.expectEqual(before + 1, platform_linux.environment_count(environment));
    try testing.expectEqualStrings(
        "three",
        platform_linux.environment_variable_from(
            environment,
            "JSN_OVERLAY_ADDED",
            &buffer,
        ).?,
    );
    const added_entry = platform_linux.environment_at(environment, before, &buffer).?;
    try testing.expectEqualStrings("JSN_OVERLAY_ADDED=three", added_entry);

    // Replacing a starting variable keeps its position and the count.
    try testing.expect(platform_linux.set_environment("JSN_OVERLAY_FIRST", "changed"));
    try testing.expectEqual(before + 1, platform_linux.environment_count(environment));
    try testing.expectEqualStrings(
        "changed",
        platform_linux.environment_variable_from(
            environment,
            "JSN_OVERLAY_FIRST",
            &buffer,
        ).?,
    );

    // Removing the added variable hides it again.
    try testing.expect(platform_linux.set_environment("JSN_OVERLAY_ADDED", null));
    try testing.expectEqual(before, platform_linux.environment_count(environment));
    try testing.expect(
        platform_linux.environment_variable_from(
            environment,
            "JSN_OVERLAY_ADDED",
            &buffer,
        ) == null,
    );

    // Removing a starting variable hides it, and setting it again brings it back.
    try testing.expect(platform_linux.set_environment("JSN_OVERLAY_FIRST", null));
    try testing.expectEqual(before - 1, platform_linux.environment_count(environment));
    try testing.expect(
        platform_linux.environment_variable_from(
            environment,
            "JSN_OVERLAY_FIRST",
            &buffer,
        ) == null,
    );
    try testing.expect(platform_linux.set_environment("JSN_OVERLAY_FIRST", "one"));
    try testing.expectEqual(before, platform_linux.environment_count(environment));

    // Names and values the overlay refuses.
    try testing.expect(!platform_linux.set_environment("", "x"));
    try testing.expect(!platform_linux.set_environment("A=B", "x"));
    try testing.expect(!platform_linux.set_environment("JSN_OVERLAY_BAD", "a\x00b"));

    // An entry that does not fit, and an index past the end.
    var small: [4]u8 = undefined;
    try testing.expect(platform_linux.environment_at(environment, 0, &small) == null);
    try testing.expect(platform_linux.environment_at(environment, 100000, &buffer) == null);
}

//
// Checks the environment source over /proc/self/environ text: entries split on zero
// bytes, empty stretches skipped, and the name of an entry is the part before its first
// '='.
//
test "environment source entries split the environ text" {
    const source: platform_linux.EnvironmentSource = .{
        .table = 0,
        .text = "A=1\x00\x00B=two=2\x00C\x00",
    };
    try testing.expectEqual(@as(u32, 3), platform_linux.environment_source_count(source));
    try testing.expectEqualStrings(
        "A=1",
        platform_linux.environment_source_entry(source, 0).?,
    );
    try testing.expectEqualStrings(
        "B=two=2",
        platform_linux.environment_source_entry(source, 1).?,
    );
    try testing.expect(platform_linux.environment_source_entry(source, 3) == null);
    try testing.expectEqualStrings(
        "B",
        platform_linux.environment_entry_name("B=two=2"),
    );
    try testing.expectEqualStrings("C", platform_linux.environment_entry_name("C"));
}

//
// Checks the process operations against the test process itself on Linux: the executable
// path is absolute, the parent id is read, the ids match the system calls, signal zero
// to this process succeeds and to a process that cannot exist fails, the resource use
// has a resident set size, the mask round-trips and is put back, changing directory to
// "." works and to a missing directory fails with ENOENT, and the standard streams'
// terminal answer is a plain yes or no.
//
test "process operations read this process" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var buffer: [4096]u8 = undefined;
    const path = platform_linux.executable_path(&buffer).?;
    try testing.expect(path.len > 1);
    try testing.expectEqual(@as(u8, '/'), path[0]);
    var small: [2]u8 = undefined;
    try testing.expect(platform_linux.executable_path(&small) == null);

    _ = platform_linux.parent_process_id();
    const ids = platform_linux.process_ids();
    try testing.expectEqual(
        @as(u32, @intCast(std.os.linux.getuid())),
        ids.user,
    );
    try testing.expectEqual(
        @as(u32, @intCast(std.os.linux.getgid())),
        ids.group,
    );

    try testing.expect(platform_linux.kill_process(platform_linux.process_id(), 0) == null);
    try testing.expect(platform_linux.kill_process(0x3fff_ffff, 0) != null);

    const usage = platform_linux.resource_usage();
    try testing.expect(usage.max_rss_kilobytes > 0);
    try testing.expectEqual(@as(u64, 0), platform_linux.__non_negative(-5));
    try testing.expectEqual(@as(u64, 5), platform_linux.__non_negative(5));

    const previous = platform_linux.file_mode_mask(0o027);
    try testing.expectEqual(@as(u32, 0o027), platform_linux.file_mode_mask(previous));

    try testing.expect(platform_linux.change_directory(".") == null);
    try testing.expectEqual(
        @as(?i32, 2),
        platform_linux.change_directory("/jsn-no-such-directory-4242"),
    );

    _ = platform_linux.stream_is_tty(0);
    _ = platform_linux.stream_is_tty(1);
    _ = platform_linux.stream_is_tty(2);
}

//
// Checks a signal handler installed with rt_sigaction records the signal for the event
// loop: SIGUSR1, 10, is sent to this process, and the pending mask the platform gives
// back has its bit set. SIGKILL is refused. The handler stays installed for the test
// process, which nothing else sends SIGUSR1 to.
//
test "install_signal_handler records a delivered signal" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var platform_record: platform.Platform = undefined;
    platform.init_platform(&platform_record, .linux, @ptrFromInt(@alignOf(u64)));
    _ = platform.take_pending_signals(&platform_record);
    try testing.expect(!platform_linux.install_signal_handler(9));
    try testing.expect(!platform_linux.install_signal_handler(0));
    try testing.expect(platform_linux.install_signal_handler(10));
    try testing.expect(
        platform_linux.kill_process(platform_linux.process_id(), 10) == null,
    );
    const pending = platform.take_pending_signals(&platform_record);
    try testing.expect(pending & (@as(u64, 1) << 10) != 0);
    try testing.expectEqual(
        @as(u64, 0),
        platform.take_pending_signals(&platform_record),
    );
}

//
// Checks the open flag translation: reading, writing and both together, every other
// bit in its kernel value with O_CLOEXEC always set, and a refusal for no access, an
// unknown bit and exclusive without create.
//
test "__file_open_flags translates the file_open bits" {
    const reading = platform_linux.__file_open_flags(platform.file_open_read).?;
    try testing.expectEqual(platform_linux.open_close_on_exec, reading);
    const writing = platform_linux.__file_open_flags(platform.file_open_write).?;
    try testing.expectEqual(
        platform_linux.open_close_on_exec | platform_linux.open_write_only,
        writing,
    );
    const both = platform_linux.__file_open_flags(
        platform.file_open_read | platform.file_open_write,
    ).?;
    try testing.expectEqual(
        platform_linux.open_close_on_exec | platform_linux.open_read_write,
        both,
    );
    const every = platform_linux.__file_open_flags(platform.file_open_flags_all).?;
    const wanted = platform_linux.open_close_on_exec | platform_linux.open_read_write |
        platform_linux.open_append | platform_linux.open_create |
        platform_linux.open_truncate | platform_linux.open_exclusive |
        platform_linux.open_sync | platform_linux.open_data_sync |
        platform_linux.open_directory | platform_linux.open_nofollow;
    try testing.expectEqual(wanted, every);
    try testing.expect(platform_linux.__file_open_flags(0) == null);
    try testing.expect(platform_linux.__file_open_flags(1024) == null);
    try testing.expect(
        platform_linux.__file_open_flags(
            platform.file_open_write | platform.file_open_exclusive,
        ) == null,
    );
}

//
// Checks the device number encoding against the values makedev gives for a small major
// and minor and for numbers past the low fields, the owner id conversion at -1, zero
// and past the uid range, and the descriptor path file_realpath reads.
//
test "device numbers, owner ids and the descriptor path" {
    try testing.expectEqual(@as(u64, 0x801), platform_linux.__file_device_number(8, 1));
    try testing.expectEqual(@as(u64, 0x103), platform_linux.__file_device_number(1, 3));
    const large = platform_linux.__file_device_number(0x1234, 0x56789);
    const major_recovered = ((large >> 8) & 0xfff) | ((large >> 32) & ~@as(u64, 0xfff));
    try testing.expectEqual(@as(u64, 0x1234), major_recovered);
    try testing.expectEqual(@as(?u64, std.math.maxInt(u32)), platform_linux.__file_owner_id(-1));
    try testing.expectEqual(@as(?u64, 0), platform_linux.__file_owner_id(0));
    try testing.expectEqual(@as(?u64, 1000), platform_linux.__file_owner_id(1000));
    try testing.expect(platform_linux.__file_owner_id(-2) == null);
    try testing.expect(platform_linux.__file_owner_id(1 << 32) == null);
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings(
        "/proc/self/fd/42",
        platform_linux.__proc_descriptor_path(42, &buffer),
    );
    try testing.expectEqualStrings(
        "/proc/self/fd/0",
        platform_linux.__proc_descriptor_path(0, &buffer),
    );
}

//
// Checks a statx result converts into a FileStat: the device numbers are encoded, the
// mode and ids pass through, the times join into nanoseconds and the birth time is
// reported only when the mask holds its bit.
//
test "__file_stat_from_statx converts a statx result" {
    var raw = std.mem.zeroes(platform_linux.Statx);
    raw.mask = platform_linux.statx_mask_wanted;
    raw.blksize = 4096;
    raw.nlink = 2;
    raw.uid = 1000;
    raw.gid = 100;
    raw.mode = 0o100640;
    raw.ino = 12345;
    raw.size = 678;
    raw.blocks = 16;
    raw.atime.seconds = 10;
    raw.atime.nanoseconds = 20;
    raw.btime.seconds = 30;
    raw.btime.nanoseconds = 40;
    raw.ctime.seconds = 50;
    raw.ctime.nanoseconds = 60;
    raw.mtime.seconds = 70;
    raw.mtime.nanoseconds = 80;
    raw.rdev_major = 1;
    raw.rdev_minor = 3;
    raw.dev_major = 8;
    raw.dev_minor = 1;
    var status: platform.FileStat = undefined;
    platform_linux.__file_stat_from_statx(&raw, &status);
    try testing.expectEqual(@as(u64, 0x801), status.dev);
    try testing.expectEqual(@as(u64, 0x103), status.rdev);
    try testing.expectEqual(@as(u64, 12345), status.ino);
    try testing.expectEqual(@as(u32, 0o100640), status.mode);
    try testing.expectEqual(@as(u64, 2), status.nlink);
    try testing.expectEqual(@as(i64, 678), status.size);
    try testing.expectEqual(@as(i64, 4096), status.blksize);
    try testing.expectEqual(@as(i64, 10_000_000_020), status.atime_ns);
    try testing.expectEqual(@as(i64, 30_000_000_040), status.birthtime_ns);
    try testing.expect(status.has_birthtime);
    raw.mask = 0;
    platform_linux.__file_stat_from_statx(&raw, &status);
    try testing.expect(!status.has_birthtime);
}

//
// Checks a getdents64 record is read from its bytes: the name, the type bits and the
// record length, and a refusal for bytes too short for a record, a record length past
// the bytes and a name with no zero byte in its record.
//
test "__directory_record reads a getdents64 record" {
    var bytes: [32]u8 = std.mem.zeroes([32]u8);
    std.mem.writeInt(u64, bytes[0..8], 99, .little);
    std.mem.writeInt(u16, bytes[16..18], 32, .little);
    bytes[18] = 8;
    @memcpy(bytes[19..27], "file.txt");
    const record = platform_linux.__directory_record(&bytes).?;
    try testing.expectEqual(@as(u32, 32), record.record_length);
    try testing.expectEqualStrings("file.txt", record.name);
    try testing.expectEqual(@as(u32, 0o100000), record.type_mode);
    try testing.expect(platform_linux.__directory_record(bytes[0..18]) == null);
    std.mem.writeInt(u16, bytes[16..18], 64, .little);
    try testing.expect(platform_linux.__directory_record(&bytes) == null);
    std.mem.writeInt(u16, bytes[16..18], 24, .little);
    @memset(bytes[19..24], 'x');
    try testing.expect(platform_linux.__directory_record(&bytes) == null);
}
