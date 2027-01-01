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
// Writes `bytes` to a file descriptor, calling write again for the rest after a short write or an
// interrupted one. Returns zero, or the negative errno of the write that failed.
//
pub fn write(imports: [*]const u64, descriptor: u32, bytes: []const u8) i32 {
    assert(descriptor < (1 << 31));
    const function = imported(WriteFunction, imports, macos_index.write);
    var remaining = bytes;
    while (remaining.len > 0) {
        const result = function(@intCast(descriptor), remaining.ptr, remaining.len);
        if (result < 0) {
            const errno = read_errno(imports);
            if (errno == error_interrupted) {
                continue;
            }
            return -errno;
        }
        assert(result > 0);
        remaining = remaining[@intCast(result)..];
    }
    return 0;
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
// The signature of host_statistics.
//
pub const HostStatisticsFunction = *const fn (u32, i32, [*]i32, *u32) callconv(.c) i32;

//
// The signature of getrlimit, which fills a struct rlimit of two rlim_t values.
//
pub const GetrlimitFunction = *const fn (i32, *[2]u64) callconv(.c) i32;

//
// The signature of sysconf.
//
pub const SysconfFunction = *const fn (i32) callconv(.c) i64;

//
// Reads host_statistics(mach_host_self(), HOST_VM_INFO, ...), the vm_statistics_data_t of
// fifteen natural_t counts libuv's darwin.c reads, into `counts`, and returns whether it
// succeeded with KERN_SUCCESS.
//
pub fn read_vm_info(imports: [*]const u64, counts: *[15]i32) bool {
    const host_self = imported(MachSelfFunction, imports, macos_index.mach_host_self);
    const statistics = imported(HostStatisticsFunction, imports, macos_index.host_statistics);
    var count: u32 = counts.len;
    return statistics(host_self(), 2, counts, &count) == 0;
}

//
// sysconf(_SC_PAGESIZE), the page size libuv multiplies the page counts by.
//
pub fn page_size(imports: [*]const u64) u64 {
    const function = imported(SysconfFunction, imports, macos_index.sysconf);
    const value = function(29);
    assert(value > 0);
    return @intCast(value);
}

//
// libuv's uv_get_free_memory on macOS: HOST_VM_INFO's free_count times the page size, or 0
// when host_statistics fails.
//
pub fn free_memory(imports: [*]const u64) u64 {
    var counts: [15]i32 = std.mem.zeroes([15]i32);
    if (!read_vm_info(imports, &counts)) {
        return 0;
    }
    const free_count: u32 = @bitCast(counts[0]);
    return @as(u64, free_count) *% page_size(imports);
}

//
// libuv's uv_get_available_memory on macOS: HOST_VM_INFO's free, inactive and purgeable
// page counts together, times the page size, or 0 when host_statistics fails.
//
pub fn available_memory(imports: [*]const u64) u64 {
    var counts: [15]i32 = std.mem.zeroes([15]i32);
    if (!read_vm_info(imports, &counts)) {
        return 0;
    }
    const free_count: u64 = @as(u32, @bitCast(counts[0]));
    const inactive_count: u64 = @as(u32, @bitCast(counts[2]));
    const purgeable_count: u64 = @as(u32, @bitCast(counts[12]));
    return (free_count + inactive_count + purgeable_count) *% page_size(imports);
}

//
// libuv's uv_get_constrained_memory on macOS, which is uv__get_rlimit_max_memory
// (src/unix/core.c): the lower of the soft RLIMIT_AS and RLIMIT_DATA limits that are not
// RLIM_INFINITY, or 0 when neither is set.
//
pub fn constrained_memory(imports: [*]const u64) u64 {
    const function = imported(GetrlimitFunction, imports, macos_index.getrlimit);
    const rlim_infinity: u64 = std.math.maxInt(i64);
    var result: u64 = 0;
    var limits: [2]u64 = .{ 0, 0 };
    if (function(5, &limits) == 0 and limits[0] != rlim_infinity) {
        result = limits[0];
    }
    if (function(2, &limits) == 0 and limits[0] != rlim_infinity) {
        if (result == 0 or limits[0] < result) {
            result = limits[0];
        }
    }
    return result;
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
// The signature of ioctl, a variadic function whose one argument here is a
// pointer.
//
pub const IoctlFunction = *const fn (i32, u64, ...) callconv(.c) i32;

//
// The signature of tcgetattr and tcsetattr, whose second argument points at
// a struct termios and whose tcsetattr action is TCSANOW, zero.
//
pub const TcgetattrFunction = *const fn (i32, [*]u8) callconv(.c) i32;

//
// The signature of tcsetattr.
//
pub const TcsetattrFunction = *const fn (i32, i32, [*]const u8) callconv(.c) i32;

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
// The struct group getgrnam returns, as macOS lays it out.
//
pub const Group = extern struct {
    name: ?[*:0]const u8,
    password: ?[*:0]const u8,
    group_id: u32,
    members: ?[*]?[*:0]const u8,
};

comptime {
    assert(@sizeOf(Group) == 32);
}

//
// The signature of getgroups and setgroups.
//
pub const GroupsFunction = *const fn (i32, [*]u32) callconv(.c) i32;

//
// The signature of initgroups.
//
pub const InitgroupsFunction = *const fn ([*:0]const u8, i32) callconv(.c) i32;

//
// The signature of getpwnam.
//
pub const GetpwnamFunction = *const fn ([*:0]const u8) callconv(.c) ?*Passwd;

//
// The signature of getgrnam.
//
pub const GetgrnamFunction = *const fn ([*:0]const u8) callconv(.c) ?*Group;

//
// Reads the supplementary group ids into `out` with getgroups, as many as fit. Returns their
// count, or the errno that stopped the read.
//
pub fn get_groups(imports: [*]const u64, out: []u32) platform.GroupsResult {
    assert(out.len > 0);
    const function = imported(GroupsFunction, imports, macos_index.getgroups);
    const capacity: i32 = @intCast(@min(out.len, std.math.maxInt(i32)));
    const result = function(capacity, out.ptr);
    if (result < 0) {
        return .{
            .system_error = read_errno(imports),
        };
    }
    return .{
        .count = @intCast(result),
    };
}

//
// Sets the supplementary group ids to `ids` with setgroups. Returns null when libSystem set
// them, or the errno that stopped it.
//
pub fn set_groups(imports: [*]const u64, ids: []const u32) ?i32 {
    if (ids.len > std.math.maxInt(i32)) {
        return 22;
    }
    const function = imported(GroupsFunction, imports, macos_index.setgroups);
    if (function(@intCast(ids.len), @constCast(ids.ptr)) == 0) {
        return null;
    }
    return read_errno(imports);
}

//
// Returns the user id of the user named `name`, from getpwnam, or null when there is none or
// the name does not fit the stack buffer with its zero byte.
//
pub fn user_id_by_name(imports: [*]const u64, name: []const u8) ?u32 {
    assert(name.len > 0);
    var name_buffer: [1024]u8 = undefined;
    const name_text = __c_string_in(name, &name_buffer) orelse return null;
    const function = imported(GetpwnamFunction, imports, macos_index.getpwnam);
    const entry = function(name_text) orelse return null;
    return entry.user_id;
}

//
// Copies the name of the user whose id is `id`, from getpwuid, into `out` and returns it, or
// null when there is none or the name does not fit.
//
pub fn user_name_by_id(imports: [*]const u64, id: u32, out: []u8) ?[]u8 {
    assert(out.len > 0);
    const function = imported(GetpwuidFunction, imports, macos_index.getpwuid);
    const entry = function(id) orelse return null;
    const name = std.mem.span(entry.name orelse return null);
    if (name.len > out.len) {
        return null;
    }
    @memcpy(out[0..name.len], name);
    return out[0..name.len];
}

//
// Returns the group id of the group named `name`, from getgrnam, or null when there is none or
// the name does not fit the stack buffer with its zero byte.
//
pub fn group_id_by_name(imports: [*]const u64, name: []const u8) ?u32 {
    assert(name.len > 0);
    var name_buffer: [1024]u8 = undefined;
    const name_text = __c_string_in(name, &name_buffer) orelse return null;
    const function = imported(GetgrnamFunction, imports, macos_index.getgrnam);
    const entry = function(name_text) orelse return null;
    return entry.group_id;
}

//
// Sets the supplementary groups of `user` and `extra_group` with initgroups. Returns null
// when libSystem set them, or the errno that stopped it; a user name that does not fit the
// stack buffer is ENAMETOOLONG, 63 on macOS.
//
pub fn init_groups(imports: [*]const u64, user: []const u8, extra_group: u32) ?i32 {
    assert(user.len > 0);
    var name_buffer: [1024]u8 = undefined;
    const name_text = __c_string_in(user, &name_buffer) orelse return 63;
    const function = imported(InitgroupsFunction, imports, macos_index.initgroups);
    if (function(name_text, @bitCast(extra_group)) == 0) {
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
// Replaces the running program with the one at `path` through execve, with the
// null-terminated argument and environment lists, for process.execve. Returns only when
// the system refused, with the errno that stopped it.
//
pub fn replace_program(
    imports: [*]const u64,
    path: [*:0]const u8,
    arguments: [*:null]const ?[*:0]const u8,
    environment: [*:null]const ?[*:0]const u8,
) i32 {
    const function = imported(ExecveFunction, imports, macos_index.execve);
    const result = function(path, arguments, environment);
    assert(result < 0);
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
// Returns whether file descriptor `descriptor` is a terminal, with isatty.
//
pub fn stream_is_tty(imports: [*]const u64, descriptor: u32) bool {
    assert(descriptor < (1 << 31));
    const function = imported(IsattyFunction, imports, macos_index.isatty);
    return function(@intCast(descriptor)) == 1;
}

//
// The TIOCGWINSZ ioctl request, which reads a terminal's window size.
//
pub const tiocgwinsz: u64 = 0x40087468;

//
// Reads the window size of terminal descriptor `descriptor` into `columns`
// and `rows` with TIOCGWINSZ, whose struct holds rows first. Returns zero,
// or the negative of the error number, ENOTTY where the descriptor is no
// terminal.
//
pub fn terminal_size(
    imports: [*]const u64,
    descriptor: u32,
    columns: *u32,
    rows: *u32,
) i32 {
    assert(descriptor < (1 << 31));
    var size: [4]u16 = std.mem.zeroes([4]u16);
    const function = imported(IoctlFunction, imports, macos_index.ioctl);
    const result = __call_variadic_three(
        @ptrCast(function),
        @intCast(descriptor),
        @bitCast(@as(u64, tiocgwinsz)),
        @intCast(@intFromPtr(&size)),
    );
    if (result != 0) {
        return -read_errno(imports);
    }
    rows.* = size[0];
    columns.* = size[1];
    assert(columns.* <= 65535);
    assert(rows.* <= 65535);
    return 0;
}

//
// Reads one flag word of a Darwin termios in `settings` at byte `offset`,
// where each flag word is eight bytes.
//
pub fn termios_word(settings: []const u8, offset: u32) u64 {
    assert(settings.len >= 72);
    assert(offset + 8 <= settings.len);
    return std.mem.readInt(u64, settings[offset..][0..8], .little);
}

//
// Writes one flag word of a Darwin termios in `settings` at byte `offset`.
//
pub fn set_termios_word(settings: []u8, offset: u32, value: u64) void {
    assert(settings.len >= 72);
    assert(offset + 8 <= settings.len);
    std.mem.writeInt(u64, settings[offset..][0..8], value, .little);
    assert(termios_word(settings, offset) == value);
}

//
// Changes a Darwin termios in `settings` to the mode node's tty handle
// gives for mode 2, called io, and mode 3, called raw, with Darwin's flag
// values: input flags for break, parity, stripping, line endings and flow
// control are cleared, the local flags for echo, canonical input, signals
// and extensions are cleared, the character size is eight bits with no
// parity, and a read waits for one byte. Mode 2 also clears output
// post-processing, where mode 3 keeps it, as libuv's tty modes give.
//
pub fn apply_terminal_mode(settings: []u8, mode: u32) void {
    assert(settings.len >= 72);
    assert(mode >= 1);
    assert(mode <= 3);
    const input_clear: u64 = 0x0001 | 0x0002 | 0x0008 | 0x0020 | 0x0040 |
        0x0080 | 0x0100 | 0x0200;
    set_termios_word(settings, 0, termios_word(settings, 0) & ~input_clear);
    if (mode != 3) {
        set_termios_word(settings, 8, termios_word(settings, 8) & ~@as(u64, 0x0001));
    }
    const control = termios_word(settings, 16);
    set_termios_word(settings, 16, (control & ~@as(u64, 0x0300 | 0x1000)) | 0x0300);
    const local_clear: u64 = 0x0008 | 0x0010 | 0x0080 | 0x0100 | 0x0400;
    set_termios_word(settings, 24, termios_word(settings, 24) & ~local_clear);
    settings[32 + 17] = 0;
    settings[32 + 16] = 1;
    assert(settings[32 + 16] == 1);
}

//
// Puts terminal descriptor `descriptor` in mode `mode` with tcgetattr and
// tcsetattr: zero restores the settings in `saved` where `saved_valid`
// holds, and does no work where it does not, and modes 2 and 3 save the
// current settings first where none are saved and write the changed
// settings. Returns zero, or the negative of the error number, ENOTTY
// where the descriptor is no terminal.
//
pub fn terminal_set_mode(
    imports: [*]const u64,
    descriptor: u32,
    mode: u32,
    saved: []u8,
    saved_valid: *bool,
) i32 {
    assert(descriptor < (1 << 31));
    assert(saved.len >= 72);
    assert(mode <= 3);
    if (mode == 0 and !saved_valid.*) {
        return 0;
    }
    const set = imported(TcsetattrFunction, imports, macos_index.tcsetattr);
    if (mode == 0) {
        if (set(@intCast(descriptor), 0, saved.ptr) != 0) {
            return -read_errno(imports);
        }
        return 0;
    }
    var settings: [72]u8 = std.mem.zeroes([72]u8);
    const get = imported(TcgetattrFunction, imports, macos_index.tcgetattr);
    if (get(@intCast(descriptor), &settings) != 0) {
        return -read_errno(imports);
    }
    if (!saved_valid.*) {
        @memcpy(saved[0..72], &settings);
        saved_valid.* = true;
    }
    apply_terminal_mode(&settings, mode);
    if (set(@intCast(descriptor), 0, &settings) != 0) {
        return -read_errno(imports);
    }
    return 0;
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
// Sets what signal `signal` does when it arrives, with no handler of the program's: nothing at
// all when `ignored` is true, and the system's own default action otherwise.
//
pub fn set_signal_ignored(imports: [*]const u64, signal: u32, ignored: bool) void {
    assert(signal > 0);
    assert(signal <= 64);
    const action: Sigaction = .{
        .handler = if (ignored) 1 else 0,
        .mask = 0,
        .flags = 0,
    };
    const function = imported(SigactionFunction, imports, macos_index.sigaction);
    _ = function(@intCast(signal), &action, null);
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
pub const at_symlink_nofollow: i32 = 0x0020;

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
// Calls a variadic libSystem function with two fixed arguments and one variadic one, as
// fcntl and ioctl are called. On aarch64 Darwin reads a variadic argument from the stack,
// while the runtime image is built freestanding, where the C calling convention puts it
// in a register, so a plain call hands Darwin whatever the stack held: fcntl's F_SETFD
// then sets no close-on-exec flag, and a child inherits the parent's pipe ends. The
// assembly below puts the argument on the stack, as Darwin requires, and in x2 too, so a
// function that reads it from the register, as a test's fake does on aarch64 Linux,
// reads the same value. On x86_64 the variadic form already matches Darwin.
//
pub fn __call_variadic_three(
    function: *const anyopaque,
    first: i64,
    second: i64,
    third: i64,
) i32 {
    if (on_aarch64) {
        return asm volatile (
            \\ sub sp, sp, #16
            \\ str x2, [sp]
            \\ blr x4
            \\ add sp, sp, #16
            : [ret] "={x0}" (-> i32),
            : [first] "{x0}" (first),
              [second] "{x1}" (second),
              [third] "{x2}" (third),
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
    const variadic: *const fn (i64, i64, ...) callconv(.c) i32 = @ptrCast(@alignCast(function));
    return variadic(first, second, third);
}

//
// Calls fcntl with an argument, through __call_variadic_three.
//
pub fn __fcntl_with_argument(
    function: FcntlFunction,
    descriptor: i32,
    command: i32,
    argument: i64,
) i32 {
    return __call_variadic_three(@ptrCast(function), descriptor, command, argument);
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

//
// The socket family numbers of macOS, AF_INET and AF_INET6, and the datagram socket
// type, SOCK_DGRAM, for dns_exchange. AF_INET6 is 30 on macOS where Linux has 10 and
// Windows has 23.
//
pub const address_family_ipv4: i32 = 2;
pub const address_family_ipv6: i32 = 30;
pub const socket_datagram: i32 = 2;

//
// The poll event bit for a descriptor with data to read, POLLIN, and the returned bits
// for an error and a closed descriptor, POLLERR and POLLHUP, for dns_exchange.
//
pub const poll_input: i16 = 0x0001;
pub const poll_error: i16 = 0x0008;
pub const poll_hung_up: i16 = 0x0010;

//
// The errno values dns_exchange compares a failed call against and the one it maps
// EPERM to, beyond the file error numbers above: EPERM, EACCES, EAGAIN, EMSGSIZE and
// ECONNREFUSED, in the numbers of macOS.
//
pub const error_not_permitted: i32 = 1;
pub const error_access_denied: i32 = 13;
pub const error_would_block: i32 = 35;
pub const error_message_too_long: i32 = 40;
pub const error_connection_refused: i32 = 61;

//
// A struct pollfd, as poll reads and fills it.
//
pub const PollDescriptor = extern struct {
    descriptor: i32,
    events: i16,
    returned_events: i16,
};

comptime {
    assert(@sizeOf(PollDescriptor) == 8);
}

//
// The signature of socket.
//
pub const SocketFunction = *const fn (i32, i32, i32) callconv(.c) i32;

//
// The signature of sendto.
//
pub const SendtoFunction = *const fn (
    i32,
    [*]const u8,
    u64,
    i32,
    [*]const u8,
    u32,
) callconv(.c) i64;

//
// The signature of recvfrom.
//
pub const RecvfromFunction = *const fn (
    i32,
    [*]u8,
    u64,
    i32,
    [*]u8,
    *u32,
) callconv(.c) i64;

//
// The signature of poll.
//
pub const PollFunction = *const fn ([*]PollDescriptor, u32, i32) callconv(.c) i32;

//
// Returns the macOS socket family number of a parsed DNS server address.
//
pub fn __dns_family_value(server: *const platform.DnsServerAddress) i32 {
    if (server.family == .ipv6) {
        return address_family_ipv6;
    }
    assert(server.family == .ipv4);
    assert(server.scope_id == 0);
    return address_family_ipv4;
}

//
// Returns the negative error number dns_exchange reports for an errno, as
// platform.dns_exchange describes: the negative of the errno, with EPERM reported as
// the negative of EACCES so -1 means only the timeout.
//
pub fn __dns_error_number(errno_value: i32) i64 {
    assert(errno_value > 0);
    if (errno_value == error_not_permitted) {
        return -error_access_denied;
    }
    assert(errno_value != error_not_permitted);
    return -@as(i64, errno_value);
}

//
// Sends one UDP datagram to a DNS server and waits for one response datagram from it,
// as platform.dns_exchange describes, with the socket, sendto, poll, recvfrom and close
// functions of the imports table. The socket address carries its length in its first
// byte, as macOS lays out struct sockaddr_in and struct sockaddr_in6. A response from
// another address or port, an interrupted wait and a connection refused report from an
// unreachable port all leave the wait running until the deadline, which the monotonic
// clock measures.
//
pub fn dns_exchange(
    imports: [*]const u64,
    server: *const platform.DnsServerAddress,
    port: u16,
    query: []const u8,
    response: []u8,
    timeout_milliseconds: u32,
) i64 {
    assert(query.len > 0);
    assert(response.len > 0);
    const family_value = __dns_family_value(server);
    var address: [28]u8 = undefined;
    const address_length = platform.build_dns_sockaddr(
        server,
        port,
        @intCast(family_value),
        true,
        &address,
    );
    const deadline = platform.dns_deadline_nanoseconds(
        clock_nanoseconds(imports, clock_monotonic),
        timeout_milliseconds,
    );
    const socket_function = imported(SocketFunction, imports, macos_index.socket);
    const descriptor = socket_function(family_value, socket_datagram, 0);
    if (descriptor < 0) {
        return __dns_error_number(read_errno(imports));
    }
    assert(descriptor >= 0);
    const close_function = imported(DescriptorFunction, imports, macos_index.close);
    defer _ = close_function(descriptor);
    const send_function = imported(SendtoFunction, imports, macos_index.sendto);
    var send_attempts: u32 = 0;
    while (send_attempts < 1000000) {
        send_attempts += 1;
        const sent = send_function(
            descriptor,
            query.ptr,
            query.len,
            0,
            &address,
            address_length,
        );
        if (sent >= 0) {
            if (sent != @as(i64, @intCast(query.len))) {
                return -error_message_too_long;
            }
            break;
        }
        if (read_errno(imports) != error_interrupted) {
            return __dns_error_number(read_errno(imports));
        }
        if (send_attempts == 1000000) {
            return -error_interrupted;
        }
    }
    var response_length = response.len;
    if (response_length > 65535) {
        response_length = 65535;
    }
    const poll_function = imported(PollFunction, imports, macos_index.poll);
    const receive_function = imported(RecvfromFunction, imports, macos_index.recvfrom);
    var waited = false;
    var attempts: u32 = 0;
    while (attempts < 1000000) {
        attempts += 1;
        const remaining = platform.dns_remaining_nanoseconds(
            deadline,
            clock_nanoseconds(imports, clock_monotonic),
        );
        if (waited and remaining == 0) {
            return -1;
        }
        waited = true;
        var wait_milliseconds = std.math.divCeil(u64, remaining, std.time.ns_per_ms) catch {
            unreachable;
        };
        if (wait_milliseconds > std.math.maxInt(i32)) {
            wait_milliseconds = std.math.maxInt(i32);
        }
        var poll_descriptor: PollDescriptor = .{
            .descriptor = descriptor,
            .events = poll_input,
            .returned_events = 0,
        };
        const ready = poll_function(
            @ptrCast(&poll_descriptor),
            1,
            @intCast(wait_milliseconds),
        );
        if (ready < 0) {
            if (read_errno(imports) == error_interrupted) {
                continue;
            }
            return __dns_error_number(read_errno(imports));
        }
        if (ready == 0) {
            return -1;
        }
        assert(ready == 1);
        if (poll_descriptor.returned_events & (poll_input | poll_error | poll_hung_up) == 0) {
            return -error_bad_descriptor;
        }
        var source: [28]u8 = undefined;
        var source_length: u32 = source.len;
        const received = receive_function(
            descriptor,
            response.ptr,
            response_length,
            0,
            &source,
            &source_length,
        );
        if (received < 0) {
            const errno_value = read_errno(imports);
            if (errno_value == error_interrupted or errno_value == error_would_block) {
                continue;
            }
            if (errno_value == error_connection_refused) {
                continue;
            }
            return __dns_error_number(errno_value);
        }
        assert(received <= @as(i64, @intCast(response_length)));
        if (source_length > source.len) {
            source_length = source.len;
        }
        const matches = platform.dns_source_matches(
            server,
            port,
            @intCast(family_value),
            true,
            source[0..source_length],
        );
        if (matches) {
            return received;
        }
    }
    assert(attempts == 1000000);
    return -1;
}

//
// The errno values the child process functions below return or compare against without
// calling libSystem: E2BIG, ENOEXEC, ECHILD, EAGAIN, EACCES, ENOTDIR and ELOOP, which
// is 62 on macOS where Linux has 40. libSystem reports the same numbers for the calls
// it refuses, so a caller sees one set of numbers.
//
pub const error_too_big: i32 = 7;
pub const error_exec_format: i32 = 8;
pub const error_no_child: i32 = 10;
pub const error_permission_denied: i32 = 13;
pub const error_not_directory: i32 = 20;
pub const error_loop: i32 = 62;

//
// The fcntl commands the child process functions use: F_GETFD, F_SETFD, F_GETFL,
// F_SETFL and F_DUPFD_CLOEXEC, which duplicates a descriptor to the lowest free
// descriptor at or past a minimum with the close-on-exec flag set. The flag values are
// FD_CLOEXEC and O_NONBLOCK, in the values of macOS fcntl.h.
//
pub const fcntl_get_descriptor_flags: i32 = 1;
pub const fcntl_set_descriptor_flags: i32 = 2;
pub const fcntl_get_status_flags: i32 = 3;
pub const fcntl_set_status_flags: i32 = 4;
pub const fcntl_duplicate_close_on_exec: i32 = 67;
pub const descriptor_close_on_exec: i32 = 1;
pub const open_nonblocking: i32 = 0x0004;

//
// The values the child process calls take: WNOHANG for waitpid, AF_UNIX and
// SOCK_STREAM for socketpair and SIG_SETMASK for sigprocmask, which is 3 on macOS
// where Linux has 2.
//
pub const wait_no_hang: i32 = 1;
pub const socket_unix: i32 = 1;
pub const socket_stream: i32 = 1;
pub const signal_set_mask: i32 = 3;

//
// The signature of fork and setsid.
//
pub const ForkFunction = *const fn () callconv(.c) i32;

//
// The signature of execve.
//
pub const ExecveFunction = *const fn (
    [*:0]const u8,
    [*]const ?[*:0]const u8,
    [*]const ?[*:0]const u8,
) callconv(.c) i32;

//
// The signature of pipe.
//
pub const PipeFunction = *const fn (*[2]i32) callconv(.c) i32;

//
// The signature of dup2.
//
pub const Dup2Function = *const fn (i32, i32) callconv(.c) i32;

//
// The signature of fcntl. It is a variadic function in C, taking a third argument for
// the commands that set a value, and the variadic form matters on arm64, where a
// variadic argument goes on the stack and a fixed argument in a register.
//
pub const FcntlFunction = *const fn (i32, i32, ...) callconv(.c) i32;

//
// The signature of waitpid.
//
pub const WaitpidFunction = *const fn (i32, *i32, i32) callconv(.c) i32;

//
// The signature of socketpair.
//
pub const SocketpairFunction = *const fn (i32, i32, i32, *[2]i32) callconv(.c) i32;

//
// The signature of sigprocmask, whose signal set is a 32-bit mask on macOS.
//
pub const SigprocmaskFunction = *const fn (i32, ?*const u32, ?*u32) callconv(.c) i32;

//
// The descriptors child_spawn set up before forking: the descriptor to duplicate onto
// each stdio index in the child, whether child_spawn made that descriptor and so the
// parent closes it after the fork, the parent end of each pipe and the two ends of the
// error pipe the child reports a failed start through. A descriptor of -1 is an index
// with no pipe or no source.
//
pub const ChildSetup = struct {
    //
    // The descriptor to duplicate onto each stdio index in the child.
    //
    sources: [64]i64,

    //
    // Whether child_spawn made the source at each index, as a pipe end or the null
    // device, rather than naming a descriptor this process already had.
    //
    source_owned: [64]bool,

    //
    // The parent end of the pipe at each stdio index, or -1 where there is no pipe.
    //
    parent_ends: [64]i64,

    //
    // The read end of the error pipe, which the parent reads.
    //
    error_read: i64,

    //
    // The write end of the error pipe, which the child writes a failed start's errno
    // to and which exec closes, so the parent reads the end of the pipe when the
    // program starts.
    //
    error_write: i64,
};

//
// Closes descriptor `descriptor` when it is one, and leaves -1 alone, for the
// cleanup paths of child_spawn where an index may have no descriptor yet.
//
pub fn __child_close(imports: [*]const u64, descriptor: i64) void {
    assert(descriptor >= -1);
    assert(descriptor < (1 << 31));
    if (descriptor >= 0) {
        const function = imported(DescriptorFunction, imports, macos_index.close);
        _ = function(@intCast(descriptor));
    }
}

//
// Closes every descriptor of `setup` the parent owns after a fork or a failed setup:
// the parent pipe ends and the sources child_spawn made. The error pipe ends are
// closed by the caller, which reads one of them first on the fork path.
//
pub fn __child_close_parent_setup(imports: [*]const u64, setup: *const ChildSetup) void {
    assert(setup.error_read >= -1);
    assert(setup.error_write >= -1);
    for (setup.parent_ends) |descriptor| {
        __child_close(imports, descriptor);
    }
    for (setup.sources, setup.source_owned) |descriptor, owned| {
        if (owned) {
            __child_close(imports, descriptor);
        }
    }
}

//
// Writes the errno `errno_value` to the error pipe at `descriptor` and ends the child
// with _exit and exit code 127, which the parent never reports because it reads the
// errno first. The write is made again for the rest after a short write or an
// interruption, up to a fixed number of attempts, because the parent is waiting on
// these four bytes. _exit is used rather than exit so no cleanup registered in the
// parent runs in the child.
//
pub fn __child_fail(imports: [*]const u64, descriptor: i32, errno_value: i32) noreturn {
    assert(descriptor >= 0);
    assert(errno_value > 0);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(i32, &bytes, errno_value, .little);
    const write_function = imported(WriteFunction, imports, macos_index.write);
    var written: u32 = 0;
    var attempts: u32 = 0;
    while (written < 4 and attempts < 1000) {
        const result = write_function(descriptor, bytes[written..].ptr, 4 - written);
        if (result < 0) {
            if (read_errno(imports) != error_interrupted) {
                break;
            }
        } else {
            assert(result <= 4 - written);
            written += @intCast(result);
        }
        attempts += 1;
    }
    const exit_function = imported(ExitFunction, imports, macos_index._exit);
    exit_function(127);
}

//
// Waits for the child `pid` to end and reaps it, for the child_spawn path where the
// child reported a failed start and is ending. An interruption is waited through,
// because the child must not be left for the caller to reap after a failed spawn.
//
pub fn __child_reap(imports: [*]const u64, pid: i64) void {
    assert(pid > 0);
    assert(pid < (1 << 31));
    const function = imported(WaitpidFunction, imports, macos_index.waitpid);
    var status: i32 = 0;
    var attempts: u32 = 0;
    while (attempts < 1000) {
        const result = function(@intCast(pid), &status, 0);
        if (result >= 0) {
            return;
        }
        if (read_errno(imports) != error_interrupted) {
            return;
        }
        attempts += 1;
    }
    assert(attempts == 1000);
}

//
// Duplicates descriptor `descriptor` to a free descriptor at or past sixteen with
// F_DUPFD_CLOEXEC and returns it, reporting a failure through the error pipe at
// `error_write`. The staged descriptor cannot be one the setup already holds, because
// the system gives out a free one, and it is past every stdio index, so duplicating
// the staged descriptors onto their indexes cannot overwrite a source that is still
// needed or the error pipe.
//
pub fn __child_stage(imports: [*]const u64, error_write: i32, descriptor: i32) i32 {
    assert(error_write >= 0);
    assert(descriptor >= 0);
    const function = imported(FcntlFunction, imports, macos_index.fcntl);
    const result = __fcntl_with_argument(function, descriptor, fcntl_duplicate_close_on_exec, 16);
    if (result < 0) {
        __child_fail(imports, error_write, read_errno(imports));
    }
    assert(result >= 16);
    return result;
}

//
// Closes descriptor `descriptor` in the child unless it is one of the stdio indexes
// the child now holds, below `stdio_count`, or the staged error pipe at `keep`, which
// exec closes. A descriptor of -1 is left alone.
//
pub fn __child_close_unless_target(
    imports: [*]const u64,
    descriptor: i64,
    stdio_count: u64,
    keep: i32,
) void {
    assert(descriptor >= -1);
    assert(stdio_count <= platform.child_stdio_max);
    if (descriptor < 0) {
        return;
    }
    if (descriptor < stdio_count) {
        return;
    }
    if (descriptor == keep) {
        return;
    }
    __child_close(imports, descriptor);
}

//
// Runs in the child between the fork and the exec: starts a new session when the
// request is detached, unblocks every signal, changes directory, sets the group and
// user ids, duplicates each source onto its stdio index, closes the descriptors the
// setup made and tries each candidate path with execve until one starts. Every failure
// is reported through the error pipe with __child_fail, so child_spawn returns the
// errno and no child is left running a program that did not start. A candidate the
// system refuses with ENOEXEC is run through /bin/sh with the candidate as the script
// name, as execvp runs it. The lookup keeps trying past a candidate that is missing,
// not a directory, not executable or a loop of links, and reports EACCES when a
// candidate was there but not executable and the rest were missing, as execvp does.
//
pub fn __child_exec(
    imports: [*]const u64,
    request: *const platform.ChildRequest,
    packed_request: *platform.ChildPacked,
    setup: *const ChildSetup,
) noreturn {
    assert(setup.error_write >= 0);
    assert(request.stdio.len <= platform.child_stdio_max);
    const error_write: i32 = @intCast(setup.error_write);
    // An ignored signal stays ignored across exec, so libuv resets every one first.
    var signal: u32 = 1;
    while (signal < 32) : (signal += 1) {
        set_signal_ignored(imports, signal, false);
    }
    if (request.detached) {
        const setsid = imported(ForkFunction, imports, macos_index.setsid);
        _ = setsid();
    }
    const empty_mask: u32 = 0;
    const sigprocmask = imported(SigprocmaskFunction, imports, macos_index.sigprocmask);
    _ = sigprocmask(signal_set_mask, &empty_mask, null);
    if (packed_request.cwd) |cwd| {
        const chdir = imported(ChdirFunction, imports, macos_index.chdir);
        if (chdir(cwd) != 0) {
            __child_fail(imports, error_write, read_errno(imports));
        }
    }
    if (request.gid) |gid| {
        const setgid = imported(SetidFunction, imports, macos_index.setgid);
        if (setgid(gid) != 0) {
            __child_fail(imports, error_write, read_errno(imports));
        }
    }
    if (request.uid) |uid| {
        const setuid = imported(SetidFunction, imports, macos_index.setuid);
        if (setuid(uid) != 0) {
            __child_fail(imports, error_write, read_errno(imports));
        }
    }
    const staged_error = __child_stage(imports, error_write, error_write);
    var staged: [64]i64 = [_]i64{-1} ** 64;
    var index: u32 = 0;
    while (index < request.stdio.len) {
        const source = setup.sources[index];
        assert(source >= 0);
        staged[index] = __child_stage(imports, error_write, @intCast(source));
        index += 1;
    }
    const dup2 = imported(Dup2Function, imports, macos_index.dup2);
    index = 0;
    while (index < request.stdio.len) {
        if (dup2(@intCast(staged[index]), @intCast(index)) < 0) {
            __child_fail(imports, staged_error, read_errno(imports));
        }
        index += 1;
    }
    for (staged) |descriptor| {
        __child_close(imports, descriptor);
    }
    for (setup.parent_ends) |descriptor| {
        __child_close_unless_target(imports, descriptor, request.stdio.len, staged_error);
    }
    for (setup.sources) |descriptor| {
        __child_close_unless_target(imports, descriptor, request.stdio.len, staged_error);
    }
    __child_close_unless_target(imports, setup.error_read, request.stdio.len, staged_error);
    __child_close_unless_target(imports, setup.error_write, request.stdio.len, staged_error);
    const execve = imported(ExecveFunction, imports, macos_index.execve);
    const candidate_count = platform.__child_candidate_count(
        request.file,
        packed_request.path_value,
    );
    var last_errno: i32 = error_no_entry;
    var saw_permission_denied = false;
    var candidate_index: u32 = 0;
    while (candidate_index < candidate_count) {
        const candidate = platform.__child_candidate(
            request.file,
            packed_request.path_value,
            candidate_index,
            packed_request.candidate[0..packed_request.candidate_capacity],
        ) orelse break;
        _ = execve(
            @ptrCast(candidate.ptr),
            packed_request.arguments,
            packed_request.environment,
        );
        const errno_value = read_errno(imports);
        if (errno_value == error_exec_format) {
            packed_request.shell_arguments[1] = @ptrCast(candidate.ptr);
            _ = execve(
                packed_request.shell_arguments[0].?,
                @ptrCast(packed_request.shell_arguments),
                packed_request.environment,
            );
            __child_fail(imports, staged_error, read_errno(imports));
        }
        last_errno = errno_value;
        if (errno_value == error_permission_denied) {
            saw_permission_denied = true;
        }
        if (errno_value != error_no_entry and errno_value != error_not_directory and
            errno_value != error_permission_denied and errno_value != error_loop and
            errno_value != error_name_too_long)
        {
            break;
        }
        candidate_index += 1;
    }
    if (saw_permission_denied) {
        if (last_errno == error_no_entry or last_errno == error_not_directory) {
            last_errno = error_permission_denied;
        }
    }
    assert(last_errno > 0);
    __child_fail(imports, staged_error, last_errno);
}

//
// Sets the close-on-exec flag on descriptor `descriptor` with fcntl and returns zero
// or the errno that stopped it, for the pipe and socket pair ends pipe and socketpair
// make without the flag on macOS, where there is no pipe2.
//
pub fn __child_set_close_on_exec(imports: [*]const u64, descriptor: i32) i32 {
    assert(descriptor >= 0);
    const function = imported(FcntlFunction, imports, macos_index.fcntl);
    const result = __fcntl_with_argument(
        function,
        descriptor,
        fcntl_set_descriptor_flags,
        descriptor_close_on_exec,
    );
    if (result < 0) {
        return read_errno(imports);
    }
    assert(result == 0);
    return 0;
}

//
// Makes a pipe with both ends close-on-exec and writes its read and write ends to
// `pair`, or makes a socket pair instead when `socket` is set, whose ends can each be
// read and written. Returns zero, or the errno that stopped it with both ends closed.
//
pub fn __child_make_pair(imports: [*]const u64, socket: bool, pair: *[2]i32) i32 {
    assert(pair[0] == -1);
    assert(pair[1] == -1);
    var result: i32 = 0;
    if (socket) {
        const function = imported(SocketpairFunction, imports, macos_index.socketpair);
        result = function(socket_unix, socket_stream, 0, pair);
    } else {
        const function = imported(PipeFunction, imports, macos_index.pipe);
        result = function(pair);
    }
    if (result != 0) {
        return read_errno(imports);
    }
    assert(pair[0] >= 0);
    assert(pair[1] >= 0);
    const first = __child_set_close_on_exec(imports, pair[0]);
    const second = __child_set_close_on_exec(imports, pair[1]);
    if (first != 0 or second != 0) {
        __child_close(imports, pair[0]);
        __child_close(imports, pair[1]);
        pair[0] = -1;
        pair[1] = -1;
        if (first != 0) {
            return first;
        }
        return second;
    }
    return 0;
}

//
// Sets up stdio index `index` of `setup` for the entry `entry`: makes the pipe or
// socket pair and records its parent end and the child's source, opens the null device
// for ignore and records the descriptor itself for inherit and descriptor. Returns
// zero, or the errno that stopped it, with the descriptors made so far left in `setup`
// for the caller to close.
//
pub fn __child_setup_stdio(
    imports: [*]const u64,
    index: u32,
    entry: platform.ChildStdio,
    setup: *ChildSetup,
) i32 {
    assert(index < platform.child_stdio_max);
    assert(setup.sources[index] == -1);
    switch (entry.kind) {
        .pipe => {
            var pair: [2]i32 = .{ -1, -1 };
            const made = __child_make_pair(imports, index >= 3, &pair);
            if (made != 0) {
                return made;
            }
            assert(pair[0] >= 0);
            assert(pair[1] >= 0);
            if (index == 0) {
                setup.sources[index] = pair[0];
                setup.parent_ends[index] = pair[1];
            } else {
                setup.sources[index] = pair[1];
                setup.parent_ends[index] = pair[0];
            }
            setup.source_owned[index] = true;
            return 0;
        },
        .inherit => {
            setup.sources[index] = index;
            return 0;
        },
        .ignore => {
            var flags: i32 = open_close_on_exec;
            if (index != 0) {
                flags |= open_write_only;
            }
            const function = imported(OpenFunction, imports, macos_index.open);
            const descriptor = function("/dev/null", flags, @as(i32, 0));
            if (descriptor < 0) {
                return read_errno(imports);
            }
            assert(descriptor >= 0);
            setup.sources[index] = descriptor;
            setup.source_owned[index] = true;
            return 0;
        },
        .descriptor => {
            assert(entry.descriptor >= 0);
            setup.sources[index] = entry.descriptor;
            return 0;
        },
    }
}

//
// Starts the child `request` describes, as platform.child_spawn describes, with fork
// and execve in the child. The inherited environment is the live table _NSGetEnviron
// gives, so changes setenv made are the ones the child gets. The parent reads the
// error pipe until the child execs, which closes it, or writes the errno that stopped
// the start, so a failed start is reported here with the child reaped and the pipes
// closed.
//
pub fn child_spawn(
    imports: [*]const u64,
    request: *const platform.ChildRequest,
    out: *platform.ChildSpawned,
) i32 {
    assert(request.file.len < (1 << 32));
    assert(request.stdio.len < (1 << 32));
    if (!platform.__child_request_valid(request)) {
        return error_invalid_argument;
    }
    var entries: []const []const u8 = undefined;
    var entries_memory: ?[*]u8 = null;
    var entries_length: u64 = 0;
    if (request.environment) |given| {
        entries = given;
    } else {
        const table = environment_table(imports);
        const count = platform.count_string_table(table);
        if (count == 0) {
            entries = &.{};
        } else {
            entries_length = std.mem.alignForward(u64, @as(u64, count) * 16, 64 * 1024);
            const memory = map(imports, entries_length) orelse return error_no_memory;
            entries_memory = memory;
            const slices: [*][]const u8 = @ptrCast(@alignCast(memory));
            const texts: [*]const ?[*:0]const u8 = @ptrFromInt(table);
            var index: u32 = 0;
            while (index < count) {
                const text = texts[index].?;
                slices[index] = text[0..c_string_length(text)];
                index += 1;
            }
            entries = slices[0..count];
        }
    }
    defer {
        if (entries_memory) |memory| {
            unmap(imports, memory, entries_length);
        }
    }
    const packed_length = platform.__child_packed_length(request, entries);
    if (packed_length > 8 * 1024 * 1024) {
        return error_too_big;
    }
    const mapped_length = std.mem.alignForward(u64, packed_length, 64 * 1024);
    const memory = map(imports, mapped_length) orelse return error_no_memory;
    defer unmap(imports, memory, mapped_length);
    var packed_request: platform.ChildPacked = undefined;
    platform.__child_pack(memory[0..mapped_length], request, entries, &packed_request);
    var setup: ChildSetup = .{
        .sources = [_]i64{-1} ** 64,
        .source_owned = [_]bool{false} ** 64,
        .parent_ends = [_]i64{-1} ** 64,
        .error_read = -1,
        .error_write = -1,
    };
    var index: u32 = 0;
    while (index < request.stdio.len) {
        const made = __child_setup_stdio(imports, index, request.stdio[index], &setup);
        if (made != 0) {
            __child_close_parent_setup(imports, &setup);
            return made;
        }
        index += 1;
    }
    var error_pipe: [2]i32 = .{ -1, -1 };
    const pipe_made = __child_make_pair(imports, false, &error_pipe);
    if (pipe_made != 0) {
        __child_close_parent_setup(imports, &setup);
        return pipe_made;
    }
    setup.error_read = error_pipe[0];
    setup.error_write = error_pipe[1];
    assert(setup.error_read >= 0);
    assert(setup.error_write >= 0);
    const fork = imported(ForkFunction, imports, macos_index.fork);
    const fork_result = fork();
    if (fork_result < 0) {
        const errno_value = read_errno(imports);
        __child_close(imports, setup.error_read);
        __child_close(imports, setup.error_write);
        __child_close_parent_setup(imports, &setup);
        return errno_value;
    }
    if (fork_result == 0) {
        __child_exec(imports, request, &packed_request, &setup);
    }
    const pid: i64 = fork_result;
    assert(pid > 0);
    for (setup.sources, setup.source_owned) |descriptor, owned| {
        if (owned) {
            __child_close(imports, descriptor);
        }
    }
    __child_close(imports, setup.error_write);
    const read_function = imported(ReadFunction, imports, macos_index.read);
    var report: [4]u8 = std.mem.zeroes([4]u8);
    var report_length: u32 = 0;
    var read_errno_value: i32 = 0;
    while (report_length < 4) {
        const result = read_function(
            @intCast(setup.error_read),
            report[report_length..].ptr,
            4 - report_length,
        );
        if (result < 0) {
            if (read_errno(imports) == error_interrupted) {
                continue;
            }
            read_errno_value = read_errno(imports);
            break;
        }
        if (result == 0) {
            break;
        }
        assert(result <= 4 - report_length);
        report_length += @intCast(result);
    }
    __child_close(imports, setup.error_read);
    if (read_errno_value != 0 or report_length != 0) {
        __child_reap(imports, pid);
        for (setup.parent_ends) |descriptor| {
            __child_close(imports, descriptor);
        }
        if (read_errno_value != 0) {
            return read_errno_value;
        }
        if (report_length != 4) {
            return 5;
        }
        const errno_value = std.mem.readInt(i32, &report, .little);
        assert(errno_value > 0);
        return errno_value;
    }
    out.pid = pid;
    out.descriptors = setup.parent_ends;
    assert(out.pid > 0);
    return 0;
}

//
// Waits for the child `pid` with waitpid, as platform.child_wait describes. A blocking
// wait is made again when a signal interrupts it, up to a fixed number of attempts,
// because the caller asked to wait for the end and not for the signal.
//
pub fn child_wait(
    imports: [*]const u64,
    pid: i64,
    blocking: bool,
    out: *platform.ChildExit,
) i32 {
    assert(pid != std.math.minInt(i64));
    assert(out.signal < (1 << 31));
    if (pid <= 0 or pid >= (1 << 31)) {
        return error_no_child;
    }
    var options: i32 = 0;
    if (!blocking) {
        options = wait_no_hang;
    }
    const function = imported(WaitpidFunction, imports, macos_index.waitpid);
    var status: i32 = 0;
    var attempts: u32 = 0;
    while (attempts < 1000) {
        const result = function(@intCast(pid), &status, options);
        if (result < 0) {
            if (read_errno(imports) == error_interrupted) {
                attempts += 1;
                continue;
            }
            return read_errno(imports);
        }
        if (result == 0) {
            assert(!blocking);
            return 1;
        }
        assert(result == pid);
        platform.__child_exit_from_status(status, out);
        return 0;
    }
    assert(attempts == 1000);
    return error_interrupted;
}

//
// Sets descriptor `descriptor` to nonblocking or blocking reads and writes with
// fcntl, as platform.child_set_nonblocking describes: the status flags are read, the
// O_NONBLOCK bit is set or cleared and the flags are written back, so no other flag
// the descriptor has is changed.
//
pub fn child_set_nonblocking(imports: [*]const u64, descriptor: i64, nonblocking: bool) i32 {
    assert(descriptor != std.math.minInt(i64));
    const file_descriptor = __file_descriptor(descriptor) orelse return error_bad_descriptor;
    const function = imported(FcntlFunction, imports, macos_index.fcntl);
    const flags = function(file_descriptor, fcntl_get_status_flags);
    if (flags < 0) {
        return read_errno(imports);
    }
    var updated = flags;
    if (nonblocking) {
        updated |= open_nonblocking;
    } else {
        updated &= ~open_nonblocking;
    }
    if (__fcntl_with_argument(function, file_descriptor, fcntl_set_status_flags, updated) < 0) {
        return read_errno(imports);
    }
    assert((updated & open_nonblocking != 0) == nonblocking);
    return 0;
}


//
// The errno values the socket functions below return without calling libSystem, and the
// ones they compare a failed call against: EAGAIN, EINPROGRESS, EAFNOSUPPORT and
// EOPNOTSUPP, in the values of macOS. The other values are the file section's: ENOENT,
// EINTR, EBADF, ENOMEM, EINVAL, ENFILE and ENAMETOOLONG. libSystem reports the same
// numbers for the calls it refuses, so a caller sees one set of numbers, negated as
// platform.socket_open describes.
//
pub const error_again: i32 = 35;
pub const error_in_progress: i32 = 36;
pub const error_family_not_supported: i32 = 47;
pub const error_operation_not_supported: i32 = 102;

//
// The address families socket_open passes to libSystem: AF_UNIX, AF_INET and AF_INET6,
// which macOS numbers 30 where Linux and Windows number it 10 and 23.
//
pub const address_family_unix: i32 = 1;

//
// The socket type socket_open asks for, SOCK_STREAM, and the fcntl commands and bits
// that make a socket nonblocking and close-on-exec after socket and accept return it,
// because macOS socket and accept take no such flags in the type: F_GETFL, F_SETFL,
// F_GETFD, F_SETFD, O_NONBLOCK and FD_CLOEXEC.
//
pub const socket_type_stream: i32 = 1;
pub const fcntl_get_flags: i32 = 3;
pub const fcntl_set_flags: i32 = 4;

//
// The option levels setsockopt and getsockopt take: SOL_SOCKET, IPPROTO_IP, IPPROTO_TCP
// and IPPROTO_IPV6.
//
pub const option_level_socket: i32 = 0xffff;
pub const option_level_ip: i32 = 0;
pub const option_level_tcp: i32 = 6;
pub const option_level_ipv6: i32 = 41;

//
// The socket options: SO_REUSEADDR, SO_ERROR, SO_KEEPALIVE and SO_NOSIGPIPE, which keeps
// a write to a closed socket from raising SIGPIPE, at the socket level, IP_TOS at the IP
// level, TCP_NODELAY and TCP_KEEPALIVE, the idle time before the first keepalive probe,
// at the TCP level, and IPV6_V6ONLY and IPV6_TCLASS at the IPv6 level.
//
pub const option_reuse_address: i32 = 0x0004;
pub const option_error: i32 = 0x1007;
pub const option_keep_alive: i32 = 0x0008;
pub const option_no_signal_pipe: i32 = 0x1022;
pub const option_ip_type_of_service: i32 = 3;
pub const option_tcp_no_delay: i32 = 1;
pub const option_tcp_keep_alive: i32 = 0x10;
pub const option_ipv6_only: i32 = 27;
pub const option_ipv6_traffic_class: i32 = 36;

//
// The shutdown sides: SHUT_RD, SHUT_WR and SHUT_RDWR.
//
pub const shutdown_read: i32 = 0;
pub const shutdown_write: i32 = 1;
pub const shutdown_both: i32 = 2;

//
// The size of the buffer a socket address is written into: a sockaddr_storage, which
// holds the longest address, a Unix domain path of 104 bytes with its length and family
// bytes, with room to spare.
//
pub const socket_address_length: u32 = 128;

comptime {
    assert(socket_address_length > 2 + 104);
}

//
// The struct addrinfo getaddrinfo fills, as macOS lays it out: the flags, family, socket
// type and protocol, the address length, and the canonical name, address and next entry
// pointers. The address is read as bytes, as the getifaddrs addresses are.
//
pub const Addrinfo = extern struct {
    //
    // The AI_ flag bits.
    //
    flags: i32,

    //
    // The address family, AF_INET or AF_INET6 in the values of macOS.
    //
    family: i32,

    //
    // The socket type, SOCK_STREAM for the hints socket_resolve gives.
    //
    socket_type: i32,

    //
    // The protocol, IPPROTO_TCP for the hints socket_resolve gives.
    //
    protocol: i32,

    //
    // How many bytes the address uses.
    //
    address_length: u32,

    //
    // Padding before the first pointer.
    //
    padding: u32,

    //
    // The canonical name, which socket_resolve does not ask for.
    //
    canonical_name: ?[*:0]const u8,

    //
    // The socket address bytes.
    //
    address: ?[*]const u8,

    //
    // The next entry, or null at the end of the list.
    //
    next: ?*Addrinfo,
};

comptime {
    assert(@sizeOf(Addrinfo) == 48);
    assert(@offsetOf(Addrinfo, "address") == 32);
}

//
// The signature of socket.
//

//
// The signature of bind and connect, which take a socket address and its length.
//
pub const AddressFunction = *const fn (i32, [*]const u8, u32) callconv(.c) i32;

//
// The signature of listen and shutdown, which take a descriptor and a number.
//
pub const DescriptorNumberFunction = *const fn (i32, i32) callconv(.c) i32;

//
// The signature of accept, getsockname and getpeername, which fill a socket address and
// its length.
//
pub const AcceptFunction = *const fn (i32, [*]u8, *u32) callconv(.c) i32;

//
// The signature of setsockopt, which takes the option value by address and its length.
//
pub const SetsockoptFunction = *const fn (i32, i32, i32, *const anyopaque, u32) callconv(.c) i32;

//
// The signature of getsockopt, which fills the option value and its length.
//
pub const GetsockoptFunction = *const fn (i32, i32, i32, *anyopaque, *u32) callconv(.c) i32;

//
// The signature of recv and send, which move bytes with flag bits this interface leaves
// at zero, SO_NOSIGPIPE doing the work MSG_NOSIGNAL does on Linux.
//
pub const TransferFunction = *const fn (i32, [*]u8, u64, i32) callconv(.c) i64;

//
// The signature of poll.
//

//
// The signature of fcntl. It is a variadic function in C, taking the flag bits only for
// the commands that set them, and the variadic form matters on arm64, where a variadic
// argument goes on the stack and a fixed argument in a register.
//

//
// The signature of getaddrinfo, called with no service text, because the port is the
// caller's number and is written into the endpoints here.
//
pub const GetaddrinfoFunction = *const fn (
    [*:0]const u8,
    ?[*:0]const u8,
    *const Addrinfo,
    *?*Addrinfo,
) callconv(.c) i32;

//
// The signature of freeaddrinfo.
//
pub const FreeaddrinfoFunction = *const fn (*Addrinfo) callconv(.c) void;

//
// The signature of if_nametoindex, which returns the interface index of a name, or zero
// when no interface has that name.
//
pub const IfNametoindexFunction = *const fn ([*:0]const u8) callconv(.c) u32;

//
// Writes `endpoint` as a macOS socket address into `buffer`, which must hold
// socket_address_length bytes, and its length in bytes to `out_length`. The first byte
// is the length and the second the family, as macOS lays a sockaddr out. Returns zero,
// or the errno that refuses the endpoint, in the positive form the file functions
// return: EINVAL for an endpoint __socket_endpoint_valid refuses and ENAMETOOLONG for a
// Unix domain path in the file system past 103 bytes, which leaves no room for its zero
// byte in the 104-byte path field. An abstract path, whose first byte is zero, is
// EINVAL, because macOS has no form of the Linux abstract address. The whole buffer
// is zeroed first, so no byte of an earlier address is passed on.
//
pub fn __socket_address(
    endpoint: *const platform.SocketEndpoint,
    buffer: []u8,
    out_length: *u32,
) i32 {
    assert(buffer.len == socket_address_length);
    out_length.* = 0;
    if (!platform.__socket_endpoint_valid(endpoint, false)) {
        return error_invalid_argument;
    }
    @memset(buffer, 0);
    if (endpoint.family == 4) {
        buffer[0] = 16;
        buffer[1] = @intCast(address_family_ipv4);
        buffer[2] = @intCast(endpoint.port >> 8);
        buffer[3] = @intCast(endpoint.port & 0xff);
        @memcpy(buffer[4..8], endpoint.bytes[0..4]);
        out_length.* = 16;
        return 0;
    }
    if (endpoint.family == 6) {
        buffer[0] = 28;
        buffer[1] = @intCast(address_family_ipv6);
        buffer[2] = @intCast(endpoint.port >> 8);
        buffer[3] = @intCast(endpoint.port & 0xff);
        std.mem.writeInt(u32, buffer[4..8], endpoint.flowlabel, .big);
        @memcpy(buffer[8..24], &endpoint.bytes);
        std.mem.writeInt(u32, buffer[24..28], endpoint.scope_id, .little);
        out_length.* = 28;
        return 0;
    }
    assert(endpoint.family == 0);
    const path = endpoint.path[0..endpoint.path_length];
    if (path[0] != 0 and path.len > 103) {
        return error_name_too_long;
    }
    if (path[0] == 0) {
        return error_invalid_argument;
    }
    buffer[1] = @intCast(address_family_unix);
    @memcpy(buffer[2 .. 2 + path.len], path);
    var length: u32 = 2 + endpoint.path_length;
    if (path[0] != 0) {
        buffer[length] = 0;
        length += 1;
    }
    buffer[0] = @intCast(length);
    assert(length <= socket_address_length);
    out_length.* = length;
    return 0;
}

//
// Fills `out` from a macOS socket address of `length` bytes in `buffer`, the form accept,
// getsockname, getpeername and getaddrinfo write. Returns zero, or the errno that
// refuses the address: EINVAL for an address too short for its family and EAFNOSUPPORT
// for a family this interface does not report. An address of no bytes and a Unix domain
// address with no path both give family 0 with no path, the endpoint of a socket with no
// name. The zero byte after a Unix domain path in the file system is not part of the
// path and is left out of it.
//
pub fn __socket_endpoint_from(buffer: []const u8, length: u32, out: *platform.SocketEndpoint) i32 {
    assert(length <= buffer.len);
    out.* = std.mem.zeroes(platform.SocketEndpoint);
    if (length == 0) {
        return 0;
    }
    if (length < 2) {
        return error_invalid_argument;
    }
    const family = buffer[1];
    if (family == address_family_ipv4) {
        if (length < 16) {
            return error_invalid_argument;
        }
        out.family = 4;
        out.port = (@as(u32, buffer[2]) << 8) | buffer[3];
        @memcpy(out.bytes[0..4], buffer[4..8]);
        return 0;
    }
    if (family == address_family_ipv6) {
        if (length < 28) {
            return error_invalid_argument;
        }
        out.family = 6;
        out.port = (@as(u32, buffer[2]) << 8) | buffer[3];
        out.flowlabel = std.mem.readInt(u32, buffer[4..8], .big) & 0x000f_ffff;
        @memcpy(&out.bytes, buffer[8..24]);
        out.scope_id = std.mem.readInt(u32, buffer[24..28], .little);
        return 0;
    }
    if (family == address_family_unix) {
        var path = buffer[2..length];
        if (path.len > 0 and path[0] != 0 and path[path.len - 1] == 0) {
            path = path[0 .. path.len - 1];
        }
        if (path.len > 108) {
            return error_name_too_long;
        }
        out.family = 0;
        @memcpy(out.path[0..path.len], path);
        out.path_length = @intCast(path.len);
        assert(out.path_length <= 108);
        return 0;
    }
    return error_family_not_supported;
}

//
// Returns zero for a libSystem result that worked, or the negative errno of one that
// failed, in the form the socket functions return.
//
pub fn __socket_result(imports: [*]const u64, result: i32) i32 {
    if (result == 0) {
        return 0;
    }
    assert(result == -1);
    return -read_errno(imports);
}

//
// Sets the integer socket option `option` at `level` on descriptor `descriptor` to
// `value` with setsockopt, and returns zero or the negative errno that stopped it.
//
pub fn __socket_set_option(
    imports: [*]const u64,
    descriptor: i32,
    level: i32,
    option: i32,
    value: i32,
) i32 {
    assert(descriptor >= 0);
    const function = imported(SetsockoptFunction, imports, macos_index.setsockopt);
    return __socket_result(imports, function(descriptor, level, option, &value, 4));
}

//
// Reads the integer socket option `option` at `level` on descriptor `descriptor` with
// getsockopt into `out`, and returns zero or the negative errno that stopped it.
//
pub fn __socket_get_option(
    imports: [*]const u64,
    descriptor: i32,
    level: i32,
    option: i32,
    out: *i32,
) i32 {
    assert(descriptor >= 0);
    out.* = 0;
    var length: u32 = 4;
    const function = imported(GetsockoptFunction, imports, macos_index.getsockopt);
    const result = function(descriptor, level, option, out, &length);
    if (result != 0) {
        return __socket_result(imports, result);
    }
    assert(length == 4);
    return 0;
}

//
// Makes descriptor `descriptor` nonblocking and close-on-exec with fcntl and sets
// SO_NOSIGPIPE on it, and returns zero or the negative errno that stopped it. socket and
// accept leave a socket blocking and inherited, so every socket this interface hands out
// passes through here first.
//
pub fn __socket_make_nonblocking(imports: [*]const u64, descriptor: i32) i32 {
    assert(descriptor >= 0);
    const function = imported(FcntlFunction, imports, macos_index.fcntl);
    const flags = function(descriptor, fcntl_get_flags);
    if (flags < 0) {
        return -read_errno(imports);
    }
    const nonblocking_flags = flags | open_nonblocking;
    if (__fcntl_with_argument(function, descriptor, fcntl_set_flags, nonblocking_flags) < 0) {
        return -read_errno(imports);
    }
    const descriptor_flags = function(descriptor, fcntl_get_descriptor_flags);
    if (descriptor_flags < 0) {
        return -read_errno(imports);
    }
    const set_flags = descriptor_flags | descriptor_close_on_exec;
    if (__fcntl_with_argument(function, descriptor, fcntl_set_descriptor_flags, set_flags) < 0) {
        return -read_errno(imports);
    }
    const option_result = __socket_set_option(
        imports,
        descriptor,
        option_level_socket,
        option_no_signal_pipe,
        1,
    );
    assert(option_result <= 0);
    return option_result;
}

//
// Returns the family of the socket `handle` names, 0, 4 or 6, read from its local
// endpoint, or the negative errno that stopped the read. The type of service functions
// need it to choose between IP_TOS and IPV6_TCLASS.
//
pub fn __socket_family(imports: [*]const u64, handle: i64) i32 {
    var endpoint: platform.SocketEndpoint = undefined;
    const result = socket_local_endpoint(imports, handle, &endpoint);
    if (result != 0) {
        return result;
    }
    assert(endpoint.family <= 6);
    return @intCast(endpoint.family);
}

//
// Opens a nonblocking stream socket of `family` with socket and fcntl, as
// platform.socket_open describes. A socket that cannot be made nonblocking is closed
// and the error is returned, so no blocking socket reaches the caller.
//
pub fn socket_open(imports: [*]const u64, family: u32) i64 {
    var kernel_family: i32 = 0;
    if (family == 4) {
        kernel_family = address_family_ipv4;
    } else {
        if (family == 6) {
            kernel_family = address_family_ipv6;
        } else {
            if (family == 0) {
                kernel_family = address_family_unix;
            } else {
                return -error_family_not_supported;
            }
        }
    }
    const function = imported(SocketFunction, imports, macos_index.socket);
    const descriptor = function(kernel_family, socket_type_stream, 0);
    if (descriptor < 0) {
        return -read_errno(imports);
    }
    const setup_result = __socket_make_nonblocking(imports, descriptor);
    if (setup_result != 0) {
        const close_function = imported(DescriptorFunction, imports, macos_index.close);
        _ = close_function(descriptor);
        return setup_result;
    }
    assert(descriptor >= 0);
    return descriptor;
}

//
// Binds `handle` to `endpoint` with bind, setting the reuse and IPv6-only options
// first, as platform.socket_bind describes.
//
pub fn socket_bind(
    imports: [*]const u64,
    handle: i64,
    endpoint: *const platform.SocketEndpoint,
    reuse_address: bool,
    ipv6_only: bool,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var buffer: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    const address_error = __socket_address(endpoint, &buffer, &length);
    if (address_error != 0) {
        return -address_error;
    }
    if (reuse_address) {
        const option_result = __socket_set_option(
            imports,
            descriptor,
            option_level_socket,
            option_reuse_address,
            1,
        );
        if (option_result != 0) {
            return option_result;
        }
    }
    if (ipv6_only and endpoint.family == 6) {
        const option_result = __socket_set_option(
            imports,
            descriptor,
            option_level_ipv6,
            option_ipv6_only,
            1,
        );
        if (option_result != 0) {
            return option_result;
        }
    }
    const function = imported(AddressFunction, imports, macos_index.bind);
    return __socket_result(imports, function(descriptor, &buffer, length));
}

//
// Listens on `handle` with listen, as platform.socket_listen describes.
//
pub fn socket_listen(imports: [*]const u64, handle: i64, backlog: u32) i32 {
    assert(backlog < (1 << 31));
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    const function = imported(DescriptorNumberFunction, imports, macos_index.listen);
    return __socket_result(imports, function(descriptor, @intCast(backlog)));
}

//
// Accepts one connection on `handle` with accept and makes the new socket nonblocking
// and close-on-exec, as platform.socket_accept describes, making the call again when a
// signal interrupted it. A peer address this interface cannot report, or a socket that
// cannot be made nonblocking, closes the new socket and is the error returned.
//
pub fn socket_accept(imports: [*]const u64, handle: i64, out: *platform.SocketEndpoint) i64 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    out.* = std.mem.zeroes(platform.SocketEndpoint);
    const function = imported(AcceptFunction, imports, macos_index.accept);
    var buffer: [socket_address_length]u8 = std.mem.zeroes([socket_address_length]u8);
    var accepted: i32 = -1;
    var length: u32 = socket_address_length;
    var attempts: u32 = 0;
    while (attempts < 1000) {
        length = socket_address_length;
        accepted = function(descriptor, &buffer, &length);
        if (accepted >= 0) {
            break;
        }
        if (read_errno(imports) != error_interrupted) {
            return -read_errno(imports);
        }
        attempts += 1;
    }
    if (accepted < 0) {
        return -error_interrupted;
    }
    const close_function = imported(DescriptorFunction, imports, macos_index.close);
    if (length > socket_address_length) {
        _ = close_function(accepted);
        return -error_name_too_long;
    }
    const endpoint_error = __socket_endpoint_from(&buffer, length, out);
    if (endpoint_error != 0) {
        _ = close_function(accepted);
        out.* = std.mem.zeroes(platform.SocketEndpoint);
        return -endpoint_error;
    }
    const setup_result = __socket_make_nonblocking(imports, accepted);
    if (setup_result != 0) {
        _ = close_function(accepted);
        out.* = std.mem.zeroes(platform.SocketEndpoint);
        return setup_result;
    }
    assert(accepted >= 0);
    return accepted;
}

//
// Starts connecting `handle` to `endpoint` with connect, as platform.socket_connect
// describes. The call is made once and not again after a signal, because a connection a
// signal interrupted is still being made and a second connect would report EALREADY
// instead of the EINPROGRESS the caller waits on.
//
pub fn socket_connect(
    imports: [*]const u64,
    handle: i64,
    endpoint: *const platform.SocketEndpoint,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var buffer: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    const address_error = __socket_address(endpoint, &buffer, &length);
    if (address_error != 0) {
        return -address_error;
    }
    const function = imported(AddressFunction, imports, macos_index.connect);
    return __socket_result(imports, function(descriptor, &buffer, length));
}

//
// Returns the SO_ERROR value of `handle`, negated when it names a failure, as
// platform.socket_connect_error describes.
//
pub fn socket_connect_error(imports: [*]const u64, handle: i64) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var value: i32 = 0;
    const result = __socket_get_option(
        imports,
        descriptor,
        option_level_socket,
        option_error,
        &value,
    );
    if (result != 0) {
        return result;
    }
    assert(value >= 0);
    return -value;
}

//
// Moves bytes on `handle` with recv or send, chosen by `writing`, for socket_read and
// socket_write, making the call again when a signal interrupted it, as the file
// functions make theirs again. The socket is nonblocking, so the retry returns EAGAIN
// at once when no data has arrived or no room has freed.
//
pub fn __socket_transfer(
    imports: [*]const u64,
    handle: i64,
    buffer: []u8,
    writing: bool,
) i64 {
    assert(buffer.len > 0);
    assert(buffer.len < (1 << 32));
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var wanted: u64 = buffer.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    var index: u32 = macos_index.recv;
    if (writing) {
        index = macos_index.send;
    }
    const function = imported(TransferFunction, imports, index);
    var attempts: u32 = 0;
    while (attempts < 1000) {
        const result = function(descriptor, buffer.ptr, wanted, 0);
        if (result >= 0) {
            assert(@as(u64, @intCast(result)) <= wanted);
            return result;
        }
        if (read_errno(imports) != error_interrupted) {
            return -read_errno(imports);
        }
        attempts += 1;
    }
    assert(attempts == 1000);
    return -error_interrupted;
}

//
// Reads from `handle` with recv, as platform.socket_read describes.
//
pub fn socket_read(imports: [*]const u64, handle: i64, buffer: []u8) i64 {
    return __socket_transfer(imports, handle, buffer, false);
}

//
// Writes to `handle` with send, as platform.socket_write describes. SO_NOSIGPIPE was set
// when the socket was opened or accepted, so a closed socket reports EPIPE instead of
// raising SIGPIPE.
//
pub fn socket_write(imports: [*]const u64, handle: i64, bytes: []const u8) i64 {
    const writable: []u8 = @constCast(bytes);
    return __socket_transfer(imports, handle, writable, true);
}

//
// Shuts down the sides of `handle` the flags name, with shutdown, as
// platform.socket_shutdown describes.
//
pub fn socket_shutdown(
    imports: [*]const u64,
    handle: i64,
    read_side: bool,
    write_side: bool,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var how: i32 = shutdown_both;
    if (read_side and !write_side) {
        how = shutdown_read;
    } else {
        if (write_side and !read_side) {
            how = shutdown_write;
        } else {
            if (!read_side and !write_side) {
                return -error_invalid_argument;
            }
        }
    }
    const function = imported(DescriptorNumberFunction, imports, macos_index.shutdown);
    return __socket_result(imports, function(descriptor, how));
}

//
// Closes `handle` with close, once, as platform.socket_close describes, giving back any
// directory reading state the descriptor held, as file_close does. A directory whose
// reading started is closed with closedir there; a socket never has reading state, so
// the state is cleared and close is called.
//
pub fn socket_close(imports: [*]const u64, handle: i64) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    __directory_slot_clear(handle);
    const function = imported(DescriptorFunction, imports, macos_index.close);
    return __socket_result(imports, function(descriptor));
}

//
// Fills `out` with the local or remote endpoint of `handle`, with getsockname or
// getpeername chosen by `remote`, for socket_local_endpoint and socket_remote_endpoint.
//
pub fn __socket_endpoint_of(
    imports: [*]const u64,
    handle: i64,
    remote: bool,
    out: *platform.SocketEndpoint,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    out.* = std.mem.zeroes(platform.SocketEndpoint);
    var buffer: [socket_address_length]u8 = std.mem.zeroes([socket_address_length]u8);
    var length: u32 = socket_address_length;
    var index: u32 = macos_index.getsockname;
    if (remote) {
        index = macos_index.getpeername;
    }
    const function = imported(AcceptFunction, imports, index);
    const result = function(descriptor, &buffer, &length);
    if (result != 0) {
        return __socket_result(imports, result);
    }
    if (length > socket_address_length) {
        return -error_name_too_long;
    }
    const endpoint_error = __socket_endpoint_from(&buffer, length, out);
    if (endpoint_error != 0) {
        out.* = std.mem.zeroes(platform.SocketEndpoint);
        return -endpoint_error;
    }
    return 0;
}

//
// Fills `out` with the local endpoint of `handle`, as platform.socket_local_endpoint
// describes.
//
pub fn socket_local_endpoint(
    imports: [*]const u64,
    handle: i64,
    out: *platform.SocketEndpoint,
) i32 {
    return __socket_endpoint_of(imports, handle, false, out);
}

//
// Fills `out` with the remote endpoint of `handle`, as platform.socket_remote_endpoint
// describes.
//
pub fn socket_remote_endpoint(
    imports: [*]const u64,
    handle: i64,
    out: *platform.SocketEndpoint,
) i32 {
    return __socket_endpoint_of(imports, handle, true, out);
}

//
// Sets TCP_NODELAY on `handle`, as platform.socket_set_no_delay describes.
//
pub fn socket_set_no_delay(imports: [*]const u64, handle: i64, enabled: bool) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var value: i32 = 0;
    if (enabled) {
        value = 1;
    }
    return __socket_set_option(imports, descriptor, option_level_tcp, option_tcp_no_delay, value);
}

//
// Sets SO_KEEPALIVE on `handle` and, when `delay_seconds` is above zero, TCP_KEEPALIVE
// to it, as platform.socket_set_keep_alive describes. A delay past the largest value the
// option holds is cut to that value.
//
pub fn socket_set_keep_alive(
    imports: [*]const u64,
    handle: i64,
    enabled: bool,
    delay_seconds: u32,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var value: i32 = 0;
    if (enabled) {
        value = 1;
    }
    const result = __socket_set_option(
        imports,
        descriptor,
        option_level_socket,
        option_keep_alive,
        value,
    );
    if (result != 0) {
        return result;
    }
    if (delay_seconds == 0) {
        return 0;
    }
    var delay: u32 = delay_seconds;
    if (delay > std.math.maxInt(i32)) {
        delay = std.math.maxInt(i32);
    }
    assert(delay > 0);
    return __socket_set_option(
        imports,
        descriptor,
        option_level_tcp,
        option_tcp_keep_alive,
        @intCast(delay),
    );
}

//
// Sets the type of service byte of `handle`, as platform.socket_set_type_of_service
// describes, choosing IP_TOS or IPV6_TCLASS by the socket's family.
//
pub fn socket_set_type_of_service(imports: [*]const u64, handle: i64, value: u32) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    if (value > 255) {
        return -error_invalid_argument;
    }
    const family = __socket_family(imports, handle);
    if (family < 0) {
        return family;
    }
    if (family == 0) {
        return -error_operation_not_supported;
    }
    var level: i32 = option_level_ip;
    var option: i32 = option_ip_type_of_service;
    if (family == 6) {
        level = option_level_ipv6;
        option = option_ipv6_traffic_class;
    }
    return __socket_set_option(imports, descriptor, level, option, @intCast(value));
}

//
// Returns the type of service byte of `handle`, as platform.socket_type_of_service
// describes. An unset traffic class reads as a negative value and is reported as zero
// here.
//
pub fn socket_type_of_service(imports: [*]const u64, handle: i64) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    const family = __socket_family(imports, handle);
    if (family < 0) {
        return family;
    }
    if (family == 0) {
        return -error_operation_not_supported;
    }
    var level: i32 = option_level_ip;
    var option: i32 = option_ip_type_of_service;
    if (family == 6) {
        level = option_level_ipv6;
        option = option_ipv6_traffic_class;
    }
    var value: i32 = 0;
    const result = __socket_get_option(imports, descriptor, level, option, &value);
    if (result != 0) {
        return result;
    }
    if (value < 0) {
        return 0;
    }
    assert(value <= 255);
    return value;
}

//
// Waits on the sockets in `polls` with poll, as platform.socket_poll describes. The
// pollfd array is on the stack for up to 256 sockets and in mapped memory past that, so
// a wait on many sockets allocates no memory from a heap the runtime does not have here.
// A handle outside the descriptor range is left out of the array with a descriptor of
// -1, which poll ignores, and gets the error bit when the wait finishes.
//
pub fn socket_poll(
    imports: [*]const u64,
    polls: []platform.SocketPoll,
    timeout_milliseconds: i32,
) i32 {
    assert(polls.len < (1 << 32));
    if (timeout_milliseconds < -1) {
        return -error_invalid_argument;
    }
    for (polls) |*entry| {
        entry.ready = 0;
        if (entry.wanted & ~platform.socket_poll_bits_all != 0) {
            return -error_invalid_argument;
        }
    }
    var stack_records: [256]PollDescriptor = undefined;
    var records: []PollDescriptor = stack_records[0..0];
    var mapped: ?[*]u8 = null;
    var mapped_length: u64 = 0;
    if (polls.len <= stack_records.len) {
        records = stack_records[0..polls.len];
    } else {
        mapped_length = std.mem.alignForward(u64, polls.len * @sizeOf(PollDescriptor), 64 * 1024);
        mapped = map(imports, mapped_length) orelse return -error_no_memory;
        const pointer: [*]PollDescriptor = @ptrCast(@alignCast(mapped.?));
        records = pointer[0..polls.len];
    }
    defer {
        if (mapped) |memory| {
            unmap(imports, memory, mapped_length);
        }
    }
    for (polls, 0..) |entry, index| {
        var descriptor: i32 = -1;
        if (__file_descriptor(entry.handle)) |valid| {
            descriptor = valid;
        }
        records[index] = .{
            .descriptor = descriptor,
            .events = platform.__socket_poll_events(entry.wanted),
            .returned_events = 0,
        };
    }
    const function = imported(PollFunction, imports, macos_index.poll);
    var records_pointer: [*]PollDescriptor = stack_records[0..].ptr;
    if (records.len > 0) {
        records_pointer = records.ptr;
    }
    const wait_result = function(records_pointer, @intCast(records.len), timeout_milliseconds);
    if (wait_result < 0) {
        return -read_errno(imports);
    }
    assert(wait_result <= records.len);
    for (polls, 0..) |*entry, index| {
        if (records[index].descriptor < 0) {
            entry.ready = platform.socket_poll_error;
        } else {
            entry.ready = platform.__socket_poll_ready(records[index].returned_events);
        }
    }
    return 0;
}

//
// Translates an EAI error code of macOS getaddrinfo into the negative EAI code
// platform.socket_resolve returns on every operating system: EAI_ADDRFAMILY and
// EAI_NODATA are the no-address error, EAI_AGAIN the temporary failure, EAI_FAIL,
// EAI_BADFLAGS, EAI_BADHINTS and EAI_PROTOCOL the failure retrying will not fix,
// EAI_FAMILY the family error, EAI_MEMORY and EAI_OVERFLOW the out-of-memory error,
// EAI_NONAME the name-not-known error, EAI_SERVICE the service error, EAI_SOCKTYPE the
// socket type error and EAI_SYSTEM the system error. A code outside those is the failure
// retrying will not fix.
//
pub fn __socket_resolve_error(code: i32) i32 {
    assert(code != 0);
    switch (code) {
        1, 7 => {
            return -5;
        },
        2 => {
            return -3;
        },
        5 => {
            return -6;
        },
        6, 14 => {
            return -10;
        },
        8 => {
            return -2;
        },
        9 => {
            return -8;
        },
        10 => {
            return -7;
        },
        11 => {
            return -11;
        },
        else => {
            return -4;
        },
    }
}

//
// Looks `host` up with getaddrinfo, as platform.socket_resolve describes. A numeric host
// is answered here, with if_nametoindex turning a zone name into a scope id, so the
// numeric forms and errors match the other operating systems; a name goes to
// getaddrinfo with hints asking for a TCP stream socket of the family the hint names,
// and the list it returns is read into `out` in its order, each endpoint given
// `service_port`, and freed with freeaddrinfo. At most 1024 entries are read, which
// bounds the work a list can cause; `out` fills long before that.
//
pub fn socket_resolve(
    imports: [*]const u64,
    host: []const u8,
    service_port: u32,
    family_hint: u32,
    out: []platform.SocketEndpoint,
    out_count: *u32,
) i32 {
    out_count.* = 0;
    const argument_error = platform.__socket_resolve_arguments(
        host,
        service_port,
        family_hint,
        out.len,
    );
    if (argument_error != 0) {
        return argument_error;
    }
    if (std.mem.indexOfScalar(u8, host, 0) != null) {
        return -22;
    }
    if (platform.__socket_parse_numeric(host, service_port)) |numeric| {
        if (family_hint != 0 and numeric.endpoint.family != family_hint) {
            return -2;
        }
        var endpoint = numeric.endpoint;
        if (numeric.scope_name.len > 0) {
            var name_buffer: [256]u8 = undefined;
            const name_text = __c_string_in(numeric.scope_name, &name_buffer) orelse return -2;
            const function = imported(IfNametoindexFunction, imports, macos_index.if_nametoindex);
            endpoint.scope_id = function(name_text);
            if (endpoint.scope_id == 0) {
                return -2;
            }
        }
        out[0] = endpoint;
        out_count.* = 1;
        return 0;
    }
    var host_buffer: [1024]u8 = undefined;
    const host_text = __c_string_in(host, &host_buffer) orelse return -2;
    var hints = std.mem.zeroes(Addrinfo);
    if (family_hint == 4) {
        hints.family = address_family_ipv4;
    } else {
        if (family_hint == 6) {
            hints.family = address_family_ipv6;
        }
    }
    hints.socket_type = socket_type_stream;
    hints.protocol = option_level_tcp;
    var list: ?*Addrinfo = null;
    const function = imported(GetaddrinfoFunction, imports, macos_index.getaddrinfo);
    const result = function(host_text, null, &hints, &list);
    if (result != 0) {
        return __socket_resolve_error(result);
    }
    const entries = list orelse return -5;
    defer {
        const free_function = imported(FreeaddrinfoFunction, imports, macos_index.freeaddrinfo);
        free_function(entries);
    }
    var entry: ?*Addrinfo = entries;
    var read_count: u32 = 0;
    while (entry != null and read_count < 1024) {
        const current = entry.?;
        entry = current.next;
        read_count += 1;
        const address = current.address orelse continue;
        if (current.address_length > socket_address_length) {
            continue;
        }
        var endpoint: platform.SocketEndpoint = undefined;
        const endpoint_error = __socket_endpoint_from(
            address[0..current.address_length],
            current.address_length,
            &endpoint,
        );
        if (endpoint_error != 0) {
            continue;
        }
        if (endpoint.family != 4 and endpoint.family != 6) {
            continue;
        }
        if (family_hint != 0 and endpoint.family != family_hint) {
            continue;
        }
        endpoint.port = service_port;
        out_count.* = platform.__socket_endpoint_add(out, out_count.*, &endpoint);
    }
    if (out_count.* == 0) {
        return -5;
    }
    assert(out_count.* <= out.len);
    return 0;
}



//
// The datagram socket type, SOCK_DGRAM, and the not supported error, ENOTSUP, which
// libuv gives a reuse-port bind on macOS.
//
pub const socket_type_datagram: i32 = 2;
pub const error_not_supported_socket: i32 = 45;

//
// The datagram socket options datagram_bind and datagram_set_option set on macOS:
// SO_BROADCAST, SO_SNDBUF, SO_RCVBUF and SO_REUSEPORT at the socket level; IP_TTL,
// IP_MULTICAST_IF, IP_MULTICAST_TTL, IP_MULTICAST_LOOP, IP_ADD_MEMBERSHIP,
// IP_DROP_MEMBERSHIP, IP_ADD_SOURCE_MEMBERSHIP and IP_DROP_SOURCE_MEMBERSHIP at the IPv4
// level; and IPV6_UNICAST_HOPS, IPV6_MULTICAST_IF, IPV6_MULTICAST_HOPS,
// IPV6_MULTICAST_LOOP, IPV6_JOIN_GROUP, IPV6_LEAVE_GROUP, MCAST_JOIN_SOURCE_GROUP and
// MCAST_LEAVE_SOURCE_GROUP at the IPv6 level.
//
pub const option_broadcast: i32 = 0x20;
pub const option_send_buffer: i32 = 0x1001;
pub const option_receive_buffer: i32 = 0x1002;
pub const option_reuse_port: i32 = 0x200;
pub const option_ip_ttl: i32 = 4;
pub const option_ip_multicast_interface: i32 = 9;
pub const option_ip_multicast_ttl: i32 = 10;
pub const option_ip_multicast_loop: i32 = 11;
pub const option_ip_add_membership: i32 = 12;
pub const option_ip_drop_membership: i32 = 13;
pub const option_ip_add_source_membership: i32 = 70;
pub const option_ip_drop_source_membership: i32 = 71;
pub const option_ipv6_unicast_hops: i32 = 4;
pub const option_ipv6_multicast_interface: i32 = 9;
pub const option_ipv6_multicast_hops: i32 = 10;
pub const option_ipv6_multicast_loop: i32 = 11;
pub const option_ipv6_join_group: i32 = 12;
pub const option_ipv6_leave_group: i32 = 13;
pub const option_join_source_group: i32 = 82;
pub const option_leave_source_group: i32 = 83;

//
// The size of the group_source_req MCAST_JOIN_SOURCE_GROUP takes on macOS, which packs
// it to four bytes: the interface index, then the group and the source as two 128-byte
// socket addresses.
//
pub const group_source_request_length: u32 = 260;

//
// Sets the socket option `option` at `level` on `descriptor` to the bytes of `value`,
// for the options whose value is not one integer, and returns zero or the negative errno
// that stopped it.
//
pub fn __datagram_set_bytes(
    imports: [*]const u64,
    descriptor: i32,
    level: i32,
    option: i32,
    value: []const u8,
) i32 {
    assert(descriptor >= 0);
    assert(value.len > 0);
    const function = imported(SetsockoptFunction, imports, macos_index.setsockopt);
    const result = function(descriptor, level, option, value.ptr, @intCast(value.len));
    return __socket_result(imports, result);
}

//
// Opens a nonblocking datagram socket of `family` with socket and fcntl, as
// platform.datagram_open describes. A socket that cannot be made nonblocking is closed
// and the error is returned.
//
pub fn datagram_open(imports: [*]const u64, family: u32) i64 {
    var kernel_family: i32 = address_family_ipv4;
    if (family == 6) {
        kernel_family = address_family_ipv6;
    } else {
        if (family != 4) {
            return -error_family_not_supported;
        }
    }
    const function = imported(SocketFunction, imports, macos_index.socket);
    const descriptor = function(kernel_family, socket_type_datagram, 0);
    if (descriptor < 0) {
        return -read_errno(imports);
    }
    const setup_result = __socket_make_nonblocking(imports, descriptor);
    if (setup_result != 0) {
        const close_function = imported(DescriptorFunction, imports, macos_index.close);
        _ = close_function(descriptor);
        return setup_result;
    }
    assert(descriptor >= 0);
    return descriptor;
}

//
// Binds the datagram socket `handle` with the reuse and IPv6-only options the flags ask
// for, as platform.datagram_bind describes. The reuse-address flag sets SO_REUSEPORT,
// as libuv's uv__sock_reuseaddr does on macOS, and the reuse-port flag is ENOTSUP.
//
pub fn datagram_bind(
    imports: [*]const u64,
    handle: i64,
    endpoint: *const platform.SocketEndpoint,
    flags: u32,
) i32 {
    if (flags & ~platform.datagram_bind_flags_all != 0) {
        return -error_invalid_argument;
    }
    if (flags & platform.datagram_bind_ipv6_only != 0 and endpoint.family != 6) {
        return -error_invalid_argument;
    }
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var buffer: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    const address_error = __socket_address(endpoint, &buffer, &length);
    if (address_error != 0) {
        return -address_error;
    }
    if (flags & platform.datagram_bind_reuse_address != 0) {
        const result = __socket_set_option(
            imports,
            descriptor,
            option_level_socket,
            option_reuse_port,
            1,
        );
        if (result != 0) {
            return result;
        }
    }
    if (flags & platform.datagram_bind_reuse_port != 0) {
        return -error_not_supported_socket;
    }
    if (flags & platform.datagram_bind_ipv6_only != 0) {
        const result = __socket_set_option(imports, descriptor, option_level_ipv6, option_ipv6_only, 1);
        if (result != 0) {
            return result;
        }
    }
    const function = imported(AddressFunction, imports, macos_index.bind);
    const code = __socket_result(imports, function(descriptor, &buffer, length));
    if (code == -error_family_not_supported) {
        return -error_invalid_argument;
    }
    return code;
}

//
// Sends one datagram on `handle` with sendto, or with send to the connected address
// when `endpoint` is null, making the call again when a signal interrupted it, as
// platform.datagram_send describes.
//
pub fn datagram_send(
    imports: [*]const u64,
    handle: i64,
    bytes: []const u8,
    endpoint: ?*const platform.SocketEndpoint,
) i64 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var buffer: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    if (endpoint) |destination| {
        const address_error = __socket_address(destination, &buffer, &length);
        if (address_error != 0) {
            return -address_error;
        }
    }
    var attempts: u32 = 0;
    while (attempts < 1000) {
        var result: i64 = 0;
        if (endpoint != null) {
            const function = imported(SendtoFunction, imports, macos_index.sendto);
            result = function(descriptor, bytes.ptr, bytes.len, 0, &buffer, length);
        } else {
            const function = imported(TransferFunction, imports, macos_index.send);
            result = function(descriptor, @constCast(bytes.ptr), bytes.len, 0);
        }
        if (result >= 0) {
            assert(@as(u64, @intCast(result)) <= bytes.len);
            return result;
        }
        if (read_errno(imports) != error_interrupted) {
            return -read_errno(imports);
        }
        attempts += 1;
    }
    return -error_interrupted;
}

//
// Receives one datagram on `handle` with recvfrom, making the call again when a signal
// interrupted it, as platform.datagram_receive describes.
//
pub fn datagram_receive(
    imports: [*]const u64,
    handle: i64,
    buffer: []u8,
    out: *platform.SocketEndpoint,
) i64 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    const function = imported(RecvfromFunction, imports, macos_index.recvfrom);
    var address: [socket_address_length]u8 = std.mem.zeroes([socket_address_length]u8);
    var attempts: u32 = 0;
    while (attempts < 1000) {
        var length: u32 = socket_address_length;
        const result = function(descriptor, buffer.ptr, buffer.len, 0, &address, &length);
        if (result >= 0) {
            assert(@as(u64, @intCast(result)) <= buffer.len);
            const endpoint_error = __socket_endpoint_from(&address, @min(length, socket_address_length), out);
            if (endpoint_error != 0) {
                return -endpoint_error;
            }
            return result;
        }
        if (read_errno(imports) != error_interrupted) {
            return -read_errno(imports);
        }
        attempts += 1;
    }
    return -error_interrupted;
}

//
// Disconnects the datagram socket `handle` with a connect to an AF_UNSPEC address, as
// platform.datagram_disconnect describes, taking the address family and invalid argument
// errors as success, as libuv takes them on the BSDs.
//
pub fn datagram_disconnect(imports: [*]const u64, handle: i64) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var address = std.mem.zeroes([16]u8);
    address[0] = 16;
    const function = imported(AddressFunction, imports, macos_index.connect);
    const code = __socket_result(imports, function(descriptor, &address, 16));
    if (code == -error_family_not_supported or code == -error_invalid_argument) {
        return 0;
    }
    return code;
}

//
// Sets one integer option of the datagram socket `handle`, as
// platform.datagram_set_option describes.
//
pub fn datagram_set_option(
    imports: [*]const u64,
    handle: i64,
    ipv6: bool,
    option: platform.DatagramOption,
    value: i32,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var level: i32 = option_level_ip;
    if (ipv6) {
        level = option_level_ipv6;
    }
    const name: i32 = switch (option) {
        .broadcast => option_broadcast,
        .ttl => if (ipv6) option_ipv6_unicast_hops else option_ip_ttl,
        .multicast_ttl => if (ipv6) option_ipv6_multicast_hops else option_ip_multicast_ttl,
        .multicast_loop => if (ipv6) option_ipv6_multicast_loop else option_ip_multicast_loop,
    };
    if (option == .broadcast) {
        level = option_level_socket;
    }
    return __socket_set_option(imports, descriptor, level, name, value);
}

//
// Reads or sets a buffer size of the datagram socket `handle`, as
// platform.datagram_buffer_size describes.
//
pub fn datagram_buffer_size(imports: [*]const u64, handle: i64, receive: bool, value: *i32) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var name = option_send_buffer;
    if (receive) {
        name = option_receive_buffer;
    }
    if (value.* == 0) {
        return __socket_get_option(imports, descriptor, option_level_socket, name, value);
    }
    return __socket_set_option(imports, descriptor, option_level_socket, name, value.*);
}

