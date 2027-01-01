//
// Tests the system, memory, environment, process and terminal functions of
// platform-macos.zig through a stand-in imports table, so each wrapper's handling of the
// C library's answers runs without macOS.
//

const std = @import("std");
const platform = @import("platform.zig");
const platform_macos = @import("platform-macos.zig");
const fakes = @import("platform-fakes.test.zig");

const testing = std.testing;
const index = platform.macos_index;
const macos = platform_macos;

//
// The errno __error points at, which the stand-ins set when they fail.
//
pub var errno_value: i32 = 0;

fn error_address(_: *const fakes.Arguments) u64 {
    return @intFromPtr(&errno_value);
}

//
// Where the fake system call takes the memory it maps from: the unit tests' debug allocator, so a
// mapping the platform code never gives back fails the test.
//
const mapping_allocator = std.testing.allocator;

//
// The alignment of each fake mapping: the platform's mapping granularity, as the system's.
//
const mapping_alignment: std.mem.Alignment = .fromByteUnits(platform.mapping_granularity);

//
// The mappings mmap gave, by address, so munmap can give them back.
//
var mapped_addresses: [128]u64 = @splat(0);
var mapped_lengths: [128]u64 = @splat(0);
pub var mmap_fails = false;

fn mmap(arguments: *const fakes.Arguments) u64 {
    if (mmap_fails) {
        return std.math.maxInt(u64);
    }
    const length = arguments[1];
    const memory = mapping_allocator.alignedAlloc(u8, mapping_alignment, length) catch return std.math.maxInt(u64);
    @memset(memory, 0);
    for (&mapped_addresses, &mapped_lengths) |*address, *mapped_length| {
        if (address.* == 0) {
            address.* = @intFromPtr(memory.ptr);
            mapped_length.* = length;
            return address.*;
        }
    }
    unreachable;
}

fn munmap(arguments: *const fakes.Arguments) u64 {
    for (&mapped_addresses, &mapped_lengths) |*address, *mapped_length| {
        if (address.* == arguments[0]) {
            const memory: [*]u8 = @ptrFromInt(address.*);
            mapping_allocator.free(@as([]align(mapping_alignment.toByteUnits()) u8, @alignCast(memory[0..mapped_length.*])));
            address.* = 0;
            return 0;
        }
    }
    unreachable;
}

//
// Returns a stand-in table for the macOS imports with mmap and munmap giving real memory and
// __error pointing at errno_value, after clearing the stand-ins.
//
pub fn macos_table() [platform.macos_imports.len]u64 {
    fakes.reset();
    fakes.handlers[index.mmap] = mmap;
    fakes.handlers[index.munmap] = munmap;
    fakes.handlers[index.__error] = error_address;
    errno_value = 0;
    mmap_fails = false;
    return fakes.table(platform.macos_imports.len, .c);
}

//
// Returns minus one as a C int return, which the stand-ins return as a 64-bit word.
//
pub const minus_one: u64 = std.math.maxInt(u64);

test "writes, memory, clocks, randomness and the local offset" {
    var imports = macos_table();
    fakes.handlers[index.write] = struct {
        fn write(arguments: *const fakes.Arguments) u64 {
            return @min(arguments[2], 3);
        }
    }.write;
    try testing.expectEqual(0, macos.write(&imports, 1, "abc"));
    // A short write is finished with another.
    try testing.expectEqual(0, macos.write(&imports, 1, "abcdef"));
    try testing.expectEqual(3, fakes.calls[index.write]);
    fakes.handlers[index.write] = null;
    fakes.results[index.write] = minus_one;
    errno_value = 32;
    try testing.expectEqual(-32, macos.write(&imports, 1, "a"));

    const memory = macos.map(&imports, 4096).?;
    try testing.expect(macos.protect_none(&imports, memory, 4096));
    macos.unmap(&imports, memory, 4096);
    mmap_fails = true;
    try testing.expect(macos.map(&imports, 4096) == null);
    mmap_fails = false;

    fakes.handlers[index.clock_gettime] = struct {
        fn now(arguments: *const fakes.Arguments) u64 {
            const time = fakes.pointer(macos.Timespec, arguments[1]);
            time.seconds = @intCast(arguments[0] + 2);
            time.nanoseconds = 5;
            return 0;
        }
    }.now;
    try testing.expectEqual(@as(u64, 2_000_000_005), macos.clock_nanoseconds(&imports, macos.clock_realtime));
    macos.sleep(&imports, 1_500_000_000);
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.nanosleep]);
    fakes.handlers[index.getentropy] = struct {
        fn fill(arguments: *const fakes.Arguments) u64 {
            @memset(fakes.many(u8, arguments[0])[0..arguments[1]], 7);
            return 0;
        }
    }.fill;
    var random: [3]u8 = undefined;
    macos.fill_random(&imports, &random);
    try testing.expectEqualSlices(u8, &.{ 7, 7, 7 }, &random);
}

