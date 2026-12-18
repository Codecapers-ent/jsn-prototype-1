//
// Calls the libSystem functions of the macOS imports table, whose addresses the executable's
// startup code passes in, with the C calling convention of the processor.
//

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform.zig");

const assert = std.debug.assert;
const macos_index = platform.macos_index;

//
// The imports table indexes of the six file functions whose name differs by processor:
// x86_64 calls the $INODE64 forms, since its unsuffixed forms fill the older structs with
// 32-bit inodes, and aarch64 calls the unsuffixed forms, the only ones its libSystem has.
//
const on_aarch64 = builtin.cpu.arch == .aarch64;
pub const stat_index: u32 = if (on_aarch64) macos_index.stat_aarch64 else macos_index.stat_inode64;
pub const lstat_index: u32 = if (on_aarch64) macos_index.lstat_aarch64 else macos_index.lstat_inode64;
pub const fstat_index: u32 = if (on_aarch64) macos_index.fstat_aarch64 else macos_index.fstat_inode64;
pub const fdopendir_index: u32 =
    if (on_aarch64) macos_index.fdopendir_aarch64 else macos_index.fdopendir_inode64;
pub const readdir_index: u32 =
    if (on_aarch64) macos_index.readdir_aarch64 else macos_index.readdir_inode64;
pub const statfs_index: u32 = if (on_aarch64) macos_index.statfs_aarch64 else macos_index.statfs_inode64;

//
// The clock ids of macOS clock_gettime.
//
pub const clock_realtime: u64 = 0;
pub const clock_monotonic: u64 = 6;

//
// The mmap protection and flag bits: PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON.
//
pub const protection_read_write: i32 = 3;
pub const map_private_anonymous: i32 = 0x1002;

//
// The two words of a struct timespec.
//
pub const Timespec = extern struct {
    seconds: i64,
    nanoseconds: i64,
};

//
// The struct tm localtime_r fills, as macOS lays it out: nine ints, then the offset from UTC in
// seconds and the zone name.
//
pub const Tm = extern struct {
    second: i32,
    minute: i32,
    hour: i32,
    day: i32,
    month: i32,
    year: i32,
    weekday: i32,
    year_day: i32,
    is_daylight_saving: i32,
    offset_seconds: i64,
    zone_name: ?[*:0]const u8,
};

//
// The signature of write.
//
pub const WriteFunction = *const fn (i32, [*]const u8, u64) callconv(.c) i64;

//
// The signature of mmap.
//
pub const MmapFunction = *const fn (?*anyopaque, u64, i32, i32, i32, i64) callconv(.c) i64;

//
// The signature of munmap.
//
pub const MunmapFunction = *const fn ([*]u8, u64) callconv(.c) i32;

//
// The signature of mprotect.
//
pub const MprotectFunction = *const fn ([*]u8, u64, i32) callconv(.c) i32;

//
// The signature of exit.
//
pub const ExitFunction = *const fn (i32) callconv(.c) noreturn;

//
// The signature of clock_gettime.
//
pub const ClockGettimeFunction = *const fn (u64, *Timespec) callconv(.c) i32;

//
// The signature of nanosleep.
//
pub const NanosleepFunction = *const fn (*const Timespec, ?*Timespec) callconv(.c) i32;

//
// The signature of getentropy.
//
pub const GetentropyFunction = *const fn ([*]u8, u64) callconv(.c) i32;

//
// The signature of getcwd.
//
pub const GetcwdFunction = *const fn ([*]u8, u64) callconv(.c) ?[*]u8;

//
// The signature of getpid.
//
pub const GetpidFunction = *const fn () callconv(.c) i32;

//
// The signature of localtime_r.
//
pub const LocaltimeFunction = *const fn (*const i64, *Tm) callconv(.c) ?*Tm;

//
// Returns the function at an index of the imports table as a function pointer of type
// `Function`.
//
pub fn imported(comptime Function: type, imports: [*]const u64, index: u32) Function {
    assert(index < platform.macos_imports.len);
    const address = imports[index];
    assert(address != 0);
    return @ptrFromInt(address);
}

//
// Writes `bytes` to a file descriptor with one call to write. Returns whether every byte was
// written.
//
pub fn write(imports: [*]const u64, descriptor: u32, bytes: []const u8) bool {
    assert(descriptor < (1 << 31));
    const function = imported(WriteFunction, imports, macos_index.write);
    const result = function(@intCast(descriptor), bytes.ptr, bytes.len);
    if (result < 0) {
        return false;
    }
    return @as(u64, @intCast(result)) == bytes.len;
}

//
// Maps `length` bytes of zeroed private memory. Returns null when mmap fails.
//
pub fn map(imports: [*]const u64, length: u64) ?[*]u8 {
    assert(length > 0);
    const function = imported(MmapFunction, imports, macos_index.mmap);
    const result = function(null, length, protection_read_write, map_private_anonymous, -1, 0);
    if (result == -1) {
        return null;
    }
    assert(result > 0);
    return @ptrFromInt(@as(u64, @intCast(result)));
}

//
// Unmaps `length` bytes at `memory`.
//
pub fn unmap(imports: [*]const u64, memory: [*]u8, length: u64) void {
    const function = imported(MunmapFunction, imports, macos_index.munmap);
    const result = function(memory, length);
    assert(result == 0);
}

//
// Makes `length` bytes at `memory` inaccessible. Returns whether mprotect did it.
//
pub fn protect_none(imports: [*]const u64, memory: [*]u8, length: u64) bool {
    const function = imported(MprotectFunction, imports, macos_index.mprotect);
    return function(memory, length, 0) == 0;
}

//
// Ends the process with an exit code.
//
pub fn exit(imports: [*]const u64, code: u8) noreturn {
    const function = imported(ExitFunction, imports, macos_index.exit);
    function(code);
}

//
// Returns the nanoseconds of a clock.
//
pub fn clock_nanoseconds(imports: [*]const u64, clock: u64) u64 {
    const function = imported(ClockGettimeFunction, imports, macos_index.clock_gettime);
    var time: Timespec = .{
        .seconds = 0,
        .nanoseconds = 0,
    };
    const result = function(clock, &time);
    assert(result == 0);
    assert(time.seconds >= 0);
    return @as(u64, @intCast(time.seconds)) * std.time.ns_per_s + @as(u64, @intCast(time.nanoseconds));
}

//
// Sleeps for `nanoseconds`.
//
pub fn sleep(imports: [*]const u64, nanoseconds: u64) void {
    const function = imported(NanosleepFunction, imports, macos_index.nanosleep);
    const request: Timespec = .{
        .seconds = @intCast(nanoseconds / std.time.ns_per_s),
        .nanoseconds = @intCast(nanoseconds % std.time.ns_per_s),
    };
    _ = function(&request, null);
}

//
// Fills `buffer` with getentropy, which takes at most 256 bytes a call.
//
pub fn fill_random(imports: [*]const u64, buffer: []u8) void {
    assert(buffer.len <= 256);
    const function = imported(GetentropyFunction, imports, macos_index.getentropy);
    const result = function(buffer.ptr, buffer.len);
    assert(result == 0);
}

//
// Returns the offset of local time from UTC in minutes at a moment in milliseconds since the
// epoch, from localtime_r's tm_gmtoff.
//
pub fn local_offset_minutes(imports: [*]const u64, epoch_milliseconds: i64) i32 {
    const function = imported(LocaltimeFunction, imports, macos_index.localtime_r);
    const seconds: i64 = @divFloor(epoch_milliseconds, std.time.ms_per_s);
    var broken_down: Tm = std.mem.zeroes(Tm);
    const result = function(&seconds, &broken_down);
    if (result == null) {
        return 0;
    }
    assert(@abs(broken_down.offset_seconds) < 24 * 60 * 60);
    return @intCast(@divTrunc(broken_down.offset_seconds, 60));
}

//
// Writes the current directory's absolute path into `buffer` with getcwd and returns it, without
// its zero byte, or returns null when it does not fit or cannot be read.
//
pub fn current_directory(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    const function = imported(GetcwdFunction, imports, macos_index.getcwd);
    const result = function(buffer.ptr, buffer.len) orelse return null;
    assert(result == buffer.ptr);
    const length = std.mem.indexOfScalar(u8, buffer, 0) orelse return null;
    if (length == 0) {
        return null;
    }
    return buffer[0..length];
}

//
// Returns the process id with getpid, which cannot fail.
//
pub fn process_id(imports: [*]const u64) u32 {
    const function = imported(GetpidFunction, imports, macos_index.getpid);
    const result = function();
    assert(result > 0);
    return @intCast(result);
}


//
// The struct utsname uname fills: five fields of 256 bytes each.
//
pub const Utsname = extern struct {
    system_name: [256]u8,
    node_name: [256]u8,
    release: [256]u8,
    version: [256]u8,
    machine: [256]u8,
};

//
// The struct passwd getpwuid returns, as macOS lays it out.
//
pub const Passwd = extern struct {
    name: ?[*:0]const u8,
    password: ?[*:0]const u8,
    user_id: u32,
    group_id: u32,
    change_time: i64,
    user_class: ?[*:0]const u8,
    gecos: ?[*:0]const u8,
    home_directory: ?[*:0]const u8,
    shell: ?[*:0]const u8,
    expire_time: i64,
};

//
// One entry of the list getifaddrs returns. The addresses are sockaddr structures read as
// bytes: the length first, then the family, then the address at a family-dependent offset.
//
pub const Ifaddrs = extern struct {
    next: ?*Ifaddrs,
    name: ?[*:0]const u8,
    flags: u32,
    address: ?[*]const u8,
    netmask: ?[*]const u8,
    destination: ?[*]const u8,
    data: ?*anyopaque,
};

comptime {
    assert(@sizeOf(Utsname) == 1280);
    assert(@sizeOf(Passwd) == 72);
    assert(@sizeOf(Ifaddrs) == 56);
}

//
// The signature of getenv.
//
pub const GetenvFunction = *const fn ([*:0]const u8) callconv(.c) ?[*:0]const u8;

//
// The signature of gethostname.
//
pub const GethostnameFunction = *const fn ([*]u8, u64) callconv(.c) i32;

//
// The signature of uname.
//
pub const UnameFunction = *const fn (*Utsname) callconv(.c) i32;

//
// The signature of sysctlbyname.
//
pub const SysctlbynameFunction = *const fn (
    [*:0]const u8,
    ?[*]u8,
    *u64,
    ?[*]const u8,
    u64,
) callconv(.c) i32;

//
// The signature of getloadavg.
//
pub const GetloadavgFunction = *const fn ([*]f64, i32) callconv(.c) i32;

//
// The signature of getuid and getgid.
//
pub const GetidFunction = *const fn () callconv(.c) u32;

