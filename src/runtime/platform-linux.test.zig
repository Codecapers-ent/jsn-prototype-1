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
// Checks scan_unsigned converts as sscanf's %PRIu64 does: leading white space and a sign,
// saturation past the largest u64, a minus sign negating modulo 2^64 and no match without a
// digit.
//
test "scan_unsigned converts as sscanf's unsigned conversion does" {
    try testing.expectEqual(@as(u64, 833892), platform_linux.scan_unsigned("     833892 kB\n").?);
    try testing.expectEqual(@as(u64, 7), platform_linux.scan_unsigned("\n+7").?);
    try testing.expectEqual(std.math.maxInt(u64), platform_linux.scan_unsigned("-1").?);
    try testing.expectEqual(std.math.maxInt(u64), platform_linux.scan_unsigned("99999999999999999999999").?);
    try testing.expect(platform_linux.scan_unsigned("max\n") == null);
    try testing.expect(platform_linux.scan_unsigned("") == null);
    try testing.expect(platform_linux.scan_unsigned(" -") == null);
}

//
// Checks the cgroup text parsers find libuv's paths: cgroup1's memory controller line, past
// other controllers, its absence, and cgroup2's single entry.
//
test "the cgroup parsers find the memory controller's path" {
    const cgroup1 = "12:cpu,cpuacct:/a\n4:memory:/user.slice/x\n1:name=systemd:/b\n";
    try testing.expectEqualStrings("user.slice/x", platform_linux.cgroup1_find_memory_controller(cgroup1).?);
    try testing.expect(platform_linux.cgroup1_find_memory_controller("3:cpu:/a\n2:pids:/b\n") == null);
    try testing.expect(platform_linux.cgroup1_find_memory_controller("") == null);
    try testing.expect(!platform_linux.is_cgroup2(cgroup1));
    const cgroup2 = "0::/system.slice/jsn.service\n";
    try testing.expect(platform_linux.is_cgroup2(cgroup2));
    try testing.expectEqualStrings("system.slice/jsn.service", platform_linux.cgroup2_path(cgroup2));
    try testing.expectEqualStrings("", platform_linux.cgroup2_path("0::/"));
    var filename: [4097]u8 = undefined;
    const made = platform_linux.cgroup_filename(&filename, "/sys/fs/cgroup/", "a/b", "/memory.max");
    try testing.expectEqualStrings("/sys/fs/cgroup/a/b/memory.max", std.mem.span(made));
}

//
// Checks the memory readings agree with each other on this machine: the free memory is no
// more than the total, the page size is a power of two, and the available memory is what
// libuv's rules give from the constrained and free figures.
//
test "the memory readings agree with each other" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const total = platform_linux.total_memory();
    try testing.expect(total > 0);
    try testing.expect(platform_linux.free_memory() <= total);
    try testing.expect(platform_linux.read_proc_meminfo("MemTotal:") == total);
    try testing.expect(platform_linux.read_proc_meminfo("NoSuchLine:") == 0);
    const page = platform_linux.page_size();
    try testing.expect(page >= 4096 and std.math.isPowerOfTwo(page));
    _ = platform_linux.constrained_memory();
    try testing.expect(platform_linux.available_memory() <= @max(total, platform_linux.constrained_memory()));
    try testing.expectEqual(@as(u64, 0), platform_linux.read_uint64("/no/such/file"));
    try testing.expect(platform_linux.slurp("/no/such/file", &filename_buffer) == null);
}

var filename_buffer: [16]u8 = undefined;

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
// Checks next_database_entry reads passwd and group lines in order, with a group's
// members, and skips a line with too few fields or an id that is not a number.
//
test "next_database_entry reads passwd and group lines and skips bad ones" {
    var passwd: []const u8 = "root:x:0:0:root:/root:/bin/bash\nbad:x:zero:0:::\nshort:x\n" ++
        "ada:x:1000:1000:Ada:/home/ada:/bin/sh";
    const first = platform_linux.next_database_entry(&passwd, 7).?;
    try std.testing.expectEqualStrings("root", first.name);
    try std.testing.expectEqual(@as(u64, 0), first.id);
    const second = platform_linux.next_database_entry(&passwd, 7).?;
    try std.testing.expectEqualStrings("ada", second.name);
    try std.testing.expectEqual(@as(u64, 1000), second.id);
    try std.testing.expect(platform_linux.next_database_entry(&passwd, 7) == null);
    var group: []const u8 = "wheel:x:10:ada,root\n:x:11:\nstaff:x:20:\n";
    const wheel = platform_linux.next_database_entry(&group, 4).?;
    try std.testing.expectEqualStrings("wheel", wheel.name);
    try std.testing.expectEqualStrings("ada,root", wheel.members);
    const staff = platform_linux.next_database_entry(&group, 4).?;
    try std.testing.expectEqual(@as(u64, 20), staff.id);
    try std.testing.expectEqualStrings("", staff.members);
    try std.testing.expect(platform_linux.next_database_entry(&group, 4) == null);
}