//
// Answers getenv for HOME and PATH, and null for any other name.
//
fn getenv(arguments: *const fakes.Arguments) u64 {
    const text: [*:0]const u8 = @ptrFromInt(arguments[0]);
    if (std.mem.eql(u8, std.mem.span(text), "HOME")) {
        return @intFromPtr("/Users/ada");
    }
    return 0;
}

test "directories, environment, host names, uname and sysctl" {
    var imports = macos_table();
    var buffer: [64]u8 = undefined;
    fakes.handlers[index.getcwd] = struct {
        fn cwd(arguments: *const fakes.Arguments) u64 {
            const destination = fakes.many(u8, arguments[0]);
            @memcpy(destination[0..5], "/work");
            destination[5] = 0;
            return arguments[0];
        }
    }.cwd;
    try testing.expectEqualStrings("/work", macos.current_directory(&imports, &buffer).?);
    fakes.handlers[index.getcwd] = null;
    try testing.expect(macos.current_directory(&imports, &buffer) == null);
    fakes.results[index.getpid] = 77;
    try testing.expectEqual(@as(u32, 77), macos.process_id(&imports));
    fakes.results[index.getppid] = 7;
    try testing.expectEqual(@as(u32, 7), macos.parent_process_id(&imports));

    fakes.handlers[index.getenv] = getenv;
    try testing.expectEqualStrings("/Users/ada", macos.environment_variable(&imports, "HOME", &buffer).?);
    try testing.expect(macos.environment_variable(&imports, "NOPE", &buffer) == null);
    try testing.expect(macos.environment_variable(&imports, "x" ** 2000, &buffer) == null);

    fakes.handlers[index.gethostname] = struct {
        fn name(arguments: *const fakes.Arguments) u64 {
            @memcpy(fakes.many(u8, arguments[0])[0..4], "mac\x00");
            return 0;
        }
    }.name;
    try testing.expectEqualStrings("mac", macos.host_name(&imports, &buffer).?);
    var tiny: [1]u8 = undefined;
    try testing.expect(macos.host_name(&imports, &tiny) == null);
    fakes.handlers[index.gethostname] = null;
    fakes.results[index.gethostname] = minus_one;
    try testing.expect(macos.host_name(&imports, &buffer) == null);

    fakes.handlers[index.uname] = struct {
        fn names(arguments: *const fakes.Arguments) u64 {
            const all = fakes.pointer(macos.Utsname, arguments[0]);
            @memcpy(all.release[0..6], "24.1.0");
            @memcpy(all.version[0..6], "Darwin");
            @memcpy(all.machine[0..5], "arm64");
            return 0;
        }
    }.names;
    try testing.expectEqualStrings("24.1.0", macos.system_release(&imports, &buffer).?);
    try testing.expectEqualStrings("Darwin", macos.system_version(&imports, &buffer).?);
    try testing.expectEqualStrings("arm64", macos.machine_name(&imports, &buffer).?);
    try testing.expect(macos.machine_name(&imports, &tiny) == null);
    fakes.handlers[index.uname] = null;
    fakes.results[index.uname] = minus_one;
    try testing.expect(macos.system_release(&imports, &buffer) == null);

    fakes.handlers[index.sysctlbyname] = sysctl;
    sysctl_fails = false;
    try testing.expectEqual(@as(?u64, 16 << 30), macos.sysctl_integer(&imports, "hw.memsize"));
    try testing.expectEqual(@as(u64, 16 << 30), macos.total_memory(&imports));
    try testing.expectEqualStrings("Apple M9", macos.sysctl_string(&imports, "machdep.cpu.brand_string", &buffer).?);
    sysctl_fails = true;
    try testing.expectEqual(@as(?u64, null), macos.sysctl_integer(&imports, "hw.memsize"));
    try testing.expect(macos.sysctl_string(&imports, "machdep.cpu.brand_string", &buffer) == null);
    try testing.expectEqual(@as(u64, 0), macos.total_memory(&imports));
}