//
// The signature of getpwuid.
//
pub const GetpwuidFunction = *const fn (u32) callconv(.c) ?*Passwd;

//
// The signature of getpriority.
//
pub const GetpriorityFunction = *const fn (i32, i32) callconv(.c) i32;

//
// The signature of setpriority.
//
pub const SetpriorityFunction = *const fn (i32, i32, i32) callconv(.c) i32;

//
// The signature of __error, which returns the address of this thread's errno.
//
pub const ErrorFunction = *const fn () callconv(.c) *i32;

//
// The signature of getifaddrs.
//
pub const GetifaddrsFunction = *const fn (*?*Ifaddrs) callconv(.c) i32;

//
// The signature of freeifaddrs.
//
pub const FreeifaddrsFunction = *const fn (*Ifaddrs) callconv(.c) void;

//
// The signature of mach_host_self and mach_task_self, which return a Mach port.
//
pub const MachSelfFunction = *const fn () callconv(.c) u32;

//
// The signature of host_statistics64.
//
pub const HostStatistics64Function = *const fn (u32, i32, [*]i32, *u32) callconv(.c) i32;

//
// The signature of host_processor_info.
//
pub const HostProcessorInfoFunction = *const fn (u32, i32, *u32, *[*]i32, *u32) callconv(.c) i32;

//
// The signature of vm_deallocate.
//
pub const VmDeallocateFunction = *const fn (u32, u64, u64) callconv(.c) i32;

//
// Returns the length of a zero-terminated string, looking at most 8192 bytes, for the strings
// libSystem returns.
//
pub fn c_string_length(text: [*:0]const u8) u32 {
    var length: u32 = 0;
    while (length < 8192 and text[length] != 0) {
        length += 1;
    }
    assert(length <= 8192);
    return length;
}

//
// Copies a zero-terminated string into `buffer` and returns it, or returns null when the
// string is null or does not fit.
//
pub fn copy_c_string(text: ?[*:0]const u8, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    const value = text orelse return null;
    const length = c_string_length(value);
    if (length > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..length], value[0..length]);
    return buffer[0..length];
}

//
// Copies a zero-terminated string into a fixed array, cut short when it does not fit, and
// returns how many bytes were copied. A null string copies nothing.
//
pub fn store_c_string(destination: []u8, text: ?[*:0]const u8) u32 {
    assert(destination.len > 0);
    const value = text orelse {
        @memset(destination, 0);
        return 0;
    };
    const length = c_string_length(value);
    return platform.store_string(destination, value[0..length]);
}

//
// Writes the value of the environment variable `name` into `buffer` and returns it, or
// returns null when it is not set, does not fit, or its name is longer than getenv is given
// room for here.
//
pub fn environment_variable(imports: [*]const u64, name: []const u8, buffer: []u8) ?[]u8 {
    assert(name.len > 0);
    assert(buffer.len > 0);
    var name_buffer: [1024]u8 = undefined;
    if (name.len >= name_buffer.len) {
        return null;
    }
    @memcpy(name_buffer[0..name.len], name);
    name_buffer[name.len] = 0;
    const function = imported(GetenvFunction, imports, macos_index.getenv);
    const value = function(@ptrCast(&name_buffer));
    return copy_c_string(value, buffer);
}

//
// Writes the host name into `buffer` and returns it, or returns null when gethostname fails
// or the name does not fit.
//
pub fn host_name(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    var name_buffer: [256]u8 = std.mem.zeroes([256]u8);
    const function = imported(GethostnameFunction, imports, macos_index.gethostname);
    if (function(&name_buffer, name_buffer.len) != 0) {
        return null;
    }
    const length = std.mem.indexOfScalar(u8, &name_buffer, 0) orelse return null;
    if (length > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..length], name_buffer[0..length]);
    return buffer[0..length];
}

//
// Writes one field of the uname result, chosen by `field` counting from zero in Utsname
// order, into `buffer` and returns it, or returns null when uname fails or the field does
// not fit.
//
pub fn uname_field(imports: [*]const u64, field: u32, buffer: []u8) ?[]u8 {
    assert(field < 5);
    assert(buffer.len > 0);
    var names: Utsname = std.mem.zeroes(Utsname);
    const function = imported(UnameFunction, imports, macos_index.uname);
    if (function(&names) != 0) {
        return null;
    }
    const fields = [_]*const [256]u8{
        &names.system_name,
        &names.node_name,
        &names.release,
        &names.version,
        &names.machine,
    };
    const text = fields[field];
    const length = std.mem.indexOfScalar(u8, text, 0) orelse text.len;
    if (length > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..length], text[0..length]);
    return buffer[0..length];
}

//
// Writes the Darwin release, such as "24.3.0", into `buffer` and returns it.
//
pub fn system_release(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    return uname_field(imports, 2, buffer);
}

//
// Writes the Darwin version, such as "Darwin Kernel Version 24.3.0: ...", into `buffer` and
// returns it.
//
pub fn system_version(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    return uname_field(imports, 3, buffer);
}

//
// Writes the machine name, "arm64" or "x86_64", into `buffer` and returns it.
//
pub fn machine_name(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    return uname_field(imports, 4, buffer);
}

//
// Reads the sysctl named `name` as an integer and returns it, or null when sysctlbyname
// fails. The value is read into eight zeroed bytes, which holds both the int and the
// quad-sized sysctls this file reads, on the little-endian processors macOS runs on.
//
pub fn sysctl_integer(imports: [*]const u64, name: [*:0]const u8) ?u64 {
    var value: u64 = 0;
    var length: u64 = @sizeOf(u64);
    const function = imported(SysctlbynameFunction, imports, macos_index.sysctlbyname);
    const result = function(name, @ptrCast(&value), &length, null, 0);
    if (result != 0) {
        return null;
    }
    assert(length == 4 or length == 8);
    return value;
}

//
// Writes the sysctl string named `name` into `buffer` and returns it, or returns null when
// sysctlbyname fails or the string, with its zero byte, does not fit in the room given it
// here. The returned text has no zero byte.
//
pub fn sysctl_string(imports: [*]const u64, name: [*:0]const u8, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    var length: u64 = buffer.len;
    const function = imported(SysctlbynameFunction, imports, macos_index.sysctlbyname);
    const result = function(name, buffer.ptr, &length, null, 0);
    if (result != 0) {
        return null;
    }
    assert(length <= buffer.len);
    if (length > 0 and buffer[length - 1] == 0) {
        length -= 1;
    }
    return buffer[0..length];
}

//
// Returns the total memory in bytes, the hw.memsize sysctl, or zero when it cannot be read.
//
pub fn total_memory(imports: [*]const u64) u64 {
    const value = sysctl_integer(imports, "hw.memsize") orelse return 0;
    assert(value > 0);
    return value;
}

//
// Returns the free memory in bytes: the free page count of host_statistics64's
// HOST_VM_INFO64 times the page size, which is what node reports on macOS, or zero when the
// count cannot be read.
//
pub fn free_memory(imports: [*]const u64) u64 {
    const host_self = imported(MachSelfFunction, imports, macos_index.mach_host_self);
    const statistics = imported(
        HostStatistics64Function,
        imports,
        macos_index.host_statistics64,
    );
    //
    // vm_statistics64 is 168 bytes, 42 integer_t values, and the count handed to
    // host_statistics64 must cover the whole structure the kernel writes.
    //
    var counts: [42]i32 = std.mem.zeroes([42]i32);
    var count: u32 = counts.len;
    const host_port = host_self();
    assert(host_port != 0);
    if (statistics(host_port, 4, &counts, &count) != 0) {
        return 0;
    }
    const free_pages: u32 = @bitCast(counts[0]);
    var page_size: u64 = 4096;
    if (sysctl_integer(imports, "hw.pagesize")) |value| {
        if (value > 0) {
            page_size = value;
        }
    }
    assert(page_size >= 4096);
    return @as(u64, free_pages) * page_size;
}

//
// Returns how many seconds the system has been running: the wall clock now minus the
// kern.boottime sysctl, or the monotonic clock when the boot time cannot be read.
//
pub fn uptime_seconds(imports: [*]const u64) f64 {
    var boot_time: [16]u8 = std.mem.zeroes([16]u8);
    var length: u64 = boot_time.len;
    const function = imported(SysctlbynameFunction, imports, macos_index.sysctlbyname);
    const result = function("kern.boottime", &boot_time, &length, null, 0);
    if (result == 0 and length >= 12) {
        const boot_seconds = std.mem.readInt(i64, boot_time[0..8], .little);
        const boot_microseconds = std.mem.readInt(i32, boot_time[8..12], .little);
        if (boot_seconds > 0) {
            const now_nanoseconds = clock_nanoseconds(imports, clock_realtime);
            const now_seconds = @as(f64, @floatFromInt(now_nanoseconds)) / std.time.ns_per_s;
            const boot = @as(f64, @floatFromInt(boot_seconds)) +
                @as(f64, @floatFromInt(boot_microseconds)) / std.time.us_per_s;
            const uptime = now_seconds - boot;
            if (uptime >= 0) {
                return uptime;
            }
        }
    }
    const monotonic = clock_nanoseconds(imports, clock_monotonic);
    return @as(f64, @floatFromInt(monotonic)) / std.time.ns_per_s;
}

//
// Returns the load averages of the last 1, 5 and 15 minutes from getloadavg, zeroes for any
// it does not give.
//
pub fn load_average(imports: [*]const u64) [3]f64 {
    var averages: [3]f64 = .{ 0, 0, 0 };
    const function = imported(GetloadavgFunction, imports, macos_index.getloadavg);
    const count = function(&averages, 3);
    if (count < 3) {
        var index: u32 = 0;
        if (count > 0) {
            index = @intCast(count);
        }
        while (index < 3) {
            averages[index] = 0;
            index += 1;
        }
    }
    return averages;
}

//
// Returns how many logical processors the system has, the hw.logicalcpu sysctl, then
// hw.ncpu, then one.
//
pub fn available_parallelism(imports: [*]const u64) u32 {
    if (sysctl_integer(imports, "hw.logicalcpu")) |value| {
        if (value > 0 and value < (1 << 32)) {
            return @intCast(value);
        }
    }
    if (sysctl_integer(imports, "hw.ncpu")) |value| {
        if (value > 0 and value < (1 << 32)) {
            return @intCast(value);
        }
    }
    return 1;
}