//
// Joins or leaves a multicast group on `handle`, as platform.datagram_membership
// describes, with an ip_mreq or an ipv6_mreq laid out as on Linux.
//
pub fn datagram_membership(
    imports: [*]const u64,
    handle: i64,
    group: *const platform.SocketEndpoint,
    interface: ?*const platform.SocketEndpoint,
    join: bool,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var request = std.mem.zeroes([20]u8);
    if (group.family == 4) {
        @memcpy(request[0..4], group.bytes[0..4]);
        if (interface) |chosen| {
            @memcpy(request[4..8], chosen.bytes[0..4]);
        }
        var name = option_ip_drop_membership;
        if (join) {
            name = option_ip_add_membership;
        }
        return __datagram_set_bytes(imports, descriptor, option_level_ip, name, request[0..8]);
    }
    @memcpy(request[0..16], &group.bytes);
    if (interface) |chosen| {
        std.mem.writeInt(u32, request[16..20], chosen.scope_id, .little);
    }
    var name = option_ipv6_leave_group;
    if (join) {
        name = option_ipv6_join_group;
    }
    return __datagram_set_bytes(imports, descriptor, option_level_ipv6, name, request[0..20]);
}

//
// Joins or leaves a source-specific multicast group on `handle`, as
// platform.datagram_source_membership describes. macOS lays an ip_mreq_source out as the
// group, the source and the interface, four bytes each, and a group_source_req as the
// interface index, the group's socket address at byte 4 and the source's at byte 132.
//
pub fn datagram_source_membership(
    imports: [*]const u64,
    handle: i64,
    group: *const platform.SocketEndpoint,
    source: *const platform.SocketEndpoint,
    interface: ?*const platform.SocketEndpoint,
    join: bool,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    if (group.family == 4) {
        var request = std.mem.zeroes([12]u8);
        @memcpy(request[0..4], group.bytes[0..4]);
        @memcpy(request[4..8], source.bytes[0..4]);
        if (interface) |chosen| {
            @memcpy(request[8..12], chosen.bytes[0..4]);
        }
        var name = option_ip_drop_source_membership;
        if (join) {
            name = option_ip_add_source_membership;
        }
        return __datagram_set_bytes(imports, descriptor, option_level_ip, name, &request);
    }
    var request = std.mem.zeroes([group_source_request_length]u8);
    if (interface) |chosen| {
        std.mem.writeInt(u32, request[0..4], chosen.scope_id, .little);
    }
    var length: u32 = 0;
    const group_error = __socket_address(group, request[4 .. 4 + socket_address_length], &length);
    if (group_error != 0) {
        return -group_error;
    }
    const source_error = __socket_address(source, request[132 .. 132 + socket_address_length], &length);
    if (source_error != 0) {
        return -source_error;
    }
    var name = option_leave_source_group;
    if (join) {
        name = option_join_source_group;
    }
    return __datagram_set_bytes(imports, descriptor, option_level_ipv6, name, &request);
}

