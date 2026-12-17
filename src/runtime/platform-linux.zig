//
// Makes the Linux system calls the runtime needs, by inline assembly, on x86_64 (`syscall`) and
// aarch64 (`svc #0`). The executable links no C library, so these calls are the runtime's only
// way to the kernel on Linux.
//

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform.zig");

const assert = std.debug.assert;

//
// The system call numbers of each processor, from the kernel's tables (arch/x86/entry/syscalls
// and include/uapi/asm-generic/unistd.h).
//
pub const SystemCallNumbers = struct {
    write: u64,
    mmap: u64,
    munmap: u64,
    mprotect: u64,
    exit_group: u64,
    clock_gettime: u64,
    nanosleep: u64,
    getrandom: u64,
    getcwd: u64,
    getpid: u64,
    read: u64,
    close: u64,
    openat: u64,
    ioctl: u64,
    socket: u64,
    uname: u64,
    sysinfo: u64,
    getuid: u64,
    getgid: u64,
    getpriority: u64,
    setpriority: u64,
    sched_getaffinity: u64,
    readlinkat: u64,
    getppid: u64,
    geteuid: u64,
    getegid: u64,
    setuid: u64,
    setgid: u64,
    setresuid: u64,
    setresgid: u64,
    chdir: u64,
    umask: u64,
    kill: u64,
    getrusage: u64,
    rt_sigaction: u64,
    rt_sigreturn: u64,
    pread64: u64,
    pwrite64: u64,
    statx: u64,
    faccessat: u64,
    mkdirat: u64,
    unlinkat: u64,
    renameat: u64,
    linkat: u64,
    symlinkat: u64,
    fchmodat: u64,
    fchmod: u64,
    fchownat: u64,
    fchown: u64,
    truncate: u64,
    ftruncate: u64,
    utimensat: u64,
    fsync: u64,
    fdatasync: u64,
    getdents64: u64,
    statfs: u64,
};

//
// The x86_64 numbers.
//
pub const x86_64_numbers: SystemCallNumbers = .{
    .write = 1,
    .mmap = 9,
    .munmap = 11,
    .mprotect = 10,
    .exit_group = 231,
    .clock_gettime = 228,
    .nanosleep = 35,
    .getrandom = 318,
    .getcwd = 79,
    .getpid = 39,
    .read = 0,
    .close = 3,
    .openat = 257,
    .ioctl = 16,
    .socket = 41,
    .uname = 63,
    .sysinfo = 99,
    .getuid = 102,
    .getgid = 104,
    .getpriority = 140,
    .setpriority = 141,
    .sched_getaffinity = 204,
    .readlinkat = 267,
    .getppid = 110,
    .geteuid = 107,
    .getegid = 108,
    .setuid = 105,
    .setgid = 106,
    .setresuid = 117,
    .setresgid = 119,
    .chdir = 80,
    .umask = 95,
    .kill = 62,
    .getrusage = 98,
    .rt_sigaction = 13,
    .rt_sigreturn = 15,
    .pread64 = 17,
    .pwrite64 = 18,
    .statx = 332,
    .faccessat = 269,
    .mkdirat = 258,
    .unlinkat = 263,
    .renameat = 264,
    .linkat = 265,
    .symlinkat = 266,
    .fchmodat = 268,
    .fchmod = 91,
    .fchownat = 260,
    .fchown = 93,
    .truncate = 76,
    .ftruncate = 77,
    .utimensat = 280,
    .fsync = 74,
    .fdatasync = 75,
    .getdents64 = 217,
    .statfs = 137,
};

//
// The aarch64 numbers, the kernel's generic table.
//
pub const aarch64_numbers: SystemCallNumbers = .{
    .write = 64,
    .mmap = 222,
    .munmap = 215,
    .mprotect = 226,
    .exit_group = 94,
    .clock_gettime = 113,
    .nanosleep = 101,
    .getrandom = 278,
    .getcwd = 17,
    .getpid = 172,
    .read = 63,
    .close = 57,
    .openat = 56,
    .ioctl = 29,
    .socket = 198,
    .uname = 160,
    .sysinfo = 179,
    .getuid = 174,
    .getgid = 176,
    .getpriority = 141,
    .setpriority = 140,
    .sched_getaffinity = 123,
    .readlinkat = 78,
    .getppid = 173,
    .geteuid = 175,
    .getegid = 177,
    .setuid = 146,
    .setgid = 144,
    .setresuid = 147,
    .setresgid = 149,
    .chdir = 49,
    .umask = 166,
    .kill = 129,
    .getrusage = 165,
    .rt_sigaction = 134,
    .rt_sigreturn = 139,
    .pread64 = 67,
    .pwrite64 = 68,
    .statx = 291,
    .faccessat = 48,
    .mkdirat = 34,
    .unlinkat = 35,
    .renameat = 38,
    .linkat = 37,
    .symlinkat = 36,
    .fchmodat = 53,
    .fchmod = 52,
    .fchownat = 54,
    .fchown = 55,
    .truncate = 45,
    .ftruncate = 46,
    .utimensat = 88,
    .fsync = 82,
    .fdatasync = 83,
    .getdents64 = 61,
    .statfs = 43,
};

//
// The numbers for the processor this code is compiled for.
//
pub const numbers: SystemCallNumbers = switch (builtin.cpu.arch) {
    .x86_64 => x86_64_numbers,
    .aarch64 => aarch64_numbers,
    else => @compileError("The runtime runs on x86_64 and aarch64."),
};

//
// The clock ids of clock_gettime.
//
pub const clock_realtime: u64 = 0;
pub const clock_monotonic: u64 = 1;

//
// The mmap protection and flag bits: PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS.
//
pub const protection_read_write: u64 = 3;
pub const map_private_anonymous: u64 = 0x22;

//
// The two words of a struct timespec.
//
pub const Timespec = extern struct {
    seconds: i64,
    nanoseconds: i64,
};

//
// Makes a system call with up to six arguments and returns the kernel's result: a value, or a
// negative error number between -4095 and -1.
//
pub fn system_call(
    number: u64,
    first: u64,
    second: u64,
    third: u64,
    fourth: u64,
    fifth: u64,
    sixth: u64,
) u64 {
    switch (builtin.cpu.arch) {
        .x86_64 => {
            return asm volatile ("syscall"
                : [ret] "={rax}" (-> u64),
                : [number] "{rax}" (number),
                  [first] "{rdi}" (first),
                  [second] "{rsi}" (second),
                  [third] "{rdx}" (third),
                  [fourth] "{r10}" (fourth),
                  [fifth] "{r8}" (fifth),
                  [sixth] "{r9}" (sixth),
                : .{
                  .rcx = true,
                  .r11 = true,
                  .memory = true,
                });
        },
        .aarch64 => {
            return asm volatile ("svc #0"
                : [ret] "={x0}" (-> u64),
                : [number] "{x8}" (number),
                  [first] "{x0}" (first),
                  [second] "{x1}" (second),
                  [third] "{x2}" (third),
                  [fourth] "{x3}" (fourth),
                  [fifth] "{x4}" (fifth),
                  [sixth] "{x5}" (sixth),
                : .{
                  .memory = true,
                });
        },
        else => {
            @compileError("The runtime runs on x86_64 and aarch64.");
        },
    }
}

//
// Returns whether a system call result is an error number.
//
pub fn is_error(result: u64) bool {
    return result > std.math.maxInt(u64) - 4095;
}

//
// Writes `bytes` to a file descriptor with one call. Returns whether every byte was written.
//
pub fn write(descriptor: u32, bytes: []const u8) bool {
    assert(descriptor < (1 << 31));
    const result = system_call(numbers.write, descriptor, @intFromPtr(bytes.ptr), bytes.len, 0, 0, 0);
    if (is_error(result)) {
        return false;
    }
    return result == bytes.len;
}

//
// Maps `length` bytes of zeroed private memory. Returns null when the kernel refuses.
//
pub fn map(length: u64) ?[*]u8 {
    assert(length > 0);
    const result = system_call(
        numbers.mmap,
        0,
        length,
        protection_read_write,
        map_private_anonymous,
        std.math.maxInt(u64),
        0,
    );
    if (is_error(result)) {
        return null;
    }
    assert(result != 0);
    return @ptrFromInt(result);
}

//
// Unmaps `length` bytes at `memory`.
//
pub fn unmap(memory: [*]u8, length: u64) void {
    const result = system_call(numbers.munmap, @intFromPtr(memory), length, 0, 0, 0, 0);
    assert(!is_error(result));
}

//
// Makes `length` bytes at `memory` inaccessible. Returns whether the kernel did it.
//
pub fn protect_none(memory: [*]u8, length: u64) bool {
    const result = system_call(numbers.mprotect, @intFromPtr(memory), length, 0, 0, 0, 0);
    return !is_error(result);
}

//
// Ends every thread of the process with an exit code.
//
pub fn exit(code: u8) noreturn {
    _ = system_call(numbers.exit_group, code, 0, 0, 0, 0, 0);
    unreachable;
}

//
// Returns the nanoseconds of a clock.
//
pub fn clock_nanoseconds(clock: u64) u64 {
    var time: Timespec = .{
        .seconds = 0,
        .nanoseconds = 0,
    };
    const result = system_call(numbers.clock_gettime, clock, @intFromPtr(&time), 0, 0, 0, 0);
    assert(!is_error(result));
    assert(time.seconds >= 0);
    return @as(u64, @intCast(time.seconds)) * std.time.ns_per_s + @as(u64, @intCast(time.nanoseconds));
}

//
// Sleeps for `nanoseconds`.
//
pub fn sleep(nanoseconds: u64) void {
    const request: Timespec = .{
        .seconds = @intCast(nanoseconds / std.time.ns_per_s),
        .nanoseconds = @intCast(nanoseconds % std.time.ns_per_s),
    };
    _ = system_call(numbers.nanosleep, @intFromPtr(&request), 0, 0, 0, 0, 0);
}

//
// Fills `buffer` from the kernel's random source. Requests of 256 bytes or less are never cut
// short, so one call fills the buffer.
//
pub fn fill_random(buffer: []u8) void {
    assert(buffer.len <= 256);
    const result = system_call(numbers.getrandom, @intFromPtr(buffer.ptr), buffer.len, 0, 0, 0, 0);
    assert(result == buffer.len);
}

//
// Writes the current directory's absolute path into `buffer` with getcwd and returns it, without
// the zero byte the kernel ends it with, or returns null when it does not fit or the directory
// was removed.
//
pub fn current_directory(buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    const result = system_call(numbers.getcwd, @intFromPtr(buffer.ptr), buffer.len, 0, 0, 0, 0);
    if (is_error(result) or result == 0) {
        return null;
    }
    const length = std.mem.indexOfScalar(u8, buffer[0..result], 0) orelse result;
    if (length == 0 or buffer[0] != '/') {
        return null;
    }
    return buffer[0..length];
}

//
// Returns the process id with getpid, which cannot fail.
//
pub fn process_id() u32 {
    const result = system_call(numbers.getpid, 0, 0, 0, 0, 0, 0);
    assert(!is_error(result));
    return @intCast(result);
}

//
// The openat arguments for reading a file by its absolute path: AT_FDCWD, and O_RDONLY with
// O_CLOEXEC so a child process never inherits the descriptor.
//
pub const at_current_directory: u64 = @bitCast(@as(i64, -100));
pub const open_read_only_close_on_exec: u64 = 0x80000;

//
// The struct utsname the uname system call fills: six fields of 65 bytes each.
//
pub const Utsname = extern struct {
    system_name: [65]u8,
    node_name: [65]u8,
    release: [65]u8,
    version: [65]u8,
    machine: [65]u8,
    domain_name: [65]u8,
};

//
// The struct sysinfo the sysinfo system call fills, as the kernel lays it out.
//
pub const Sysinfo = extern struct {
    uptime: i64,
    loads: [3]u64,
    total_ram: u64,
    free_ram: u64,
    shared_ram: u64,
    buffer_ram: u64,
    total_swap: u64,
    free_swap: u64,
    process_count: u16,
    padding: u16,
    padding_two: u32,
    total_high: u64,
    free_high: u64,
    memory_unit: u32,
    padding_three: u32,
};

comptime {
    assert(@sizeOf(Utsname) == 390);
    assert(@sizeOf(Sysinfo) == 112);
}

//
// Returns the errno of a failed system call result, which the kernel gives as the negative
// of the errno.
//
pub fn error_number(result: u64) i32 {
    assert(is_error(result));
    const negative: i64 = @bitCast(result);
    assert(negative >= -4095);
    assert(negative < 0);
    return @intCast(-negative);
}