//
// Fills `out` with one entry per logical processor and returns how many were filled. The
// model is the machdep.cpu.brand_string sysctl, the same for every processor, the speed is
// the hw.cpufrequency sysctl in megahertz, zero on Apple silicon where that sysctl is
// absent, as node reports there, and the times are host_processor_info's per-processor tick
// counts at ten milliseconds a tick, the scale node uses. The interrupt time is zero, as
// node reports on macOS.
//
pub fn cpu_infos(imports: [*]const u64, out: []platform.CpuInfo) u32 {
    assert(out.len > 0);
    var count = available_parallelism(imports);
    if (count > out.len) {
        count = @intCast(out.len);
    }
    assert(count >= 1);
    var model_buffer: [128]u8 = undefined;
    var model: []const u8 = "unknown";
    if (sysctl_string(imports, "machdep.cpu.brand_string", &model_buffer)) |text| {
        if (text.len > 0) {
            model = text;
        }
    }
    var speed_mhz: u32 = 0;
    if (sysctl_integer(imports, "hw.cpufrequency")) |hertz| {
        speed_mhz = @intCast(hertz / std.time.us_per_s);
    }
    for (out[0..count]) |*info| {
        info.* = std.mem.zeroes(platform.CpuInfo);
        info.model_length = platform.store_string(&info.model, model);
        info.speed_mhz = speed_mhz;
    }
    const host_self = imported(MachSelfFunction, imports, macos_index.mach_host_self);
    const processor_info = imported(
        HostProcessorInfoFunction,
        imports,
        macos_index.host_processor_info,
    );
    var processor_count: u32 = 0;
    var ticks: [*]i32 = undefined;
    var ticks_count: u32 = 0;
    const result = processor_info(host_self(), 2, &processor_count, &ticks, &ticks_count);
    if (result == 0) {
        var index: u32 = 0;
        while (index < count and index < processor_count) {
            const base = index * 4;
            if (base + 4 <= ticks_count) {
                out[index].times = .{
                    .user = @as(u64, @as(u32, @bitCast(ticks[base]))) * 10,
                    .system = @as(u64, @as(u32, @bitCast(ticks[base + 1]))) * 10,
                    .idle = @as(u64, @as(u32, @bitCast(ticks[base + 2]))) * 10,
                    .nice = @as(u64, @as(u32, @bitCast(ticks[base + 3]))) * 10,
                    .interrupt = 0,
                };
            }
            index += 1;
        }
        const task_self = imported(MachSelfFunction, imports, macos_index.mach_task_self);
        const deallocate = imported(VmDeallocateFunction, imports, macos_index.vm_deallocate);
        const address: u64 = @intFromPtr(ticks);
        _ = deallocate(task_self(), address, @as(u64, ticks_count) * 4);
    }
    assert(count <= out.len);
    return count;
}

//
// Returns the mac address bytes of the interface `name` from the getifaddrs list headed by
// `head`, whose AF_LINK entry holds them after its name, or all zeroes when the list has no
// such entry, as for a loopback interface.
//
pub fn mac_address_of(head: *Ifaddrs, name: []const u8) [6]u8 {
    assert(name.len > 0);
    var mac_bytes: [6]u8 = std.mem.zeroes([6]u8);
    var entry: ?*Ifaddrs = head;
    var steps: u32 = 0;
    while (entry) |current| {
        steps += 1;
        if (steps > 4096) {
            break;
        }
        entry = current.next;
        const address = current.address orelse continue;
        if (address[1] != 18) {
            continue;
        }
        const entry_name = current.name orelse continue;
        const entry_name_length = c_string_length(entry_name);
        if (!std.mem.eql(u8, entry_name[0..entry_name_length], name)) {
            continue;
        }
        const name_length = address[5];
        const address_length = address[6];
        if (address_length >= 6) {
            @memcpy(&mac_bytes, address[8 + name_length ..][0..6]);
            return mac_bytes;
        }
    }
    return mac_bytes;
}

//
// Fills `out` with one entry per IPv4 or IPv6 address of the getifaddrs list and returns how
// many were filled, each with its interface name, netmask, mac address, loopback flag and,
// for IPv6, scope id.
//
pub fn network_addresses(imports: [*]const u64, out: []platform.NetworkAddress) u32 {
    assert(out.len > 0);
    const get_list = imported(GetifaddrsFunction, imports, macos_index.getifaddrs);
    var head: ?*Ifaddrs = null;
    if (get_list(&head) != 0) {
        return 0;
    }
    const list = head orelse return 0;
    defer {
        const free_list = imported(FreeifaddrsFunction, imports, macos_index.freeifaddrs);
        free_list(list);
    }
    var filled: u32 = 0;
    var entry: ?*Ifaddrs = list;
    var steps: u32 = 0;
    while (entry) |current| {
        steps += 1;
        if (steps > 4096 or filled >= out.len) {
            break;
        }
        entry = current.next;
        const address = current.address orelse continue;
        const family = address[1];
        if (family != 2 and family != 30) {
            continue;
        }
        const name_pointer = current.name orelse continue;
        const name_length = c_string_length(name_pointer);
        const name = name_pointer[0..name_length];
        if (name.len == 0) {
            continue;
        }
        var result = &out[filled];
        platform.clear_network_address(result);
        result.interface_name_length = platform.store_string(&result.interface_name, name);
        result.internal = current.flags & 0x8 != 0;
        const mac_bytes = mac_address_of(list, name);
        const mac_text = platform.format_mac(&mac_bytes, &result.mac);
        assert(mac_text.len == 17);
        result.mac[17] = 0;
        if (family == 2) {
            var address_bytes: [4]u8 = undefined;
            @memcpy(&address_bytes, address[4..8]);
            const address_text = platform.format_ipv4(&address_bytes, &result.address);
            result.address_length = @intCast(address_text.len);
            var netmask_bytes: [4]u8 = std.mem.zeroes([4]u8);
            if (current.netmask) |netmask| {
                @memcpy(&netmask_bytes, netmask[4..8]);
            }
            const netmask_text = platform.format_ipv4(&netmask_bytes, &result.netmask);
            result.netmask_length = @intCast(netmask_text.len);
            result.family = .ipv4;
            result.scope_id = 0;
        } else {
            var address_bytes: [16]u8 = undefined;
            @memcpy(&address_bytes, address[8..24]);
            const address_text = platform.format_ipv6(&address_bytes, &result.address);
            result.address_length = @intCast(address_text.len);
            var netmask_bytes: [16]u8 = std.mem.zeroes([16]u8);
            if (current.netmask) |netmask| {
                @memcpy(&netmask_bytes, netmask[8..24]);
            }
            const netmask_text = platform.format_ipv6(&netmask_bytes, &result.netmask);
            result.netmask_length = @intCast(netmask_text.len);
            result.family = .ipv6;
            result.scope_id = std.mem.readInt(u32, address[24..28], .little);
        }
        assert(result.address_length > 0);
        filled += 1;
    }
    assert(filled <= out.len);
    return filled;
}

//
// Fills `out` with the user the process runs as, from getuid and its getpwuid entry, and
// returns whether an entry was found.
//
pub fn user_info(imports: [*]const u64, out: *platform.UserInfo) bool {
    const get_user_id = imported(GetidFunction, imports, macos_index.getuid);
    const get_group_id = imported(GetidFunction, imports, macos_index.getgid);
    const get_entry = imported(GetpwuidFunction, imports, macos_index.getpwuid);
    const user_id = get_user_id();
    const entry = get_entry(user_id) orelse return false;
    out.* = std.mem.zeroes(platform.UserInfo);
    out.uid = user_id;
    out.gid = get_group_id();
    out.username_length = store_c_string(&out.username, entry.name);
    out.home_directory_length = store_c_string(&out.home_directory, entry.home_directory);
    out.shell_length = store_c_string(&out.shell, entry.shell);
    out.has_shell = out.shell_length > 0;
    assert(out.username_length > 0);
    return true;
}

//
// Returns the scheduling priority of the process `pid`, or of this process when pid is zero,
// or the errno that stopped the read. A priority of -1 is a real priority, so errno is
// cleared before getpriority and read after it, through __error, to tell the two apart.
//
pub fn priority_of(imports: [*]const u64, pid: i64) platform.PriorityResult {
    assert(pid >= 0);
    if (pid > std.math.maxInt(i32)) {
        return .{
            .system_error = 3,
        };
    }
    const error_address = imported(ErrorFunction, imports, macos_index.__error);
    const errno_pointer = error_address();
    errno_pointer.* = 0;
    const function = imported(GetpriorityFunction, imports, macos_index.getpriority);
    const result = function(0, @intCast(pid));
    if (result == -1 and errno_pointer.* != 0) {
        return .{
            .system_error = errno_pointer.*,
        };
    }
    assert(result >= -20);
    assert(result <= 19);
    return .{
        .value = result,
    };
}

//
// Sets the scheduling priority of the process `pid`, or of this process when pid is zero.
// Returns null when setpriority set it, or the errno that stopped it. A priority outside -20
// to 19 is EINVAL, 22, as node reports it.
//
pub fn set_priority(imports: [*]const u64, pid: i64, priority: i32) ?i32 {
    assert(pid >= 0);
    if (priority < -20 or priority > 19) {
        return 22;
    }
    if (pid > std.math.maxInt(i32)) {
        return 3;
    }
    const function = imported(SetpriorityFunction, imports, macos_index.setpriority);
    if (function(0, @intCast(pid), priority) == 0) {
        return null;
    }
    const error_address = imported(ErrorFunction, imports, macos_index.__error);
    const errno_value = error_address().*;
    assert(errno_value != 0);
    return errno_value;
}

//
// The signature of read.
//
pub const ReadFunction = *const fn (i32, [*]u8, u64) callconv(.c) i64;

//
// The signature of getppid.
//
pub const GetppidFunction = *const fn () callconv(.c) i32;

//
// The signature of setuid, seteuid, setgid and setegid.
//
pub const SetidFunction = *const fn (u32) callconv(.c) i32;

//
// The signature of chdir.
//
pub const ChdirFunction = *const fn ([*:0]const u8) callconv(.c) i32;

//
// The signature of umask.
//
pub const UmaskFunction = *const fn (i32) callconv(.c) i32;

//
// The signature of kill.
//
pub const KillFunction = *const fn (i32, i32) callconv(.c) i32;

//
// The signature of getrusage.
//
pub const GetrusageFunction = *const fn (i32, *Rusage) callconv(.c) i32;

//
// The signature of isatty.
//
pub const IsattyFunction = *const fn (i32) callconv(.c) i32;

//
// The signature of setenv.
//
pub const SetenvFunction = *const fn ([*:0]const u8, [*:0]const u8, i32) callconv(.c) i32;

//
// The signature of unsetenv.
//
pub const UnsetenvFunction = *const fn ([*:0]const u8) callconv(.c) i32;

//
// The signature of _NSGetExecutablePath.
//
pub const GetExecutablePathFunction = *const fn ([*]u8, *u32) callconv(.c) i32;