//
// Checks the database lookups find root, which every Linux system has, and give null
// for a name or id no entry has.
//
test "the user and group lookups find root and nothing for an unknown name" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    try std.testing.expectEqual(@as(?u32, 0), platform_linux.user_id_by_name("root"));
    try std.testing.expectEqual(@as(?u32, 0), platform_linux.group_id_by_name("root"));
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("root", platform_linux.user_name_by_id(0, &buffer).?);
    try std.testing.expect(platform_linux.user_id_by_name("no-such-user-jsn") == null);
    try std.testing.expect(platform_linux.group_id_by_name("no-such-group-jsn") == null);
    try std.testing.expect(platform_linux.user_name_by_id(4294967290, &buffer) == null);
    var tiny: [2]u8 = undefined;
    try std.testing.expect(platform_linux.user_name_by_id(0, &tiny) == null);
}

//
// Checks get_groups reads at least the groups the process has, and set_groups and
// init_groups refuse a change a process without root may not make, or make it as root.
//
test "get_groups reads the groups and set_groups keeps them" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var ids: [256]u32 = undefined;
    const count = switch (platform_linux.get_groups(&ids)) {
        .count => |read| read,
        .system_error => return error.TestUnexpectedResult,
    };
    const outcome = platform_linux.set_groups(ids[0..count]);
    if (outcome) |code| {
        try std.testing.expectEqual(@as(i32, 1), code);
    }
    var tiny: [1]u32 = undefined;
    switch (platform_linux.get_groups(&tiny)) {
        .count => |read| try std.testing.expect(read <= 1),
        .system_error => |code| try std.testing.expectEqual(@as(i32, 22), code),
    }
    const user_id = std.os.linux.getuid();
    if (user_id != 0) {
        try std.testing.expectEqual(@as(?i32, 1), platform_linux.init_groups("root", 0));
    }
}