//
// Reads the whole file at `path` into `buffer` and returns the bytes read, or null when the
// file cannot be opened or read. A file longer than `buffer` is cut short at buffer.len, so
// callers give a buffer far longer than the file they read.
//
pub fn read_file(path: [*:0]const u8, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    const opened = system_call(
        numbers.openat,
        at_current_directory,
        @intFromPtr(path),
        open_read_only_close_on_exec,
        0,
        0,
        0,
    );
    if (is_error(opened)) {
        return null;
    }
    const descriptor: u32 = @intCast(opened);
    var length: u32 = 0;
    while (length < buffer.len) {
        const wanted = buffer.len - length;
        const result = system_call(
            numbers.read,
            descriptor,
            @intFromPtr(buffer.ptr + length),
            wanted,
            0,
            0,
            0,
        );
        if (is_error(result)) {
            _ = system_call(numbers.close, descriptor, 0, 0, 0, 0, 0);
            return null;
        }
        if (result == 0) {
            break;
        }
        assert(result <= wanted);
        length += @intCast(result);
    }
    _ = system_call(numbers.close, descriptor, 0, 0, 0, 0, 0);
    return buffer[0..length];
}

//
// Maps `length` bytes of scratch memory, a multiple of 64 KiB, for reading a file too long
// for the stack, such as /proc/cpuinfo on a machine with many processors. Returns null when
// the kernel refuses. The caller gives the memory back with unmap and the same length.
//
pub fn map_scratch(length: u64) ?[*]u8 {
    assert(length > 0);
    assert(length % (64 * 1024) == 0);
    return map(length);
}

//
// Returns the value of the environment variable `name` in the text of /proc/self/environ,
// where entries are "NAME=value" separated by zero bytes, or null when no entry matches. The
// first matching entry wins, as getenv returns the first.
//
pub fn find_environment_value(text: []const u8, name: []const u8) ?[]const u8 {
    assert(name.len > 0);
    var start: u32 = 0;
    while (start < text.len) {
        var end = start;
        while (end < text.len and text[end] != 0) {
            end += 1;
        }
        const entry = text[start..end];
        if (entry.len > name.len and entry[name.len] == '=') {
            if (std.mem.eql(u8, entry[0..name.len], name)) {
                return entry[name.len + 1 ..];
            }
        }
        start = end + 1;
    }
    return null;
}

//
// Writes the value of the environment variable `name` into `buffer` and returns it, or
// returns null when it is not set or does not fit, reading the overlay over
// /proc/self/environ, as environment_variable_from does with no starting table.
//
pub fn environment_variable(name: []const u8, buffer: []u8) ?[]u8 {
    return environment_variable_from(0, name, buffer);
}

//
// Writes one field of the uname result, chosen by `field` counting from zero in Utsname
// order, into `buffer` and returns it, or returns null when uname fails or the field does
// not fit.
//
pub fn uname_field(field: u32, buffer: []u8) ?[]u8 {
    assert(field < 6);
    assert(buffer.len > 0);
    var names: Utsname = std.mem.zeroes(Utsname);
    const result = system_call(numbers.uname, @intFromPtr(&names), 0, 0, 0, 0, 0);
    if (is_error(result)) {
        return null;
    }
    const fields = [_]*const [65]u8{
        &names.system_name,
        &names.node_name,
        &names.release,
        &names.version,
        &names.machine,
        &names.domain_name,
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
// Writes the host name, the uname node name, into `buffer` and returns it.
//
pub fn host_name(buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    return uname_field(1, buffer);
}

//
// Writes the kernel release, such as "6.8.0-31-generic", into `buffer` and returns it.
//
pub fn system_release(buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    return uname_field(2, buffer);
}

//
// Writes the kernel version, such as "#31-Ubuntu SMP PREEMPT_DYNAMIC", into `buffer` and
// returns it.
//
pub fn system_version(buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    return uname_field(3, buffer);
}

//
// Writes the machine name, such as "x86_64" or "aarch64", into `buffer` and returns it.
//
pub fn machine_name(buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    return uname_field(4, buffer);
}

//
// Fills `info` with sysinfo and returns whether the kernel did it.
//
pub fn read_sysinfo(info: *Sysinfo) bool {
    const result = system_call(numbers.sysinfo, @intFromPtr(info), 0, 0, 0, 0, 0);
    if (is_error(result)) {
        return false;
    }
    assert(info.memory_unit > 0);
    return true;
}

//
// Returns the value in kibibytes of the `key` line of /proc/meminfo text, such as
// "MemAvailable:", or null when the line is absent. The key includes its colon.
//
pub fn meminfo_value_kibibytes(text: []const u8, key: []const u8) ?u64 {
    assert(key.len > 0);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, key)) {
            return parse_unsigned(line[key.len..]);
        }
    }
    return null;
}

//
// Parses the unsigned decimal integer at the start of `text`, after any spaces, and returns
// it, or null when no digit follows the spaces. Parsing stops at the first character that is
// not a digit.
//
pub fn parse_unsigned(text: []const u8) ?u64 {
    var index: u32 = 0;
    while (index < text.len and (text[index] == ' ' or text[index] == '\t')) {
        index += 1;
    }
    if (index >= text.len or text[index] < '0' or text[index] > '9') {
        return null;
    }
    var value: u64 = 0;
    while (index < text.len and text[index] >= '0' and text[index] <= '9') {
        value = value * 10 + (text[index] - '0');
        index += 1;
    }
    return value;
}

//
// Returns the total memory in bytes from sysinfo, or from /proc/meminfo when sysinfo fails,
// or zero when both fail.
//
pub fn total_memory() u64 {
    var info: Sysinfo = std.mem.zeroes(Sysinfo);
    if (read_sysinfo(&info)) {
        assert(info.total_ram > 0);
        return info.total_ram * info.memory_unit;
    }
    var buffer: [8192]u8 = undefined;
    const text = read_file("/proc/meminfo", &buffer) orelse return 0;
    const kibibytes = meminfo_value_kibibytes(text, "MemTotal:") orelse return 0;
    return kibibytes * 1024;
}

//
// Returns the free memory in bytes: MemAvailable from /proc/meminfo, the memory available
// for new work without swapping, which is what node reports on Linux, then MemFree on a
// kernel too old for MemAvailable, then the free ram of sysinfo.
//
pub fn free_memory() u64 {
    var buffer: [8192]u8 = undefined;
    if (read_file("/proc/meminfo", &buffer)) |text| {
        if (meminfo_value_kibibytes(text, "MemAvailable:")) |kibibytes| {
            return kibibytes * 1024;
        }
        if (meminfo_value_kibibytes(text, "MemFree:")) |kibibytes| {
            return kibibytes * 1024;
        }
    }
    var info: Sysinfo = std.mem.zeroes(Sysinfo);
    if (read_sysinfo(&info)) {
        return info.free_ram * info.memory_unit;
    }
    return 0;
}

//
// Parses a decimal number such as "9074.03" at the start of `text`, after any spaces, and
// returns it, or null when no digit is there. Parsing stops at the first character that is
// not a digit or the one decimal point.
//
pub fn parse_decimal(text: []const u8) ?f64 {
    var index: u32 = 0;
    while (index < text.len and (text[index] == ' ' or text[index] == '\t')) {
        index += 1;
    }
    if (index >= text.len or text[index] < '0' or text[index] > '9') {
        return null;
    }
    var value: f64 = 0;
    while (index < text.len and text[index] >= '0' and text[index] <= '9') {
        value = value * 10 + @as(f64, @floatFromInt(text[index] - '0'));
        index += 1;
    }
    if (index < text.len and text[index] == '.') {
        index += 1;
        var divisor: f64 = 1;
        while (index < text.len and text[index] >= '0' and text[index] <= '9') {
            value = value * 10 + @as(f64, @floatFromInt(text[index] - '0'));
            divisor *= 10;
            index += 1;
        }
        value /= divisor;
    }
    assert(value >= 0);
    return value;
}

//
// Returns the seconds the system has been running, from the first number of /proc/uptime,
// or from sysinfo in whole seconds when the file cannot be read.
//
pub fn uptime_seconds() f64 {
    var buffer: [256]u8 = undefined;
    if (read_file("/proc/uptime", &buffer)) |text| {
        if (parse_decimal(text)) |seconds| {
            assert(seconds >= 0);
            return seconds;
        }
    }
    var info: Sysinfo = std.mem.zeroes(Sysinfo);
    if (read_sysinfo(&info) and info.uptime > 0) {
        return @floatFromInt(info.uptime);
    }
    return 0;
}

//
// Parses the three load averages at the start of /proc/loadavg text, such as
// "1.37 1.38 1.95 4/447 459738". A missing or unreadable average is zero.
//
pub fn parse_load_average(text: []const u8) [3]f64 {
    var averages: [3]f64 = .{ 0, 0, 0 };
    var rest = text;
    for (0..3) |index| {
        const value = parse_decimal(rest) orelse return averages;
        averages[index] = value;
        const space = std.mem.indexOfScalar(u8, rest, ' ') orelse return averages;
        rest = rest[space + 1 ..];
    }
    return averages;
}

//
// Returns the load averages of the last 1, 5 and 15 minutes from /proc/loadavg, or from
// sysinfo, whose loads are fixed point with 16 fraction bits, when the file cannot be read.
//
pub fn load_average() [3]f64 {
    var buffer: [256]u8 = undefined;
    if (read_file("/proc/loadavg", &buffer)) |text| {
        return parse_load_average(text);
    }
    var info: Sysinfo = std.mem.zeroes(Sysinfo);
    if (read_sysinfo(&info)) {
        var averages: [3]f64 = undefined;
        for (0..3) |index| {
            averages[index] = @as(f64, @floatFromInt(info.loads[index])) / 65536;
        }
        return averages;
    }
    return .{ 0, 0, 0 };
}

//
// Returns how many processors /proc/stat lists, counting its "cpu" lines that end in a
// number, or zero when the file cannot be read. The first line, "cpu" with no number, is the
// total of all processors and is not counted.
//
pub fn count_processors() u32 {
    const scratch_length: u64 = 256 * 1024;
    const scratch = map_scratch(scratch_length) orelse return 0;
    defer unmap(scratch, scratch_length);
    const text = read_file("/proc/stat", scratch[0..scratch_length]) orelse return 0;
    var count: u32 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (processor_index_of_stat_line(line) != null) {
            count += 1;
        }
    }
    return count;
}

//
// Returns the processor number of a /proc/stat line such as "cpu3 100 0 50 ...", or null
// when the line is not one processor's line.
//
pub fn processor_index_of_stat_line(line: []const u8) ?u32 {
    if (line.len < 5) {
        return null;
    }
    if (!std.mem.startsWith(u8, line, "cpu")) {
        return null;
    }
    if (line[3] < '0' or line[3] > '9') {
        return null;
    }
    const number = parse_unsigned(line[3..]) orelse return null;
    assert(number < (1 << 32));
    return @intCast(number);
}

//
// Returns how many processors the process may run on, from its sched_getaffinity mask, or
// how many processors /proc/stat lists when the mask cannot be read, or one when neither
// works.
//
pub fn available_parallelism() u32 {
    var mask: [128]u8 = std.mem.zeroes([128]u8);
    const result = system_call(
        numbers.sched_getaffinity,
        0,
        mask.len,
        @intFromPtr(&mask),
        0,
        0,
        0,
    );
    if (!is_error(result) and result > 0 and result <= mask.len) {
        var count: u32 = 0;
        for (mask[0..result]) |byte| {
            count += @popCount(byte);
        }
        if (count > 0) {
            assert(count <= mask.len * 8);
            return count;
        }
    }
    const processors = count_processors();
    if (processors > 0) {
        return processors;
    }
    return 1;
}

//
// Returns the clock ticks per second the kernel counts processor times in, AT_CLKTCK from
// /proc/self/auxv, or 100, the value of every processor jsn runs on, when the file cannot be
// read.
//
pub fn clock_ticks_per_second() u64 {
    var buffer: [4096]u8 = undefined;
    const text = read_file("/proc/self/auxv", &buffer) orelse return 100;
    var offset: u32 = 0;
    while (offset + 16 <= text.len) {
        const kind = std.mem.readInt(u64, text[offset..][0..8], .little);
        const value = std.mem.readInt(u64, text[offset + 8 ..][0..8], .little);
        if (kind == 0) {
            break;
        }
        if (kind == 17 and value > 0) {
            assert(value <= 100000);
            return value;
        }
        offset += 16;
    }
    return 100;
}

//
// Returns the next space-separated token of `text` at or after `index`, moving `index` past
// it, or null when only spaces remain.
//
pub fn next_token(text: []const u8, index: *u32) ?[]const u8 {
    assert(index.* <= text.len);
    while (index.* < text.len and (text[index.*] == ' ' or text[index.*] == '\t')) {
        index.* += 1;
    }
    if (index.* >= text.len) {
        return null;
    }
    const start = index.*;
    while (index.* < text.len and text[index.*] != ' ' and text[index.*] != '\t') {
        index.* += 1;
    }
    assert(index.* > start);
    return text[start..index.*];
}