//
// The signature of _NSGetEnviron, which returns the address of the environ variable.
//
pub const GetEnvironFunction = *const fn () callconv(.c) *u64;

//
// The signature of realpath.
//
pub const RealpathFunction = *const fn ([*:0]const u8, [*]u8) callconv(.c) ?[*]u8;

//
// The signature of sigaction.
//
pub const SigactionFunction = *const fn (i32, *const Sigaction, ?*Sigaction) callconv(.c) i32;

//
// The struct rusage getrusage fills on macOS: two timevals, each a 64-bit seconds count
// and a 32-bit microseconds count with padding, then fourteen longs. The maximum
// resident set size is in bytes here, not kilobytes as on Linux.
//
pub const Rusage = extern struct {
    user_seconds: i64,
    user_microseconds: i32,
    user_padding: i32,
    system_seconds: i64,
    system_microseconds: i32,
    system_padding: i32,
    max_rss_bytes: i64,
    shared_memory_kilobytes: i64,
    unshared_data_kilobytes: i64,
    unshared_stack_kilobytes: i64,
    minor_page_faults: i64,
    major_page_faults: i64,
    swapped_out: i64,
    fs_read: i64,
    fs_write: i64,
    ipc_sent: i64,
    ipc_received: i64,
    signals_received: i64,
    voluntary_context_switches: i64,
    involuntary_context_switches: i64,
};

comptime {
    assert(@sizeOf(Rusage) == 144);
}

//
// The struct __sigaction sigaction takes on macOS: the handler, the mask of blocked
// signals as a 32-bit set, and the flags.
//
pub const Sigaction = extern struct {
    handler: u64,
    mask: u32,
    flags: i32,
};

comptime {
    assert(@sizeOf(Sigaction) == 16);
}

//
// Returns this thread's errno, through __error.
//
pub fn read_errno(imports: [*]const u64) i32 {
    const function = imported(ErrorFunction, imports, macos_index.__error);
    const value = function().*;
    assert(value != 0);
    return value;
}

//
// Returns the address of the live environment table, through _NSGetEnviron, so changes
// setenv made, which can move the table, are the ones environment_count and
// environment_at report.
//
pub fn environment_table(imports: [*]const u64) u64 {
    const function = imported(GetEnvironFunction, imports, macos_index._NSGetEnviron);
    return function().*;
}

//
// Copies `text` into `buffer` with a zero byte after it and returns it as a C string, or
// returns null when it does not fit with the zero byte or holds a zero byte of its own.
//
pub fn __c_string_in(text: []const u8, buffer: []u8) ?[*:0]const u8 {
    if (text.len >= buffer.len) {
        return null;
    }
    if (std.mem.indexOfScalar(u8, text, 0) != null) {
        return null;
    }
    @memcpy(buffer[0..text.len], text);
    buffer[text.len] = 0;
    assert(buffer[text.len] == 0);
    return @ptrCast(buffer.ptr);
}

//
// Sets variable `name` to `value` with setenv, overwriting, or removes it with unsetenv
// when `value` is null. Returns whether libSystem accepted the change. A value too long
// for the stack buffer is copied into mapped scratch memory, so only a value past the
// memory the system gives is refused.
//
pub fn set_environment(imports: [*]const u64, name: []const u8, value: ?[]const u8) bool {
    var name_buffer: [1024]u8 = undefined;
    const name_text = __c_string_in(name, &name_buffer) orelse return false;
    if (value == null) {
        const function = imported(UnsetenvFunction, imports, macos_index.unsetenv);
        return function(name_text) == 0;
    }
    const text = value.?;
    var value_buffer: [4096]u8 = undefined;
    if (__c_string_in(text, &value_buffer)) |value_text| {
        const function = imported(SetenvFunction, imports, macos_index.setenv);
        return function(name_text, value_text, 1) == 0;
    }
    if (std.mem.indexOfScalar(u8, text, 0) != null) {
        return false;
    }
    const scratch_length = std.mem.alignForward(u64, text.len + 1, 64 * 1024);
    const scratch = map(imports, scratch_length) orelse return false;
    defer unmap(imports, scratch, scratch_length);
    const value_text = __c_string_in(text, scratch[0..scratch_length]) orelse return false;
    const function = imported(SetenvFunction, imports, macos_index.setenv);
    return function(name_text, value_text, 1) == 0;
}

//
// Writes the absolute path of the executable into `buffer` and returns it, or returns
// null when it does not fit or cannot be read. _NSGetExecutablePath can give a path with
// "." and ".." in it, so realpath resolves it, as libuv does for node's
// process.execPath; when realpath refuses, the unresolved path is used.
//
pub fn executable_path(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    var path_buffer: [4096]u8 = std.mem.zeroes([4096]u8);
    var path_length: u32 = path_buffer.len;
    const function = imported(
        GetExecutablePathFunction,
        imports,
        macos_index._NSGetExecutablePath,
    );
    if (function(&path_buffer, &path_length) != 0) {
        return null;
    }
    var resolved_buffer: [4096]u8 = std.mem.zeroes([4096]u8);
    const resolve = imported(RealpathFunction, imports, macos_index.realpath);
    const resolved = resolve(@ptrCast(&path_buffer), &resolved_buffer);
    if (resolved != null) {
        return copy_c_string(@ptrCast(&resolved_buffer), buffer);
    }
    return copy_c_string(@ptrCast(&path_buffer), buffer);
}

//
// Returns the parent process id with getppid, which cannot fail. Zero means the parent
// has gone and launchd has not taken the process, or the process is launchd's child
// with parent 1 reported as 1.
//
pub fn parent_process_id(imports: [*]const u64) u32 {
    const function = imported(GetppidFunction, imports, macos_index.getppid);
    const result = function();
    assert(result >= 0);
    return @intCast(result);
}

//
// Returns the real and effective user and group ids, which cannot fail to read.
//
pub fn process_ids(imports: [*]const u64) platform.Ids {
    const get_user = imported(GetidFunction, imports, macos_index.getuid);
    const get_effective_user = imported(GetidFunction, imports, macos_index.geteuid);
    const get_group = imported(GetidFunction, imports, macos_index.getgid);
    const get_effective_group = imported(GetidFunction, imports, macos_index.getegid);
    return .{
        .user = get_user(),
        .effective_user = get_effective_user(),
        .group = get_group(),
        .effective_group = get_effective_group(),
    };
}

//
// Sets the real user id with setuid, or the effective user id with seteuid when
// `effective` is set. Returns null when libSystem set it, or the errno that stopped it.
//
pub fn set_user_id(imports: [*]const u64, id: u32, effective: bool) ?i32 {
    var index = macos_index.setuid;
    if (effective) {
        index = macos_index.seteuid;
    }
    const function = imported(SetidFunction, imports, index);
    if (function(id) == 0) {
        return null;
    }
    return read_errno(imports);
}

//
// Sets the real group id with setgid, or the effective group id with setegid when
// `effective` is set. Returns null when libSystem set it, or the errno that stopped it.
//
pub fn set_group_id(imports: [*]const u64, id: u32, effective: bool) ?i32 {
    var index = macos_index.setgid;
    if (effective) {
        index = macos_index.setegid;
    }
    const function = imported(SetidFunction, imports, index);
    if (function(id) == 0) {
        return null;
    }
    return read_errno(imports);
}

//
// Changes the current directory to `path` with chdir. Returns null when libSystem
// changed it, or the errno that stopped it. A path that does not fit the stack buffer
// with its zero byte is ENAMETOOLONG, 63 on macOS.
//
pub fn change_directory(imports: [*]const u64, path: []const u8) ?i32 {
    assert(path.len > 0);
    var path_buffer: [4096]u8 = undefined;
    const path_text = __c_string_in(path, &path_buffer) orelse {
        if (std.mem.indexOfScalar(u8, path, 0) != null) {
            return 2;
        }
        return 63;
    };
    const function = imported(ChdirFunction, imports, macos_index.chdir);
    if (function(path_text) == 0) {
        return null;
    }
    return read_errno(imports);
}

//
// Sets the file mode creation mask to the low nine bits of `mask` with umask and returns
// the mask it replaced, which cannot fail.
//
pub fn file_mode_mask(imports: [*]const u64, mask: u32) u32 {
    const function = imported(UmaskFunction, imports, macos_index.umask);
    const previous = function(@intCast(mask & 0o777));
    assert(previous >= 0);
    assert(previous <= 0o777);
    return @intCast(previous);
}

//
// Sends signal `signal` to process `pid` with kill. Returns null when libSystem sent it,
// or the errno that stopped it. A pid past the range kill takes is ESRCH, 3.
//
pub fn kill_process(imports: [*]const u64, pid: i64, signal: u32) ?i32 {
    if (pid > std.math.maxInt(i32) or pid < std.math.minInt(i32)) {
        return 3;
    }
    if (signal > std.math.maxInt(i32)) {
        return 22;
    }
    const function = imported(KillFunction, imports, macos_index.kill);
    if (function(@intCast(pid), @intCast(signal)) == 0) {
        return null;
    }
    return read_errno(imports);
}

//
// Returns `value` as an unsigned count, or zero when it is negative.
//
pub fn __non_negative(value: i64) u64 {
    if (value < 0) {
        return 0;
    }
    return @intCast(value);
}

//
// Returns the resource use of this process from getrusage with RUSAGE_SELF, 0. The
// maximum resident set size is converted from bytes to kilobytes, rounded down.
//
pub fn resource_usage(imports: [*]const u64) platform.ResourceUsage {
    var usage: Rusage = std.mem.zeroes(Rusage);
    const function = imported(GetrusageFunction, imports, macos_index.getrusage);
    const result = function(0, &usage);
    assert(result == 0);
    return .{
        .user_microseconds = __non_negative(usage.user_seconds) * 1_000_000 +
            __non_negative(usage.user_microseconds),
        .system_microseconds = __non_negative(usage.system_seconds) * 1_000_000 +
            __non_negative(usage.system_microseconds),
        .max_rss_kilobytes = @divFloor(__non_negative(usage.max_rss_bytes), 1024),
        .shared_memory_kilobytes = __non_negative(usage.shared_memory_kilobytes),
        .unshared_data_kilobytes = __non_negative(usage.unshared_data_kilobytes),
        .unshared_stack_kilobytes = __non_negative(usage.unshared_stack_kilobytes),
        .minor_page_faults = __non_negative(usage.minor_page_faults),
        .major_page_faults = __non_negative(usage.major_page_faults),
        .swapped_out = __non_negative(usage.swapped_out),
        .fs_read = __non_negative(usage.fs_read),
        .fs_write = __non_negative(usage.fs_write),
        .ipc_sent = __non_negative(usage.ipc_sent),
        .ipc_received = __non_negative(usage.ipc_received),
        .signals_received = __non_negative(usage.signals_received),
        .voluntary_context_switches = __non_negative(usage.voluntary_context_switches),
        .involuntary_context_switches = __non_negative(usage.involuntary_context_switches),
    };
}