//
// Sets the interface multicast datagrams of `handle` leave from, as
// platform.datagram_set_multicast_interface describes.
//
pub fn datagram_set_multicast_interface(
    imports: [*]const u64,
    handle: i64,
    interface: *const platform.SocketEndpoint,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    if (interface.family == 4) {
        return __datagram_set_bytes(
            imports,
            descriptor,
            option_level_ip,
            option_ip_multicast_interface,
            interface.bytes[0..4],
        );
    }
    var scope: [4]u8 = undefined;
    std.mem.writeInt(u32, &scope, interface.scope_id, .little);
    return __datagram_set_bytes(
        imports,
        descriptor,
        option_level_ipv6,
        option_ipv6_multicast_interface,
        &scope,
    );
}


//
// Returns the interface index of the interface named `name` with if_nametoindex, or
// zero when no interface has that name or the name is too long to pass, as
// platform.interface_index describes.
//
pub fn interface_index(imports: [*]const u64, name: []const u8) u32 {
    var name_buffer: [256]u8 = undefined;
    const name_text = __c_string_in(name, &name_buffer) orelse return 0;
    const function = imported(IfNametoindexFunction, imports, macos_index.if_nametoindex);
    return function(name_text);
}


//
// The signature of select.
//
pub const SelectFunction = *const fn (i32, *DescriptorSet, ?*anyopaque, ?*anyopaque, ?*const TimeValue) callconv(.c) i32;