//
// Parses one processor line of /proc/stat, such as "cpu0 204135 57 62429 627751 6386 0
// 6366 4453 0 0", into milliseconds: user, nice, system, idle and interrupt ticks, each
// scaled by `ticks_per_second`. Returns null when the line does not hold those counts.
//
pub fn parse_cpu_times(line: []const u8, ticks_per_second: u64) ?platform.CpuTimes {
    assert(ticks_per_second > 0);
    if (processor_index_of_stat_line(line) == null) {
        return null;
    }
    var index: u32 = 0;
    _ = next_token(line, &index) orelse return null;
    var ticks: [7]u64 = std.mem.zeroes([7]u64);
    for (0..7) |field| {
        const token = next_token(line, &index) orelse return null;
        ticks[field] = parse_unsigned(token) orelse return null;
    }
    const scale = struct {
        //
        // Converts one tick count to milliseconds.
        //
        pub fn milliseconds(count: u64, per_second: u64) u64 {
            assert(per_second > 0);
            return count * 1000 / per_second;
        }
    };
    return .{
        .user = scale.milliseconds(ticks[0], ticks_per_second),
        .nice = scale.milliseconds(ticks[1], ticks_per_second),
        .system = scale.milliseconds(ticks[2], ticks_per_second),
        .idle = scale.milliseconds(ticks[3], ticks_per_second),
        .interrupt = scale.milliseconds(ticks[5], ticks_per_second),
    };
}

//
// Returns `text` without spaces and tabs at either end, for the values of /proc/cpuinfo
// lines.
//
pub fn trimmed(text: []const u8) []const u8 {
    var start: u32 = 0;
    var end: u32 = @intCast(text.len);
    while (start < end and (text[start] == ' ' or text[start] == '\t')) {
        start += 1;
    }
    while (end > start and (text[end - 1] == ' ' or text[end - 1] == '\t')) {
        end -= 1;
    }
    assert(start <= end);
    return text[start..end];
}

//
// Fills `out` with one entry per processor and returns how many were filled. The times come
// from /proc/stat and the model and speed from /proc/cpuinfo: "model name" and "cpu MHz" on
// x86_64, and on aarch64, which names neither, the "Hardware" line when there is one and
// "unknown" when there is not, as node reports there.
//
pub fn cpu_infos(out: []platform.CpuInfo) u32 {
    assert(out.len > 0);
    const ticks_per_second = clock_ticks_per_second();
    var filled: u32 = 0;
    {
        const scratch_length: u64 = 256 * 1024;
        const scratch = map_scratch(scratch_length) orelse return 0;
        defer unmap(scratch, scratch_length);
        const text = read_file("/proc/stat", scratch[0..scratch_length]) orelse return 0;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const index = processor_index_of_stat_line(line) orelse continue;
            if (index >= out.len) {
                continue;
            }
            const times = parse_cpu_times(line, ticks_per_second) orelse continue;
            out[index] = std.mem.zeroes(platform.CpuInfo);
            out[index].times = times;
            if (index + 1 > filled) {
                filled = index + 1;
            }
        }
    }
    if (filled == 0) {
        return 0;
    }
    const scratch_length: u64 = 1024 * 1024;
    const scratch = map_scratch(scratch_length) orelse return filled;
    defer unmap(scratch, scratch_length);
    var hardware_model: []const u8 = "";
    if (read_file("/proc/cpuinfo", scratch[0..scratch_length])) |text| {
        var current: u32 = 0;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const key = trimmed(line[0..colon]);
            const value = trimmed(line[colon + 1 ..]);
            if (std.mem.eql(u8, key, "processor")) {
                const number = parse_unsigned(value) orelse continue;
                if (number < (1 << 32)) {
                    current = @intCast(number);
                }
            } else {
                if (std.mem.eql(u8, key, "model name")) {
                    if (current < filled) {
                        out[current].model_length = platform.store_string(
                            &out[current].model,
                            value,
                        );
                    }
                } else {
                    if (std.mem.eql(u8, key, "cpu MHz")) {
                        if (current < filled) {
                            if (parse_decimal(value)) |megahertz| {
                                out[current].speed_mhz = @intFromFloat(@round(megahertz));
                            }
                        }
                    } else {
                        if (std.mem.eql(u8, key, "Hardware")) {
                            hardware_model = value;
                        }
                    }
                }
            }
        }
    }
    for (out[0..filled]) |*info| {
        if (info.model_length == 0) {
            var model: []const u8 = "unknown";
            if (hardware_model.len > 0) {
                model = hardware_model;
            }
            info.model_length = platform.store_string(&info.model, model);
        }
        assert(info.model_length > 0);
    }
    assert(filled <= out.len);
    return filled;
}

//
// The ioctl requests that read interface addresses, netmasks, hardware addresses and flags,
// and the flag bit of a loopback interface.
//
pub const siocgifconf: u64 = 0x8912;
pub const siocgifflags: u64 = 0x8913;
pub const siocgifnetmask: u64 = 0x891b;
pub const siocgifhwaddr: u64 = 0x8927;
pub const interface_flag_loopback: u16 = 0x8;

//
// A struct ifreq: the interface name, then a union whose first two bytes are the address
// family, or the flags for SIOCGIFFLAGS. For an IPv4 address or netmask the four address
// bytes are at data[2..6]; for a hardware address the six mac bytes are at data[0..6].
//
pub const Ifreq = extern struct {
    name: [16]u8,
    family: u16,
    data: [22]u8,
};

//
// A struct ifconf: the length of the ifreq array and the array itself.
//
pub const Ifconf = extern struct {
    length: i32,
    padding: u32,
    requests: [*]Ifreq,
};

comptime {
    assert(@sizeOf(Ifreq) == 40);
    assert(@sizeOf(Ifconf) == 16);
}

//
// Makes one ioctl request on `descriptor` and returns whether the kernel did it.
//
pub fn ioctl_request(descriptor: u32, request: u64, argument: *anyopaque) bool {
    assert(descriptor < (1 << 31));
    const result = system_call(
        numbers.ioctl,
        descriptor,
        request,
        @intFromPtr(argument),
        0,
        0,
        0,
    );
    return !is_error(result);
}

//
// Opens a datagram socket for interface ioctls and returns its descriptor, or null when the
// kernel refuses. The caller closes it.
//
pub fn open_interface_socket() ?u32 {
    const result = system_call(numbers.socket, 2, 2, 0, 0, 0, 0);
    if (is_error(result)) {
        return null;
    }
    assert(result < (1 << 31));
    return @intCast(result);
}

//
// Returns the interface name in an ifreq, up to its zero byte.
//
pub fn interface_name_of(request: *const Ifreq) []const u8 {
    const length = std.mem.indexOfScalar(u8, &request.name, 0) orelse request.name.len;
    assert(length <= request.name.len);
    return request.name[0..length];
}

//
// Fills `entry` with the name, mac address and loopback flag of the interface `name`, read
// with ioctls on `descriptor`, which may be null when no socket could be opened, in which
// case the mac is all zeroes and the interface is not internal. The address fields are left
// for the caller.
//
pub fn fill_interface_identity(
    descriptor: ?u32,
    name: []const u8,
    entry: *platform.NetworkAddress,
) void {
    assert(name.len > 0);
    assert(name.len < 16);
    entry.interface_name_length = platform.store_string(&entry.interface_name, name);
    var mac_bytes: [6]u8 = std.mem.zeroes([6]u8);
    entry.internal = false;
    if (descriptor) |socket_descriptor| {
        var request: Ifreq = std.mem.zeroes(Ifreq);
        @memcpy(request.name[0..name.len], name);
        if (ioctl_request(socket_descriptor, siocgifhwaddr, &request)) {
            @memcpy(&mac_bytes, request.data[0..6]);
        }
        var flags_request: Ifreq = std.mem.zeroes(Ifreq);
        @memcpy(flags_request.name[0..name.len], name);
        if (ioctl_request(socket_descriptor, siocgifflags, &flags_request)) {
            entry.internal = flags_request.family & interface_flag_loopback != 0;
        }
    }
    const mac_text = platform.format_mac(&mac_bytes, &entry.mac);
    assert(mac_text.len == 17);
    entry.mac[17] = 0;
}

//
// Fills `out` from `count` on with the IPv4 addresses SIOCGIFCONF lists, with their netmasks
// from SIOCGIFNETMASK, and returns the new count. The socket stays open for the IPv6 part.
//
pub fn fill_ipv4_addresses(
    descriptor: u32,
    out: []platform.NetworkAddress,
    count: u32,
) u32 {
    assert(count <= out.len);
    var requests: [128]Ifreq = std.mem.zeroes([128]Ifreq);
    var configuration: Ifconf = .{
        .length = @sizeOf(@TypeOf(requests)),
        .padding = 0,
        .requests = &requests,
    };
    if (!ioctl_request(descriptor, siocgifconf, &configuration)) {
        return count;
    }
    if (configuration.length <= 0) {
        return count;
    }
    const entries: u32 = @intCast(@divTrunc(configuration.length, @sizeOf(Ifreq)));
    var filled = count;
    var index: u32 = 0;
    while (index < entries and filled < out.len) {
        const request = &requests[index];
        index += 1;
        if (request.family != 2) {
            continue;
        }
        const name = interface_name_of(request);
        if (name.len == 0 or name.len >= 16) {
            continue;
        }
        var address_bytes: [4]u8 = undefined;
        @memcpy(&address_bytes, request.data[2..6]);
        var netmask_bytes: [4]u8 = std.mem.zeroes([4]u8);
        var netmask_request: Ifreq = std.mem.zeroes(Ifreq);
        @memcpy(netmask_request.name[0..name.len], name);
        if (ioctl_request(descriptor, siocgifnetmask, &netmask_request)) {
            @memcpy(&netmask_bytes, netmask_request.data[2..6]);
        }
        const entry = &out[filled];
        platform.clear_network_address(entry);
        fill_interface_identity(descriptor, name, entry);
        const address_text = platform.format_ipv4(&address_bytes, &entry.address);
        entry.address_length = @intCast(address_text.len);
        const netmask_text = platform.format_ipv4(&netmask_bytes, &entry.netmask);
        entry.netmask_length = @intCast(netmask_text.len);
        entry.family = .ipv4;
        entry.scope_id = 0;
        filled += 1;
    }
    assert(filled <= out.len);
    return filled;
}

//
// Parses the hexadecimal unsigned integer in `text` and returns it, or null when a character
// is not a hexadecimal digit.
//
pub fn parse_hexadecimal(text: []const u8) ?u64 {
    if (text.len == 0 or text.len > 16) {
        return null;
    }
    var value: u64 = 0;
    for (text) |character| {
        var digit: u64 = 0;
        if (character >= '0' and character <= '9') {
            digit = character - '0';
        } else {
            if (character >= 'a' and character <= 'f') {
                digit = character - 'a' + 10;
            } else {
                if (character >= 'A' and character <= 'F') {
                    digit = character - 'A' + 10;
                } else {
                    return null;
                }
            }
        }
        value = value * 16 + digit;
    }
    return value;
}

//
// Parses one line of /proc/net/if_inet6, such as "fe8000000000000070dc7cfffe342ffd 02 40 20
// 80 host0": the address in hexadecimal, the interface index, the prefix length and the
// scope, all in hexadecimal, a flags field, and the interface name. Fills `entry` except for
// its mac address and internal flag, and returns the interface name, or null when the line
// does not parse. The scope id is the interface index for a link-local address, scope 0x20,
// and zero otherwise, as node reports it.
//
pub fn parse_if_inet6_line(
    line: []const u8,
    entry: *platform.NetworkAddress,
) ?[]const u8 {
    var index: u32 = 0;
    const address_token = next_token(line, &index) orelse return null;
    if (address_token.len != 32) {
        return null;
    }
    var address_bytes: [16]u8 = undefined;
    for (0..16) |byte_index| {
        const pair = address_token[byte_index * 2 .. byte_index * 2 + 2];
        const byte = parse_hexadecimal(pair) orelse return null;
        address_bytes[byte_index] = @intCast(byte);
    }
    const interface_token = next_token(line, &index) orelse return null;
    const interface_index = parse_hexadecimal(interface_token) orelse return null;
    const prefix_token = next_token(line, &index) orelse return null;
    const prefix_length = parse_hexadecimal(prefix_token) orelse return null;
    if (prefix_length > 128) {
        return null;
    }
    const scope_token = next_token(line, &index) orelse return null;
    const scope = parse_hexadecimal(scope_token) orelse return null;
    _ = next_token(line, &index) orelse return null;
    const name = next_token(line, &index) orelse return null;
    if (name.len == 0 or name.len >= 16) {
        return null;
    }
    platform.clear_network_address(entry);
    const address_text = platform.format_ipv6(&address_bytes, &entry.address);
    entry.address_length = @intCast(address_text.len);
    var netmask_bytes: [16]u8 = undefined;
    platform.netmask_bytes(@intCast(prefix_length), &netmask_bytes);
    const netmask_text = platform.format_ipv6(&netmask_bytes, &entry.netmask);
    entry.netmask_length = @intCast(netmask_text.len);
    entry.family = .ipv6;
    entry.scope_id = 0;
    if (scope == 0x20) {
        entry.scope_id = @intCast(interface_index);
    }
    assert(entry.address_length > 0);
    return name;
}