//
// Checks parse_passwd_entry finds the line with the user id and reads its fields.
//
test "parse_passwd_entry finds the user id" {
    const text = "root:x:0:0:root:/root:/bin/bash\n" ++
        "daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin\n" ++
        "ada:x:1000:1000:Ada:/home/ada:/bin/zsh\n";
    const entry = platform_linux.parse_passwd_entry(text, 1000).?;
    try testing.expectEqualStrings("ada", entry.name);
    try testing.expectEqual(@as(u64, 1000), entry.group_id);
    try testing.expectEqualStrings("/home/ada", entry.home_directory);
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
// Checks EnvironmentEntries walks the same entries environment_source_entry numbers, for the
// environ text and for a table, and that a long environment lists its variables, the first of
// each name only, with environment_count and environment_at's walk, which once asked for every
// entry by its number and took time growing with the fourth power of the variables.
//
test "environment entries walk the text and the table in order" {
    const text_source: platform_linux.EnvironmentSource = .{
        .table = 0,
        .text = "A=1\x00\x00B=two=2\x00C\x00",
    };
    var walk: platform_linux.EnvironmentEntries = .{ .source = text_source };
    try testing.expectEqualStrings("A=1", walk.next().?);
    try testing.expectEqualStrings("B=two=2", walk.next().?);
    try testing.expectEqualStrings("C", walk.next().?);
    try testing.expect(walk.next() == null);
    const first: [*:0]const u8 = "X=1";
    const second: [*:0]const u8 = "Y=2";
    const table = [_]u64{ @intFromPtr(first), @intFromPtr(second), 0 };
    const table_source: platform_linux.EnvironmentSource = .{
        .table = @intFromPtr(&table),
        .text = "",
    };
    var table_walk: platform_linux.EnvironmentEntries = .{ .source = table_source };
    try testing.expectEqualStrings("X=1", table_walk.next().?);
    try testing.expectEqualStrings("Y=2", table_walk.next().?);
    try testing.expect(table_walk.next() == null);
    try testing.expect(platform_linux.__environment_source_has(table_source, "Y"));
    try testing.expect(!platform_linux.__environment_source_has(table_source, "Z"));

    // 400 variables, every tenth named again later, which getenv and so the count hide.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var index: u32 = 0;
    while (index < 400) : (index += 1) {
        const name = if (index % 10 == 9) index - 9 else index;
        try text.print(testing.allocator, "V{d}={d}\x00", .{ name, index });
    }
    const long_source: platform_linux.EnvironmentSource = .{ .table = 0, .text = text.items };
    // Variables only the overlay holds, which an earlier test may have set, follow the source's.
    const overlay_only = platform_linux.__environment_count_over(.{ .table = 0, .text = "" });
    const count = platform_linux.__environment_count_over(long_source);
    try testing.expectEqual(@as(u32, 360) + overlay_only, count);
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("V0=0", platform_linux.__environment_at_over(long_source, 0, &buffer).?);
    try testing.expectEqualStrings("V10=10", platform_linux.__environment_at_over(long_source, 9, &buffer).?);
    try testing.expectEqualStrings("V398=398", platform_linux.__environment_at_over(long_source, 359, &buffer).?);
    try testing.expect(platform_linux.__environment_at_over(long_source, count, &buffer) == null);
    try testing.expect(platform_linux.__environment_entry_visible(long_source, 0));
    try testing.expect(!platform_linux.__environment_entry_visible(long_source, 9));
}

//
// Collects what __environment_each_over visits, for the test below, and stops after `limit`
// entries to check that a visit returning false ends the walk.
//
const EnvironmentCollector = struct {
    //
    // The entries visited, each copied, which the test frees.
    //
    entries: std.ArrayList([]u8) = .empty,
    //
    // How many entries to take before the visit returns false.
    //
    limit: usize = std.math.maxInt(usize),

    //
    // Copies one entry, and returns false once `limit` entries are taken.
    //
    pub fn visit(collector: *EnvironmentCollector, entry: []const u8) bool {
        const copy = testing.allocator.dupe(u8, entry) catch return false;
        collector.entries.append(testing.allocator, copy) catch {
            testing.allocator.free(copy);
            return false;
        };
        return collector.entries.items.len < collector.limit;
    }

    //
    // Frees every copied entry and the list.
    //
    pub fn deinit(collector: *EnvironmentCollector) void {
        for (collector.entries.items) |entry| {
            testing.allocator.free(entry);
        }
        collector.entries.deinit(testing.allocator);
    }
};

//
// Checks that environment_each's one pass visits exactly the entries environment_at numbers,
// in the same order, the first of each name only, and stops when a visit returns false.
//
test "environment_each visits what environment_at numbers, in one pass" {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var index: u32 = 0;
    while (index < 400) : (index += 1) {
        const name = if (index % 10 == 9) index - 9 else index;
        try text.print(testing.allocator, "V{d}={d}\x00", .{ name, index });
    }
    const source: platform_linux.EnvironmentSource = .{ .table = 0, .text = text.items };
    var buffer: [64]u8 = undefined;
    var collector: EnvironmentCollector = .{};
    defer collector.deinit();
    platform_linux.__environment_each_over(source, &buffer, &collector);
    const count = platform_linux.__environment_count_over(source);
    try testing.expectEqual(@as(usize, count), collector.entries.items.len);
    var at_buffer: [64]u8 = undefined;
    for (collector.entries.items, 0..) |entry, position| {
        const at = platform_linux.__environment_at_over(source, @intCast(position), &at_buffer).?;
        try testing.expectEqualStrings(at, entry);
    }
    var stopping: EnvironmentCollector = .{ .limit = 3 };
    defer stopping.deinit();
    platform_linux.__environment_each_over(source, &buffer, &stopping);
    try testing.expectEqual(@as(usize, 3), stopping.entries.items.len);
    try testing.expectEqualStrings("V2=2", stopping.entries.items[2]);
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
// Checks that an ignored signal does nothing when it arrives, and that set_signal_ignored puts
// the kernel's default action back: a write to a pipe with its reading end closed raises
// SIGPIPE, 13, which would end the test process, and fails with EPIPE, 32, while it is ignored.
//
test "set_signal_ignored ignores a signal and restores its default" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const linux = std.os.linux;
    var before: linux.Sigaction = undefined;
    _ = linux.sigaction(.PIPE, null, &before);
    defer _ = linux.sigaction(.PIPE, &before, null);
    var platform_record: platform.Platform = undefined;
    platform.init_platform(&platform_record, .linux, @ptrFromInt(@alignOf(u64)));
    platform.ignore_write_signals(&platform_record);
    var ends: [2]i32 = undefined;
    try testing.expectEqual(@as(usize, 0), linux.pipe2(&ends, .{}));
    _ = linux.close(ends[0]);
    const written = linux.write(ends[1], "x", 1);
    try testing.expectEqual(linux.E.PIPE, linux.errno(written));
    _ = linux.close(ends[1]);
    var action: linux.Sigaction = undefined;
    _ = linux.sigaction(.XFSZ, null, &action);
    try testing.expectEqual(linux.SIG.IGN, action.handler.handler);
    platform_linux.set_signal_ignored(25, false);
    _ = linux.sigaction(.XFSZ, null, &action);
    try testing.expectEqual(linux.SIG.DFL, action.handler.handler);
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

//
// Checks apply_terminal_mode clears the flags node's tty modes clear, mode
// 2 clearing output post-processing where mode 3 keeps it, and the size
// and mode workings refuse a descriptor that is no terminal while mode
// zero with no saved settings does no work.
//
test "terminal mode changes a termios and refuses no terminal" {
    //
    // A termios holding every flag bit gives the cleared input, local and
    // control words, with VMIN one and VTIME zero.
    //
    var settings: [64]u8 = std.mem.zeroes([64]u8);
    for (0..4) |index| {
        platform_linux.set_termios_word(&settings, @intCast(index * 4), 0xffffffff);
    }
    platform_linux.apply_terminal_mode(&settings, 3);
    try testing.expectEqual(
        @as(u32, 0xfffffa14),
        platform_linux.termios_word(&settings, 0),
    );
    try testing.expectEqual(
        @as(u32, 0xffffffff),
        platform_linux.termios_word(&settings, 4),
    );
    try testing.expectEqual(
        @as(u32, 0xfffffeff),
        platform_linux.termios_word(&settings, 8),
    );
    try testing.expectEqual(
        @as(u32, 0xffff7fb4),
        platform_linux.termios_word(&settings, 12),
    );
    try testing.expectEqual(@as(u8, 0), settings[17 + 5]);
    try testing.expectEqual(@as(u8, 1), settings[17 + 6]);
    platform_linux.apply_terminal_mode(&settings, 2);
    try testing.expectEqual(
        @as(u32, 0xfffffffe),
        platform_linux.termios_word(&settings, 4),
    );
    if (builtin.os.tag == .linux) {
        var columns: u32 = 0;
        var rows: u32 = 0;
        try testing.expect(platform_linux.terminal_size(99, &columns, &rows) < 0);
        var saved: [72]u8 = std.mem.zeroes([72]u8);
        var saved_valid = false;
        try testing.expectEqual(
            @as(i32, 0),
            platform_linux.terminal_set_mode(99, 0, &saved, &saved_valid),
        );
        try testing.expect(platform_linux.terminal_set_mode(99, 3, &saved, &saved_valid) < 0);
        try testing.expect(!saved_valid);
    }
}

//
// The state the dns_exchange test's loopback server thread fills: the socket it reads
// the query from, the query it received and whether a call of its failed.
//
const DnsTestServer = struct {
    descriptor: i32,
    query: [64]u8,
    query_length: u32,
    failed: bool,
};

//
// Reads one datagram on the test server's socket, records it and sends the fixed
// response datagram back to the sender, for the dns_exchange test.
//
fn dns_test_server(server: *DnsTestServer) void {
    const linux = std.os.linux;
    var source: linux.sockaddr.in = undefined;
    var source_length: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    const received = linux.recvfrom(
        server.descriptor,
        &server.query,
        server.query.len,
        0,
        @ptrCast(&source),
        &source_length,
    );
    if (linux.errno(received) != .SUCCESS) {
        server.failed = true;
        return;
    }
    server.query_length = @intCast(received);
    const response = "response-bytes";
    const sent = linux.sendto(
        server.descriptor,
        response,
        response.len,
        0,
        @ptrCast(&source),
        source_length,
    );
    if (linux.errno(sent) != .SUCCESS or sent != response.len) {
        server.failed = true;
    }
}

//
// Checks dns_exchange on Linux sends one UDP datagram to a loopback server in this
// process and returns the response datagram it sends back, and returns -1 when the
// same server sends no response within the timeout. The test skips itself where a
// probe datagram is refused with EPERM or EACCES, as some sandboxes refuse every UDP
// send. __dns_error_number reports EPERM as -13 and every other errno as its negative,
// so -1 means only the timeout.
//
test "dns_exchange exchanges one datagram with a loopback server" {
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const linux = std.os.linux;
    const opened = linux.socket(linux.AF.INET, linux.SOCK.DGRAM, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(opened));
    const descriptor: i32 = @intCast(opened);
    defer _ = linux.close(descriptor);
    const bind_address: linux.sockaddr.in = .{
        .family = linux.AF.INET,
        .port = 0,
        .addr = @bitCast([4]u8{ 127, 0, 0, 1 }),
    };
    const bound = linux.bind(
        descriptor,
        @ptrCast(&bind_address),
        @sizeOf(linux.sockaddr.in),
    );
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(bound));
    var bound_address: linux.sockaddr.in = undefined;
    var bound_length: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    const named = linux.getsockname(
        descriptor,
        @ptrCast(&bound_address),
        &bound_length,
    );
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(named));
    const port = std.mem.bigToNative(u16, bound_address.port);
    try testing.expect(port != 0);

    // Some sandboxes refuse every UDP send with EPERM. Probe with one datagram to the
    // server, drain it, and skip the test where the probe is refused, because the
    // exchange cannot run there at all.
    const probe_opened = linux.socket(linux.AF.INET, linux.SOCK.DGRAM, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(probe_opened));
    const probe_descriptor: i32 = @intCast(probe_opened);
    const probe_sent = linux.sendto(
        probe_descriptor,
        "probe",
        5,
        0,
        @ptrCast(&bound_address),
        @sizeOf(linux.sockaddr.in),
    );
    _ = linux.close(probe_descriptor);
    if (linux.errno(probe_sent) == .PERM or linux.errno(probe_sent) == .ACCES) {
        return error.SkipZigTest;
    }
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(probe_sent));
    var probe_buffer: [16]u8 = undefined;
    const probe_received = linux.recvfrom(
        descriptor,
        &probe_buffer,
        probe_buffer.len,
        0,
        null,
        null,
    );
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(probe_received));
    try testing.expectEqualStrings("probe", probe_buffer[0..probe_received]);

    var server: DnsTestServer = .{
        .descriptor = descriptor,
        .query = undefined,
        .query_length = 0,
        .failed = false,
    };
    const thread = try std.Thread.spawn(.{}, dns_test_server, .{&server});
    var record: platform.Platform = undefined;
    platform.init_platform(&record, .linux, @ptrFromInt(@alignOf(u64)));
    var response: [64]u8 = undefined;
    const count = platform.dns_exchange(
        &record,
        "127.0.0.1",
        port,
        "query-bytes",
        &response,
        5000,
    );
    if (count < 0) {
        _ = linux.shutdown(descriptor, linux.SHUT.RDWR);
    }
    thread.join();
    try testing.expect(!server.failed);
    try testing.expectEqualStrings(
        "query-bytes",
        server.query[0..server.query_length],
    );
    try testing.expectEqual(@as(i64, 14), count);
    try testing.expectEqualStrings("response-bytes", response[0..@intCast(count)]);

    const timed_out = platform.dns_exchange(
        &record,
        "127.0.0.1",
        port,
        "query-bytes",
        &response,
        50,
    );
    try testing.expectEqual(@as(i64, -1), timed_out);
}