//
// Answers sysctlbyname for the names the platform code reads, or fails for any name when
// sysctl_fails is set, and for kern.boottime when boot_time_missing is set.
//
var sysctl_fails = false;
var boot_time_missing = false;
var logical_processors: u64 = 4;

fn sysctl(arguments: *const fakes.Arguments) u64 {
    if (sysctl_fails) {
        return minus_one;
    }
    const name = std.mem.span(@as([*:0]const u8, @ptrFromInt(arguments[0])));
    const length = fakes.pointer(u64, arguments[2]);
    if (std.mem.eql(u8, name, "hw.memsize")) {
        fakes.pointer(u64, arguments[1]).* = 16 << 30;
        return 0;
    }
    if (std.mem.eql(u8, name, "hw.pagesize")) {
        fakes.pointer(u64, arguments[1]).* = 16384;
        return 0;
    }
    if (std.mem.eql(u8, name, "hw.logicalcpu")) {
        fakes.pointer(u64, arguments[1]).* = logical_processors;
        return 0;
    }
    if (std.mem.eql(u8, name, "hw.ncpu")) {
        fakes.pointer(u64, arguments[1]).* = 3;
        return 0;
    }
    if (std.mem.eql(u8, name, "hw.cpufrequency")) {
        fakes.pointer(u64, arguments[1]).* = 3_200_000_000;
        return 0;
    }
    if (std.mem.eql(u8, name, "machdep.cpu.brand_string")) {
        const text = "Apple M9\x00";
        @memcpy(fakes.many(u8, arguments[1])[0..text.len], text);
        length.* = text.len;
        return 0;
    }
    if (std.mem.eql(u8, name, "kern.boottime") and !boot_time_missing) {
        const bytes = fakes.many(u8, arguments[1]);
        std.mem.writeInt(i64, bytes[0..8], 100, .little);
        std.mem.writeInt(i32, bytes[8..12], 500_000, .little);
        length.* = 16;
        return 0;
    }
    return minus_one;
}

//
// Fills the free, inactive and purgeable page counts of host_statistics's HOST_VM_INFO, after
// checking the flavor and the count of fifteen, or fails when statistics_fail is set.
//
var statistics_fail = false;

fn host_statistics(arguments: *const fakes.Arguments) u64 {
    if (statistics_fail) {
        return 5;
    }
    std.debug.assert(arguments[1] == 2);
    std.debug.assert(fakes.pointer(u32, arguments[3]).* == 15);
    const counts = fakes.many(i32, arguments[2]);
    counts[0] = 10;
    counts[2] = 3;
    counts[12] = 2;
    return 0;
}

//
// Answers sysconf(_SC_PAGESIZE) with 16384, as an Apple silicon Mac does.
//
fn sysconf(arguments: *const fakes.Arguments) u64 {
    std.debug.assert(arguments[0] == 29);
    return 16384;
}

//
// Gives soft limits for RLIMIT_AS and RLIMIT_DATA from rlimits, RLIM_INFINITY standing for
// none, or fails when rlimit_fail is set.
//
var rlimit_fail = false;
var rlimits: [2]u64 = .{ std.math.maxInt(i64), std.math.maxInt(i64) };

fn getrlimit(arguments: *const fakes.Arguments) u64 {
    if (rlimit_fail) {
        return minus_one;
    }
    const limits = fakes.pointer([2]u64, arguments[1]);
    limits.* = .{ if (arguments[0] == 5) rlimits[0] else rlimits[1], std.math.maxInt(i64) };
    return 0;
}

//
// Gives two processors' tick counts from host_processor_info, or fails when processors_fail.
//
var processors_fail = false;
var ticks: [8]i32 = .{ 1, 2, 3, 4, 5, 6, 7, 8 };

fn host_processor_info(arguments: *const fakes.Arguments) u64 {
    if (processors_fail) {
        return 5;
    }
    fakes.pointer(u32, arguments[2]).* = 2;
    fakes.pointer([*]i32, arguments[3]).* = &ticks;
    fakes.pointer(u32, arguments[4]).* = 8;
    return 0;
}