//
// Fills `out` with one entry per network address and returns how many were filled: the IPv4
// addresses from SIOCGIFCONF, then the IPv6 addresses from /proc/net/if_inet6, each with its
// interface name, netmask, mac address and loopback flag.
//
pub fn network_addresses(out: []platform.NetworkAddress) u32 {
    assert(out.len > 0);
    var filled: u32 = 0;
    const descriptor = open_interface_socket();
    if (descriptor) |socket_descriptor| {
        filled = fill_ipv4_addresses(socket_descriptor, out, filled);
    }
    if (filled < out.len) {
        const scratch_length: u64 = 256 * 1024;
        if (map_scratch(scratch_length)) |scratch| {
            defer unmap(scratch, scratch_length);
            if (read_file("/proc/net/if_inet6", scratch[0..scratch_length])) |text| {
                var lines = std.mem.splitScalar(u8, text, '\n');
                while (lines.next()) |line| {
                    if (filled >= out.len) {
                        break;
                    }
                    if (line.len == 0) {
                        continue;
                    }
                    const entry = &out[filled];
                    const name = parse_if_inet6_line(line, entry) orelse continue;
                    var name_copy: [16]u8 = std.mem.zeroes([16]u8);
                    @memcpy(name_copy[0..name.len], name);
                    const name_length = name.len;
                    fill_interface_identity(descriptor, name_copy[0..name_length], entry);
                    filled += 1;
                }
            }
        }
    }
    if (descriptor) |socket_descriptor| {
        _ = system_call(numbers.close, socket_descriptor, 0, 0, 0, 0, 0);
    }
    assert(filled <= out.len);
    return filled;
}

//
// One line of /etc/passwd that matched a user id, its fields as slices of the file text.
//
pub const PasswdEntry = struct {
    name: []const u8,
    user_id: u64,
    group_id: u64,
    home_directory: []const u8,
    shell: []const u8,
};

//
// Returns the /etc/passwd entry whose user id field is `user_id`, from the text of the file,
// or null when no line matches. Each line is
// "name:password:uid:gid:gecos:home:shell".
//
pub fn parse_passwd_entry(text: []const u8, user_id: u64) ?PasswdEntry {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var fields: [7][]const u8 = undefined;
        var field_count: u32 = 0;
        var parts = std.mem.splitScalar(u8, line, ':');
        while (parts.next()) |part| {
            if (field_count >= 7) {
                break;
            }
            fields[field_count] = part;
            field_count += 1;
        }
        if (field_count < 7) {
            continue;
        }
        const entry_user_id = parse_unsigned(fields[2]) orelse continue;
        if (entry_user_id != user_id) {
            continue;
        }
        const entry_group_id = parse_unsigned(fields[3]) orelse continue;
        assert(fields[0].len > 0);
        return .{
            .name = fields[0],
            .user_id = entry_user_id,
            .group_id = entry_group_id,
            .home_directory = fields[5],
            .shell = fields[6],
        };
    }
    return null;
}

//
// Fills `out` with the user the process runs as, from getuid, getgid and the matching
// /etc/passwd entry, and returns whether an entry matched.
//
pub fn user_info(out: *platform.UserInfo) bool {
    const user_result = system_call(numbers.getuid, 0, 0, 0, 0, 0, 0);
    const group_result = system_call(numbers.getgid, 0, 0, 0, 0, 0, 0);
    assert(!is_error(user_result));
    assert(!is_error(group_result));
    const scratch_length: u64 = 1024 * 1024;
    const scratch = map_scratch(scratch_length) orelse return false;
    defer unmap(scratch, scratch_length);
    const text = read_file("/etc/passwd", scratch[0..scratch_length]) orelse return false;
    const entry = parse_passwd_entry(text, user_result) orelse return false;
    out.* = std.mem.zeroes(platform.UserInfo);
    out.uid = @intCast(user_result);
    out.gid = @intCast(group_result);
    out.username_length = platform.store_string(&out.username, entry.name);
    out.home_directory_length = platform.store_string(&out.home_directory, entry.home_directory);
    out.shell_length = platform.store_string(&out.shell, entry.shell);
    out.has_shell = entry.shell.len > 0;
    assert(out.username_length > 0);
    return true;
}

//
// Returns the scheduling priority of the process `pid`, or of this process when pid is zero,
// or the errno that stopped the read. The raw getpriority system call returns 20 minus the
// priority, so that a priority of -20 comes back as 40 and never looks like an error; this
// converts it back.
//
pub fn priority_of(pid: i64) platform.PriorityResult {
    assert(pid >= 0);
    const result = system_call(numbers.getpriority, 0, @intCast(pid), 0, 0, 0, 0);
    if (is_error(result)) {
        return .{
            .system_error = error_number(result),
        };
    }
    assert(result >= 1);
    assert(result <= 40);
    return .{
        .value = @intCast(20 - @as(i64, @intCast(result))),
    };
}

//
// Sets the scheduling priority of the process `pid`, or of this process when pid is zero.
// Returns null when the kernel set it, or the errno that stopped it. A priority outside -20
// to 19 is EINVAL, 22, as node reports it, rather than the clamping the kernel would do.
//
pub fn set_priority(pid: i64, priority: i32) ?i32 {
    assert(pid >= 0);
    if (priority < -20 or priority > 19) {
        return 22;
    }
    const priority_word: u64 = @bitCast(@as(i64, priority));
    const result = system_call(numbers.setpriority, 0, @intCast(pid), priority_word, 0, 0, 0);
    if (is_error(result)) {
        return error_number(result);
    }
    return null;
}

//
// The addresses of the argument and environment tables in the initial stack.
//
pub const StackPointers = struct {
    //
    // The address of the argument table.
    //
    arguments: u64,

    //
    // The address of the environment table.
    //
    environment: u64,
};

//
// Derives the argument and environment table addresses from the initial stack address the
// startup stub passes: the argument count is the first word, the argument table follows,
// then a zero word, then the environment table. Returns zero addresses when the stack does
// not have that form, which the kernel's stack always does.
//
pub fn initial_stack_pointers(stack: u64) StackPointers {
    assert(stack != 0);
    assert(stack % 8 == 0);
    const words: [*]const u64 = @ptrFromInt(stack);
    const argument_count = words[0];
    if (argument_count > 1_000_000) {
        return .{
            .arguments = 0,
            .environment = 0,
        };
    }
    if (words[1 + argument_count] != 0) {
        return .{
            .arguments = 0,
            .environment = 0,
        };
    }
    return .{
        .arguments = stack + 8,
        .environment = stack + 8 * (argument_count + 2),
    };
}

//
// The most distinct variable names the environment overlay remembers, set or removed.
// A program that sets more distinct names than this gets false from set_environment for
// the names past the limit. The entries are a fixed table because the overlay is reached
// through a const Platform that other code copies by value, so the state cannot live in
// the Platform record; it lives here, in the one process the program runs in.
//
pub const environment_overlay_entry_max: u32 = 512;

//
// One variable the program set or removed: where its name and value lie in the overlay
// arena, and whether it is present. A removed variable stays as an entry with present
// false, so it hides the starting environment's variable of the same name.
//
pub const EnvironmentOverlayEntry = struct {
    //
    // The offset of the name in the arena.
    //
    name_offset: u32,

    //
    // The length of the name.
    //
    name_length: u32,

    //
    // The offset of the value in the arena.
    //
    value_offset: u32,

    //
    // The length of the value.
    //
    value_length: u32,

    //
    // Whether the variable is present, or was removed.
    //
    present: bool,
};

//
// The overlay entries, of which the first environment_overlay_count are in use. A global
// for the reason environment_overlay_entry_max gives.
//
pub var environment_overlay_entries: [environment_overlay_entry_max]EnvironmentOverlayEntry =
    undefined;

//
// How many overlay entries are in use.
//
pub var environment_overlay_count: u32 = 0;

//
// The mapped memory holding the overlay names and values, grown by doubling when a set
// needs more room, and how much of it there is and is used. Replacing a value appends the
// new value and leaves the old bytes, so the arena grows with the total size of every
// value ever set, not only the live ones. A global for the reason
// environment_overlay_entry_max gives.
//
pub var environment_overlay_arena: [*]u8 = undefined;
pub var environment_overlay_arena_length: u64 = 0;
pub var environment_overlay_arena_used: u32 = 0;

//
// What the overlay holds for one name: a value the program set, a removal, or no change
// from the starting environment.
//
pub const EnvironmentOverlayLookup = union(enum) {
    //
    // The value the program set.
    //
    value: []const u8,

    //
    // The program removed the variable.
    //
    removed,

    //
    // The program has not touched the variable.
    //
    unchanged,
};

//
// Returns the name of overlay entry `index`, borrowed from the arena.
//
pub fn environment_overlay_name(index: u32) []const u8 {
    assert(index < environment_overlay_count);
    const entry = environment_overlay_entries[index];
    return environment_overlay_arena[entry.name_offset..][0..entry.name_length];
}

//
// Returns what the overlay holds for `name`.
//
pub fn environment_overlay_lookup(name: []const u8) EnvironmentOverlayLookup {
    var index: u32 = 0;
    while (index < environment_overlay_count) {
        if (std.mem.eql(u8, environment_overlay_name(index), name)) {
            const entry = environment_overlay_entries[index];
            if (!entry.present) {
                return .removed;
            }
            const value = environment_overlay_arena[entry.value_offset..][0..entry.value_length];
            return .{
                .value = value,
            };
        }
        index += 1;
    }
    return .unchanged;
}

//
// Appends `text` to the overlay arena, growing it when needed, and returns its offset, or
// null when the kernel gives no more memory.
//
pub fn __environment_overlay_store(text: []const u8) ?u32 {
    const needed = environment_overlay_arena_used + text.len;
    if (needed > environment_overlay_arena_length) {
        var new_length: u64 = 64 * 1024;
        if (environment_overlay_arena_length > 0) {
            new_length = environment_overlay_arena_length * 2;
        }
        while (new_length < needed) {
            new_length *= 2;
        }
        const new_arena = map(new_length) orelse return null;
        if (environment_overlay_arena_length > 0) {
            @memcpy(
                new_arena[0..environment_overlay_arena_used],
                environment_overlay_arena[0..environment_overlay_arena_used],
            );
            unmap(environment_overlay_arena, environment_overlay_arena_length);
        }
        environment_overlay_arena = new_arena;
        environment_overlay_arena_length = new_length;
    }
    assert(needed <= environment_overlay_arena_length);
    const offset = environment_overlay_arena_used;
    @memcpy(environment_overlay_arena[offset..][0..text.len], text);
    environment_overlay_arena_used = @intCast(needed);
    return offset;
}

//
// Sets variable `name` to `value` in the overlay, or removes it when `value` is null.
// Returns false when the name is empty or holds '=' or a zero byte, the value holds a
// zero byte, the overlay already remembers environment_overlay_entry_max other names, or
// the arena cannot grow. The starting environment table cannot be changed in place: its
// strings have no room to grow and there is no C library environ to replace, so the
// overlay is what environment_variable, environment_count and environment_at read over
// the starting table.
//
pub fn set_environment(name: []const u8, value: ?[]const u8) bool {
    if (name.len == 0) {
        return false;
    }
    if (std.mem.indexOfScalar(u8, name, '=') != null) {
        return false;
    }
    if (std.mem.indexOfScalar(u8, name, 0) != null) {
        return false;
    }
    if (value) |text| {
        if (std.mem.indexOfScalar(u8, text, 0) != null) {
            return false;
        }
    }
    var index: u32 = 0;
    while (index < environment_overlay_count) {
        if (std.mem.eql(u8, environment_overlay_name(index), name)) {
            break;
        }
        index += 1;
    }
    if (index == environment_overlay_count) {
        if (environment_overlay_count >= environment_overlay_entry_max) {
            return false;
        }
        const name_offset = __environment_overlay_store(name) orelse return false;
        environment_overlay_entries[index] = .{
            .name_offset = name_offset,
            .name_length = @intCast(name.len),
            .value_offset = 0,
            .value_length = 0,
            .present = false,
        };
        environment_overlay_count += 1;
    }
    assert(index < environment_overlay_count);
    if (value) |text| {
        const value_offset = __environment_overlay_store(text) orelse return false;
        environment_overlay_entries[index].value_offset = value_offset;
        environment_overlay_entries[index].value_length = @intCast(text.len);
        environment_overlay_entries[index].present = true;
    } else {
        environment_overlay_entries[index].present = false;
        environment_overlay_entries[index].value_length = 0;
    }
    return true;
}

//
// Where the starting environment is read from: the table the startup stub passed, or the
// text of /proc/self/environ in a test platform with no table, where entries are
// "NAME=value" separated by zero bytes.
//
pub const EnvironmentSource = struct {
    //
    // The address of the environment table, or zero when text is used.
    //
    table: u64,

    //
    // The text of /proc/self/environ, used when table is zero.
    //
    text: []const u8,
};

//
// Returns how many entries the starting environment source holds.
//
pub fn environment_source_count(source: EnvironmentSource) u32 {
    if (source.table != 0) {
        return platform.count_string_table(source.table);
    }
    var count: u32 = 0;
    var start: u32 = 0;
    while (start < source.text.len) {
        var end = start;
        while (end < source.text.len and source.text[end] != 0) {
            end += 1;
        }
        if (end > start) {
            count += 1;
        }
        start = end + 1;
    }
    return count;
}