//
// Checks __dns_error_number maps EPERM to -13 and leaves other errno values as their
// negative.
//
test "__dns_error_number maps EPERM to the access denied error" {
    try testing.expectEqual(@as(i64, -13), platform_linux.__dns_error_number(1));
    try testing.expectEqual(@as(i64, -22), platform_linux.__dns_error_number(22));
    try testing.expectEqual(@as(i64, -111), platform_linux.__dns_error_number(111));
}

//
// Checks the child process system call numbers are the kernel's numbers for the
// processor this code is compiled for, and that waiting for a process that is not a
// child and setting a descriptor that is not open to nonblocking report their errno.
//
test "child process system call numbers and errors" {
    const numbers = platform_linux.numbers;
    if (builtin.cpu.arch == .x86_64) {
        try testing.expectEqual(@as(u64, 56), numbers.clone);
        try testing.expectEqual(@as(u64, 59), numbers.execve);
        try testing.expectEqual(@as(u64, 293), numbers.pipe2);
        try testing.expectEqual(@as(u64, 33), numbers.dup2_or_dup3);
        try testing.expectEqual(@as(u64, 72), numbers.fcntl);
        try testing.expectEqual(@as(u64, 112), numbers.setsid);
        try testing.expectEqual(@as(u64, 61), numbers.wait4);
        try testing.expectEqual(@as(u64, 53), numbers.socketpair);
        try testing.expectEqual(@as(u64, 14), numbers.rt_sigprocmask);
    } else {
        try testing.expectEqual(@as(u64, 220), numbers.clone);
        try testing.expectEqual(@as(u64, 221), numbers.execve);
        try testing.expectEqual(@as(u64, 59), numbers.pipe2);
        try testing.expectEqual(@as(u64, 24), numbers.dup2_or_dup3);
        try testing.expectEqual(@as(u64, 25), numbers.fcntl);
        try testing.expectEqual(@as(u64, 157), numbers.setsid);
        try testing.expectEqual(@as(u64, 260), numbers.wait4);
        try testing.expectEqual(@as(u64, 199), numbers.socketpair);
        try testing.expectEqual(@as(u64, 135), numbers.rt_sigprocmask);
    }
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var exit: platform.ChildExit = .{
        .exited = false,
        .code = 0,
        .signal = 0,
    };
    try testing.expectEqual(@as(i32, 10), platform_linux.child_wait(-1, true, &exit));
    try testing.expectEqual(
        @as(i32, 9),
        platform_linux.child_set_nonblocking(-1, true),
    );
}