test "memory, uptime, load and processors" {
    var imports = macos_table();
    fakes.handlers[index.sysctlbyname] = sysctl;
    fakes.handlers[index.host_statistics] = host_statistics;
    fakes.handlers[index.sysconf] = sysconf;
    fakes.handlers[index.getrlimit] = getrlimit;
    fakes.results[index.mach_host_self] = 0x103;
    fakes.results[index.mach_task_self] = 0x203;
    sysctl_fails = false;
    statistics_fail = false;
    try testing.expectEqual(@as(u64, 10 * 16384), macos.free_memory(&imports));
    try testing.expectEqual(@as(u64, 15 * 16384), macos.available_memory(&imports));
    statistics_fail = true;
    try testing.expectEqual(@as(u64, 0), macos.free_memory(&imports));
    try testing.expectEqual(@as(u64, 0), macos.available_memory(&imports));
    statistics_fail = false;
    try testing.expectEqual(@as(u64, 0), macos.constrained_memory(&imports));
    rlimits = .{ 8000, std.math.maxInt(i64) };
    try testing.expectEqual(@as(u64, 8000), macos.constrained_memory(&imports));
    rlimits = .{ 8000, 6000 };
    try testing.expectEqual(@as(u64, 6000), macos.constrained_memory(&imports));
    rlimits = .{ std.math.maxInt(i64), 6000 };
    try testing.expectEqual(@as(u64, 6000), macos.constrained_memory(&imports));
    rlimit_fail = true;
    try testing.expectEqual(@as(u64, 0), macos.constrained_memory(&imports));
    rlimit_fail = false;
    rlimits = .{ std.math.maxInt(i64), std.math.maxInt(i64) };
    sysctl_fails = false;

    fakes.handlers[index.clock_gettime] = struct {
        fn now(arguments: *const fakes.Arguments) u64 {
            const time = fakes.pointer(macos.Timespec, arguments[1]);
            time.seconds = 200;
            time.nanoseconds = 0;
            return 0;
        }
    }.now;
    boot_time_missing = false;
    try testing.expectEqual(@as(f64, 99.5), macos.uptime_seconds(&imports));
    boot_time_missing = true;
    try testing.expectEqual(@as(f64, 200), macos.uptime_seconds(&imports));
    boot_time_missing = false;

    fakes.handlers[index.getloadavg] = struct {
        fn load(arguments: *const fakes.Arguments) u64 {
            fakes.many(f64, arguments[0])[0] = 1.5;
            return 1;
        }
    }.load;
    try testing.expectEqual([3]f64{ 1.5, 0, 0 }, macos.load_average(&imports));
    fakes.handlers[index.getloadavg] = null;
    fakes.results[index.getloadavg] = minus_one;
    try testing.expectEqual([3]f64{ 0, 0, 0 }, macos.load_average(&imports));

    logical_processors = 2;
    try testing.expectEqual(@as(u32, 2), macos.available_parallelism(&imports));
    logical_processors = 0;
    try testing.expectEqual(@as(u32, 3), macos.available_parallelism(&imports));
    sysctl_fails = true;
    try testing.expectEqual(@as(u32, 1), macos.available_parallelism(&imports));
    sysctl_fails = false;
    logical_processors = 2;

    fakes.handlers[index.host_processor_info] = host_processor_info;
    processors_fail = false;
    var infos: [4]platform.CpuInfo = undefined;
    try testing.expectEqual(@as(u32, 2), macos.cpu_infos(&imports, &infos));
    try testing.expectEqualStrings("Apple M9", infos[0].model[0..infos[0].model_length]);
    try testing.expectEqual(@as(u32, 3200), infos[0].speed_mhz);
    try testing.expectEqual(@as(u64, 10), infos[0].times.user);
    try testing.expectEqual(@as(u64, 80), infos[1].times.nice);
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.vm_deallocate]);
    processors_fail = true;
    sysctl_fails = true;
    var one: [1]platform.CpuInfo = undefined;
    try testing.expectEqual(@as(u32, 1), macos.cpu_infos(&imports, &one));
    try testing.expectEqualStrings("unknown", one[0].model[0..one[0].model_length]);
    sysctl_fails = false;
}