//
// Returns entry `index` of the starting environment source, the whole "NAME=value" text,
// or null when the index is past the end.
//
pub fn environment_source_entry(source: EnvironmentSource, index: u32) ?[]const u8 {
    if (source.table != 0) {
        return platform.string_table_entry(source.table, index);
    }
    var count: u32 = 0;
    var start: u32 = 0;
    while (start < source.text.len) {
        var end = start;
        while (end < source.text.len and source.text[end] != 0) {
            end += 1;
        }
        if (end > start) {
            if (count == index) {
                return source.text[start..end];
            }
            count += 1;
        }
        start = end + 1;
    }
    return null;
}

//
// Returns the name of an environment entry, the part before its first '=', or the whole
// entry when it has none.
//
pub fn environment_entry_name(entry: []const u8) []const u8 {
    const equals = std.mem.indexOfScalar(u8, entry, '=') orelse return entry;
    return entry[0..equals];
}

//
// Returns whether entry `index` of the source is one environment_count and
// environment_at report: the first entry of its name, and not removed in the overlay.
// A later entry with the same name is hidden, as getenv returns the first.
//
pub fn __environment_entry_visible(source: EnvironmentSource, index: u32) bool {
    const entry = environment_source_entry(source, index) orelse return false;
    const name = environment_entry_name(entry);
    var earlier: u32 = 0;
    while (earlier < index) {
        const other = environment_source_entry(source, earlier) orelse break;
        if (std.mem.eql(u8, environment_entry_name(other), name)) {
            return false;
        }
        earlier += 1;
    }
    switch (environment_overlay_lookup(name)) {
        .removed => {
            return false;
        },
        .value, .unchanged => {
            return true;
        },
    }
}

//
// Returns whether the source holds an entry named `name`.
//
pub fn __environment_source_has(source: EnvironmentSource, name: []const u8) bool {
    const count = environment_source_count(source);
    var index: u32 = 0;
    while (index < count) {
        const entry = environment_source_entry(source, index) orelse return false;
        if (std.mem.eql(u8, environment_entry_name(entry), name)) {
            return true;
        }
        index += 1;
    }
    return false;
}

//
// Counts the environment variables over `source`: its visible entries, plus the overlay
// variables present whose names the source does not hold.
//
pub fn __environment_count_over(source: EnvironmentSource) u32 {
    var total: u32 = 0;
    const count = environment_source_count(source);
    var index: u32 = 0;
    while (index < count) {
        if (__environment_entry_visible(source, index)) {
            total += 1;
        }
        index += 1;
    }
    var overlay_index: u32 = 0;
    while (overlay_index < environment_overlay_count) {
        const entry = environment_overlay_entries[overlay_index];
        if (entry.present) {
            if (!__environment_source_has(source, environment_overlay_name(overlay_index))) {
                total += 1;
            }
        }
        overlay_index += 1;
    }
    return total;
}

//
// Copies `text` into `buffer` and returns it, or returns null when it does not fit.
//
pub fn __copy_environment_text(text: []const u8, buffer: []u8) ?[]u8 {
    if (text.len > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..text.len], text);
    assert(text.len <= buffer.len);
    return buffer[0..text.len];
}

//
// Writes "name=value" into `buffer` and returns it, or returns null when it does not fit.
//
pub fn __copy_environment_name_value(name: []const u8, value: []const u8, buffer: []u8) ?[]u8 {
    const length = name.len + 1 + value.len;
    if (length > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..name.len], name);
    buffer[name.len] = '=';
    @memcpy(buffer[name.len + 1 ..][0..value.len], value);
    assert(length <= buffer.len);
    return buffer[0..length];
}

//
// Writes environment entry `index` over `source` into `buffer` and returns it, or returns
// null when the index is out of range or the entry does not fit. A variable the overlay
// set keeps its starting position with its new value; a variable only in the overlay
// follows the starting entries, in the order the program first set them.
//
pub fn __environment_at_over(source: EnvironmentSource, index: u32, buffer: []u8) ?[]u8 {
    var seen: u32 = 0;
    const count = environment_source_count(source);
    var entry_index: u32 = 0;
    while (entry_index < count) {
        if (__environment_entry_visible(source, entry_index)) {
            if (seen == index) {
                const entry = environment_source_entry(source, entry_index) orelse return null;
                const name = environment_entry_name(entry);
                switch (environment_overlay_lookup(name)) {
                    .value => |value| {
                        return __copy_environment_name_value(name, value, buffer);
                    },
                    .removed, .unchanged => {
                        return __copy_environment_text(entry, buffer);
                    },
                }
            }
            seen += 1;
        }
        entry_index += 1;
    }
    var overlay_index: u32 = 0;
    while (overlay_index < environment_overlay_count) {
        const entry = environment_overlay_entries[overlay_index];
        if (entry.present) {
            const name = environment_overlay_name(overlay_index);
            if (!__environment_source_has(source, name)) {
                if (seen == index) {
                    const value =
                        environment_overlay_arena[entry.value_offset..][0..entry.value_length];
                    return __copy_environment_name_value(name, value, buffer);
                }
                seen += 1;
            }
        }
        overlay_index += 1;
    }
    return null;
}

//
// Returns how many environment variables the process has, counting the overlay over the
// starting environment: the table at `environment`, or /proc/self/environ read into
// scratch memory when the table is zero, as in a test platform.
//
pub fn environment_count(environment: u64) u32 {
    if (environment != 0) {
        return __environment_count_over(.{
            .table = environment,
            .text = "",
        });
    }
    const scratch_length: u64 = 256 * 1024;
    const scratch = map_scratch(scratch_length) orelse return __environment_count_over(.{
        .table = 0,
        .text = "",
    });
    defer unmap(scratch, scratch_length);
    const text = read_file("/proc/self/environ", scratch[0..scratch_length]) orelse "";
    return __environment_count_over(.{
        .table = 0,
        .text = text,
    });
}

//
// Writes environment entry `index` into `buffer` and returns it, or returns null when the
// index is out of range or the entry does not fit, reading the starting environment from
// the table at `environment` or from /proc/self/environ when it is zero.
//
pub fn environment_at(environment: u64, index: u32, buffer: []u8) ?[]u8 {
    if (environment != 0) {
        return __environment_at_over(.{
            .table = environment,
            .text = "",
        }, index, buffer);
    }
    const scratch_length: u64 = 256 * 1024;
    const scratch = map_scratch(scratch_length) orelse return null;
    defer unmap(scratch, scratch_length);
    const text = read_file("/proc/self/environ", scratch[0..scratch_length]) orelse "";
    return __environment_at_over(.{
        .table = 0,
        .text = text,
    }, index, buffer);
}

//
// Writes the value of environment variable `name` into `buffer` and returns it, or
// returns null when it is not set or does not fit. The overlay is read first, then the
// starting environment: the table at `environment`, or /proc/self/environ when it is
// zero.
//
pub fn environment_variable_from(environment: u64, name: []const u8, buffer: []u8) ?[]u8 {
    assert(name.len > 0);
    assert(buffer.len > 0);
    switch (environment_overlay_lookup(name)) {
        .value => |value| {
            return __copy_environment_text(value, buffer);
        },
        .removed => {
            return null;
        },
        .unchanged => {},
    }
    if (environment != 0) {
        const source: EnvironmentSource = .{
            .table = environment,
            .text = "",
        };
        const count = environment_source_count(source);
        var index: u32 = 0;
        while (index < count) {
            const entry = environment_source_entry(source, index) orelse return null;
            if (std.mem.eql(u8, environment_entry_name(entry), name)) {
                const equals = std.mem.indexOfScalar(u8, entry, '=') orelse return null;
                return __copy_environment_text(entry[equals + 1 ..], buffer);
            }
            index += 1;
        }
        return null;
    }
    const scratch_length: u64 = 256 * 1024;
    const scratch = map_scratch(scratch_length) orelse return null;
    defer unmap(scratch, scratch_length);
    const text = read_file("/proc/self/environ", scratch[0..scratch_length]) orelse return null;
    const value = find_environment_value(text, name) orelse return null;
    return __copy_environment_text(value, buffer);
}

//
// Writes the absolute path of the executable into `buffer` and returns it, or returns
// null when it does not fit or the /proc/self/exe link cannot be read. A buffer the path
// exactly fills is refused, because readlinkat cannot tell that from a cut-short path.
// The " (deleted)" the kernel adds to the link of a removed executable is dropped, as
// libuv drops it for node's process.execPath.
//
pub fn executable_path(buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    const path: [*:0]const u8 = "/proc/self/exe";
    const result = system_call(
        numbers.readlinkat,
        at_current_directory,
        @intFromPtr(path),
        @intFromPtr(buffer.ptr),
        buffer.len,
        0,
        0,
    );
    if (is_error(result) or result == 0 or result >= buffer.len) {
        return null;
    }
    var length: u32 = @intCast(result);
    const deleted = " (deleted)";
    if (length > deleted.len) {
        if (std.mem.eql(u8, buffer[length - deleted.len .. length], deleted)) {
            length -= @intCast(deleted.len);
        }
    }
    assert(buffer[0] == '/');
    return buffer[0..length];
}

//
// Returns the parent process id with getppid, which cannot fail. Zero means the parent
// is in another process namespace or has gone.
//
pub fn parent_process_id() u32 {
    const result = system_call(numbers.getppid, 0, 0, 0, 0, 0, 0);
    assert(!is_error(result));
    return @intCast(result);
}

//
// Returns the real and effective user and group ids, which cannot fail to read.
//
pub fn process_ids() platform.Ids {
    const user = system_call(numbers.getuid, 0, 0, 0, 0, 0, 0);
    const effective_user = system_call(numbers.geteuid, 0, 0, 0, 0, 0, 0);
    const group = system_call(numbers.getgid, 0, 0, 0, 0, 0, 0);
    const effective_group = system_call(numbers.getegid, 0, 0, 0, 0, 0, 0);
    assert(!is_error(user));
    assert(!is_error(effective_user));
    assert(!is_error(group));
    assert(!is_error(effective_group));
    return .{
        .user = @intCast(user),
        .effective_user = @intCast(effective_user),
        .group = @intCast(group),
        .effective_group = @intCast(effective_group),
    };
}

//
// Sets the real user id with setuid, or only the effective user id with setresuid when
// `effective` is set, as seteuid does. Returns null when the kernel set it, or the errno
// that stopped it.
//
pub fn set_user_id(id: u32, effective: bool) ?i32 {
    var result: u64 = 0;
    if (effective) {
        const unchanged: u64 = @bitCast(@as(i64, -1));
        result = system_call(numbers.setresuid, unchanged, id, unchanged, 0, 0, 0);
    } else {
        result = system_call(numbers.setuid, id, 0, 0, 0, 0, 0);
    }
    if (is_error(result)) {
        return error_number(result);
    }
    return null;
}

//
// Sets the real group id with setgid, or only the effective group id with setresgid when
// `effective` is set, as setegid does. Returns null when the kernel set it, or the errno
// that stopped it.
//
pub fn set_group_id(id: u32, effective: bool) ?i32 {
    var result: u64 = 0;
    if (effective) {
        const unchanged: u64 = @bitCast(@as(i64, -1));
        result = system_call(numbers.setresgid, unchanged, id, unchanged, 0, 0, 0);
    } else {
        result = system_call(numbers.setgid, id, 0, 0, 0, 0, 0);
    }
    if (is_error(result)) {
        return error_number(result);
    }
    return null;
}

//
// Changes the current directory to `path` with chdir. Returns null when the kernel
// changed it, or the errno that stopped it. A path that does not fit the stack buffer
// with its zero byte is ENAMETOOLONG, 36, the errno the kernel gives a path past its
// limit.
//
pub fn change_directory(path: []const u8) ?i32 {
    assert(path.len > 0);
    var path_buffer: [4096]u8 = undefined;
    if (path.len >= path_buffer.len) {
        return 36;
    }
    if (std.mem.indexOfScalar(u8, path, 0) != null) {
        return 2;
    }
    @memcpy(path_buffer[0..path.len], path);
    path_buffer[path.len] = 0;
    const result = system_call(numbers.chdir, @intFromPtr(&path_buffer), 0, 0, 0, 0, 0);
    if (is_error(result)) {
        return error_number(result);
    }
    return null;
}

//
// Sets the file mode creation mask to the low nine bits of `mask` with umask and returns
// the mask it replaced, which cannot fail.
//
pub fn file_mode_mask(mask: u32) u32 {
    const result = system_call(numbers.umask, mask & 0o777, 0, 0, 0, 0, 0);
    assert(!is_error(result));
    assert(result <= 0o777);
    return @intCast(result);
}

//
// Sends signal `signal` to process `pid` with kill. Returns null when the kernel sent
// it, or the errno that stopped it.
//
pub fn kill_process(pid: i64, signal: u32) ?i32 {
    const pid_word: u64 = @bitCast(pid);
    const result = system_call(numbers.kill, pid_word, signal, 0, 0, 0, 0);
    if (is_error(result)) {
        return error_number(result);
    }
    return null;
}