//
// Checks the socket address conversion: IPv4, IPv6 with its flow label and scope id, a
// Unix domain path and a Linux abstract path write the kernel layout and read back as
// the same endpoint, an endpoint the interface refuses is EINVAL, a path past 107 bytes
// is ENAMETOOLONG, and an address of a family the interface does not report is
// EAFNOSUPPORT.
//
test "__socket_address and __socket_endpoint_from round-trip" {
    var buffer: [platform_linux.socket_address_length]u8 = undefined;
    var length: u32 = 0;
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 4;
    endpoint.port = 8080;
    @memcpy(endpoint.bytes[0..4], &[_]u8{ 192, 0, 2, 1 });
    try testing.expectEqual(
        @as(i32, 0),
        platform_linux.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 16), length);
    try testing.expectEqual(@as(u8, 2), buffer[0]);
    try testing.expectEqual(@as(u8, 0x1f), buffer[2]);
    try testing.expectEqual(@as(u8, 0x90), buffer[3]);
    var read_back: platform.SocketEndpoint = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform_linux.__socket_endpoint_from(&buffer, length, &read_back),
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
        platform_linux.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 28), length);
    try testing.expectEqual(@as(u8, 10), buffer[0]);
    try testing.expectEqual(
        @as(i32, 0),
        platform_linux.__socket_endpoint_from(&buffer, length, &read_back),
    );
    try testing.expectEqual(@as(u32, 0xabcde), read_back.flowlabel);
    try testing.expectEqual(@as(u32, 7), read_back.scope_id);

    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    @memcpy(endpoint.path[0..9], "/tmp/a.so");
    endpoint.path_length = 9;
    try testing.expectEqual(
        @as(i32, 0),
        platform_linux.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 12), length);
    try testing.expectEqual(@as(u8, 0), buffer[11]);
    try testing.expectEqual(
        @as(i32, 0),
        platform_linux.__socket_endpoint_from(&buffer, length, &read_back),
    );
    try testing.expectEqualStrings("/tmp/a.so", read_back.path[0..read_back.path_length]);

    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.path[1] = 'a';
    endpoint.path_length = 2;
    try testing.expectEqual(
        @as(i32, 0),
        platform_linux.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 4), length);
    try testing.expectEqual(
        @as(i32, 0),
        platform_linux.__socket_endpoint_from(&buffer, length, &read_back),
    );
    try testing.expectEqual(@as(u32, 2), read_back.path_length);
    try testing.expectEqual(@as(u8, 0), read_back.path[0]);

    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 5;
    try testing.expectEqual(
        platform_linux.error_invalid_argument,
        platform_linux.__socket_address(&endpoint, &buffer, &length),
    );
    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    @memset(&endpoint.path, 'a');
    endpoint.path_length = 108;
    try testing.expectEqual(
        platform_linux.error_name_too_long,
        platform_linux.__socket_address(&endpoint, &buffer, &length),
    );
    @memset(&buffer, 0);
    buffer[0] = 99;
    try testing.expectEqual(
        platform_linux.error_family_not_supported,
        platform_linux.__socket_endpoint_from(&buffer, 16, &read_back),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform_linux.__socket_endpoint_from(&buffer, 0, &read_back),
    );
    try testing.expectEqual(@as(u32, 0), read_back.family);
}