//
// The set of descriptors select takes: a bit for each descriptor below FD_SETSIZE, 1024.
//
pub const DescriptorSet = [32]u32;

//
// A struct timeval, which gives select its longest wait.
//
pub const TimeValue = extern struct {
    seconds: i64,
    microseconds: i32,
};

//
// Waits with select until one of the descriptors of `reads` has something to read, or its end,
// as platform.wait_for_reads describes, and sets its place in `ready`. libuv uses select for a
// terminal too, since neither kqueue nor poll takes every device. A descriptor select can't
// take counts as ready, so its read gives the error.
//
pub fn wait_for_descriptors(imports: [*]const u64, reads: []const *platform.WaitingRead, ready: []bool, timeout_milliseconds: i32) void {
    assert(reads.len == ready.len);
    var set: DescriptorSet = @splat(0);
    var highest: i32 = -1;
    for (reads, ready) |read, *is_ready| {
        if (read.fd >= 1024) {
            is_ready.* = true;
            continue;
        }
        const fd: u32 = @intCast(read.fd);
        set[fd / 32] |= @as(u32, 1) << @intCast(fd % 32);
        highest = @max(highest, @as(i32, @intCast(fd)));
    }
    if (highest < 0) {
        return;
    }
    const some_ready = std.mem.indexOfScalar(bool, ready, true) != null;
    const wait: i32 = if (some_ready) 0 else timeout_milliseconds;
    const limit: TimeValue = .{ .seconds = @divTrunc(@max(wait, 0), 1000), .microseconds = @rem(@max(wait, 0), 1000) * 1000 };
    const function = imported(SelectFunction, imports, macos_index.select);
    const found = function(highest + 1, &set, null, null, if (wait < 0) null else &limit);
    const interrupted = 4;
    if (found < 0) {
        // A bad descriptor: each read finds its own error. An interrupted wait found nothing.
        if (read_errno(imports) != interrupted) {
            @memset(ready, true);
        }
        return;
    }
    for (reads, ready) |read, *is_ready| {
        if (read.fd < 1024) {
            const fd: u32 = @intCast(read.fd);
            is_ready.* = set[fd / 32] & (@as(u32, 1) << @intCast(fd % 32)) != 0;
        }
    }
}

test {
    _ = @import("platform-macos.test.zig");
    _ = @import("platform-macos-system.test.zig");
    _ = @import("platform-macos-files.test.zig");
    _ = @import("platform-macos-network.test.zig");
    _ = @import("platform-macos-datagram.test.zig");
}