//
// Builds a getifaddrs list: a link-layer entry naming en0's hardware address, an IPv4 and an
// IPv6 address of en0, a loopback address, an entry of another family, an entry with no
// address and one with an empty name.
//
var interface_entries: [7]macos.Ifaddrs = undefined;
var interface_addresses: [7][28]u8 = undefined;
var interface_netmasks: [7][28]u8 = undefined;
var getifaddrs_fails = false;

fn getifaddrs(arguments: *const fakes.Arguments) u64 {
    if (getifaddrs_fails) {
        return minus_one;
    }
    for (&interface_entries, &interface_addresses, &interface_netmasks, 0..) |*entry, *address, *netmask, position| {
        @memset(address, 0);
        @memset(netmask, 0);
        entry.* = .{
            .next = null,
            .name = "en0",
            .flags = 0,
            .address = address,
            .netmask = netmask,
            .destination = null,
            .data = null,
        };
        if (position + 1 < interface_entries.len) {
            entry.next = &interface_entries[position + 1];
        }
    }
    interface_addresses[0][1] = 18;
    interface_addresses[0][5] = 3;
    interface_addresses[0][6] = 6;
    @memcpy(interface_addresses[0][11..17], &[_]u8{ 0xa4, 0x83, 0xe7, 0x01, 0x02, 0x03 });
    interface_addresses[1][1] = 2;
    @memcpy(interface_addresses[1][4..8], &[_]u8{ 192, 168, 0, 5 });
    @memcpy(interface_netmasks[1][4..8], &[_]u8{ 255, 255, 255, 0 });
    interface_addresses[2][1] = 30;
    interface_addresses[2][8] = 0xfe;
    interface_addresses[2][9] = 0x80;
    interface_addresses[2][23] = 1;
    std.mem.writeInt(u32, interface_addresses[2][24..28], 4, .little);
    interface_netmasks[2][8] = 0xff;
    interface_entries[3].name = "lo0";
    interface_entries[3].flags = 0x8;
    interface_entries[3].netmask = null;
    interface_addresses[3][1] = 2;
    @memcpy(interface_addresses[3][4..8], &[_]u8{ 127, 0, 0, 1 });
    interface_addresses[4][1] = 7;
    interface_entries[5].address = null;
    interface_entries[6].name = "";
    interface_addresses[6][1] = 2;
    fakes.pointer(?*macos.Ifaddrs, arguments[0]).* = &interface_entries[0];
    return 0;
}

test "network addresses walk the interface list" {
    var imports = macos_table();
    fakes.handlers[index.getifaddrs] = getifaddrs;
    getifaddrs_fails = false;
    var addresses: [8]platform.NetworkAddress = undefined;
    try testing.expectEqual(@as(u32, 3), macos.network_addresses(&imports, &addresses));
    try testing.expectEqualStrings("192.168.0.5", addresses[0].address[0..addresses[0].address_length]);
    try testing.expectEqualStrings("255.255.255.0", addresses[0].netmask[0..addresses[0].netmask_length]);
    try testing.expectEqualStrings("a4:83:e7:01:02:03", addresses[0].mac[0..17]);
    try testing.expectEqualStrings("fe80::1", addresses[1].address[0..addresses[1].address_length]);
    try testing.expectEqual(@as(u32, 4), addresses[1].scope_id);
    try testing.expect(addresses[2].internal);
    try testing.expectEqualStrings("00:00:00:00:00:00", addresses[2].mac[0..17]);
    var one: [1]platform.NetworkAddress = undefined;
    try testing.expectEqual(@as(u32, 1), macos.network_addresses(&imports, &one));
    try testing.expectEqual(@as(u32, 2), fakes.calls[index.freeifaddrs]);
    getifaddrs_fails = true;
    try testing.expectEqual(@as(u32, 0), macos.network_addresses(&imports, &addresses));
}

//
// The password entry getpwuid answers with.
//
var password_entry: macos.Passwd = .{
    .name = "ada",
    .password = null,
    .user_id = 501,
    .group_id = 20,
    .change_time = 0,
    .user_class = null,
    .gecos = null,
    .home_directory = "/Users/ada",
    .shell = "/bin/zsh",
    .expire_time = 0,
};