//
// Checks __socket_hosts_lookup reads /etc/hosts text: the address of a line is given for
// each name on it, ignoring case and comments, both families are collected, the family
// hint keeps one, and a name on no line adds no endpoint.
//
test "__socket_hosts_lookup reads hosts text" {
    const text = "# a comment\n" ++
        "127.0.0.1 localhost loopback\n" ++
        "::1 localhost ip6-localhost\n" ++
        "192.0.2.5 Example.COM # trailing comment\n" ++
        "not-an-address broken.example\n";
    var out: [4]platform.SocketEndpoint = undefined;
    var count = platform_linux.__socket_hosts_lookup(text, "LOCALHOST", 80, 0, &out, 0);
    try testing.expectEqual(@as(u32, 2), count);
    try testing.expectEqual(@as(u32, 4), out[0].family);
    try testing.expectEqual(@as(u32, 6), out[1].family);
    try testing.expectEqual(@as(u32, 80), out[0].port);
    count = platform_linux.__socket_hosts_lookup(text, "localhost", 80, 6, &out, 0);
    try testing.expectEqual(@as(u32, 1), count);
    try testing.expectEqual(@as(u32, 6), out[0].family);
    count = platform_linux.__socket_hosts_lookup(text, "example.com", 443, 0, &out, 0);
    try testing.expectEqual(@as(u32, 1), count);
    try testing.expectEqualSlices(u8, &.{ 192, 0, 2, 5 }, out[0].bytes[0..4]);
    count = platform_linux.__socket_hosts_lookup(text, "missing.example", 80, 0, &out, 0);
    try testing.expectEqual(@as(u32, 0), count);
}