//
// The struct rusage getrusage fills: two timevals of seconds and microseconds, then
// fourteen longs. The fields are the kernel's, in its order.
//
pub const Rusage = extern struct {
    user_seconds: i64,
    user_microseconds: i64,
    system_seconds: i64,
    system_microseconds: i64,
    max_rss_kilobytes: i64,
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
// Returns `value` as an unsigned count, or zero when the kernel reported a negative
// number, as it does for fields it does not maintain.
//
pub fn __non_negative(value: i64) u64 {
    if (value < 0) {
        return 0;
    }
    return @intCast(value);
}

//
// Returns the resource use of this process from getrusage with RUSAGE_SELF, 0. The
// maximum resident set size is already in kilobytes on Linux.
//
pub fn resource_usage() platform.ResourceUsage {
    var usage: Rusage = std.mem.zeroes(Rusage);
    const result = system_call(numbers.getrusage, 0, @intFromPtr(&usage), 0, 0, 0, 0);
    assert(!is_error(result));
    return .{
        .user_microseconds = __non_negative(usage.user_seconds) * 1_000_000 +
            __non_negative(usage.user_microseconds),
        .system_microseconds = __non_negative(usage.system_seconds) * 1_000_000 +
            __non_negative(usage.system_microseconds),
        .max_rss_kilobytes = __non_negative(usage.max_rss_kilobytes),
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
pub fn read_standard_input(buffer: []u8) i64 {
    assert(buffer.len > 0);
    const result = system_call(
        numbers.read,
        0,
        @intFromPtr(buffer.ptr),
        buffer.len,
        0,
        0,
        0,
    );
    if (is_error(result)) {
        return -@as(i64, error_number(result));
    }
    assert(result <= buffer.len);
    return @intCast(result);
}

//
// The TCGETS ioctl request, which reads a terminal's settings and fails on anything that
// is not a terminal.
//
pub const tcgets: u64 = 0x5401;

//
// Returns whether file descriptor `descriptor` is a terminal, by asking for its terminal
// settings with TCGETS into a buffer large enough for struct termios.
//
pub fn stream_is_tty(descriptor: u32) bool {
    var settings: [64]u8 = std.mem.zeroes([64]u8);
    return ioctl_request(descriptor, tcgets, &settings);
}

//
// The handler rt_sigaction installs: it records the signal for the event loop and does
// no other work, because it runs between any two instructions of the program.
//
pub fn __signal_handler(signal: i32) callconv(.c) void {
    if (signal > 0) {
        platform.record_pending_signal(@intCast(signal));
    }
}

//
// The restorer the kernel jumps to when the signal handler returns, on x86_64, where
// rt_sigaction needs one with SA_RESTORER: it makes the rt_sigreturn system call, which
// never returns. On aarch64 the kernel supplies its own restorer and this is not used,
// but the same code is compiled, making that processor's rt_sigreturn call.
//
pub fn __signal_restorer() callconv(.naked) noreturn {
    switch (builtin.cpu.arch) {
        .x86_64 => {
            asm volatile (
                \\mov $15, %%rax
                \\syscall
                ::: .{ .memory = true });
        },
        .aarch64 => {
            asm volatile (
                \\mov x8, #139
                \\svc #0
                ::: .{ .memory = true });
        },
        else => {
            @compileError("The runtime runs on x86_64 and aarch64.");
        },
    }
}

//
// The struct kernel_sigaction rt_sigaction takes: the handler, the flags, the restorer
// and the mask of signals blocked while the handler runs, one word on both processors.
//
pub const KernelSigaction = extern struct {
    handler: u64,
    flags: u64,
    restorer: u64,
    mask: u64,
};

comptime {
    assert(@sizeOf(KernelSigaction) == 32);
}

//
// The sigaction flags: SA_RESTART, so a system call the signal interrupts is restarted
// rather than failing with EINTR, and on x86_64 SA_RESTORER, which says the restorer
// field is set. The event loop's wait is capped while signal listeners exist, so the
// restart does not delay delivery past that cap.
//
pub const signal_flags: u64 = switch (builtin.cpu.arch) {
    .x86_64 => 0x1000_0000 | 0x0400_0000,
    else => 0x1000_0000,
};

//
// Installs __signal_handler for signal `signal` with rt_sigaction, with an empty mask
// and the size of the kernel's signal set, 8, as the fourth argument. Returns whether
// the kernel installed it; SIGKILL and SIGSTOP are refused by the kernel.
//
pub fn install_signal_handler(signal: u32) bool {
    if (signal == 0 or signal > 64) {
        return false;
    }
    var restorer: u64 = 0;
    if (builtin.cpu.arch == .x86_64) {
        restorer = @intFromPtr(&__signal_restorer);
    }
    const action: KernelSigaction = .{
        .handler = @intFromPtr(&__signal_handler),
        .flags = signal_flags,
        .restorer = restorer,
        .mask = 0,
    };
    const result = system_call(
        numbers.rt_sigaction,
        signal,
        @intFromPtr(&action),
        0,
        8,
        0,
        0,
    );
    return !is_error(result);
}

//
// The errno values the file functions below return without making a system call, and
// the one they compare a failed call against: ENOENT, EINTR, EBADF, ENOMEM, EINVAL,
// ENFILE, ERANGE, ENAMETOOLONG and ENOSYS. The kernel reports the same numbers for the
// calls it refuses, so a caller sees one set of numbers.
//
pub const error_no_entry: i32 = 2;
pub const error_interrupted: i32 = 4;
pub const error_bad_descriptor: i32 = 9;
pub const error_no_memory: i32 = 12;
pub const error_invalid_argument: i32 = 22;
pub const error_too_many_open_files_in_system: i32 = 23;
pub const error_range: i32 = 34;
pub const error_name_too_long: i32 = 36;
pub const error_not_supported: i32 = 38;

//
// The openat flag bits the file functions use, in the kernel's values: O_WRONLY, O_RDWR,
// O_CREAT, O_EXCL, O_TRUNC, O_APPEND, O_DIRECTORY, O_NOFOLLOW, O_CLOEXEC, O_DSYNC, O_SYNC
// and O_PATH. O_RDONLY is zero, so it needs no constant. O_SYNC holds the O_DSYNC bit as
// well, as the kernel defines it. O_DIRECTORY and O_NOFOLLOW differ between the two
// architectures: aarch64 moves them down to make room for O_DIRECT and O_LARGEFILE, so
// the x86_64 values there would mean O_DIRECT and O_LARGEFILE and fail with EINVAL.
//
pub const open_write_only: u64 = 0o1;
pub const open_read_write: u64 = 0o2;
pub const open_create: u64 = 0o100;
pub const open_exclusive: u64 = 0o200;
pub const open_truncate: u64 = 0o1000;
pub const open_append: u64 = 0o2000;
pub const open_directory: u64 = switch (builtin.cpu.arch) {
    .aarch64 => 0o40000,
    else => 0o200000,
};
pub const open_nofollow: u64 = switch (builtin.cpu.arch) {
    .aarch64 => 0o100000,
    else => 0o400000,
};
pub const open_close_on_exec: u64 = 0o2000000;
pub const open_data_sync: u64 = 0o10000;
pub const open_sync: u64 = 0o4010000;
pub const open_path_only: u64 = 0o10000000;

//
// The at flag bits the file functions use: AT_SYMLINK_NOFOLLOW, AT_REMOVEDIR and
// AT_EMPTY_PATH, in the kernel's values. AT_FDCWD is at_current_directory above.
//
pub const at_symlink_nofollow: u64 = 0x100;
pub const at_remove_directory: u64 = 0x200;
pub const at_empty_path: u64 = 0x1000;

//
// The most bytes one read or write call moves, 0x7ffff000, the limit the kernel applies
// to a single call. A longer buffer is cut to this length for one call.
//
pub const file_transfer_length_max: u64 = 0x7ffff000;

//
// Copies `path` into `buffer` with a zero byte after it for a system call. Returns null
// when the copy is ready, or the errno that refuses the path: ENAMETOOLONG when it does
// not fit with its zero byte and ENOENT when it is empty or holds a zero byte, which is
// what the kernel reports for an empty path and what a zero byte would cut short.
//
pub fn __file_path(path: []const u8, buffer: []u8) ?i32 {
    assert(buffer.len == platform.file_path_buffer_length);
    assert(path.len < (1 << 32));
    if (path.len >= buffer.len) {
        return error_name_too_long;
    }
    if (path.len == 0) {
        return error_no_entry;
    }
    if (std.mem.indexOfScalar(u8, path, 0) != null) {
        return error_no_entry;
    }
    @memcpy(buffer[0..path.len], path);
    buffer[path.len] = 0;
    assert(buffer[path.len] == 0);
    return null;
}

//
// Makes a system call for a file function and makes it again when a signal interrupted
// it, up to a thousand times, so EINTR reaches the caller only when signals keep
// arriving. Closing is not done through here, because a close a signal interrupts may
// or may not have closed the descriptor and making it again could close a descriptor
// another part of the program opened in between.
//
pub fn __file_call(
    number: u64,
    first: u64,
    second: u64,
    third: u64,
    fourth: u64,
    fifth: u64,
    sixth: u64,
) u64 {
    var attempts: u32 = 0;
    while (attempts < 1000) {
        const result = system_call(number, first, second, third, fourth, fifth, sixth);
        if (!is_error(result)) {
            return result;
        }
        if (error_number(result) != error_interrupted) {
            return result;
        }
        attempts += 1;
    }
    assert(attempts == 1000);
    return @bitCast(@as(i64, -error_interrupted));
}

//
// Returns zero for a system call result that worked, or the errno of one that failed,
// in the form the file functions return.
//
pub fn __file_result(result: u64) i32 {
    if (is_error(result)) {
        const errno_value = error_number(result);
        assert(errno_value > 0);
        return errno_value;
    }
    assert(result < (1 << 63));
    return 0;
}

//
// Returns the descriptor `fd` as the kernel takes it, or null when it is outside the
// range a descriptor can hold, so the caller reports EBADF instead of passing the
// kernel a value it would cut short.
//
pub fn __file_descriptor(fd: i64) ?u32 {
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
// Translates the file_open flags of platform.zig into openat flags, with O_CLOEXEC
// always set so a child process never inherits the descriptor. Returns null for a flag
// bit the interface does not define, for neither reading nor writing, and for exclusive
// without create, which POSIX leaves undefined and the caller must not ask for.
//
pub fn __file_open_flags(flags: u32) ?u64 {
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
    var translated: u64 = open_close_on_exec;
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
// The reading state of one open directory: the descriptor it belongs to, the getdents64
// buffer the kernel filled, how much of it is in use and where the next entry starts.
// A descriptor of -1 marks a free entry. The buffer is mapped when the directory is
// first read and given back when the descriptor closes, so an open directory that is
// never read costs no memory.
//
pub const DirectorySlot = struct {
    //
    // The descriptor of the directory, or -1 when the entry is free.
    //
    descriptor: i64,

    //
    // The mapped getdents64 buffer, or null before the first read.
    //
    buffer: ?[*]u8,

    //
    // How many bytes of the buffer the last getdents64 call filled.
    //
    buffer_length: u32,

    //
    // Where the next entry starts in the buffer.
    //
    buffer_offset: u32,
};

//
// How many directories can be read at once. The table is a global because the file
// interface passes only the descriptor between calls, with nowhere to keep the reading
// state of each directory; the state belongs to the descriptor, and a program has one
// set of descriptors. Thirty-two is far past the directories node:fs reads at once in
// one call stack, and opening one more directory for reading fails with ENFILE rather
// than losing entries.
//
pub const directory_slot_count: u32 = 32;

//
// The size of each getdents64 buffer. A directory entry is at most a 255-byte name and
// a 19-byte header, so 8192 bytes hold many entries per call and any single entry.
//
pub const directory_buffer_length: u64 = 8192;

//
// The directory reading table, one entry per directory being read.
//
pub var directory_slots: [directory_slot_count]DirectorySlot = [_]DirectorySlot{.{
    .descriptor = -1,
    .buffer = null,
    .buffer_length = 0,
    .buffer_offset = 0,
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
    slot.buffer = null;
    slot.buffer_length = 0;
    slot.buffer_offset = 0;
    assert(slot.descriptor == fd);
    return slot;
}

//
// Gives back the reading state kept for descriptor `fd`, unmapping its buffer, when
// there is any. Closing a descriptor calls it, so a descriptor number the kernel gives
// out again starts with no state of the directory that held it before.
//
pub fn __directory_slot_release(fd: i64) void {
    assert(fd >= 0);
    const slot = __directory_slot(fd, false) orelse return;
    if (slot.buffer) |buffer| {
        unmap(buffer, directory_buffer_length);
    }
    slot.descriptor = -1;
    slot.buffer = null;
    slot.buffer_length = 0;
    slot.buffer_offset = 0;
    assert(slot.descriptor == -1);
}

//
// Opens the file or directory at `path` with openat, as platform.file_open describes.
// Opening a directory also reserves its reading state, and the open fails with ENFILE
// when every entry of the table is in use.
//
pub fn file_open(path: []const u8, flags: u32, mode: u32, out_fd: *i64) i32 {
    assert(path.len < (1 << 32));
    const translated = __file_open_flags(flags) orelse return error_invalid_argument;
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.openat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        translated,
        mode & 0o7777,
        0,
        0,
    );
    if (is_error(result)) {
        return error_number(result);
    }
    assert(result < (1 << 31));
    const descriptor: i64 = @intCast(result);
    if (flags & platform.file_open_directory != 0) {
        if (__directory_slot(descriptor, true) == null) {
            _ = system_call(numbers.close, result, 0, 0, 0, 0, 0);
            return error_too_many_open_files_in_system;
        }
    }
    out_fd.* = descriptor;
    assert(out_fd.* >= 0);
    return 0;
}

//
// Closes descriptor `fd` with close, giving back any directory reading state first, as
// platform.file_close describes. The close is made once, for the reason __file_call
// gives.
//
pub fn file_close(fd: i64) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    __directory_slot_release(fd);
    const result = system_call(numbers.close, descriptor, 0, 0, 0, 0, 0);
    return __file_result(result);
}

//
// Reads from descriptor `fd` with read, or with pread64 at `position`, as
// platform.file_read describes.
//
pub fn file_read(fd: i64, buffer: []u8, position: i64, out_count: *u32) i32 {
    assert(buffer.len < (1 << 32));
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    if (position < -1) {
        return error_invalid_argument;
    }
    var wanted: u64 = buffer.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    var result: u64 = 0;
    if (position == -1) {
        result = __file_call(
            numbers.read,
            descriptor,
            @intFromPtr(buffer.ptr),
            wanted,
            0,
            0,
            0,
        );
    } else {
        result = __file_call(
            numbers.pread64,
            descriptor,
            @intFromPtr(buffer.ptr),
            wanted,
            @bitCast(position),
            0,
            0,
        );
    }
    if (is_error(result)) {
        return error_number(result);
    }
    assert(result <= wanted);
    out_count.* = @intCast(result);
    return 0;
}

//
// Writes to descriptor `fd` with write, or with pwrite64 at `position`, as
// platform.file_write describes.
//
pub fn file_write(fd: i64, bytes: []const u8, position: i64, out_count: *u32) i32 {
    assert(bytes.len < (1 << 32));
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    if (position < -1) {
        return error_invalid_argument;
    }
    var wanted: u64 = bytes.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    var result: u64 = 0;
    if (position == -1) {
        result = __file_call(
            numbers.write,
            descriptor,
            @intFromPtr(bytes.ptr),
            wanted,
            0,
            0,
            0,
        );
    } else {
        result = __file_call(
            numbers.pwrite64,
            descriptor,
            @intFromPtr(bytes.ptr),
            wanted,
            @bitCast(position),
            0,
            0,
        );
    }
    if (is_error(result)) {
        return error_number(result);
    }
    assert(result <= wanted);
    out_count.* = @intCast(result);
    return 0;
}

//
// One time of a statx result: whole seconds and the nanoseconds past them, with the
// padding the kernel lays out after them.
//
pub const StatxTimestamp = extern struct {
    //
    // Whole seconds since the epoch.
    //
    seconds: i64,

    //
    // Nanoseconds past the seconds.
    //
    nanoseconds: i32,

    //
    // Padding the kernel keeps at zero.
    //
    reserved: i32,
};

//
// The struct statx the statx system call fills, as the kernel lays it out in
// include/uapi/linux/stat.h. The mask records which fields the file system reported,
// and the birth time is the one that can be missing. The device numbers come as a major and a
// minor number each, for the file's device and for a device file itself.
//
pub const Statx = extern struct {
    //
    // Which fields were reported, the STATX_ bits.
    //
    mask: u32,

    //
    // The block size for input and output.
    //
    blksize: u32,

    //
    // File attributes, which this interface does not report.
    //
    attributes: u64,

    //
    // How many hard links name the file.
    //
    nlink: u32,

    //
    // The user id of the owner.
    //
    uid: u32,

    //
    // The group id of the owner.
    //
    gid: u32,

    //
    // The file type bits and permission bits.
    //
    mode: u16,

    //
    // Padding the kernel keeps at zero.
    //
    spare_zero: u16,

    //
    // The inode number.
    //
    ino: u64,

    //
    // The size of the file in bytes.
    //
    size: u64,

    //
    // How many 512-byte blocks the file uses.
    //
    blocks: u64,

    //
    // Which attributes the file system supports, not reported here.
    //
    attributes_mask: u64,

    //
    // The last access time.
    //
    atime: StatxTimestamp,

    //
    // The creation time, when the mask holds the birth time bit.
    //
    btime: StatxTimestamp,

    //
    // The last status change time.
    //
    ctime: StatxTimestamp,

    //
    // The last modification time.
    //
    mtime: StatxTimestamp,

    //
    // The major number of the device a device file names.
    //
    rdev_major: u32,

    //
    // The minor number of the device a device file names.
    //
    rdev_minor: u32,

    //
    // The major number of the device the file is on.
    //
    dev_major: u32,

    //
    // The minor number of the device the file is on.
    //
    dev_minor: u32,

    //
    // The mount id, not reported here.
    //
    mount_id: u64,

    //
    // Direct input and output alignment, not reported here.
    //
    dio_memory_alignment: u32,

    //
    // Direct input and output offset alignment, not reported here.
    //
    dio_offset_alignment: u32,

    //
    // Padding the kernel keeps at zero for fields it adds later.
    //
    spare: [12]u64,
};

comptime {
    assert(@sizeOf(StatxTimestamp) == 16);
    assert(@sizeOf(Statx) == 256);
    assert(@offsetOf(Statx, "atime") == 64);
    assert(@offsetOf(Statx, "rdev_major") == 128);
}

//
// The statx mask the file functions ask for: STATX_BASIC_STATS, the fields a stat call
// reports, with STATX_BTIME for the creation time. The value is 0x07ff with 0x0800.
//
pub const statx_mask_wanted: u32 = 0x0fff;

//
// The STATX_BTIME bit of a statx mask, set when the file system reported a creation
// time.
//
pub const statx_mask_birthtime: u32 = 0x0800;

//
// Encodes a device major and minor number into the device number form a stat call
// reports, the encoding the kernel's makedev uses: the low twelve bits of the major and
// the low eight bits of the minor in the low sixteen bits, then the rest of the minor
// and the rest of the major above them.
//
pub fn __file_device_number(major: u32, minor: u32) u64 {
    const major_low: u64 = major & 0xfff;
    const minor_low: u64 = minor & 0xff;
    const minor_high: u64 = minor & ~@as(u32, 0xff);
    const major_high: u64 = major & ~@as(u32, 0xfff);
    const encoded = (major_low << 8) | minor_low | (minor_high << 12) | (major_high << 32);
    assert(encoded & 0xff == minor_low);
    return encoded;
}

//
// Fills `out` from a statx result `raw`, converting the device numbers and the times
// into the form platform.FileStat holds. The size is cut to the range an i64 holds,
// which no file the kernel reports passes.
//
pub fn __file_stat_from_statx(raw: *const Statx, out: *platform.FileStat) void {
    assert(raw.blksize <= std.math.maxInt(i64));
    var size: i64 = std.math.maxInt(i64);
    if (raw.size <= std.math.maxInt(i64)) {
        size = @intCast(raw.size);
    }
    var blocks: i64 = std.math.maxInt(i64);
    if (raw.blocks <= std.math.maxInt(i64)) {
        blocks = @intCast(raw.blocks);
    }
    out.* = .{
        .dev = __file_device_number(raw.dev_major, raw.dev_minor),
        .ino = raw.ino,
        .mode = raw.mode,
        .nlink = raw.nlink,
        .uid = raw.uid,
        .gid = raw.gid,
        .rdev = __file_device_number(raw.rdev_major, raw.rdev_minor),
        .size = size,
        .blksize = raw.blksize,
        .blocks = blocks,
        .atime_ns = platform.nanoseconds_from_timespec(raw.atime.seconds, raw.atime.nanoseconds),
        .mtime_ns = platform.nanoseconds_from_timespec(raw.mtime.seconds, raw.mtime.nanoseconds),
        .ctime_ns = platform.nanoseconds_from_timespec(raw.ctime.seconds, raw.ctime.nanoseconds),
        .birthtime_ns = platform.nanoseconds_from_timespec(
            raw.btime.seconds,
            raw.btime.nanoseconds,
        ),
        .has_birthtime = raw.mask & statx_mask_birthtime != 0,
    };
    assert(out.mode == raw.mode);
    assert(out.ino == raw.ino);
}

//
// Fills `out` with the status of the file at `path` with statx, as
// platform.file_stat_path describes.
//
pub fn file_stat_path(path: []const u8, follow: bool, out: *platform.FileStat) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    var flags: u64 = 0;
    if (!follow) {
        flags = at_symlink_nofollow;
    }
    var raw: Statx = std.mem.zeroes(Statx);
    const result = __file_call(
        numbers.statx,
        at_current_directory,
        @intFromPtr(&path_buffer),
        flags,
        statx_mask_wanted,
        @intFromPtr(&raw),
        0,
    );
    if (is_error(result)) {
        return error_number(result);
    }
    __file_stat_from_statx(&raw, out);
    assert(out.mode != 0);
    return 0;
}

//
// Fills `out` with the status of the open file `fd` names with statx and an empty path,
// as platform.file_stat_fd describes.
//
pub fn file_stat_fd(fd: i64, out: *platform.FileStat) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const empty_path: [*:0]const u8 = "";
    var raw: Statx = std.mem.zeroes(Statx);
    const result = __file_call(
        numbers.statx,
        descriptor,
        @intFromPtr(empty_path),
        at_empty_path,
        statx_mask_wanted,
        @intFromPtr(&raw),
        0,
    );
    if (is_error(result)) {
        return error_number(result);
    }
    __file_stat_from_statx(&raw, out);
    assert(out.mode != 0);
    return 0;
}

//
// Checks access to the file at `path` with faccessat, as platform.file_access
// describes. A mode bit outside existence, reading, writing and executing is EINVAL,
// which faccessat would also report.
//
pub fn file_access(path: []const u8, mode: u32) i32 {
    assert(path.len < (1 << 32));
    if (mode & ~@as(u32, 7) != 0) {
        return error_invalid_argument;
    }
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.faccessat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        mode,
        0,
        0,
        0,
    );
    return __file_result(result);
}

//
// Makes the directory at `path` with mkdirat, as platform.file_mkdir describes.
//
pub fn file_mkdir(path: []const u8, mode: u32) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.mkdirat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        mode & 0o7777,
        0,
        0,
        0,
    );
    return __file_result(result);
}