//
// Reads up to buffer.len bytes from file descriptor 0 with read, waiting for input.
// Returns how many bytes were read, zero at the end of the input, or the negative of the
// errno that stopped the read.
//
pub fn read_standard_input(imports: [*]const u64, buffer: []u8) i64 {
    assert(buffer.len > 0);
    const function = imported(ReadFunction, imports, macos_index.read);
    const result = function(0, buffer.ptr, buffer.len);
    if (result < 0) {
        return -@as(i64, read_errno(imports));
    }
    assert(result <= buffer.len);
    return result;
}

//
// Returns whether file descriptor `descriptor` is a terminal, with isatty.
//
pub fn stream_is_tty(imports: [*]const u64, descriptor: u32) bool {
    assert(descriptor < (1 << 31));
    const function = imported(IsattyFunction, imports, macos_index.isatty);
    return function(@intCast(descriptor)) == 1;
}

//
// The handler sigaction installs: it records the signal for the event loop and does
// no other work, because it runs between any two instructions of the program.
//
pub fn __signal_handler(signal: i32) callconv(.c) void {
    if (signal > 0) {
        platform.record_pending_signal(@intCast(signal));
    }
}

//
// Installs __signal_handler for signal `signal` with sigaction, with an empty mask and
// SA_RESTART, 0x0002, so a system call the signal interrupts is restarted rather than
// failing with EINTR. The event loop's wait is capped while signal listeners exist, so
// the restart does not delay delivery past that cap. Returns whether libSystem installed
// it; SIGKILL and SIGSTOP are refused.
//
pub fn install_signal_handler(imports: [*]const u64, signal: u32) bool {
    if (signal == 0 or signal > 64) {
        return false;
    }
    const action: Sigaction = .{
        .handler = @intFromPtr(&__signal_handler),
        .mask = 0,
        .flags = 0x0002,
    };
    const function = imported(SigactionFunction, imports, macos_index.sigaction);
    return function(@intCast(signal), &action, null) == 0;
}

//
// The errno values the file functions below return without calling libSystem, and the
// one they compare a failed call against: ENOENT, EINTR, EBADF, ENOMEM, EINVAL, ENFILE,
// ERANGE and ENAMETOOLONG, which is 63 on macOS. libSystem reports the same numbers for
// the calls it refuses, so a caller sees one set of numbers.
//
pub const error_no_entry: i32 = 2;
pub const error_interrupted: i32 = 4;
pub const error_bad_descriptor: i32 = 9;
pub const error_no_memory: i32 = 12;
pub const error_invalid_argument: i32 = 22;
pub const error_too_many_open_files_in_system: i32 = 23;
pub const error_range: i32 = 34;
pub const error_name_too_long: i32 = 63;

//
// The open flag bits the file functions use, in the values of macOS fcntl.h: O_WRONLY,
// O_RDWR, O_APPEND, O_SYNC, O_NOFOLLOW, O_CREAT, O_TRUNC, O_EXCL, O_DIRECTORY, O_DSYNC
// and O_CLOEXEC. O_RDONLY is zero, so it needs no constant.
//
pub const open_write_only: i32 = 0x0001;
pub const open_read_write: i32 = 0x0002;
pub const open_append: i32 = 0x0008;
pub const open_sync: i32 = 0x0080;
pub const open_nofollow: i32 = 0x0100;
pub const open_create: i32 = 0x0200;
pub const open_truncate: i32 = 0x0400;
pub const open_exclusive: i32 = 0x0800;
pub const open_directory: i32 = 0x0010_0000;
pub const open_data_sync: i32 = 0x0040_0000;
pub const open_close_on_exec: i32 = 0x0100_0000;

//
// The at values the file functions use: AT_FDCWD, the descriptor that names the current
// directory, and AT_SYMLINK_NOFOLLOW, in the values of macOS fcntl.h and sys/stat.h.
//
pub const at_current_directory: i32 = -2;
pub const at_symlink_nofollow: i32 = 0x0100;

//
// The most bytes one read or write call moves, 0x7ffff000, the limit Linux applies to
// a single call, kept the same here so a caller sees one limit on every operating
// system. A longer buffer is cut to this length for one call.
//
pub const file_transfer_length_max: u64 = 0x7ffff000;

//
// The signature of open. It is a variadic function in C, taking the mode only when the
// file is created, and the variadic form matters on arm64, where a variadic argument
// goes on the stack and a fixed argument in a register.
//
pub const OpenFunction = *const fn ([*:0]const u8, i32, ...) callconv(.c) i32;

//
// Calls open with a mode. On aarch64 Darwin reads the variadic mode from the stack,
// while the runtime image is built freestanding, where the C calling convention puts
// a variadic argument in a register, so a plain variadic call hands Darwin whatever
// the stack held and a created file gets garbage permissions. The assembly below
// puts the mode on the stack itself, as Darwin's variadic convention requires, on
// every aarch64 build, the native test build included. On x86_64 the variadic form
// already matches Darwin, so it calls through the function type.
//
pub fn __open_with_mode(
    function: OpenFunction,
    path: [*:0]const u8,
    flags: i32,
    mode: i32,
) i32 {
    assert(flags != 0 or mode >= 0);
    assert(mode >= 0);
    if (on_aarch64) {
        return asm volatile (
            \\ sub sp, sp, #16
            \\ str x3, [sp]
            \\ blr x4
            \\ add sp, sp, #16
            : [ret] "={x0}" (-> i32),
            : [path] "{x0}" (path),
              [flags] "{x1}" (@as(i64, flags)),
              [mode] "{x3}" (@as(i64, mode)),
              [function] "{x4}" (@intFromPtr(function)),
            : .{
              .x1 = true,
              .x2 = true,
              .x3 = true,
              .x4 = true,
              .x5 = true,
              .x6 = true,
              .x7 = true,
              .x8 = true,
              .x9 = true,
              .x10 = true,
              .x11 = true,
              .x12 = true,
              .x13 = true,
              .x14 = true,
              .x15 = true,
              .x16 = true,
              .x17 = true,
              .x30 = true,
              .memory = true,
            });
    }
    return function(path, flags, mode);
}

//
// The signature of close and fsync and fdatasync.
//
pub const DescriptorFunction = *const fn (i32) callconv(.c) i32;

//
// The signature of pread and pwrite.
//
pub const PositionedTransferFunction = *const fn (i32, [*]u8, u64, i64) callconv(.c) i64;

//
// The signature of rmdir and unlink.
//
pub const PathFunction = *const fn ([*:0]const u8) callconv(.c) i32;

//
// The signature of access.
//
pub const AccessFunction = *const fn ([*:0]const u8, i32) callconv(.c) i32;

//
// The signature of mkdir and chmod, which take a path and a mode.
//

pub const PathModeFunction = *const fn ([*:0]const u8, u32) callconv(.c) i32;

//
// The signature of rename, link and symlink.
//
pub const TwoPathsFunction = *const fn ([*:0]const u8, [*:0]const u8) callconv(.c) i32;

//
// The signature of readlink.
//
pub const ReadlinkFunction = *const fn ([*:0]const u8, [*]u8, u64) callconv(.c) i64;

//
// The signature of fchmod.
//
pub const DescriptorModeFunction = *const fn (i32, u32) callconv(.c) i32;

//
// The signature of fchmodat.
//
pub const FchmodatFunction = *const fn (i32, [*:0]const u8, u32, i32) callconv(.c) i32;

//
// The signature of chown and lchown.
//
pub const PathOwnerFunction = *const fn ([*:0]const u8, u32, u32) callconv(.c) i32;

//
// The signature of fchown.
//
pub const DescriptorOwnerFunction = *const fn (i32, u32, u32) callconv(.c) i32;

//
// The signature of truncate.
//
pub const PathLengthFunction = *const fn ([*:0]const u8, i64) callconv(.c) i32;

//
// The signature of ftruncate.
//
pub const DescriptorLengthFunction = *const fn (i32, i64) callconv(.c) i32;

//
// The signature of utimensat.
//
pub const UtimensatFunction = *const fn (
    i32,
    [*:0]const u8,
    *const [2]Timespec,
    i32,
) callconv(.c) i32;

//
// The signature of futimens.
//
pub const FutimensFunction = *const fn (i32, *const [2]Timespec) callconv(.c) i32;

//
// The signature of fdopendir, which returns the DIR pointer readdir and closedir take,
// or null when it fails.
//
pub const FdopendirFunction = *const fn (i32) callconv(.c) ?*anyopaque;

//
// The signature of readdir, which returns the next entry or null at the end of the
// directory and on failure, with errno telling the two apart.
//
pub const ReaddirFunction = *const fn (*anyopaque) callconv(.c) ?*DirectoryRecord;

//
// The signature of closedir.
//
pub const ClosedirFunction = *const fn (*anyopaque) callconv(.c) i32;

//
// The struct dirent readdir returns in its 64-bit inode form, as macOS lays it out: the
// inode number, the seek offset, the record length, the name length, the entry type
// and the name. The name is name_length bytes of name, without needing its zero byte.
//
pub const DirectoryRecord = extern struct {
    //
    // The inode number of the entry.
    //
    ino: u64,

    //
    // The offset of the next entry, for seekdir.
    //
    seek_offset: u64,

    //
    // How many bytes the record uses.
    //
    record_length: u16,

    //
    // How many bytes the entry name uses.
    //
    name_length: u16,

    //
    // The entry type, the DT_ values.
    //
    entry_type: u8,

    //
    // The entry name bytes, name_length of them and a zero byte after them.
    //
    name: [1024]u8,
};

comptime {
    assert(@sizeOf(DirectoryRecord) == 1048);
    assert(@offsetOf(DirectoryRecord, "name") == 21);
}