//
// Checks __socket_resolv_parse reads /etc/resolv.conf text: the name servers in order,
// the search domains, the ndots, timeout and attempts options cut to their ranges, the
// domain line standing in for a search line, and the loopback server and defaults of an
// empty file.
//
test "__socket_resolv_parse reads resolv.conf text" {
    const text = "# a comment\n" ++
        "nameserver 192.0.2.53\n" ++
        "nameserver 2001:db8::53\n" ++
        "search example.com example.org\n" ++
        "options ndots:2 timeout:3 attempts:4 rotate\n";
    var config: platform_linux.ResolvConfig = undefined;
    platform_linux.__socket_resolv_parse(text, &config);
    try testing.expectEqual(@as(u32, 2), config.server_count);
    try testing.expectEqual(@as(u32, 4), config.servers[0].family);
    try testing.expectEqual(@as(u32, 53), config.servers[0].port);
    try testing.expectEqual(@as(u32, 6), config.servers[1].family);
    try testing.expectEqual(@as(u32, 2), config.search_count);
    try testing.expectEqualStrings(
        "example.com",
        config.search_domains[0][0..config.search_lengths[0]],
    );
    try testing.expectEqual(@as(u32, 2), config.ndots);
    try testing.expectEqual(@as(u32, 3), config.timeout_seconds);
    try testing.expectEqual(@as(u32, 4), config.attempts);

    platform_linux.__socket_resolv_parse(
        "domain example.net\noptions ndots:99 timeout:0 attempts:99\n",
        &config,
    );
    try testing.expectEqual(@as(u32, 1), config.server_count);
    try testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, config.servers[0].bytes[0..4]);
    try testing.expectEqual(@as(u32, 1), config.search_count);
    try testing.expectEqualStrings(
        "example.net",
        config.search_domains[0][0..config.search_lengths[0]],
    );
    try testing.expectEqual(@as(u32, 15), config.ndots);
    try testing.expectEqual(@as(u32, 1), config.timeout_seconds);
    try testing.expectEqual(@as(u32, 5), config.attempts);

    platform_linux.__socket_resolv_parse("", &config);
    try testing.expectEqual(@as(u32, 1), config.ndots);
    try testing.expectEqual(@as(u32, 5), config.timeout_seconds);
    try testing.expectEqual(@as(u32, 2), config.attempts);
    try testing.expectEqual(@as(u32, 0), config.search_count);
}