//
// Removes the empty directory at `path` with unlinkat and AT_REMOVEDIR, as
// platform.file_rmdir describes.
//
pub fn file_rmdir(path: []const u8) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.unlinkat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        at_remove_directory,
        0,
        0,
        0,
    );
    return __file_result(result);
}

//
// Removes the file or symbolic link at `path` with unlinkat, as platform.file_unlink
// describes.
//
pub fn file_unlink(path: []const u8) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.unlinkat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        0,
        0,
        0,
        0,
    );
    return __file_result(result);
}

//
// Renames `old_path` to `new_path` with renameat, as platform.file_rename describes.
//
pub fn file_rename(old_path: []const u8, new_path: []const u8) i32 {
    assert(old_path.len < (1 << 32));
    assert(new_path.len < (1 << 32));
    var old_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(old_path, &old_buffer)) |errno_value| {
        return errno_value;
    }
    var new_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(new_path, &new_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.renameat,
        at_current_directory,
        @intFromPtr(&old_buffer),
        at_current_directory,
        @intFromPtr(&new_buffer),
        0,
        0,
    );
    return __file_result(result);
}

//
// Makes `new_path` a hard link to the file at `old_path` with linkat, as
// platform.file_link describes. The link is made to the file itself, following a
// symbolic link at old_path, as link does.
//
pub fn file_link(old_path: []const u8, new_path: []const u8) i32 {
    assert(old_path.len < (1 << 32));
    assert(new_path.len < (1 << 32));
    var old_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(old_path, &old_buffer)) |errno_value| {
        return errno_value;
    }
    var new_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(new_path, &new_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.linkat,
        at_current_directory,
        @intFromPtr(&old_buffer),
        at_current_directory,
        @intFromPtr(&new_buffer),
        0,
        0,
    );
    return __file_result(result);
}

//
// Makes the symbolic link at `path` pointing at `target` with symlinkat, as
// platform.file_symlink describes. The target is stored as written, so it goes through
// the same path checks: a target with a zero byte or past the buffer length is refused,
// and an empty target is ENOENT, as the kernel reports it.
//
pub fn file_symlink(target: []const u8, path: []const u8, is_directory: bool) i32 {
    assert(target.len < (1 << 32));
    assert(path.len < (1 << 32));
    _ = is_directory;
    var target_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(target, &target_buffer)) |errno_value| {
        return errno_value;
    }
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.symlinkat,
        @intFromPtr(&target_buffer),
        at_current_directory,
        @intFromPtr(&path_buffer),
        0,
        0,
        0,
    );
    return __file_result(result);
}