//
// The struct stat of macOS in its 64-bit inode form, as sys/stat.h lays it out. The
// $INODE64 forms of stat, lstat and fstat fill it on x86_64 and arm64 alike, which is
// why the imports table names those forms: the unsuffixed stat of x86_64 fills the
// older form without a birth time, and arm64 has only this form. The times are the
// access, modification, status change and birth times, each a timespec.
//
pub const FileStatus = extern struct {
    //
    // The device the file is on.
    //
    dev: i32,

    //
    // The file type bits and permission bits.
    //
    mode: u16,

    //
    // How many hard links name the file.
    //
    nlink: u16,

    //
    // The inode number.
    //
    ino: u64,

    //
    // The user id of the owner.
    //
    uid: u32,

    //
    // The group id of the owner.
    //
    gid: u32,

    //
    // The device number of a device file.
    //
    rdev: i32,

    //
    // The last access time.
    //
    atime: Timespec,

    //
    // The last modification time.
    //
    mtime: Timespec,

    //
    // The last status change time.
    //
    ctime: Timespec,

    //
    // The creation time.
    //
    birthtime: Timespec,

    //
    // The size of the file in bytes.
    //
    size: i64,

    //
    // How many 512-byte blocks the file uses.
    //
    blocks: i64,

    //
    // The block size for input and output.
    //
    blksize: i32,

    //
    // The user defined flags, not reported here.
    //
    flags: u32,

    //
    // The generation number, not reported here.
    //
    generation: u32,

    //
    // Padding the system keeps at zero.
    //
    spare: i32,

    //
    // Padding the system keeps at zero.
    //
    spare_two: [2]i64,
};

comptime {
    assert(@sizeOf(FileStatus) == 144);
    assert(@offsetOf(FileStatus, "atime") == 32);
    assert(@offsetOf(FileStatus, "size") == 96);
}

//
// The signature of stat and lstat in their $INODE64 forms.
//
pub const StatFunction = *const fn ([*:0]const u8, *FileStatus) callconv(.c) i32;

//
// The signature of fstat in its $INODE64 form.
//
pub const FstatFunction = *const fn (i32, *FileStatus) callconv(.c) i32;

//
// The struct statfs of macOS in its 64-bit inode form, as sys/mount.h lays it out. The
// counts are in units of the block size. The fields after the free file count name the
// file system and where it is mounted, which this interface does not report, but they
// are part of the struct statfs fills and so are laid out here.
//
pub const FileSystemStatus = extern struct {
    //
    // The block size the counts are in.
    //
    block_size: u32,

    //
    // The input and output block size.
    //
    io_size: i32,

    //
    // How many blocks the file system holds.
    //
    blocks: u64,

    //
    // How many blocks are free.
    //
    blocks_free: u64,

    //
    // How many blocks an unprivileged user may still use.
    //
    blocks_available: u64,

    //
    // How many file nodes the file system holds.
    //
    files: u64,

    //
    // How many file nodes are free.
    //
    files_free: u64,

    //
    // The file system id, two words.
    //
    file_system_id: [2]i32,

    //
    // The user id of the user who mounted the file system.
    //
    owner: u32,

    //
    // The file system type number.
    //
    type: u32,

    //
    // The mount flags.
    //
    flags: u32,

    //
    // The file system subtype number.
    //
    subtype: u32,

    //
    // The file system type name.
    //
    type_name: [16]u8,

    //
    // The path the file system is mounted on.
    //
    mount_on_name: [1024]u8,

    //
    // The path the file system is mounted from.
    //
    mount_from_name: [1024]u8,

    //
    // More mount flags.
    //
    flags_extended: u32,

    //
    // Padding the system keeps at zero.
    //
    reserved: [7]u32,
};

comptime {
    assert(@sizeOf(FileSystemStatus) == 2168);
    assert(@offsetOf(FileSystemStatus, "blocks") == 8);
    assert(@offsetOf(FileSystemStatus, "type_name") == 72);
}

//
// The signature of statfs in its $INODE64 form.
//
pub const StatfsFunction = *const fn ([*:0]const u8, *FileSystemStatus) callconv(.c) i32;

//
// Copies `path` into `buffer` as a C string for a libSystem call. Returns the C string,
// or the errno that refuses the path in `out_error` with a null return: ENAMETOOLONG
// when it does not fit with its zero byte and ENOENT when it is empty or holds a zero
// byte, which is what libSystem reports for an empty path.
//
pub fn __file_path(path: []const u8, buffer: []u8, out_error: *i32) ?[*:0]const u8 {
    assert(buffer.len == platform.file_path_buffer_length);
    assert(path.len < (1 << 32));
    out_error.* = 0;
    if (path.len >= buffer.len) {
        out_error.* = error_name_too_long;
        return null;
    }
    if (path.len == 0) {
        out_error.* = error_no_entry;
        return null;
    }
    if (std.mem.indexOfScalar(u8, path, 0) != null) {
        out_error.* = error_no_entry;
        return null;
    }
    const text = __c_string_in(path, buffer);
    assert(text != null);
    return text;
}

//
// Returns zero for a libSystem result that worked, or the errno of one that failed, in
// the form the file functions return.
//
pub fn __file_result(imports: [*]const u64, result: i32) i32 {
    if (result == 0) {
        return 0;
    }
    assert(result == -1);
    return read_errno(imports);
}

//
// Returns the descriptor `fd` as libSystem takes it, or null when it is outside the
// range a descriptor can hold, so the caller reports EBADF.
//
pub fn __file_descriptor(fd: i64) ?i32 {
    if (fd < 0) {
        return null;
    }
    if (fd >= (1 << 31)) {
        return null;
    }
    assert(fd >= 0);
    return @intCast(fd);
}

//
// Translates the file_open flags of platform.zig into macOS open flags, with O_CLOEXEC
// always set so a child process never inherits the descriptor. Returns null for a flag
// bit the interface does not define, for neither reading nor writing, and for exclusive
// without create, which POSIX leaves undefined and the caller must not ask for.
//
pub fn __file_open_flags(flags: u32) ?i32 {
    if (flags & ~platform.file_open_flags_all != 0) {
        return null;
    }
    const reading = flags & platform.file_open_read != 0;
    const writing = flags & platform.file_open_write != 0;
    if (!reading and !writing) {
        return null;
    }
    if (flags & platform.file_open_exclusive != 0) {
        if (flags & platform.file_open_create == 0) {
            return null;
        }
    }
    var translated: i32 = open_close_on_exec;
    if (reading and writing) {
        translated |= open_read_write;
    } else {
        if (writing) {
            translated |= open_write_only;
        }
    }
    if (flags & platform.file_open_append != 0) {
        translated |= open_append;
    }
    if (flags & platform.file_open_create != 0) {
        translated |= open_create;
    }
    if (flags & platform.file_open_truncate != 0) {
        translated |= open_truncate;
    }
    if (flags & platform.file_open_exclusive != 0) {
        translated |= open_exclusive;
    }
    if (flags & platform.file_open_sync != 0) {
        translated |= open_sync;
    }
    if (flags & platform.file_open_datasync != 0) {
        translated |= open_data_sync;
    }
    if (flags & platform.file_open_directory != 0) {
        translated |= open_directory;
    }
    if (flags & platform.file_open_nofollow != 0) {
        translated |= open_nofollow;
    }
    assert(translated & open_close_on_exec != 0);
    return translated;
}

//
// The reading state of one open directory: the descriptor it belongs to, the DIR
// pointer fdopendir made for it, and one entry read from readdir but not yet given to
// the caller, kept when the caller's name buffer was too short for it. A descriptor of
// -1 marks a free entry.
//
pub const DirectorySlot = struct {
    //
    // The descriptor of the directory, or -1 when the entry is free.
    //
    descriptor: i64,

    //
    // The DIR pointer, or null before the directory is first read.
    //
    directory: ?*anyopaque,

    //
    // The name of the entry kept for the next call.
    //
    pending_name: [1024]u8,

    //
    // How many bytes of pending_name the kept entry name uses.
    //
    pending_name_length: u32,

    //
    // The type bits of the kept entry.
    //
    pending_type_mode: u32,

    //
    // Whether an entry is kept for the next call.
    //
    has_pending: bool,
};

//
// How many directories can be read at once. The table is a global because the file
// interface passes only the descriptor between calls, with nowhere to keep the reading
// state of each directory; the state belongs to the descriptor, and a program has one
// set of descriptors. Opening one more directory for reading than the table holds
// fails with ENFILE rather than losing entries.
//
pub const directory_slot_count: u32 = 32;

//
// The directory reading table, one entry per directory being read.
//
pub var directory_slots: [directory_slot_count]DirectorySlot = [_]DirectorySlot{.{
    .descriptor = -1,
    .directory = null,
    .pending_name = std.mem.zeroes([1024]u8),
    .pending_name_length = 0,
    .pending_type_mode = 0,
    .has_pending = false,
}} ** directory_slot_count;

//
// Returns the reading state kept for descriptor `fd`, making a free entry ready for it
// when `reserve` is set, or null when there is none and none can be made. Reserving
// happens when a directory is opened, so the failure to keep state is reported by the
// open and not part way through reading the directory.
//
pub fn __directory_slot(fd: i64, reserve: bool) ?*DirectorySlot {
    assert(fd >= 0);
    var free_slot: ?*DirectorySlot = null;
    for (&directory_slots) |*slot| {
        if (slot.descriptor == fd) {
            return slot;
        }
        if (slot.descriptor == -1 and free_slot == null) {
            free_slot = slot;
        }
    }
    if (!reserve) {
        return null;
    }
    const slot = free_slot orelse return null;
    slot.descriptor = fd;
    slot.directory = null;
    slot.pending_name_length = 0;
    slot.pending_type_mode = 0;
    slot.has_pending = false;
    assert(slot.descriptor == fd);
    return slot;
}

//
// Clears the reading state kept for descriptor `fd` without closing anything, for
// file_close to call after it has closed the directory or the descriptor. The pending
// name is zeroed so no entry name is left in the table.
//
pub fn __directory_slot_clear(fd: i64) void {
    assert(fd >= 0);
    const slot = __directory_slot(fd, false) orelse return;
    slot.descriptor = -1;
    slot.directory = null;
    @memset(&slot.pending_name, 0);
    slot.pending_name_length = 0;
    slot.pending_type_mode = 0;
    slot.has_pending = false;
    assert(slot.descriptor == -1);
}

//
// Opens the file or directory at `path` with open, as platform.file_open describes,
// making the call again when a signal interrupted it. Opening a directory also
// reserves its reading state, and the open fails with ENFILE when every entry of the
// table is in use.
//
pub fn file_open(
    imports: [*]const u64,
    path: []const u8,
    flags: u32,
    mode: u32,
    out_fd: *i64,
) i32 {
    assert(path.len < (1 << 32));
    const translated = __file_open_flags(flags) orelse return error_invalid_argument;
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    const function = imported(OpenFunction, imports, macos_index.open);
    var descriptor: i32 = -1;
    var attempts: u32 = 0;
    while (attempts < 1000) {
        descriptor = __open_with_mode(
            function,
            path_text,
            translated,
            @as(i32, @intCast(mode & 0o7777)),
        );
        if (descriptor >= 0) {
            break;
        }
        if (read_errno(imports) != error_interrupted) {
            return read_errno(imports);
        }
        attempts += 1;
    }
    if (descriptor < 0) {
        return error_interrupted;
    }
    if (flags & platform.file_open_directory != 0) {
        if (__directory_slot(descriptor, true) == null) {
            const close_function = imported(DescriptorFunction, imports, macos_index.close);
            _ = close_function(descriptor);
            return error_too_many_open_files_in_system;
        }
    }
    out_fd.* = descriptor;
    assert(out_fd.* >= 0);
    return 0;
}