test "users, ids, priorities, environment changes and kills" {
    var imports = macos_table();
    fakes.results[index.getuid] = 501;
    fakes.results[index.getgid] = 20;
    fakes.results[index.geteuid] = 0;
    fakes.results[index.getegid] = 1;
    fakes.results[index.getpwuid] = @intFromPtr(&password_entry);
    var user: platform.UserInfo = undefined;
    try testing.expect(macos.user_info(&imports, &user));
    try testing.expectEqualStrings("ada", user.username[0..user.username_length]);
    try testing.expectEqualStrings("/bin/zsh", user.shell[0..user.shell_length]);
    try testing.expectEqual(@as(i64, 20), user.gid);
    fakes.results[index.getpwuid] = 0;
    try testing.expect(!macos.user_info(&imports, &user));
    const ids = macos.process_ids(&imports);
    try testing.expectEqual(@as(u32, 501), ids.user);
    try testing.expectEqual(@as(u32, 1), ids.effective_group);

    fakes.results[index.getpriority] = 10;
    try testing.expectEqual(platform.PriorityResult{ .value = 10 }, macos.priority_of(&imports, 0));
    fakes.handlers[index.getpriority] = struct {
        fn failed(_: *const fakes.Arguments) u64 {
            errno_value = 3;
            return minus_one;
        }
    }.failed;
    try testing.expectEqual(platform.PriorityResult{ .system_error = 3 }, macos.priority_of(&imports, 9));
    try testing.expectEqual(platform.PriorityResult{ .system_error = 3 }, macos.priority_of(&imports, 1 << 40));
    try testing.expectEqual(@as(?i32, 22), macos.set_priority(&imports, 0, 30));
    try testing.expectEqual(@as(?i32, 3), macos.set_priority(&imports, 1 << 40, 0));
    try testing.expectEqual(@as(?i32, null), macos.set_priority(&imports, 0, 5));
    fakes.results[index.setpriority] = minus_one;
    errno_value = 13;
    try testing.expectEqual(@as(?i32, 13), macos.set_priority(&imports, 0, 5));

    try testing.expect(macos.set_environment(&imports, "A", "1"));
    try testing.expect(macos.set_environment(&imports, "A", null));
    try testing.expect(!macos.set_environment(&imports, "A\x00", "1"));
    try testing.expect(macos.set_environment(&imports, "A", "v" ** 5000));
    try testing.expect(!macos.set_environment(&imports, "A", ("v" ** 5000) ++ "\x00"));
    mmap_fails = true;
    try testing.expect(!macos.set_environment(&imports, "A", "v" ** 5000));
    mmap_fails = false;

    fakes.results[index.setuid] = 0;
    try testing.expectEqual(@as(?i32, null), macos.set_user_id(&imports, 5, false));
    fakes.results[index.seteuid] = minus_one;
    errno_value = 1;
    try testing.expectEqual(@as(?i32, 1), macos.set_user_id(&imports, 5, true));
    try testing.expectEqual(@as(?i32, null), macos.set_group_id(&imports, 5, false));
    fakes.results[index.setegid] = minus_one;
    try testing.expectEqual(@as(?i32, 1), macos.set_group_id(&imports, 5, true));

    try testing.expectEqual(@as(?i32, null), macos.change_directory(&imports, "/tmp"));
    try testing.expectEqual(@as(?i32, 2), macos.change_directory(&imports, "a\x00"));
    try testing.expectEqual(@as(?i32, 63), macos.change_directory(&imports, "a" ** 5000));
    fakes.results[index.chdir] = minus_one;
    errno_value = 2;
    try testing.expectEqual(@as(?i32, 2), macos.change_directory(&imports, "/nope"));
    fakes.results[index.umask] = 0o022;
    try testing.expectEqual(@as(u32, 0o022), macos.file_mode_mask(&imports, 0o077));

    try testing.expectEqual(@as(?i32, null), macos.kill_process(&imports, 5, 15));
    try testing.expectEqual(@as(?i32, 3), macos.kill_process(&imports, 1 << 40, 15));
    try testing.expectEqual(@as(?i32, 22), macos.kill_process(&imports, 5, 1 << 31));
    fakes.results[index.kill] = minus_one;
    errno_value = 1;
    try testing.expectEqual(@as(?i32, 1), macos.kill_process(&imports, 5, 9));

    fakes.handlers[index.getrusage] = struct {
        fn usage(arguments: *const fakes.Arguments) u64 {
            const record = fakes.pointer(macos.Rusage, arguments[1]);
            record.user_seconds = 1;
            record.user_microseconds = 5;
            record.system_seconds = -1;
            record.max_rss_bytes = 4096;
            record.minor_page_faults = 3;
            return 0;
        }
    }.usage;
    const usage = macos.resource_usage(&imports);
    try testing.expectEqual(@as(u64, 1_000_005), usage.user_microseconds);
    try testing.expectEqual(@as(u64, 0), usage.system_microseconds);
    try testing.expectEqual(@as(u64, 4), usage.max_rss_kilobytes);
    try testing.expectEqual(@as(u64, 3), usage.minor_page_faults);

    var environment_pointer: u64 = 1234;
    fakes.results[index._NSGetEnviron] = @intFromPtr(&environment_pointer);
    try testing.expectEqual(@as(u64, 1234), macos.environment_table(&imports));
    fakes.handlers[index._NSGetExecutablePath] = struct {
        fn path(arguments: *const fakes.Arguments) u64 {
            @memcpy(fakes.many(u8, arguments[0])[0..9], "/bin/app\x00");
            return 0;
        }
    }.path;
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("/bin/app", macos.executable_path(&imports, &buffer).?);
    fakes.handlers[index.realpath] = struct {
        fn resolve(arguments: *const fakes.Arguments) u64 {
            @memcpy(fakes.many(u8, arguments[1])[0..13], "/opt/bin/app\x00");
            return arguments[1];
        }
    }.resolve;
    try testing.expectEqualStrings("/opt/bin/app", macos.executable_path(&imports, &buffer).?);
    fakes.handlers[index._NSGetExecutablePath] = null;
    fakes.results[index._NSGetExecutablePath] = minus_one;
    try testing.expect(macos.executable_path(&imports, &buffer) == null);
}