//
// Checks the DNS packet reading: a query packet holds the id, the recursion bit, the
// question and the OPT record; an answer with a compressed name gives its address
// endpoint; a CNAME answer gives the name it points at; the not-known, server failure
// and cut-short answers give their codes; and an answer to another query is refused.
//
test "DNS query and answer packets read" {
    var packet_buffer: [512]u8 = undefined;
    const packet_length = platform_linux.__socket_dns_query_packet(
        "example.com",
        platform_linux.dns_type_address,
        0x1234,
        &packet_buffer,
    );
    try testing.expect(packet_length > 12);
    try testing.expectEqual(
        @as(u16, 0x1234),
        std.mem.readInt(u16, packet_buffer[0..2], .big),
    );
    try testing.expectEqual(@as(u8, 7), packet_buffer[12]);
    try testing.expectEqualStrings("example", packet_buffer[13..20]);

    var answer: [512]u8 = std.mem.zeroes([512]u8);
    @memcpy(answer[0..packet_length], packet_buffer[0..packet_length]);
    std.mem.writeInt(u16, answer[2..4], 0x8180, .big);
    std.mem.writeInt(u16, answer[6..8], 1, .big);
    std.mem.writeInt(u16, answer[10..12], 0, .big);
    const question_end = platform_linux.__socket_dns_skip_name(
        answer[0..packet_length],
        12,
    ).? + 4;
    var offset = question_end;
    answer[offset] = 0xc0;
    answer[offset + 1] = 12;
    offset += 2;
    std.mem.writeInt(u16, answer[offset..][0..2], 1, .big);
    std.mem.writeInt(u16, answer[offset + 2 ..][0..2], 1, .big);
    std.mem.writeInt(u32, answer[offset + 4 ..][0..4], 300, .big);
    std.mem.writeInt(u16, answer[offset + 8 ..][0..2], 4, .big);
    offset += 10;
    @memcpy(answer[offset .. offset + 4], &[_]u8{ 192, 0, 2, 9 });
    offset += 4;
    var out: [4]platform.SocketEndpoint = undefined;
    var out_count: u32 = 0;
    var canonical_buffer: [512]u8 = undefined;
    var canonical_length: u32 = 0;
    try testing.expectEqual(
        @as(i32, 0),
        platform_linux.__socket_dns_parse_answer(
            answer[0..offset],
            0x1234,
            "example.com",
            platform_linux.dns_type_address,
            80,
            &out,
            &out_count,
            &canonical_buffer,
            &canonical_length,
        ),
    );
    try testing.expectEqual(@as(u32, 1), out_count);
    try testing.expectEqualSlices(u8, &.{ 192, 0, 2, 9 }, out[0].bytes[0..4]);
    try testing.expectEqual(@as(u32, 80), out[0].port);

    out_count = 0;
    try testing.expectEqual(
        @as(i32, -4),
        platform_linux.__socket_dns_parse_answer(
            answer[0..offset],
            0x9999,
            "example.com",
            platform_linux.dns_type_address,
            80,
            &out,
            &out_count,
            &canonical_buffer,
            &canonical_length,
        ),
    );
    std.mem.writeInt(u16, answer[2..4], 0x8183, .big);
    try testing.expectEqual(
        @as(i32, -2),
        platform_linux.__socket_dns_parse_answer(
            answer[0..offset],
            0x1234,
            "example.com",
            platform_linux.dns_type_address,
            80,
            &out,
            &out_count,
            &canonical_buffer,
            &canonical_length,
        ),
    );
    std.mem.writeInt(u16, answer[2..4], 0x8182, .big);
    try testing.expectEqual(
        @as(i32, -3),
        platform_linux.__socket_dns_parse_answer(
            answer[0..offset],
            0x1234,
            "example.com",
            platform_linux.dns_type_address,
            80,
            &out,
            &out_count,
            &canonical_buffer,
            &canonical_length,
        ),
    );
    std.mem.writeInt(u16, answer[2..4], 0x8380, .big);
    try testing.expectEqual(
        @as(i32, 1),
        platform_linux.__socket_dns_parse_answer(
            answer[0..offset],
            0x1234,
            "example.com",
            platform_linux.dns_type_address,
            80,
            &out,
            &out_count,
            &canonical_buffer,
            &canonical_length,
        ),
    );

    var name_buffer: [512]u8 = undefined;
    const question_name = platform_linux.__socket_dns_name(
        answer[0..offset],
        12,
        &name_buffer,
    ).?;
    try testing.expectEqualStrings("example.com", question_name);
    try testing.expect(platform_linux.__socket_dns_name(answer[0..20], 12, &name_buffer) == null);
}

//
// Checks __socket_numeric_attempt tells a mistyped numeric address from a host name,
// and __socket_config_token reads the tokens of a configuration line past spaces and
// stops at a comment.
//
test "numeric attempts and configuration tokens" {
    try testing.expect(platform_linux.__socket_numeric_attempt("999.1.1.1"));
    try testing.expect(platform_linux.__socket_numeric_attempt("1.2.3.4.5"));
    try testing.expect(!platform_linux.__socket_numeric_attempt("example.com"));
    try testing.expect(!platform_linux.__socket_numeric_attempt("123abc.example"));
    try testing.expect(!platform_linux.__socket_numeric_attempt("localhost"));
    var next: u32 = 0;
    const line = "  nameserver   192.0.2.53 # comment";
    try testing.expectEqualStrings(
        "nameserver",
        platform_linux.__socket_config_token(line, 0, &next),
    );
    try testing.expectEqualStrings(
        "192.0.2.53",
        platform_linux.__socket_config_token(line, next, &next),
    );
    try testing.expectEqualStrings(
        "",
        platform_linux.__socket_config_token(line, next, &next),
    );
}