//
// Closes descriptor `fd`, as platform.file_close describes. A directory whose reading
// started is closed with closedir, which closes the descriptor with it; any other
// descriptor is closed with close. The close is made once, because a close a signal
// interrupts may or may not have closed the descriptor.
//
pub fn file_close(imports: [*]const u64, fd: i64) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const slot = __directory_slot(fd, false);
    if (slot != null and slot.?.directory != null) {
        const directory = slot.?.directory.?;
        __directory_slot_clear(fd);
        const function = imported(ClosedirFunction, imports, macos_index.closedir);
        return __file_result(imports, function(directory));
    }
    __directory_slot_clear(fd);
    const function = imported(DescriptorFunction, imports, macos_index.close);
    return __file_result(imports, function(descriptor));
}

//
// Reads from descriptor `fd` with read, or with pread at `position`, as
// platform.file_read describes, making the call again when a signal interrupted it.
//
pub fn file_read(
    imports: [*]const u64,
    fd: i64,
    buffer: []u8,
    position: i64,
    out_count: *u32,
) i32 {
    assert(buffer.len < (1 << 32));
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    if (position < -1) {
        return error_invalid_argument;
    }
    var wanted: u64 = buffer.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    var attempts: u32 = 0;
    while (attempts < 1000) {
        var result: i64 = 0;
        if (position == -1) {
            const function = imported(ReadFunction, imports, macos_index.read);
            result = function(descriptor, buffer.ptr, wanted);
        } else {
            const function = imported(PositionedTransferFunction, imports, macos_index.pread);
            result = function(descriptor, buffer.ptr, wanted, position);
        }
        if (result >= 0) {
            assert(@as(u64, @intCast(result)) <= wanted);
            out_count.* = @intCast(result);
            return 0;
        }
        if (read_errno(imports) != error_interrupted) {
            return read_errno(imports);
        }
        attempts += 1;
    }
    assert(attempts == 1000);
    return error_interrupted;
}

//
// Writes to descriptor `fd` with write, or with pwrite at `position`, as
// platform.file_write describes, making the call again when a signal interrupted it.
//
pub fn file_write(
    imports: [*]const u64,
    fd: i64,
    bytes: []const u8,
    position: i64,
    out_count: *u32,
) i32 {
    assert(bytes.len < (1 << 32));
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    if (position < -1) {
        return error_invalid_argument;
    }
    var wanted: u64 = bytes.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    var attempts: u32 = 0;
    while (attempts < 1000) {
        var result: i64 = 0;
        if (position == -1) {
            const function = imported(WriteFunction, imports, macos_index.write);
            result = function(descriptor, bytes.ptr, wanted);
        } else {
            const function = imported(PositionedTransferFunction, imports, macos_index.pwrite);
            const writable: [*]u8 = @constCast(bytes.ptr);
            result = function(descriptor, writable, wanted, position);
        }
        if (result >= 0) {
            assert(@as(u64, @intCast(result)) <= wanted);
            out_count.* = @intCast(result);
            return 0;
        }
        if (read_errno(imports) != error_interrupted) {
            return read_errno(imports);
        }
        attempts += 1;
    }
    assert(attempts == 1000);
    return error_interrupted;
}

//
// Fills `out` from a struct stat `raw`, converting the times into the form
// platform.FileStat holds. The device numbers are sign extended into the unsigned
// fields, so the value the system reported is the value the caller reads back.
//
pub fn __file_stat_from_status(raw: *const FileStatus, out: *platform.FileStat) void {
    assert(raw.blksize >= 0);
    out.* = .{
        .dev = @bitCast(@as(i64, raw.dev)),
        .ino = raw.ino,
        .mode = raw.mode,
        .nlink = raw.nlink,
        .uid = raw.uid,
        .gid = raw.gid,
        .rdev = @bitCast(@as(i64, raw.rdev)),
        .size = raw.size,
        .blksize = raw.blksize,
        .blocks = raw.blocks,
        .atime_ns = platform.nanoseconds_from_timespec(raw.atime.seconds, raw.atime.nanoseconds),
        .mtime_ns = platform.nanoseconds_from_timespec(raw.mtime.seconds, raw.mtime.nanoseconds),
        .ctime_ns = platform.nanoseconds_from_timespec(raw.ctime.seconds, raw.ctime.nanoseconds),
        .birthtime_ns = platform.nanoseconds_from_timespec(
            raw.birthtime.seconds,
            raw.birthtime.nanoseconds,
        ),
        .has_birthtime = true,
    };
    assert(out.mode == raw.mode);
    assert(out.ino == raw.ino);
}

//
// Fills `out` with the status of the file at `path` with stat or lstat, as
// platform.file_stat_path describes.
//
pub fn file_stat_path(
    imports: [*]const u64,
    path: []const u8,
    follow: bool,
    out: *platform.FileStat,
) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    var index = lstat_index;
    if (follow) {
        index = stat_index;
    }
    const function = imported(StatFunction, imports, index);
    var raw: FileStatus = std.mem.zeroes(FileStatus);
    const result = function(path_text, &raw);
    if (result != 0) {
        return read_errno(imports);
    }
    __file_stat_from_status(&raw, out);
    assert(out.mode != 0);
    return 0;
}

//
// Fills `out` with the status of the open file `fd` names with fstat, as
// platform.file_stat_fd describes.
//
pub fn file_stat_fd(imports: [*]const u64, fd: i64, out: *platform.FileStat) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const function = imported(FstatFunction, imports, fstat_index);
    var raw: FileStatus = std.mem.zeroes(FileStatus);
    const result = function(descriptor, &raw);
    if (result != 0) {
        return read_errno(imports);
    }
    __file_stat_from_status(&raw, out);
    assert(out.mode != 0);
    return 0;
}

//
// Checks access to the file at `path` with access, as platform.file_access describes. A
// mode bit outside existence, reading, writing and executing is EINVAL, which access
// would also report.
//
pub fn file_access(imports: [*]const u64, path: []const u8, mode: u32) i32 {
    assert(path.len < (1 << 32));
    if (mode & ~@as(u32, 7) != 0) {
        return error_invalid_argument;
    }
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    const function = imported(AccessFunction, imports, macos_index.access);
    return __file_result(imports, function(path_text, @intCast(mode)));
}

//
// Makes the directory at `path` with mkdir, as platform.file_mkdir describes.
//
pub fn file_mkdir(imports: [*]const u64, path: []const u8, mode: u32) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    const function = imported(PathModeFunction, imports, macos_index.mkdir);
    return __file_result(imports, function(path_text, mode & 0o7777));
}

//
// Removes the empty directory at `path` with rmdir, as platform.file_rmdir describes.
//
pub fn file_rmdir(imports: [*]const u64, path: []const u8) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    const function = imported(PathFunction, imports, macos_index.rmdir);
    return __file_result(imports, function(path_text));
}

//
// Removes the file or symbolic link at `path` with unlink, as platform.file_unlink
// describes.
//
pub fn file_unlink(imports: [*]const u64, path: []const u8) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    const function = imported(PathFunction, imports, macos_index.unlink);
    return __file_result(imports, function(path_text));
}

//
// Renames `old_path` to `new_path` with rename, as platform.file_rename describes.
//
pub fn file_rename(imports: [*]const u64, old_path: []const u8, new_path: []const u8) i32 {
    assert(old_path.len < (1 << 32));
    assert(new_path.len < (1 << 32));
    var old_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var old_error: i32 = 0;
    const old_text = __file_path(old_path, &old_buffer, &old_error) orelse return old_error;
    var new_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var new_error: i32 = 0;
    const new_text = __file_path(new_path, &new_buffer, &new_error) orelse return new_error;
    const function = imported(TwoPathsFunction, imports, macos_index.rename);
    return __file_result(imports, function(old_text, new_text));
}

//
// Makes `new_path` a hard link to the file at `old_path` with link, as
// platform.file_link describes.
//
pub fn file_link(imports: [*]const u64, old_path: []const u8, new_path: []const u8) i32 {
    assert(old_path.len < (1 << 32));
    assert(new_path.len < (1 << 32));
    var old_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var old_error: i32 = 0;
    const old_text = __file_path(old_path, &old_buffer, &old_error) orelse return old_error;
    var new_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var new_error: i32 = 0;
    const new_text = __file_path(new_path, &new_buffer, &new_error) orelse return new_error;
    const function = imported(TwoPathsFunction, imports, macos_index.link);
    return __file_result(imports, function(old_text, new_text));
}

//
// Makes the symbolic link at `path` pointing at `target` with symlink, as
// platform.file_symlink describes. The target is stored as written, so it goes through
// the same path checks as the link path.
//
pub fn file_symlink(
    imports: [*]const u64,
    target: []const u8,
    path: []const u8,
    is_directory: bool,
) i32 {
    assert(target.len < (1 << 32));
    assert(path.len < (1 << 32));
    _ = is_directory;
    var target_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var target_error: i32 = 0;
    const target_text = __file_path(target, &target_buffer, &target_error) orelse {
        return target_error;
    };
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    const function = imported(TwoPathsFunction, imports, macos_index.symlink);
    return __file_result(imports, function(target_text, path_text));
}