//
// The termios the terminal stand-ins keep, and whether they refuse.
//
var termios: [72]u8 = @splat(0xFF);
var get_refuses = false;
var set_refuses = false;

fn tcgetattr(arguments: *const fakes.Arguments) u64 {
    if (get_refuses) {
        errno_value = 25;
        return minus_one;
    }
    @memcpy(fakes.many(u8, arguments[1])[0..72], &termios);
    return 0;
}

fn tcsetattr(arguments: *const fakes.Arguments) u64 {
    if (set_refuses) {
        errno_value = 25;
        return minus_one;
    }
    @memcpy(&termios, fakes.many(u8, arguments[2])[0..72]);
    return 0;
}

//
// A select that finds `select_ready` of the descriptors asked for, a word of bits for each 32.
//
var select_ready: u32 = 0;

fn select(arguments: *const fakes.Arguments) u64 {
    const set = fakes.many(u32, arguments[1]);
    set[0] &= select_ready;
    return @popCount(set[0]);
}

test "waiting reads, terminals and signal handlers" {
    var imports = macos_table();
    fakes.handlers[index.select] = select;
    fakes.results[index.read] = 4;
    const host: platform.Platform = .{ .os = .macos, .imports = &imports, .standard_input = 0, .standard_output = 1, .standard_error = 2, .arguments = 0, .environment = 0 };
    var first: platform.WaitingRead = undefined;
    var second: platform.WaitingRead = undefined;
    platform.start_waiting_read(&host, 0, &first);
    platform.start_waiting_read(&host, 5, &second);
    select_ready = 0;
    platform.wait_for_reads(&host, &.{ &first, &second }, 10);
    try testing.expect(!first.done and !second.done);
    select_ready = 1 << 5;
    platform.wait_for_reads(&host, &.{ &first, &second }, -1);
    try testing.expect(!first.done and second.done);
    try testing.expectEqual(@as(u32, 4), second.count);
    // Nothing after all, then an error.
    select_ready = 1;
    fakes.results[index.read] = minus_one;
    errno_value = 35;
    platform.wait_for_reads(&host, &.{&first}, -1);
    try testing.expect(!first.done);
    errno_value = 9;
    platform.wait_for_reads(&host, &.{&first}, -1);
    try testing.expect(first.done and first.failed == 9);
    // A descriptor select can't take is read at once, and so is each when select fails.
    platform.start_waiting_read(&host, 2000, &first);
    platform.wait_for_reads(&host, &.{&first}, -1);
    try testing.expect(first.done);
    platform.start_waiting_read(&host, 0, &first);
    fakes.handlers[index.select] = null;
    fakes.results[index.select] = minus_one;
    platform.wait_for_reads(&host, &.{&first}, -1);
    try testing.expect(first.done);
    errno_value = 4;
    platform.start_waiting_read(&host, 0, &first);
    platform.wait_for_reads(&host, &.{&first}, -1);
    try testing.expect(!first.done);
    fakes.results[index.isatty] = 1;
    try testing.expect(macos.stream_is_tty(&imports, 0));
    fakes.results[index.isatty] = 0;
    try testing.expect(!macos.stream_is_tty(&imports, 0));

    fakes.handlers[index.ioctl] = struct {
        fn window(arguments: *const fakes.Arguments) u64 {
            const size = fakes.many(u16, arguments[2]);
            size[0] = 50;
            size[1] = 132;
            return 0;
        }
    }.window;
    var columns: u32 = 0;
    var rows: u32 = 0;
    try testing.expectEqual(@as(i32, 0), macos.terminal_size(&imports, 1, &columns, &rows));
    try testing.expectEqual(@as(u32, 132), columns);
    try testing.expectEqual(@as(u32, 50), rows);
    fakes.handlers[index.ioctl] = null;
    fakes.results[index.ioctl] = minus_one;
    errno_value = 25;
    try testing.expectEqual(@as(i32, -25), macos.terminal_size(&imports, 1, &columns, &rows));

    fakes.handlers[index.tcgetattr] = tcgetattr;
    fakes.handlers[index.tcsetattr] = tcsetattr;
    get_refuses = false;
    set_refuses = false;
    termios = @splat(0xFF);
    var saved: [72]u8 = undefined;
    var saved_valid = false;
    try testing.expectEqual(@as(i32, 0), macos.terminal_set_mode(&imports, 0, 0, &saved, &saved_valid));
    try testing.expectEqual(@as(i32, 0), macos.terminal_set_mode(&imports, 0, 2, &saved, &saved_valid));
    try testing.expect(saved_valid);
    try testing.expectEqual(@as(u8, 1), termios[48]);
    try testing.expectEqual(@as(i32, 0), macos.terminal_set_mode(&imports, 0, 3, &saved, &saved_valid));
    try testing.expectEqual(@as(i32, 0), macos.terminal_set_mode(&imports, 0, 0, &saved, &saved_valid));
    try testing.expectEqual(@as(u8, 0xFF), termios[48]);
    set_refuses = true;
    try testing.expectEqual(@as(i32, -25), macos.terminal_set_mode(&imports, 0, 0, &saved, &saved_valid));
    try testing.expectEqual(@as(i32, -25), macos.terminal_set_mode(&imports, 0, 2, &saved, &saved_valid));
    get_refuses = true;
    try testing.expectEqual(@as(i32, -25), macos.terminal_set_mode(&imports, 0, 2, &saved, &saved_valid));

    fakes.results[index.sigaction] = 0;
    try testing.expect(macos.install_signal_handler(&imports, 2));
    try testing.expect(!macos.install_signal_handler(&imports, 0));
    try testing.expect(!macos.install_signal_handler(&imports, 99));
    fakes.calls[index.sigaction] = 0;
    macos.set_signal_ignored(&imports, 13, true);
    macos.set_signal_ignored(&imports, 13, false);
    try testing.expectEqual(2, fakes.calls[index.sigaction]);
    _ = platform.take_pending_signals(undefined);
    macos.__signal_handler(15);
    macos.__signal_handler(0);
    try testing.expectEqual(@as(u64, 1 << 15), platform.take_pending_signals(undefined));
}

test "replacing the program reports the errno execve gives" {
    var imports = macos_table();
    fakes.handlers[platform.macos_index.execve] = struct {
        fn refuse(arguments: *const fakes.Arguments) u64 {
            _ = arguments;
            errno_value = 2;
            return minus_one;
        }
    }.refuse;
    const arguments = [_:null]?[*:0]const u8{"tool"};
    const environment = [_:null]?[*:0]const u8{};
    try testing.expectEqual(
        @as(i32, 2),
        macos.replace_program(&imports, "/no/tool", &arguments, &environment),
    );
}