//
// Copies `source` into the caller's `buffer` and writes its length to `out_length`, or
// fails with ERANGE and the length the source needs in out_length when it does not fit.
// The readlink and realpath functions read into their own buffer first, so the length
// they report is the whole length and not the part that fit.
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
// Writes the target of the symbolic link at `path` with readlinkat, as
// platform.file_readlink describes. The target is read into a buffer of the path length
// first; a target that fills it is ENAMETOOLONG, because readlinkat cannot tell a
// target of exactly that length from one it cut short, and no target a path can hold
// is that long.
//
pub fn file_readlink(path: []const u8, buffer: []u8, out_length: *u32) i32 {
    assert(path.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    var target_buffer: [platform.file_path_buffer_length]u8 = undefined;
    const result = __file_call(
        numbers.readlinkat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        @intFromPtr(&target_buffer),
        target_buffer.len,
        0,
        0,
    );
    if (is_error(result)) {
        return error_number(result);
    }
    if (result >= target_buffer.len) {
        return error_name_too_long;
    }
    assert(result < target_buffer.len);
    return __file_copy_path_result(target_buffer[0..result], buffer, out_length);
}

//
// Writes the resolved absolute path of `path`, as platform.file_realpath describes.
// The file is opened with O_PATH, which follows symbolic links and needs no permission
// on the file itself, and the kernel's own name for the open file is read from
// /proc/self/fd, which is the resolved path. The suffix the kernel adds to the name
// of a file removed after the open is dropped, as executable_path drops it.
//
pub fn file_realpath(path: []const u8, buffer: []u8, out_length: *u32) i32 {
    assert(path.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    const opened = __file_call(
        numbers.openat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        open_path_only | open_close_on_exec,
        0,
        0,
        0,
    );
    if (is_error(opened)) {
        return error_number(opened);
    }
    assert(opened < (1 << 31));
    defer {
        _ = system_call(numbers.close, opened, 0, 0, 0, 0, 0);
    }
    var link_buffer: [64]u8 = undefined;
    const link_path = __proc_descriptor_path(@intCast(opened), &link_buffer);
    var resolved_buffer: [platform.file_path_buffer_length]u8 = undefined;
    const result = __file_call(
        numbers.readlinkat,
        at_current_directory,
        @intFromPtr(link_path.ptr),
        @intFromPtr(&resolved_buffer),
        resolved_buffer.len,
        0,
        0,
    );
    if (is_error(result)) {
        return error_number(result);
    }
    if (result >= resolved_buffer.len) {
        return error_name_too_long;
    }
    var length: u32 = @intCast(result);
    const deleted = " (deleted)";
    if (length > deleted.len) {
        if (std.mem.eql(u8, resolved_buffer[length - deleted.len .. length], deleted)) {
            length -= @intCast(deleted.len);
        }
    }
    assert(length > 0);
    assert(resolved_buffer[0] == '/');
    return __file_copy_path_result(resolved_buffer[0..length], buffer, out_length);
}

//
// Writes "/proc/self/fd/<descriptor>" with its zero byte into `buffer`, which must hold
// 64 bytes, and returns it without the zero byte, for file_realpath to read the link
// of. The descriptor is written in decimal by write_decimal, which writes at most three
// digits, so the digits are written here in a loop over the whole number.
//
pub fn __proc_descriptor_path(descriptor: u32, buffer: []u8) []u8 {
    assert(buffer.len >= 64);
    const prefix = "/proc/self/fd/";
    @memcpy(buffer[0..prefix.len], prefix);
    var digits: [10]u8 = undefined;
    var count: u32 = 0;
    var remaining = descriptor;
    while (true) {
        digits[count] = @intCast('0' + remaining % 10);
        count += 1;
        remaining /= 10;
        if (remaining == 0) {
            break;
        }
    }
    var written: u32 = @intCast(prefix.len);
    var index: u32 = 0;
    while (index < count) {
        buffer[written] = digits[count - 1 - index];
        written += 1;
        index += 1;
    }
    buffer[written] = 0;
    assert(buffer[written] == 0);
    return buffer[0..written];
}

//
// Sets the permission bits of the file at `path` with fchmodat, as platform.file_chmod
// describes. Without following a symbolic link there is no Linux call for the link's
// own bits, and fchmodat with AT_SYMLINK_NOFOLLOW fails with ENOTSUP on Linux, so
// ENOSYS is reported without the call, as node reports lchmod there.
//
pub fn file_chmod(path: []const u8, mode: u32, follow: bool) i32 {
    assert(path.len < (1 << 32));
    if (!follow) {
        return error_not_supported;
    }
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.fchmodat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        mode & 0o7777,
        0,
        0,
        0,
    );
    return __file_result(result);
}

//
// Sets the permission bits of the open file `fd` names with fchmod, as
// platform.file_fchmod describes.
//
pub fn file_fchmod(fd: i64, mode: u32) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const result = __file_call(numbers.fchmod, descriptor, mode & 0o7777, 0, 0, 0, 0);
    return __file_result(result);
}

//
// Returns an owner id in the form the chown calls take: -1, which leaves the owner as
// it is, becomes the all-ones uid_t, and an id in the range a uid_t holds is itself.
// Returns null for any other value, so the caller reports EINVAL.
//
pub fn __file_owner_id(id: i64) ?u64 {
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
// Sets the owner of the file at `path` with fchownat, as platform.file_chown describes.
//
pub fn file_chown(path: []const u8, uid: i64, gid: i64, follow: bool) i32 {
    assert(path.len < (1 << 32));
    const user = __file_owner_id(uid) orelse return error_invalid_argument;
    const group = __file_owner_id(gid) orelse return error_invalid_argument;
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    var flags: u64 = 0;
    if (!follow) {
        flags = at_symlink_nofollow;
    }
    const result = __file_call(
        numbers.fchownat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        user,
        group,
        flags,
        0,
    );
    return __file_result(result);
}

//
// Sets the owner of the open file `fd` names with fchown, as platform.file_fchown
// describes.
//
pub fn file_fchown(fd: i64, uid: i64, gid: i64) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const user = __file_owner_id(uid) orelse return error_invalid_argument;
    const group = __file_owner_id(gid) orelse return error_invalid_argument;
    const result = __file_call(numbers.fchown, descriptor, user, group, 0, 0, 0);
    return __file_result(result);
}

//
// Cuts the file at `path` to `length` bytes with truncate, as
// platform.file_truncate_path describes.
//
pub fn file_truncate_path(path: []const u8, length: i64) i32 {
    assert(path.len < (1 << 32));
    if (length < 0) {
        return error_invalid_argument;
    }
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    const result = __file_call(
        numbers.truncate,
        @intFromPtr(&path_buffer),
        @bitCast(length),
        0,
        0,
        0,
        0,
    );
    return __file_result(result);
}

//
// Cuts the open file `fd` names to `length` bytes with ftruncate, as
// platform.file_ftruncate describes.
//
pub fn file_ftruncate(fd: i64, length: i64) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    if (length < 0) {
        return error_invalid_argument;
    }
    const result = __file_call(
        numbers.ftruncate,
        descriptor,
        @bitCast(length),
        0,
        0,
        0,
        0,
    );
    return __file_result(result);
}

//
// Builds the two timespec values utimensat takes from the access and modification
// times in nanoseconds, in that order.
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
// describes.
//
pub fn file_utimes(path: []const u8, atime_ns: i64, mtime_ns: i64, follow: bool) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    var flags: u64 = 0;
    if (!follow) {
        flags = at_symlink_nofollow;
    }
    const times = __file_timespecs(atime_ns, mtime_ns);
    const result = __file_call(
        numbers.utimensat,
        at_current_directory,
        @intFromPtr(&path_buffer),
        @intFromPtr(&times),
        flags,
        0,
        0,
    );
    return __file_result(result);
}

//
// Sets the times of the open file `fd` names with utimensat and a null path, as
// platform.file_futimes describes.
//
pub fn file_futimes(fd: i64, atime_ns: i64, mtime_ns: i64) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    const times = __file_timespecs(atime_ns, mtime_ns);
    const result = __file_call(
        numbers.utimensat,
        descriptor,
        0,
        @intFromPtr(&times),
        0,
        0,
        0,
    );
    return __file_result(result);
}

//
// Writes the data of the open file `fd` names through with fsync, or with fdatasync
// when only the data must go through, as platform.file_fsync describes.
//
pub fn file_fsync(fd: i64, data_only: bool) i32 {
    const descriptor = __file_descriptor(fd) orelse return error_bad_descriptor;
    var number = numbers.fsync;
    if (data_only) {
        number = numbers.fdatasync;
    }
    const result = __file_call(number, descriptor, 0, 0, 0, 0, 0);
    return __file_result(result);
}

//
// One entry read from a getdents64 buffer: how many bytes its record uses, the entry
// name inside the record and the type bits of the entry. The name borrows the buffer.
//
pub const DirectoryRecord = struct {
    //
    // How many bytes the whole record uses, header, name and padding together.
    //
    record_length: u32,

    //
    // The entry name, without its zero byte.
    //
    name: []const u8,

    //
    // The file type bits of the entry, or zero when the kernel reported no type.
    //
    type_mode: u32,
};

//
// Reads the getdents64 record at the start of `bytes`, which is the part of the buffer
// the kernel filled that has not been read yet, and returns it, or null when the bytes
// do not hold a whole record: a record is an inode number, an offset, a two-byte record
// length, a type byte and the name with its zero byte, 19 bytes of header and name
// together at the least. The name length is read from the zero byte, because the record
// length is padded past it.
//
pub fn __directory_record(bytes: []const u8) ?DirectoryRecord {
    assert(bytes.len < (1 << 32));
    if (bytes.len < 19) {
        return null;
    }
    const record_length = std.mem.readInt(u16, bytes[16..18], .little);
    if (record_length < 19) {
        return null;
    }
    if (record_length > bytes.len) {
        return null;
    }
    const record = bytes[0..record_length];
    const name_end = std.mem.indexOfScalar(u8, record[19..], 0) orelse return null;
    assert(name_end < record.len - 19);
    return .{
        .record_length = record_length,
        .name = record[19 .. 19 + name_end],
        .type_mode = platform.directory_type_mode(record[18]),
    };
}

//
// Reads one entry of the directory `fd` names with getdents64, as
// platform.file_read_directory describes. Entries the kernel returns are kept in the
// directory's buffer until they are all read, so one call to the kernel serves many
// entries. A descriptor that was not opened as a directory gets its reading state here,
// and getdents64 refuses it with ENOTDIR.
//
pub fn file_read_directory(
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
    if (slot.buffer == null) {
        slot.buffer = map(directory_buffer_length) orelse return error_no_memory;
        slot.buffer_length = 0;
        slot.buffer_offset = 0;
    }
    const buffer = slot.buffer.?;
    var skipped: u32 = 0;
    while (skipped < 1000000) {
        if (slot.buffer_offset >= slot.buffer_length) {
            const result = __file_call(
                numbers.getdents64,
                descriptor,
                @intFromPtr(buffer),
                directory_buffer_length,
                0,
                0,
                0,
            );
            if (is_error(result)) {
                return error_number(result);
            }
            if (result == 0) {
                out_done.* = true;
                return 0;
            }
            assert(result <= directory_buffer_length);
            slot.buffer_length = @intCast(result);
            slot.buffer_offset = 0;
        }
        const remaining = buffer[slot.buffer_offset..slot.buffer_length];
        const record = __directory_record(remaining) orelse {
            slot.buffer_offset = slot.buffer_length;
            continue;
        };
        if (std.mem.eql(u8, record.name, ".") or std.mem.eql(u8, record.name, "..")) {
            slot.buffer_offset += record.record_length;
            skipped += 1;
            continue;
        }
        out_entry.name_length = @intCast(record.name.len);
        out_entry.type_mode = record.type_mode;
        if (record.name.len > name_buffer.len) {
            return error_range;
        }
        @memcpy(name_buffer[0..record.name.len], record.name);
        slot.buffer_offset += record.record_length;
        assert(slot.buffer_offset <= slot.buffer_length);
        return 0;
    }
    assert(skipped == 1000000);
    return error_invalid_argument;
}

//
// The struct statfs the statfs system call fills, as the kernel lays it out. The counts
// are in units of the block size. The fields after the free file count are not reported
// by this interface.
//
pub const Statfs = extern struct {
    //
    // The file system type number.
    //
    type: i64,

    //
    // The block size the counts are in.
    //
    block_size: i64,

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
    // The longest name the file system holds.
    //
    name_length_max: i64,

    //
    // The fragment size.
    //
    fragment_size: i64,

    //
    // The mount flags.
    //
    flags: i64,

    //
    // Padding the kernel keeps at zero.
    //
    spare: [4]i64,
};

comptime {
    assert(@sizeOf(Statfs) == 120);
}

//
// Returns `value` as an i64 count, cut to the largest i64 when the kernel reported more
// than an i64 holds, for the statfs counts.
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
pub fn file_statfs(path: []const u8, out: *platform.StatFs) i32 {
    assert(path.len < (1 << 32));
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    if (__file_path(path, &path_buffer)) |errno_value| {
        return errno_value;
    }
    var raw: Statfs = std.mem.zeroes(Statfs);
    const result = __file_call(
        numbers.statfs,
        @intFromPtr(&path_buffer),
        @intFromPtr(&raw),
        0,
        0,
        0,
        0,
    );
    if (is_error(result)) {
        return error_number(result);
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
    _ = @import("platform-linux.test.zig");
}