//
// Copies `source` into the caller's `buffer` and writes its length to `out_length`, or
// fails with ERANGE and the length the source needs in out_length when it does not fit.
//
pub fn __file_copy_path_result(source: []const u8, buffer: []u8, out_length: *u32) i32 {
    assert(source.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    out_length.* = @intCast(source.len);
    if (source.len > buffer.len) {
        return error_range;
    }
    @memcpy(buffer[0..source.len], source);
    assert(out_length.* == source.len);
    return 0;
}

//
// Writes the target of the symbolic link at `path` with readlink, as
// platform.file_readlink describes. The target is read into a buffer of the path
// length first, for the reason the Linux function gives.
//
pub fn file_readlink(
    imports: [*]const u64,
    path: []const u8,
    buffer: []u8,
    out_length: *u32,
) i32 {
    assert(path.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    var target_buffer: [platform.file_path_buffer_length]u8 = undefined;
    const function = imported(ReadlinkFunction, imports, macos_index.readlink);
    const result = function(path_text, &target_buffer, target_buffer.len);
    if (result < 0) {
        return read_errno(imports);
    }
    if (result >= target_buffer.len) {
        return error_name_too_long;
    }
    assert(result >= 0);
    const length: u32 = @intCast(result);
    return __file_copy_path_result(target_buffer[0..length], buffer, out_length);
}

//
// Writes the resolved absolute path of `path` with realpath, as platform.file_realpath
// describes. The buffer realpath writes into is the path length, past the PATH_MAX of
// 1024 macOS requires, so a resolved path is never cut short by it.
//
pub fn file_realpath(
    imports: [*]const u64,
    path: []const u8,
    buffer: []u8,
    out_length: *u32,
) i32 {
    assert(path.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    var resolved_buffer: [platform.file_path_buffer_length]u8 = std.mem.zeroes(
        [platform.file_path_buffer_length]u8,
    );
    const function = imported(RealpathFunction, imports, macos_index.realpath);
    const resolved = function(path_text, &resolved_buffer);
    if (resolved == null) {
        return read_errno(imports);
    }
    assert(resolved.? == &resolved_buffer);
    const length = c_string_length(@ptrCast(&resolved_buffer));
    assert(length > 0);
    return __file_copy_path_result(resolved_buffer[0..length], buffer, out_length);
}

//
// Sets the permission bits of the file at `path`, as platform.file_chmod describes:
// with chmod when a symbolic link is followed and with fchmodat and AT_SYMLINK_NOFOLLOW
// when it is not, which sets the link's own bits.
//
pub fn file_chmod(imports: [*]const u64, path: []const u8, mode: u32, follow: bool) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    if (follow) {
        const function = imported(PathModeFunction, imports, macos_index.chmod);
        return __file_result(imports, function(path_text, mode & 0o7777));
    }
    const function = imported(FchmodatFunction, imports, macos_index.fchmodat);
    const result = function(
        at_current_directory,
        path_text,
        mode & 0o7777,
        at_symlink_nofollow,
    );
    return __file_result(imports, result);
}

//
// Sets the permission bits of the open file `fd` names with fchmod, as
// platform.file_fchmod describes.
//
pub fn file_fchmod(imports: [*]const u64, fd: i64, mode: u32) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const function = imported(DescriptorModeFunction, imports, macos_index.fchmod);
    return __file_result(imports, function(descriptor, mode & 0o7777));
}

//
// Returns an owner id in the form the chown calls take: -1, which leaves the owner as
// it is, becomes the all-ones uid_t, and an id in the range a uid_t holds is itself.
// Returns null for any other value, so the caller reports EINVAL.
//
pub fn __file_owner_id(id: i64) ?u32 {
    if (id == -1) {
        return std.math.maxInt(u32);
    }
    if (id < 0) {
        return null;
    }
    if (id > std.math.maxInt(u32)) {
        return null;
    }
    assert(id >= 0);
    return @intCast(id);
}

//
// Sets the owner of the file at `path` with chown, or with lchown when a symbolic link
// is not followed, as platform.file_chown describes.
//
pub fn file_chown(
    imports: [*]const u64,
    path: []const u8,
    uid: i64,
    gid: i64,
    follow: bool,
) i32 {
    assert(path.len < (1 << 32));
    const user = __file_owner_id(uid) orelse return error_invalid_argument;
    const group = __file_owner_id(gid) orelse return error_invalid_argument;
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    var index = macos_index.lchown;
    if (follow) {
        index = macos_index.chown;
    }
    const function = imported(PathOwnerFunction, imports, index);
    return __file_result(imports, function(path_text, user, group));
}

//
// Sets the owner of the open file `fd` names with fchown, as platform.file_fchown
// describes.
//
pub fn file_fchown(imports: [*]const u64, fd: i64, uid: i64, gid: i64) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const user = __file_owner_id(uid) orelse return error_invalid_argument;
    const group = __file_owner_id(gid) orelse return error_invalid_argument;
    const function = imported(DescriptorOwnerFunction, imports, macos_index.fchown);
    return __file_result(imports, function(descriptor, user, group));
}

//
// Cuts the file at `path` to `length` bytes with truncate, as
// platform.file_truncate_path describes.
//
pub fn file_truncate_path(imports: [*]const u64, path: []const u8, length: i64) i32 {
    assert(path.len < (1 << 32));
    if (length < 0) {
        return error_invalid_argument;
    }
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    const function = imported(PathLengthFunction, imports, macos_index.truncate);
    return __file_result(imports, function(path_text, length));
}

//
// Cuts the open file `fd` names to `length` bytes with ftruncate, as
// platform.file_ftruncate describes.
//
pub fn file_ftruncate(imports: [*]const u64, fd: i64, length: i64) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    if (length < 0) {
        return error_invalid_argument;
    }
    const function = imported(DescriptorLengthFunction, imports, macos_index.ftruncate);
    return __file_result(imports, function(descriptor, length));
}

//
// Builds the two timespec values utimensat and futimens take from the access and
// modification times in nanoseconds, in that order.
//
pub fn __file_timespecs(atime_ns: i64, mtime_ns: i64) [2]Timespec {
    const access = platform.timespec_parts(atime_ns);
    const modification = platform.timespec_parts(mtime_ns);
    assert(access.nanoseconds >= 0);
    assert(modification.nanoseconds >= 0);
    return .{
        .{
            .seconds = access.seconds,
            .nanoseconds = access.nanoseconds,
        },
        .{
            .seconds = modification.seconds,
            .nanoseconds = modification.nanoseconds,
        },
    };
}

//
// Sets the times of the file at `path` with utimensat, as platform.file_utimes
// describes, with AT_SYMLINK_NOFOLLOW when a symbolic link is not followed.
//
pub fn file_utimes(
    imports: [*]const u64,
    path: []const u8,
    atime_ns: i64,
    mtime_ns: i64,
    follow: bool,
) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    var flags: i32 = 0;
    if (!follow) {
        flags = at_symlink_nofollow;
    }
    const times = __file_timespecs(atime_ns, mtime_ns);
    const function = imported(UtimensatFunction, imports, macos_index.utimensat);
    const result = function(at_current_directory, path_text, &times, flags);
    return __file_result(imports, result);
}

//
// Sets the times of the open file `fd` names with futimens, as platform.file_futimes
// describes.
//
pub fn file_futimes(imports: [*]const u64, fd: i64, atime_ns: i64, mtime_ns: i64) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const times = __file_timespecs(atime_ns, mtime_ns);
    const function = imported(FutimensFunction, imports, macos_index.futimens);
    return __file_result(imports, function(descriptor, &times));
}

//
// Writes the data of the open file `fd` names through with fsync, or with fdatasync
// when only the data must go through, as platform.file_fsync describes.
//
pub fn file_fsync(imports: [*]const u64, fd: i64, data_only: bool) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    var index = macos_index.fsync;
    if (data_only) {
        index = macos_index.fdatasync;
    }
    const function = imported(DescriptorFunction, imports, index);
    return __file_result(imports, function(descriptor));
}

//
// Reads one entry of the directory `fd` names with readdir, as
// platform.file_read_directory describes. The DIR pointer is made with fdopendir on
// the first read and owns the descriptor from then on, so file_close closes it with
// closedir. errno is set to zero before each readdir call, because readdir returns
// null both at the end of the directory and on failure and errno separates them. An
// entry the caller's buffer was too short for is kept in the directory's state and
// given to the next call.
//
pub fn file_read_directory(
    imports: [*]const u64,
    fd: i64,
    name_buffer: []u8,
    out_entry: *platform.DirectoryEntry,
    out_done: *bool,
) i32 {
    assert(name_buffer.len < (1 << 32));
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const slot = __directory_slot(fd, true) orelse {
        return error_too_many_open_files_in_system;
    };
    if (slot.directory == null) {
        const function = imported(FdopendirFunction, imports, fdopendir_index);
        slot.directory = function(descriptor) orelse return read_errno(imports);
    }
    const directory = slot.directory.?;
    var skipped: u32 = 0;
    while (skipped < 1000000) {
        if (!slot.has_pending) {
            const error_function = imported(ErrorFunction, imports, macos_index.__error);
            error_function().* = 0;
            const function = imported(ReaddirFunction, imports, readdir_index);
            const record = function(directory);
            if (record == null) {
                const errno_value = error_function().*;
                if (errno_value != 0) {
                    return errno_value;
                }
                out_done.* = true;
                return 0;
            }
            const entry = record.?;
            var name_length: u32 = entry.name_length;
            if (name_length > entry.name.len) {
                name_length = entry.name.len;
            }
            const name = entry.name[0..name_length];
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) {
                skipped += 1;
                continue;
            }
            @memcpy(slot.pending_name[0..name_length], name);
            slot.pending_name_length = name_length;
            slot.pending_type_mode = platform.directory_type_mode(entry.entry_type);
            slot.has_pending = true;
        }
        out_entry.name_length = slot.pending_name_length;
        out_entry.type_mode = slot.pending_type_mode;
        if (slot.pending_name_length > name_buffer.len) {
            return error_range;
        }
        @memcpy(
            name_buffer[0..slot.pending_name_length],
            slot.pending_name[0..slot.pending_name_length],
        );
        slot.has_pending = false;
        slot.pending_name_length = 0;
        slot.pending_type_mode = 0;
        assert(!slot.has_pending);
        return 0;
    }
    assert(skipped == 1000000);
    return error_invalid_argument;
}

//
// Returns `value` as an i64 count, cut to the largest i64 when the system reported
// more than an i64 holds, for the statfs counts.
//
pub fn __file_count_i64(value: u64) i64 {
    if (value > std.math.maxInt(i64)) {
        return std.math.maxInt(i64);
    }
    assert(value <= std.math.maxInt(i64));
    return @intCast(value);
}

//
// Fills `out` with the status of the file system at `path` with statfs, as
// platform.file_statfs describes.
//
pub fn file_statfs(imports: [*]const u64, path: []const u8, out: *platform.StatFs) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const path_text = __file_path(path, &path_buffer, &path_error) orelse return path_error;
    const function = imported(StatfsFunction, imports, statfs_index);
    var raw: FileSystemStatus = std.mem.zeroes(FileSystemStatus);
    const result = function(path_text, &raw);
    if (result != 0) {
        return read_errno(imports);
    }
    out.* = .{
        .type = raw.type,
        .bsize = raw.block_size,
        .blocks = __file_count_i64(raw.blocks),
        .bfree = __file_count_i64(raw.blocks_free),
        .bavail = __file_count_i64(raw.blocks_available),
        .files = __file_count_i64(raw.files),
        .ffree = __file_count_i64(raw.files_free),
    };
    assert(out.bsize > 0);
    return 0;
}

test {
    _ = @import("platform-macos.test.zig");
}
