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
    getgroups: u64,
    setgroups: u64,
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
    sendto: u64,
    recvfrom: u64,
    ppoll: u64,
    clone: u64,
    execve: u64,
    pipe2: u64,
    dup2_or_dup3: u64,
    fcntl: u64,
    setsid: u64,
    wait4: u64,
    socketpair: u64,
    rt_sigprocmask: u64,
    bind: u64,
    listen: u64,
    accept4: u64,
    connect: u64,
    setsockopt: u64,
    getsockopt: u64,
    shutdown: u64,
    getsockname: u64,
    getpeername: u64,
    prlimit64: u64,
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
    .getgroups = 115,
    .setgroups = 116,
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
    .sendto = 44,
    .recvfrom = 45,
    .ppoll = 271,
    .clone = 56,
    .execve = 59,
    .pipe2 = 293,
    .dup2_or_dup3 = 33,
    .fcntl = 72,
    .setsid = 112,
    .wait4 = 61,
    .socketpair = 53,
    .rt_sigprocmask = 14,
    .bind = 49,
    .listen = 50,
    .accept4 = 288,
    .connect = 42,
    .setsockopt = 54,
    .getsockopt = 55,
    .shutdown = 48,
    .getsockname = 51,
    .getpeername = 52,
    .prlimit64 = 302,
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
    .getgroups = 158,
    .setgroups = 159,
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
    .sendto = 206,
    .recvfrom = 207,
    .ppoll = 73,
    .clone = 220,
    .execve = 221,
    .pipe2 = 59,
    .dup2_or_dup3 = 24,
    .fcntl = 25,
    .setsid = 157,
    .wait4 = 260,
    .socketpair = 199,
    .rt_sigprocmask = 135,
    .bind = 200,
    .listen = 201,
    .accept4 = 242,
    .connect = 203,
    .setsockopt = 208,
    .getsockopt = 209,
    .shutdown = 210,
    .getsockname = 204,
    .getpeername = 205,
    .prlimit64 = 261,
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
// Writes `bytes` to a file descriptor, calling write again for the rest after a short write or an
// interrupted one. Returns zero, or the negative errno of the write that failed.
//
pub fn write(descriptor: u32, bytes: []const u8) i32 {
    assert(descriptor < (1 << 31));
    var remaining = bytes;
    while (remaining.len > 0) {
        const result = system_call(numbers.write, descriptor, @intFromPtr(remaining.ptr), remaining.len, 0, 0, 0);
        if (is_error(result)) {
            if (error_number(result) == error_interrupted) {
                continue;
            }
            return -error_number(result);
        }
        assert(result > 0);
        remaining = remaining[result..];
    }
    return 0;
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
// libuv's uv__slurp (src/unix/core.c): opens `path` read-only and close-on-exec, reads it
// with one read of at most buffer.len - 1 bytes, retried while the read is interrupted, and
// returns the bytes read, or null when the open or the read fails. libuv writes a NUL after
// the bytes; the slice's length stands for it here.
//
pub fn slurp(path: [*:0]const u8, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    const opened = system_call(numbers.openat, at_current_directory, @intFromPtr(path), open_read_only_close_on_exec, 0, 0, 0);
    if (is_error(opened)) {
        return null;
    }
    const descriptor: u32 = @intCast(opened);
    var result = system_call(numbers.read, descriptor, @intFromPtr(buffer.ptr), buffer.len - 1, 0, 0, 0);
    while (is_error(result) and 0 -% result == 4) {
        result = system_call(numbers.read, descriptor, @intFromPtr(buffer.ptr), buffer.len - 1, 0, 0, 0);
    }
    _ = system_call(numbers.close, descriptor, 0, 0, 0, 0, 0);
    if (is_error(result)) {
        return null;
    }
    assert(result < buffer.len);
    return buffer[0..@intCast(result)];
}

//
// The conversion of sscanf's "%" PRIu64, as glibc's strtoull makes it: white space is
// skipped, an optional sign read, then decimal digits, saturating at the largest u64, and a
// minus sign negates the result modulo 2^64. Returns null when no digit follows, where
// sscanf matches nothing.
//
pub fn scan_unsigned(text: []const u8) ?u64 {
    var index: usize = 0;
    while (index < text.len and std.ascii.isWhitespace(text[index])) {
        index += 1;
    }
    var negative = false;
    if (index < text.len and (text[index] == '+' or text[index] == '-')) {
        negative = text[index] == '-';
        index += 1;
    }
    if (index >= text.len or !std.ascii.isDigit(text[index])) {
        return null;
    }
    var value: u64 = 0;
    var saturated = false;
    while (index < text.len and std.ascii.isDigit(text[index])) {
        const times = @mulWithOverflow(value, 10);
        const plus = @addWithOverflow(times[0], text[index] - '0');
        if (times[1] != 0 or plus[1] != 0) {
            saturated = true;
        }
        value = plus[0];
        index += 1;
    }
    if (saturated) {
        return std.math.maxInt(u64);
    }
    if (negative) {
        return 0 -% value;
    }
    return value;
}

//
// libuv's uv__read_proc_meminfo (src/unix/linux.c): the value of the /proc/meminfo line
// `what` names, such as "MemAvailable:", in bytes, read from the first place the text holds
// `what`, or 0 when the file cannot be read, the text does not hold it or no number
// follows it.
//
pub fn read_proc_meminfo(what: []const u8) u64 {
    assert(what.len > 0);
    var buffer: [4096]u8 = undefined;
    const text = slurp("/proc/meminfo", &buffer) orelse return 0;
    const found = std.mem.indexOf(u8, text, what) orelse return 0;
    const rc = scan_unsigned(text[found + what.len ..]) orelse 0;
    return rc *% 1024;
}

//
// libuv's uv_get_free_memory on Linux: MemAvailable from /proc/meminfo, or sysinfo's free
// ram when that reads 0, or 0 when both fail.
//
pub fn free_memory() u64 {
    const rc = read_proc_meminfo("MemAvailable:");
    if (rc != 0) {
        return rc;
    }
    var info: Sysinfo = std.mem.zeroes(Sysinfo);
    if (read_sysinfo(&info)) {
        return info.free_ram *% info.memory_unit;
    }
    return 0;
}

//
// libuv's uv_get_total_memory on Linux: MemTotal from /proc/meminfo, or sysinfo's total ram
// when that reads 0, or 0 when both fail.
//
pub fn total_memory() u64 {
    const rc = read_proc_meminfo("MemTotal:");
    if (rc != 0) {
        return rc;
    }
    var info: Sysinfo = std.mem.zeroes(Sysinfo);
    if (read_sysinfo(&info)) {
        return info.total_ram *% info.memory_unit;
    }
    return 0;
}

//
// libuv's uv__read_uint64: the unsigned number at the start of the file `filename`, read
// into 32 bytes, the largest u64 for a file holding "max\n", as cgroup2 writes for no
// limit, or 0 when the file cannot be read or holds neither.
//
pub fn read_uint64(filename: [*:0]const u8) u64 {
    var buffer: [32]u8 = undefined;
    const text = slurp(filename, &buffer) orelse return 0;
    if (scan_unsigned(text)) |rc| {
        return rc;
    }
    if (std.mem.eql(u8, text, "max\n")) {
        return std.math.maxInt(u64);
    }
    return 0;
}

//
// libuv's uv__cgroup1_find_memory_controller: in the text of a cgroup1 /proc/self/cgroup,
// the mount path of the memory controller, without its leading slash, up to the end of its
// line, or null when no line names the memory controller.
//
pub fn cgroup1_find_memory_controller(text: []const u8) ?[]const u8 {
    var position = std.mem.indexOfScalar(u8, text, ':');
    while (position) |at| {
        if (std.mem.startsWith(u8, text[at..], ":memory:")) {
            break;
        }
        const line_end = std.mem.indexOfScalarPos(u8, text, at, '\n') orelse {
            position = null;
            break;
        };
        position = std.mem.indexOfScalarPos(u8, text, line_end, ':');
    }
    const at = position orelse return null;
    const start = @min(at + ":memory:/".len, text.len);
    const length = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
    return text[start..length];
}

//
// Formats `prefix`, `path` and `suffix` into `buffer` as libuv's snprintf into its
// 4097-byte filename does, cut short to fit with its NUL, and returns the NUL-ended name.
//
pub fn cgroup_filename(buffer: *[4097]u8, prefix: []const u8, path: []const u8, suffix: []const u8) [*:0]const u8 {
    var length: usize = 0;
    for ([_][]const u8{ prefix, path, suffix }) |part| {
        const room = buffer.len - 1 - length;
        const taken = @min(room, part.len);
        @memcpy(buffer[length .. length + taken], part[0..taken]);
        length += taken;
    }
    buffer[length] = 0;
    return buffer[0..length :0].ptr;
}

//
// The memory limits of a cgroup: memory.high and memory.max on cgroup2, the soft limit and
// the limit on cgroup1, the largest u64 for none and 0 for one that cannot be read.
//
pub const MemoryLimits = struct {
    //
    // The limit past which the kernel reclaims memory from the group.
    //
    high: u64,
    //
    // The hard limit of the group.
    //
    max: u64,
};

//
// libuv's uv__get_cgroup1_memory_limits: the limits of the memory controller the cgroup
// text names, or of the global controller when the named one is missing or cannot be read,
// with cgroup1's own "no limit", LONG_MAX rounded down to a page, read as the largest u64.
//
pub fn cgroup1_memory_limits(text: []const u8) MemoryLimits {
    var filename: [4097]u8 = undefined;
    var limits: MemoryLimits = .{ .high = 0, .max = 0 };
    var found = false;
    if (cgroup1_find_memory_controller(text)) |path| {
        limits.high = read_uint64(cgroup_filename(&filename, "/sys/fs/cgroup/memory/", path, "/memory.soft_limit_in_bytes"));
        limits.max = read_uint64(cgroup_filename(&filename, "/sys/fs/cgroup/memory/", path, "/memory.limit_in_bytes"));
        found = limits.high != 0 and limits.max != 0;
    }
    if (!found) {
        limits.high = read_uint64("/sys/fs/cgroup/memory/memory.soft_limit_in_bytes");
        limits.max = read_uint64("/sys/fs/cgroup/memory/memory.limit_in_bytes");
    }
    const cgroup1_max: u64 = @as(u64, std.math.maxInt(i64)) & ~(page_size() - 1);
    if (limits.high == cgroup1_max) {
        limits.high = std.math.maxInt(u64);
    }
    if (limits.max == cgroup1_max) {
        limits.max = std.math.maxInt(u64);
    }
    return limits;
}

//
// libuv's uv__get_cgroup2_memory_limits: memory.max and memory.high of the cgroup2 group
// whose path follows "0::/" in the cgroup text, up to the end of its line.
//
pub fn cgroup2_memory_limits(text: []const u8) MemoryLimits {
    var filename: [4097]u8 = undefined;
    const path = cgroup2_path(text);
    const max = read_uint64(cgroup_filename(&filename, "/sys/fs/cgroup/", path, "/memory.max"));
    const high = read_uint64(cgroup_filename(&filename, "/sys/fs/cgroup/", path, "/memory.high"));
    return .{ .high = high, .max = max };
}

//
// The group path of a cgroup2 /proc/self/cgroup text: what follows "0::/", up to the end of
// its line, as libuv's strcspn finds it.
//
pub fn cgroup2_path(text: []const u8) []const u8 {
    const start = @min("0::/".len, text.len);
    const length = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
    return text[start..length];
}

//
// Returns whether the cgroup text is cgroup2's single entry, which starts "0::/".
//
pub fn is_cgroup2(text: []const u8) bool {
    return std.mem.startsWith(u8, text, "0::/");
}

//
// libuv's uv__get_cgroup_constrained_memory: the lower of the group's two limits, or 0 when
// either cannot be read.
//
pub fn cgroup_constrained_memory(text: []const u8) u64 {
    const limits = if (is_cgroup2(text)) cgroup2_memory_limits(text) else cgroup1_memory_limits(text);
    if (limits.high == 0 or limits.max == 0) {
        return 0;
    }
    return @min(limits.high, limits.max);
}

//
// libuv's uv__get_rlimit_max_memory (src/unix/core.c): the lower of the soft RLIMIT_AS and
// RLIMIT_DATA limits that are not infinite, or 0 when neither is set. getrlimit is glibc's
// prlimit64 of the calling process.
//
pub fn rlimit_max_memory() u64 {
    var result: u64 = 0;
    if (read_soft_rlimit(9)) |value| {
        result = value;
    }
    if (read_soft_rlimit(2)) |value| {
        if (result == 0 or value < result) {
            result = value;
        }
    }
    return result;
}

//
// Returns the soft limit of `resource`, or null when getrlimit fails or the limit is
// RLIM_INFINITY.
//
pub fn read_soft_rlimit(resource: u64) ?u64 {
    var limits: [2]u64 = .{ 0, 0 };
    const result = system_call(numbers.prlimit64, 0, resource, 0, @intFromPtr(&limits), 0, 0);
    if (is_error(result)) {
        return null;
    }
    if (limits[0] == std.math.maxInt(u64)) {
        return null;
    }
    return limits[0];
}

//
// libuv's uv_get_constrained_memory on Linux: the lower of the cgroup's memory limit and the
// rlimit one, either alone when the other is 0, or 0 when there is neither.
//
pub fn constrained_memory() u64 {
    var buffer: [1024]u8 = undefined;
    var cgroup_limit: u64 = 0;
    if (slurp("/proc/self/cgroup", &buffer)) |text| {
        cgroup_limit = cgroup_constrained_memory(text);
    }
    const rlimit_limit = rlimit_max_memory();
    if (cgroup_limit == 0) {
        return rlimit_limit;
    }
    if (rlimit_limit == 0) {
        return cgroup_limit;
    }
    return @min(cgroup_limit, rlimit_limit);
}

//
// libuv's uv__get_cgroup1_current_memory: memory.usage_in_bytes of the memory controller the
// cgroup text names, or of the global controller when that reads 0.
//
pub fn cgroup1_current_memory(text: []const u8) u64 {
    var filename: [4097]u8 = undefined;
    if (cgroup1_find_memory_controller(text)) |path| {
        const current = read_uint64(cgroup_filename(&filename, "/sys/fs/cgroup/memory/", path, "/memory.usage_in_bytes"));
        if (current != 0) {
            return current;
        }
    }
    return read_uint64("/sys/fs/cgroup/memory/memory.usage_in_bytes");
}

//
// libuv's uv__get_cgroup2_current_memory: memory.current of the cgroup2 group.
//
pub fn cgroup2_current_memory(text: []const u8) u64 {
    var filename: [4097]u8 = undefined;
    return read_uint64(cgroup_filename(&filename, "/sys/fs/cgroup/", cgroup2_path(text), "/memory.current"));
}

//
// libuv's uv_get_available_memory on Linux: 0 when /proc/self/cgroup cannot be read; the
// free memory when the group has no limit or a limit above the total memory; otherwise the
// limit less the group's current use, or 0 when the use is past the limit.
//
pub fn available_memory() u64 {
    var buffer: [1024]u8 = undefined;
    const text = slurp("/proc/self/cgroup", &buffer) orelse return 0;
    const constrained = cgroup_constrained_memory(text);
    if (constrained == 0) {
        return free_memory();
    }
    const total = total_memory();
    if (constrained > total) {
        return free_memory();
    }
    const current = if (is_cgroup2(text)) cgroup2_current_memory(text) else cgroup1_current_memory(text);
    if (constrained < current) {
        return 0;
    }
    return constrained - current;
}

//
// sysconf(_SC_PAGESIZE) as glibc answers it: AT_PAGESZ from the auxiliary vector, read from
// /proc/self/auxv, or 4096 when it cannot be read.
//
pub fn page_size() u64 {
    var buffer: [4096]u8 = undefined;
    const text = read_file("/proc/self/auxv", &buffer) orelse return 4096;
    var offset: u32 = 0;
    while (offset + 16 <= text.len) {
        const kind = std.mem.readInt(u64, text[offset..][0..8], .little);
        const value = std.mem.readInt(u64, text[offset + 8 ..][0..8], .little);
        if (kind == 0) {
            break;
        }
        if (kind == 6 and value > 0) {
            return value;
        }
        offset += 16;
    }
    return 4096;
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
// Walks the entries of a starting environment source in order, each "NAME=value" text, as
// environment_source_entry numbers them. Reading entry after entry this way costs one pass
// over the source, where asking environment_source_entry for each index in turn starts over
// every time, which made listing process.env's keys take time growing with the fourth power
// of the number of variables.
//
pub const EnvironmentEntries = struct {
    //
    // The source walked.
    //
    source: EnvironmentSource,

    //
    // The entries of the table read so far, and the number of the next one.
    //
    index: u32 = 0,

    //
    // Where the next entry of the text starts.
    //
    offset: usize = 0,

    //
    // Returns the next entry, or null after the last.
    //
    pub fn next(entries: *EnvironmentEntries) ?[]const u8 {
        if (entries.source.table != 0) {
            // As platform.string_table_entry reads an entry, without counting the table
            // again for each one.
            const table: [*]const u64 = @ptrFromInt(entries.source.table);
            if (entries.index >= 1_000_000 or table[entries.index] == 0) {
                return null;
            }
            const text: [*]const u8 = @ptrFromInt(table[entries.index]);
            var length: u32 = 0;
            while (length < 16 * 1024 * 1024 and text[length] != 0) {
                length += 1;
            }
            if (text[length] != 0) {
                return null;
            }
            entries.index += 1;
            return text[0..length];
        }
        const text = entries.source.text;
        while (entries.offset < text.len) {
            const start = entries.offset;
            var end = start;
            while (end < text.len and text[end] != 0) {
                end += 1;
            }
            entries.offset = end + 1;
            if (end > start) {
                entries.index += 1;
                return text[start..end];
            }
        }
        return null;
    }
};

//
// Returns whether one of the first `count` entries of the source is named `name`.
//
pub fn __environment_name_among_first(source: EnvironmentSource, count: u32, name: []const u8) bool {
    var entries: EnvironmentEntries = .{ .source = source };
    var seen: u32 = 0;
    while (seen < count) {
        const entry = entries.next() orelse return false;
        if (std.mem.eql(u8, environment_entry_name(entry), name)) {
            return true;
        }
        seen += 1;
    }
    return false;
}

//
// Returns whether entry number `index`, which is `entry`, is one environment_count and
// environment_at report: the first entry of its name, and not removed in the overlay.
//
pub fn __environment_visible_entry(source: EnvironmentSource, index: u32, entry: []const u8) bool {
    const name = environment_entry_name(entry);
    if (__environment_name_among_first(source, index, name)) {
        return false;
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
    return __environment_visible_entry(source, index, entry);
}

//
// Returns whether the source holds an entry named `name`.
//
pub fn __environment_source_has(source: EnvironmentSource, name: []const u8) bool {
    return __environment_name_among_first(source, std.math.maxInt(u32), name);
}

//
// Counts the environment variables over `source`: its visible entries, plus the overlay
// variables present whose names the source does not hold.
//
pub fn __environment_count_over(source: EnvironmentSource) u32 {
    var total: u32 = 0;
    var entries: EnvironmentEntries = .{ .source = source };
    var index: u32 = 0;
    while (entries.next()) |entry| {
        if (__environment_visible_entry(source, index, entry)) {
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
    var entries: EnvironmentEntries = .{ .source = source };
    var entry_index: u32 = 0;
    while (entries.next()) |entry| {
        if (__environment_visible_entry(source, entry_index, entry)) {
            if (seen == index) {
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
// Calls `visitor.visit(entry)` with each entry environment_at reports, in the same order, the
// whole "NAME=value" text written into `buffer`, until a visit returns false. An entry that
// does not fit is passed over, as environment_at returns null for it. One pass reads every
// entry, where calling environment_at for each index would look again at every entry before
// it to find the index, and spreading process.env took a second for 200 variables.
//
pub fn environment_each(environment: u64, buffer: []u8, visitor: anytype) void {
    if (environment != 0) {
        return __environment_each_over(.{
            .table = environment,
            .text = "",
        }, buffer, visitor);
    }
    const scratch_length: u64 = 256 * 1024;
    const scratch = map_scratch(scratch_length) orelse return;
    defer unmap(scratch, scratch_length);
    const text = read_file("/proc/self/environ", scratch[0..scratch_length]) orelse "";
    return __environment_each_over(.{
        .table = 0,
        .text = text,
    }, buffer, visitor);
}

//
// environment_each over `source`: its visible entries, with an overlay value in place of
// the starting one, then the overlay variables present whose names the source does not
// hold, the order __environment_at_over counts in.
//
pub fn __environment_each_over(source: EnvironmentSource, buffer: []u8, visitor: anytype) void {
    var entries: EnvironmentEntries = .{ .source = source };
    var entry_index: u32 = 0;
    while (entries.next()) |entry| {
        defer entry_index += 1;
        if (!__environment_visible_entry(source, entry_index, entry)) {
            continue;
        }
        const name = environment_entry_name(entry);
        const copied = switch (environment_overlay_lookup(name)) {
            .value => |value| __copy_environment_name_value(name, value, buffer),
            .removed, .unchanged => __copy_environment_text(entry, buffer),
        };
        if (copied) |text| {
            if (!visitor.visit(text)) {
                return;
            }
        }
    }
    var overlay_index: u32 = 0;
    while (overlay_index < environment_overlay_count) : (overlay_index += 1) {
        const entry = environment_overlay_entries[overlay_index];
        if (!entry.present) {
            continue;
        }
        const name = environment_overlay_name(overlay_index);
        if (__environment_source_has(source, name)) {
            continue;
        }
        const value = environment_overlay_arena[entry.value_offset..][0..entry.value_length];
        if (__copy_environment_name_value(name, value, buffer)) |text| {
            if (!visitor.visit(text)) {
                return;
            }
        }
    }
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
        var entries: EnvironmentEntries = .{ .source = source };
        while (entries.next()) |entry| {
            // As getenv compares, which finds a name that holds an equals sign too, such as =C:.
            if (entry.len > name.len and entry[name.len] == '=' and std.mem.startsWith(u8, entry, name)) {
                return __copy_environment_text(entry[name.len + 1 ..], buffer);
            }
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
// Reads the supplementary group ids into `out` with getgroups, as many as fit. Returns their
// count, or the errno that stopped the read: EINVAL, 22, when the process has more groups than
// `out` holds.
//
pub fn get_groups(out: []u32) platform.GroupsResult {
    assert(out.len > 0);
    const result = system_call(numbers.getgroups, out.len, @intFromPtr(out.ptr), 0, 0, 0, 0);
    if (is_error(result)) {
        return .{
            .system_error = error_number(result),
        };
    }
    assert(result <= out.len);
    return .{
        .count = @intCast(result),
    };
}

//
// Sets the supplementary group ids to `ids` with setgroups. Returns null when the kernel set
// them, or the errno that stopped it.
//
pub fn set_groups(ids: []const u32) ?i32 {
    const result = system_call(numbers.setgroups, ids.len, @intFromPtr(ids.ptr), 0, 0, 0, 0);
    if (is_error(result)) {
        return error_number(result);
    }
    return null;
}

//
// The fields of one line of /etc/passwd or /etc/group that the lookups below read: the name,
// the numeric id and, for a group, its comma-separated member list.
//
pub const DatabaseEntry = struct {
    name: []const u8,
    id: u64,
    members: []const u8,
};

//
// Returns the next entry of the text of /etc/passwd or /etc/group after `rest`, moving `rest`
// past it, or null at the end. A passwd line is "name:password:uid:gid:gecos:home:shell" and a
// group line "name:password:gid:members"; a line with too few fields or an id that is not a
// number is skipped, as glibc's files lookup skips it.
//
pub fn next_database_entry(rest: *[]const u8, field_count: u32) ?DatabaseEntry {
    assert(field_count == 4 or field_count == 7);
    while (rest.len > 0) {
        const end = std.mem.indexOfScalar(u8, rest.*, '\n') orelse rest.len;
        const line = rest.*[0..end];
        rest.* = rest.*[@min(end + 1, rest.len)..];
        var fields: [7][]const u8 = undefined;
        var count: u32 = 0;
        var parts = std.mem.splitScalar(u8, line, ':');
        while (parts.next()) |part| {
            if (count >= field_count) {
                break;
            }
            fields[count] = part;
            count += 1;
        }
        if (count < field_count or fields[0].len == 0) {
            continue;
        }
        const id = parse_unsigned(fields[2]) orelse continue;
        var members: []const u8 = "";
        if (field_count == 4) {
            members = fields[3];
        }
        return .{
            .name = fields[0],
            .id = id,
            .members = members,
        };
    }
    return null;
}

//
// The size of the scratch memory the database lookups read /etc/passwd or /etc/group into.
//
const database_scratch_length: u64 = 1024 * 1024;

//
// Returns the user id of the /etc/passwd entry named `name`, or null when no entry has it or
// the file cannot be read, as getpwnam_r finds no entry.
//
pub fn user_id_by_name(name: []const u8) ?u32 {
    assert(name.len > 0);
    const scratch = map_scratch(database_scratch_length) orelse return null;
    defer unmap(scratch, database_scratch_length);
    var rest: []const u8 = read_file("/etc/passwd", scratch[0..database_scratch_length]) orelse
        return null;
    while (next_database_entry(&rest, 7)) |entry| {
        if (std.mem.eql(u8, entry.name, name) and entry.id <= 0xffff_ffff) {
            return @intCast(entry.id);
        }
    }
    return null;
}

//
// Copies the name of the /etc/passwd entry whose user id is `id` into `out` and returns it, or
// null when no entry has the id, the file cannot be read or the name does not fit, as
// getpwuid_r finds no entry.
//
pub fn user_name_by_id(id: u32, out: []u8) ?[]u8 {
    assert(out.len > 0);
    const scratch = map_scratch(database_scratch_length) orelse return null;
    defer unmap(scratch, database_scratch_length);
    var rest: []const u8 = read_file("/etc/passwd", scratch[0..database_scratch_length]) orelse
        return null;
    while (next_database_entry(&rest, 7)) |entry| {
        if (entry.id == id) {
            if (entry.name.len > out.len) {
                return null;
            }
            @memcpy(out[0..entry.name.len], entry.name);
            return out[0..entry.name.len];
        }
    }
    return null;
}

//
// Returns the group id of the /etc/group entry named `name`, or null when no entry has it or
// the file cannot be read, as getgrnam_r finds no entry.
//
pub fn group_id_by_name(name: []const u8) ?u32 {
    assert(name.len > 0);
    const scratch = map_scratch(database_scratch_length) orelse return null;
    defer unmap(scratch, database_scratch_length);
    var rest: []const u8 = read_file("/etc/group", scratch[0..database_scratch_length]) orelse
        return null;
    while (next_database_entry(&rest, 4)) |entry| {
        if (std.mem.eql(u8, entry.name, name) and entry.id <= 0xffff_ffff) {
            return @intCast(entry.id);
        }
    }
    return null;
}

//
// The most supplementary groups init_groups gathers, the kernel's NGROUPS_MAX.
//
const max_groups: usize = 65536;

//
// Sets the supplementary groups to `extra_group` and every /etc/group entry that lists `user`
// as a member, each once, as glibc's initgroups does with the files database, then sets them
// with setgroups. Returns null when the kernel set them, or the errno that stopped it: ENOMEM,
// 12, when the memory for the list or the file cannot be mapped.
//
pub fn init_groups(user: []const u8, extra_group: u32) ?i32 {
    assert(user.len > 0);
    const list_length: u64 = max_groups * @sizeOf(u32);
    const list_memory = map_scratch(list_length) orelse return 12;
    defer unmap(list_memory, list_length);
    const list: [*]u32 = @ptrCast(@alignCast(list_memory));
    var count: usize = 0;
    list[count] = extra_group;
    count += 1;
    const scratch = map_scratch(database_scratch_length) orelse return 12;
    defer unmap(scratch, database_scratch_length);
    if (read_file("/etc/group", scratch[0..database_scratch_length])) |text| {
        var rest: []const u8 = text;
        while (next_database_entry(&rest, 4)) |entry| {
            if (entry.id > 0xffff_ffff or count >= max_groups) {
                continue;
            }
            const group: u32 = @intCast(entry.id);
            var listed = false;
            var members = std.mem.splitScalar(u8, entry.members, ',');
            while (members.next()) |member| {
                if (std.mem.eql(u8, member, user)) {
                    listed = true;
                    break;
                }
            }
            if (!listed or std.mem.indexOfScalar(u32, list[0..count], group) != null) {
                continue;
            }
            list[count] = group;
            count += 1;
        }
    }
    assert(count >= 1);
    return set_groups(list[0..count]);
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
// Replaces the running program with the one at `path` through execve, with the
// null-terminated argument and environment lists, for process.execve. Returns only when
// the kernel refused, with the errno that stopped it.
//
pub fn replace_program(
    path: [*:0]const u8,
    arguments: [*:null]const ?[*:0]const u8,
    environment: [*:null]const ?[*:0]const u8,
) i32 {
    const result = system_call(
        numbers.execve,
        @intFromPtr(path),
        @intFromPtr(arguments),
        @intFromPtr(environment),
        0,
        0,
        0,
    );
    assert(is_error(result));
    return error_number(result);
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
// The TCSETS ioctl request, which writes a terminal's settings.
//
pub const tcsets: u64 = 0x5402;

//
// The TIOCGWINSZ ioctl request, which reads a terminal's window size.
//
pub const tiocgwinsz: u64 = 0x5413;

//
// Runs ioctl `request` on descriptor `descriptor` with `argument` and returns
// zero, or the negative of the error number the kernel gives.
//
pub fn ioctl_errno(descriptor: u32, request: u64, argument: *anyopaque) i32 {
    assert(descriptor < (1 << 31));
    assert(request > 0);
    const result = system_call(
        numbers.ioctl,
        descriptor,
        request,
        @intFromPtr(argument),
        0,
        0,
        0,
    );
    if (is_error(result)) {
        return -error_number(result);
    }
    return 0;
}

//
// Reads the window size of terminal descriptor `descriptor` into `columns`
// and `rows` with TIOCGWINSZ, whose struct holds rows first. Returns zero,
// or the negative of the error number, ENOTTY where the descriptor is no
// terminal.
//
pub fn terminal_size(descriptor: u32, columns: *u32, rows: *u32) i32 {
    assert(descriptor < (1 << 31));
    var size: [4]u16 = std.mem.zeroes([4]u16);
    const failed = ioctl_errno(descriptor, tiocgwinsz, &size);
    if (failed != 0) {
        return failed;
    }
    rows.* = size[0];
    columns.* = size[1];
    assert(columns.* <= 65535);
    assert(rows.* <= 65535);
    return 0;
}

//
// Reads one flag word of a kernel termios in `settings` at byte `offset`.
//
pub fn termios_word(settings: []const u8, offset: u32) u32 {
    assert(settings.len >= 64);
    assert(offset + 4 <= settings.len);
    return std.mem.readInt(u32, settings[offset..][0..4], .little);
}

//
// Writes one flag word of a kernel termios in `settings` at byte `offset`.
//
pub fn set_termios_word(settings: []u8, offset: u32, value: u32) void {
    assert(settings.len >= 64);
    assert(offset + 4 <= settings.len);
    std.mem.writeInt(u32, settings[offset..][0..4], value, .little);
    assert(termios_word(settings, offset) == value);
}

//
// Changes a kernel termios in `settings` to the mode node's tty handle
// gives for mode 2, called io, and mode 3, called raw: input flags for
// break, parity, stripping, line endings and flow control are cleared, the
// local flags for echo, canonical input, signals and extensions are
// cleared, the character size is eight bits with no parity, and a read
// waits for one byte. Mode 2 also clears output post-processing, where
// mode 3 keeps it, as libuv's tty modes give.
//
pub fn apply_terminal_mode(settings: []u8, mode: u32) void {
    assert(settings.len >= 64);
    assert(mode >= 1);
    assert(mode <= 3);
    const input_clear: u32 = 0x0001 | 0x0002 | 0x0008 | 0x0020 | 0x0040 |
        0x0080 | 0x0100 | 0x0400;
    set_termios_word(settings, 0, termios_word(settings, 0) & ~input_clear);
    if (mode != 3) {
        set_termios_word(settings, 4, termios_word(settings, 4) & ~@as(u32, 0x0001));
    }
    const control = termios_word(settings, 8);
    set_termios_word(settings, 8, (control & ~@as(u32, 0x0030 | 0x0100)) | 0x0030);
    const local_clear: u32 = 0x0001 | 0x0002 | 0x0008 | 0x0040 | 0x8000;
    set_termios_word(settings, 12, termios_word(settings, 12) & ~local_clear);
    settings[17 + 5] = 0;
    settings[17 + 6] = 1;
    assert(settings[17 + 6] == 1);
}

//
// Puts terminal descriptor `descriptor` in mode `mode`: zero restores the
// settings in `saved` where `saved_valid` holds, and does no work where it
// does not, and modes 2 and 3 save the current settings first where none
// are saved and write the changed settings. Returns zero, or the negative
// of the error number, ENOTTY where the descriptor is no terminal.
//
pub fn terminal_set_mode(
    descriptor: u32,
    mode: u32,
    saved: []u8,
    saved_valid: *bool,
) i32 {
    assert(descriptor < (1 << 31));
    assert(saved.len >= 64);
    assert(mode <= 3);
    if (mode == 0) {
        if (!saved_valid.*) {
            return 0;
        }
        return ioctl_errno(descriptor, tcsets, saved.ptr);
    }
    var settings: [64]u8 = std.mem.zeroes([64]u8);
    const read_failed = ioctl_errno(descriptor, tcgets, &settings);
    if (read_failed != 0) {
        return read_failed;
    }
    if (!saved_valid.*) {
        @memcpy(saved[0..64], &settings);
        saved_valid.* = true;
    }
    apply_terminal_mode(&settings, mode);
    return ioctl_errno(descriptor, tcsets, &settings);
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
// Sets what signal `signal` does when it arrives, with no handler of the program's: nothing at
// all when `ignored` is true, and the kernel's own default action otherwise.
//
pub fn set_signal_ignored(signal: u32, ignored: bool) void {
    assert(signal > 0);
    assert(signal <= 64);
    const action: KernelSigaction = .{
        .handler = if (ignored) 1 else 0,
        .flags = 0,
        .restorer = 0,
        .mask = 0,
    };
    _ = system_call(numbers.rt_sigaction, signal, @intFromPtr(&action), 0, 8, 0, 0);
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

//
// The socket family numbers of Linux, AF_INET and AF_INET6, and the datagram socket
// type, SOCK_DGRAM, for dns_exchange.
//
pub const address_family_ipv4: u64 = 2;
pub const address_family_ipv6: u64 = 10;
pub const socket_datagram: u64 = 2;

//
// The poll event bit for a descriptor with data to read, POLLIN, and the returned bits
// for an error and a closed descriptor, POLLERR and POLLHUP, for dns_exchange.
//
pub const poll_input: i16 = 0x0001;
pub const poll_error: i16 = 0x0008;
pub const poll_hung_up: i16 = 0x0010;

//
// The errno values dns_exchange compares a failed call against and the one it maps
// EPERM to: EPERM, EACCES, EAGAIN, EMSGSIZE and ECONNREFUSED, in the numbers of Linux,
// with EINTR from the file error numbers above.
//
pub const error_not_permitted: i32 = 1;
pub const error_access_denied: i32 = 13;
pub const error_would_block: i32 = 11;
pub const error_message_too_long: i32 = 90;
pub const error_connection_refused: i32 = 111;

//
// A struct pollfd, as ppoll reads and fills it.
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
// Returns the Linux socket family number of a parsed DNS server address.
//
pub fn __dns_family_value(server: *const platform.DnsServerAddress) u64 {
    if (server.family == .ipv6) {
        return address_family_ipv6;
    }
    assert(server.family == .ipv4);
    assert(server.scope_id == 0);
    return address_family_ipv4;
}

//
// Closes the socket dns_exchange opened, on every return path.
//
pub fn __dns_close(descriptor: u64) void {
    assert(descriptor < (1 << 31));
    const result = system_call(numbers.close, descriptor, 0, 0, 0, 0, 0);
    assert(!is_error(result) or error_number(result) == error_interrupted);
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
// as platform.dns_exchange describes, with the socket, sendto, ppoll and recvfrom
// system calls. ppoll is the wait on both processors, because aarch64 has no poll
// system call. A response from another address or port, an interrupted wait and a
// connection refused report from an unreachable port all leave the wait running until
// the deadline, which the monotonic clock measures.
//
pub fn dns_exchange(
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
        false,
        &address,
    );
    const deadline = platform.dns_deadline_nanoseconds(
        clock_nanoseconds(clock_monotonic),
        timeout_milliseconds,
    );
    const opened = system_call(numbers.socket, family_value, socket_datagram, 0, 0, 0, 0);
    if (is_error(opened)) {
        return __dns_error_number(error_number(opened));
    }
    assert(opened < (1 << 31));
    defer __dns_close(opened);
    var send_attempts: u32 = 0;
    while (send_attempts < 1000000) {
        send_attempts += 1;
        const sent = system_call(
            numbers.sendto,
            opened,
            @intFromPtr(query.ptr),
            query.len,
            0,
            @intFromPtr(&address),
            address_length,
        );
        if (!is_error(sent)) {
            if (sent != query.len) {
                return -error_message_too_long;
            }
            break;
        }
        if (error_number(sent) != error_interrupted) {
            return __dns_error_number(error_number(sent));
        }
        if (send_attempts == 1000000) {
            return -error_interrupted;
        }
    }
    var response_length = response.len;
    if (response_length > 65535) {
        response_length = 65535;
    }
    var waited = false;
    var attempts: u32 = 0;
    while (attempts < 1000000) {
        attempts += 1;
        const remaining = platform.dns_remaining_nanoseconds(
            deadline,
            clock_nanoseconds(clock_monotonic),
        );
        if (waited and remaining == 0) {
            return -1;
        }
        waited = true;
        var descriptor: PollDescriptor = .{
            .descriptor = @intCast(opened),
            .events = poll_input,
            .returned_events = 0,
        };
        const wait: Timespec = .{
            .seconds = @intCast(remaining / std.time.ns_per_s),
            .nanoseconds = @intCast(remaining % std.time.ns_per_s),
        };
        const ready = system_call(
            numbers.ppoll,
            @intFromPtr(&descriptor),
            1,
            @intFromPtr(&wait),
            0,
            0,
            0,
        );
        if (is_error(ready)) {
            if (error_number(ready) == error_interrupted) {
                continue;
            }
            return __dns_error_number(error_number(ready));
        }
        if (ready == 0) {
            return -1;
        }
        assert(ready == 1);
        if (descriptor.returned_events & (poll_input | poll_error | poll_hung_up) == 0) {
            return -error_bad_descriptor;
        }
        var source: [28]u8 = undefined;
        var source_length: u32 = source.len;
        const received = system_call(
            numbers.recvfrom,
            opened,
            @intFromPtr(response.ptr),
            response_length,
            0,
            @intFromPtr(&source),
            @intFromPtr(&source_length),
        );
        if (is_error(received)) {
            const errno_value = error_number(received);
            if (errno_value == error_interrupted or errno_value == error_would_block) {
                continue;
            }
            if (errno_value == error_connection_refused) {
                continue;
            }
            return __dns_error_number(errno_value);
        }
        assert(received <= response_length);
        if (source_length > source.len) {
            source_length = source.len;
        }
        const matches = platform.dns_source_matches(
            server,
            port,
            @intCast(family_value),
            false,
            source[0..source_length],
        );
        if (matches) {
            return @intCast(received);
        }
    }
    assert(attempts == 1000000);
    return -1;
}

//
// The errno values the child process functions below return or compare against without
// a system call reporting them: E2BIG, ENOEXEC, ECHILD, EAGAIN, EACCES, ENOTDIR and
// ELOOP, in the kernel's numbers. The kernel reports the same numbers for the calls it
// refuses, so a caller sees one set of numbers.
//
pub const error_too_big: i32 = 7;
pub const error_exec_format: i32 = 8;
pub const error_no_child: i32 = 10;
pub const error_permission_denied: i32 = 13;
pub const error_not_directory: i32 = 20;
pub const error_loop: i32 = 40;

//
// The fcntl commands the child process functions use: F_GETFD, F_SETFD, F_GETFL,
// F_SETFL and F_DUPFD_CLOEXEC, which duplicates a descriptor to the lowest free
// descriptor at or past a minimum with the close-on-exec flag set. The flag values are
// FD_CLOEXEC and O_NONBLOCK.
//
pub const fcntl_get_descriptor_flags: u64 = 1;
pub const fcntl_set_descriptor_flags: u64 = 2;
pub const fcntl_get_status_flags: u64 = 3;
pub const fcntl_set_status_flags: u64 = 4;
pub const fcntl_duplicate_close_on_exec: u64 = 1030;
pub const descriptor_close_on_exec: u64 = 1;
pub const open_nonblocking: u64 = 0o4000;

//
// The values the child process calls take: SIGCHLD, the signal clone reports the
// child's end with when it is given no other clone flags, which makes clone act as
// fork; WNOHANG for wait4; AF_UNIX and SOCK_STREAM for socketpair, whose type also
// carries SOCK_CLOEXEC in the open_close_on_exec bits; and SIG_SETMASK for
// rt_sigprocmask.
//
pub const signal_child: u64 = 17;
pub const wait_no_hang: u64 = 1;
pub const socket_unix: u64 = 1;
pub const socket_stream: u64 = 1;
pub const signal_set_mask: u64 = 2;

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
// Duplicates descriptor `old` onto descriptor `new` with dup2 on x86_64 and dup3 with
// no flags on aarch64, which has no dup2, and returns the kernel's result.
//
pub fn __child_dup2(old: u32, new: u32) u64 {
    assert(old < (1 << 31));
    assert(new < (1 << 31));
    return system_call(numbers.dup2_or_dup3, old, new, 0, 0, 0, 0);
}

//
// Closes descriptor `descriptor` when it is one, and leaves -1 alone, for the
// cleanup paths of child_spawn where an index may have no descriptor yet.
//
pub fn __child_close(descriptor: i64) void {
    assert(descriptor >= -1);
    assert(descriptor < (1 << 31));
    if (descriptor >= 0) {
        _ = system_call(numbers.close, @intCast(descriptor), 0, 0, 0, 0, 0);
    }
}

//
// Closes every descriptor of `setup` the parent owns after a fork or a failed setup:
// the parent pipe ends and the sources child_spawn made. The error pipe ends are
// closed by the caller, which reads one of them first on the fork path.
//
pub fn __child_close_parent_setup(setup: *const ChildSetup) void {
    assert(setup.error_read >= -1);
    assert(setup.error_write >= -1);
    for (setup.parent_ends) |descriptor| {
        __child_close(descriptor);
    }
    for (setup.sources, setup.source_owned) |descriptor, owned| {
        if (owned) {
            __child_close(descriptor);
        }
    }
}

//
// Writes the errno `errno_value` to the error pipe at `descriptor` and ends the child
// with exit code 127, which the parent never reports because it reads the errno first.
// The write is made again for the rest after a short write or an interruption, up to a
// fixed number of attempts, because the parent is waiting on these four bytes.
//
pub fn __child_fail(descriptor: u32, errno_value: i32) noreturn {
    assert(descriptor < (1 << 31));
    assert(errno_value > 0);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(i32, &bytes, errno_value, .little);
    var written: u32 = 0;
    var attempts: u32 = 0;
    while (written < 4 and attempts < 1000) {
        const result = system_call(
            numbers.write,
            descriptor,
            @intFromPtr(&bytes) + written,
            4 - written,
            0,
            0,
            0,
        );
        if (is_error(result)) {
            if (error_number(result) != error_interrupted) {
                break;
            }
        } else {
            assert(result <= 4 - written);
            written += @intCast(result);
        }
        attempts += 1;
    }
    exit(127);
}

//
// Waits for the child `pid` to end and reaps it, for the child_spawn path where the
// child reported a failed start and is ending. An interruption is waited through,
// because the child must not be left for the caller to reap after a failed spawn.
//
pub fn __child_reap(pid: i64) void {
    assert(pid > 0);
    assert(pid < (1 << 31));
    var status: i32 = 0;
    var attempts: u32 = 0;
    while (attempts < 1000) {
        const result = system_call(
            numbers.wait4,
            @intCast(pid),
            @intFromPtr(&status),
            0,
            0,
            0,
            0,
        );
        if (!is_error(result)) {
            return;
        }
        if (error_number(result) != error_interrupted) {
            return;
        }
        attempts += 1;
    }
    assert(attempts == 1000);
}

//
// Runs in the child between the fork and the exec: starts a new session when the
// request is detached, unblocks every signal, changes directory, sets the group and
// user ids, duplicates each source onto its stdio index, closes the descriptors the
// setup made and tries each candidate path with execve until one starts. Every failure
// is reported through the error pipe with __child_fail, so child_spawn returns the
// errno and no child is left running a program that did not start. A candidate the
// kernel refuses with ENOEXEC is run through /bin/sh with the candidate as the script
// name, as execvp runs it. The lookup keeps trying past a candidate that is missing,
// not a directory, not executable or a loop of links, and reports EACCES when a
// candidate was there but not executable and the rest were missing, as execvp does.
//
pub fn __child_exec(
    request: *const platform.ChildRequest,
    packed_request: *platform.ChildPacked,
    setup: *const ChildSetup,
) noreturn {
    assert(setup.error_write >= 0);
    assert(request.stdio.len <= platform.child_stdio_max);
    const error_write: u32 = @intCast(setup.error_write);
    // An ignored signal stays ignored across exec, so libuv resets every one first.
    var signal: u32 = 1;
    while (signal < 32) : (signal += 1) {
        set_signal_ignored(signal, false);
    }
    if (request.detached) {
        _ = system_call(numbers.setsid, 0, 0, 0, 0, 0, 0);
    }
    const empty_mask: u64 = 0;
    _ = system_call(
        numbers.rt_sigprocmask,
        signal_set_mask,
        @intFromPtr(&empty_mask),
        0,
        8,
        0,
        0,
    );
    if (packed_request.cwd) |cwd| {
        const result = system_call(numbers.chdir, @intFromPtr(cwd), 0, 0, 0, 0, 0);
        if (is_error(result)) {
            __child_fail(error_write, error_number(result));
        }
    }
    if (request.gid) |gid| {
        const result = system_call(numbers.setgid, gid, 0, 0, 0, 0, 0);
        if (is_error(result)) {
            __child_fail(error_write, error_number(result));
        }
    }
    if (request.uid) |uid| {
        const result = system_call(numbers.setuid, uid, 0, 0, 0, 0, 0);
        if (is_error(result)) {
            __child_fail(error_write, error_number(result));
        }
    }
    const staged_error = __child_stage(error_write, error_write);
    var staged: [64]i64 = [_]i64{-1} ** 64;
    var index: u32 = 0;
    while (index < request.stdio.len) {
        const source = setup.sources[index];
        assert(source >= 0);
        staged[index] = __child_stage(error_write, @intCast(source));
        index += 1;
    }
    index = 0;
    while (index < request.stdio.len) {
        const result = __child_dup2(@intCast(staged[index]), index);
        if (is_error(result)) {
            __child_fail(staged_error, error_number(result));
        }
        index += 1;
    }
    for (staged) |descriptor| {
        __child_close(descriptor);
    }
    for (setup.parent_ends) |descriptor| {
        __child_close_unless_target(descriptor, request.stdio.len, staged_error);
    }
    for (setup.sources) |descriptor| {
        __child_close_unless_target(descriptor, request.stdio.len, staged_error);
    }
    __child_close_unless_target(setup.error_read, request.stdio.len, staged_error);
    __child_close_unless_target(setup.error_write, request.stdio.len, staged_error);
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
        const result = system_call(
            numbers.execve,
            @intFromPtr(candidate.ptr),
            @intFromPtr(packed_request.arguments),
            @intFromPtr(packed_request.environment),
            0,
            0,
            0,
        );
        assert(is_error(result));
        const errno_value = error_number(result);
        if (errno_value == error_exec_format) {
            packed_request.shell_arguments[1] = @ptrCast(candidate.ptr);
            const shell_result = system_call(
                numbers.execve,
                @intFromPtr(packed_request.shell_arguments[0].?),
                @intFromPtr(packed_request.shell_arguments),
                @intFromPtr(packed_request.environment),
                0,
                0,
                0,
            );
            assert(is_error(shell_result));
            __child_fail(staged_error, error_number(shell_result));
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
    __child_fail(staged_error, last_errno);
}

//
// Duplicates descriptor `descriptor` to a free descriptor at or past sixteen with
// F_DUPFD_CLOEXEC and returns it, reporting a failure through the error pipe at
// `error_write`. The staged descriptor cannot be one the setup already holds, because
// the kernel gives out a free one, and it is past every stdio index, so duplicating
// the staged descriptors onto their indexes cannot overwrite a source that is still
// needed or the error pipe.
//
pub fn __child_stage(error_write: u32, descriptor: u32) u32 {
    assert(error_write < (1 << 31));
    assert(descriptor < (1 << 31));
    const result = system_call(
        numbers.fcntl,
        descriptor,
        fcntl_duplicate_close_on_exec,
        16,
        0,
        0,
        0,
    );
    if (is_error(result)) {
        __child_fail(error_write, error_number(result));
    }
    assert(result >= 16);
    assert(result < (1 << 31));
    return @intCast(result);
}

//
// Closes descriptor `descriptor` in the child unless it is one of the stdio indexes
// the child now holds, below `stdio_count`, or the staged error pipe at `keep`, which
// exec closes. A descriptor of -1 is left alone.
//
pub fn __child_close_unless_target(descriptor: i64, stdio_count: u64, keep: u32) void {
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
    __child_close(descriptor);
}

//
// Copies the inherited environment, the overlay over the starting table at
// `environment`, into mapped memory and returns its entries with the memory to give
// back, or returns the errno that stopped it with no entries written. The
// entries are copied because the packed form child_spawn builds copies them again, and
// the overlay has no table of its own to point into. The text area holds four
// mebibytes of entries, past the size of an environment a program starts with in
// practice; an environment past it is E2BIG. The entries come in the order
// environment_at gives, but the starting environment is walked once, so a large one
// takes time in proportion to the square of its size at most, not to its fourth power
// as reading it with environment_at index by index would.
//
pub fn __child_inherited_environment(
    environment: u64,
    out_entries: *[]const []const u8,
    out_memory: *?[*]u8,
    out_length: *u64,
) ?i32 {
    assert(out_memory.* == null);
    assert(out_length.* == 0);
    var source = EnvironmentSource{ .table = environment, .text = "" };
    const scratch_length: u64 = 256 * 1024;
    var scratch: ?[*]u8 = null;
    defer if (scratch) |held| unmap(held, scratch_length);
    if (environment == 0) {
        scratch = map_scratch(scratch_length);
        if (scratch) |held| {
            source.text = read_file("/proc/self/environ", held[0..scratch_length]) orelse "";
        }
    }
    const source_count = environment_source_count(source);
    const entries_max: u64 = @as(u64, source_count) + environment_overlay_count;
    const text_capacity: u64 = 4 * 1024 * 1024;
    const slices_length = (@as(u64, source_count) + entries_max) * @sizeOf([]const u8);
    const length = std.mem.alignForward(u64, slices_length + text_capacity, 64 * 1024);
    const memory = map(length) orelse return error_no_memory;
    const raw: [*][]const u8 = @ptrCast(@alignCast(memory));
    const entries: [*][]const u8 = raw + source_count;
    var raw_count: u32 = 0;
    if (source.table != 0) {
        const table: [*]const u64 = @ptrFromInt(source.table);
        while (raw_count < source_count) {
            const text: [*:0]const u8 = @ptrFromInt(table[raw_count]);
            raw[raw_count] = std.mem.span(text);
            raw_count += 1;
        }
    } else {
        var start: usize = 0;
        while (start < source.text.len and raw_count < source_count) {
            var end = start;
            while (end < source.text.len and source.text[end] != 0) {
                end += 1;
            }
            if (end > start) {
                raw[raw_count] = source.text[start..end];
                raw_count += 1;
            }
            start = end + 1;
        }
    }
    var text_offset: u64 = slices_length;
    var count: u32 = 0;
    var index: u32 = 0;
    while (index < raw_count) : (index += 1) {
        const name = environment_entry_name(raw[index]);
        if (__raw_names_hold(raw[0..index], name)) {
            continue;
        }
        const room = memory[text_offset..length];
        const written = switch (environment_overlay_lookup(name)) {
            .removed => continue,
            .value => |value| __copy_environment_name_value(name, value, room),
            .unchanged => __copy_environment_text(raw[index], room),
        } orelse {
            unmap(memory, length);
            return error_too_big;
        };
        entries[count] = written;
        text_offset += written.len;
        count += 1;
    }
    var overlay_index: u32 = 0;
    while (overlay_index < environment_overlay_count) : (overlay_index += 1) {
        const entry = environment_overlay_entries[overlay_index];
        if (!entry.present) {
            continue;
        }
        const name = environment_overlay_name(overlay_index);
        if (__raw_names_hold(raw[0..raw_count], name)) {
            continue;
        }
        const value = environment_overlay_arena[entry.value_offset..][0..entry.value_length];
        const room = memory[text_offset..length];
        const written = __copy_environment_name_value(name, value, room) orelse {
            unmap(memory, length);
            return error_too_big;
        };
        entries[count] = written;
        text_offset += written.len;
        count += 1;
    }
    assert(count <= entries_max);
    out_entries.* = entries[0..count];
    out_memory.* = memory;
    out_length.* = length;
    return null;
}

//
// Returns whether any of the "NAME=value" entries `entries` is named `name`.
//
pub fn __raw_names_hold(entries: []const []const u8, name: []const u8) bool {
    for (entries) |entry| {
        if (std.mem.eql(u8, environment_entry_name(entry), name)) {
            return true;
        }
    }
    return false;
}

//
// Starts the child `request` describes, as platform.child_spawn describes, with clone
// given only SIGCHLD, which makes it act as fork, and execve in the child. The
// inherited environment is read over the starting table at `environment`. The parent
// reads the error pipe until the child execs, which closes it, or writes the errno
// that stopped the start, so a failed start is reported here with the child reaped and
// the pipes closed.
//
pub fn child_spawn(
    environment: u64,
    request: *const platform.ChildRequest,
    out: *platform.ChildSpawned,
) i32 {
    assert(request.file.len < (1 << 32));
    assert(request.stdio.len < (1 << 32));
    if (!platform.__child_request_valid(request)) {
        return error_invalid_argument;
    }
    var entries: []const []const u8 = undefined;
    var inherited_memory: ?[*]u8 = null;
    var inherited_length: u64 = 0;
    if (request.environment) |given| {
        entries = given;
    } else {
        const failed = __child_inherited_environment(
            environment,
            &entries,
            &inherited_memory,
            &inherited_length,
        );
        if (failed) |errno_value| {
            return errno_value;
        }
    }
    defer {
        if (inherited_memory) |memory| {
            unmap(memory, inherited_length);
        }
    }
    const packed_length = platform.__child_packed_length(request, entries);
    if (packed_length > 8 * 1024 * 1024) {
        return error_too_big;
    }
    const mapped_length = std.mem.alignForward(u64, packed_length, 64 * 1024);
    const memory = map(mapped_length) orelse return error_no_memory;
    defer unmap(memory, mapped_length);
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
        const entry = request.stdio[index];
        const made = __child_setup_stdio(index, entry, &setup);
        if (made != 0) {
            __child_close_parent_setup(&setup);
            return made;
        }
        index += 1;
    }
    var error_pipe: [2]i32 = .{ -1, -1 };
    const pipe_result = __file_call(
        numbers.pipe2,
        @intFromPtr(&error_pipe),
        open_close_on_exec,
        0,
        0,
        0,
        0,
    );
    if (is_error(pipe_result)) {
        __child_close_parent_setup(&setup);
        return error_number(pipe_result);
    }
    setup.error_read = error_pipe[0];
    setup.error_write = error_pipe[1];
    assert(setup.error_read >= 0);
    assert(setup.error_write >= 0);
    const fork_result = system_call(numbers.clone, signal_child, 0, 0, 0, 0, 0);
    if (is_error(fork_result)) {
        __child_close(setup.error_read);
        __child_close(setup.error_write);
        __child_close_parent_setup(&setup);
        return error_number(fork_result);
    }
    if (fork_result == 0) {
        __child_exec(request, &packed_request, &setup);
    }
    const pid: i64 = @intCast(fork_result);
    assert(pid > 0);
    for (setup.sources, setup.source_owned) |descriptor, owned| {
        if (owned) {
            __child_close(descriptor);
        }
    }
    __child_close(setup.error_write);
    var report: [4]u8 = std.mem.zeroes([4]u8);
    var report_length: u32 = 0;
    var read_errno_value: i32 = 0;
    while (report_length < 4) {
        const result = system_call(
            numbers.read,
            @intCast(setup.error_read),
            @intFromPtr(&report) + report_length,
            4 - report_length,
            0,
            0,
            0,
        );
        if (is_error(result)) {
            if (error_number(result) == error_interrupted) {
                continue;
            }
            read_errno_value = error_number(result);
            break;
        }
        if (result == 0) {
            break;
        }
        assert(result <= 4 - report_length);
        report_length += @intCast(result);
    }
    __child_close(setup.error_read);
    if (read_errno_value != 0 or report_length != 0) {
        __child_reap(pid);
        for (setup.parent_ends) |descriptor| {
            __child_close(descriptor);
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
// Sets up stdio index `index` of `setup` for the entry `entry`: makes the pipe or
// socket pair and records its parent end and the child's source, opens the null device
// for ignore and records the descriptor itself for inherit and descriptor. Returns
// zero, or the errno that stopped it, with the descriptors made so far left in `setup`
// for the caller to close.
//
pub fn __child_setup_stdio(index: u32, entry: platform.ChildStdio, setup: *ChildSetup) i32 {
    assert(index < platform.child_stdio_max);
    assert(setup.sources[index] == -1);
    switch (entry.kind) {
        .pipe => {
            var pair: [2]i32 = .{ -1, -1 };
            var result: u64 = 0;
            if (index >= 3) {
                result = __file_call(
                    numbers.socketpair,
                    socket_unix,
                    socket_stream | open_close_on_exec,
                    0,
                    @intFromPtr(&pair),
                    0,
                    0,
                );
            } else {
                result = __file_call(
                    numbers.pipe2,
                    @intFromPtr(&pair),
                    open_close_on_exec,
                    0,
                    0,
                    0,
                    0,
                );
            }
            if (is_error(result)) {
                return error_number(result);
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
            var flags: u64 = open_close_on_exec;
            if (index != 0) {
                flags |= open_write_only;
            }
            const path: [*:0]const u8 = "/dev/null";
            const result = __file_call(
                numbers.openat,
                at_current_directory,
                @intFromPtr(path),
                flags,
                0,
                0,
                0,
            );
            if (is_error(result)) {
                return error_number(result);
            }
            assert(result < (1 << 31));
            setup.sources[index] = @intCast(result);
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
// Waits for the child `pid` with wait4, as platform.child_wait describes. A blocking
// wait is made again when a signal interrupts it, up to a fixed number of attempts,
// because the caller asked to wait for the end and not for the signal.
//
pub fn child_wait(pid: i64, blocking: bool, out: *platform.ChildExit) i32 {
    assert(pid != std.math.minInt(i64));
    assert(out.signal < (1 << 31));
    if (pid <= 0 or pid >= (1 << 31)) {
        return error_no_child;
    }
    var options: u64 = 0;
    if (!blocking) {
        options = wait_no_hang;
    }
    var status: i32 = 0;
    var attempts: u32 = 0;
    while (attempts < 1000) {
        const result = system_call(
            numbers.wait4,
            @intCast(pid),
            @intFromPtr(&status),
            options,
            0,
            0,
            0,
        );
        if (is_error(result)) {
            if (error_number(result) == error_interrupted) {
                attempts += 1;
                continue;
            }
            return error_number(result);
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
pub fn child_set_nonblocking(descriptor: i64, nonblocking: bool) i32 {
    assert(descriptor != std.math.minInt(i64));
    const file_descriptor = __file_descriptor(descriptor) orelse return error_bad_descriptor;
    const read_result = __file_call(
        numbers.fcntl,
        file_descriptor,
        fcntl_get_status_flags,
        0,
        0,
        0,
        0,
    );
    if (is_error(read_result)) {
        return error_number(read_result);
    }
    var flags = read_result;
    if (nonblocking) {
        flags |= open_nonblocking;
    } else {
        flags &= ~open_nonblocking;
    }
    const write_result = __file_call(
        numbers.fcntl,
        file_descriptor,
        fcntl_set_status_flags,
        flags,
        0,
        0,
        0,
    );
    if (is_error(write_result)) {
        return error_number(write_result);
    }
    assert(!is_error(write_result));
    return 0;
}


//
// The errno values the socket functions below return without making a system call, and
// the ones they compare a failed call against: EAGAIN, EINPROGRESS, EAFNOSUPPORT and
// EOPNOTSUPP. The other values are the file section's: ENOENT, EINTR, EBADF, ENOMEM,
// EINVAL and ENAMETOOLONG. The kernel reports the same numbers for the calls it refuses,
// so a caller sees one set of numbers, negated as platform.socket_open describes.
//
pub const error_again: i32 = 11;
pub const error_in_progress: i32 = 115;
pub const error_family_not_supported: i32 = 97;
pub const error_operation_not_supported: i32 = 95;

//
// The address families socket_open passes to the kernel: AF_UNIX, AF_INET and AF_INET6.
//
pub const address_family_unix: u64 = 1;

//
// The socket type bits: SOCK_STREAM, SOCK_DGRAM for the name server queries of
// socket_resolve, SOCK_NONBLOCK so no socket call waits, and SOCK_CLOEXEC so a child
// process never inherits a socket.
//
pub const socket_type_stream: u64 = 1;
pub const socket_type_datagram: u64 = 2;
pub const socket_type_nonblocking: u64 = 0o4000;
pub const socket_type_close_on_exec: u64 = 0o2000000;

//
// The send flag that keeps a write to a closed socket from raising SIGPIPE, MSG_NOSIGNAL.
//
pub const message_no_signal: u64 = 0x4000;

//
// The option levels setsockopt and getsockopt take: SOL_SOCKET, IPPROTO_IP, IPPROTO_TCP
// and IPPROTO_IPV6.
//
pub const option_level_socket: u64 = 1;
pub const option_level_ip: u64 = 0;
pub const option_level_tcp: u64 = 6;
pub const option_level_ipv6: u64 = 41;

//
// The socket options: SO_REUSEADDR, SO_ERROR and SO_KEEPALIVE at the socket level,
// IP_TOS at the IP level, TCP_NODELAY and TCP_KEEPIDLE at the TCP level, and IPV6_V6ONLY
// and IPV6_TCLASS at the IPv6 level.
//
pub const option_reuse_address: u64 = 2;
pub const option_error: u64 = 4;
pub const option_keep_alive: u64 = 9;
pub const option_ip_type_of_service: u64 = 1;
pub const option_tcp_no_delay: u64 = 1;
pub const option_tcp_keep_idle: u64 = 4;
pub const option_ipv6_only: u64 = 26;
pub const option_ipv6_traffic_class: u64 = 67;

//
// The shutdown sides: SHUT_RD, SHUT_WR and SHUT_RDWR.
//
pub const shutdown_read: u64 = 0;
pub const shutdown_write: u64 = 1;
pub const shutdown_both: u64 = 2;

//
// The ioctl request that reads an interface index by name, SIOCGIFINDEX, for the zone of
// a numeric IPv6 host in socket_resolve.
//
pub const siocgifindex: u64 = 0x8933;

//
// The size of the buffer a socket address is written into: a sockaddr_storage, which
// holds the longest address, a Unix domain path of 108 bytes and its family and zero
// byte, with room to spare.
//
pub const socket_address_length: u32 = 128;

//
// One pollfd ppoll takes: the descriptor, the events wanted and the events found, in
// the kernel's layout.
//
pub const PollRecord = extern struct {
    //
    // The descriptor, or -1 for an entry ppoll ignores.
    //
    descriptor: i32,

    //
    // The events wanted, the POLLIN and POLLOUT bits.
    //
    events: i16,

    //
    // The events found, filled by ppoll.
    //
    revents: i16,
};

comptime {
    assert(@sizeOf(PollRecord) == 8);
    assert(socket_address_length > 2 + 108);
}

//
// Writes `endpoint` as a kernel socket address into `buffer`, which must hold
// socket_address_length bytes, and its length in bytes to `out_length`. Returns zero, or
// the errno that refuses the endpoint, in the positive form the file functions return:
// EINVAL for an endpoint __socket_endpoint_valid refuses and ENAMETOOLONG for a Unix
// domain path in the file system past 107 bytes, which leaves no room for its zero byte.
// The whole buffer is zeroed first, so no byte of an earlier address is passed on.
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
        std.mem.writeInt(u16, buffer[0..2], @intCast(address_family_ipv4), .little);
        buffer[2] = @intCast(endpoint.port >> 8);
        buffer[3] = @intCast(endpoint.port & 0xff);
        @memcpy(buffer[4..8], endpoint.bytes[0..4]);
        out_length.* = 16;
        return 0;
    }
    if (endpoint.family == 6) {
        std.mem.writeInt(u16, buffer[0..2], @intCast(address_family_ipv6), .little);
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
    if (path[0] != 0 and path.len > 107) {
        return error_name_too_long;
    }
    std.mem.writeInt(u16, buffer[0..2], @intCast(address_family_unix), .little);
    @memcpy(buffer[2 .. 2 + path.len], path);
    var length: u32 = 2 + endpoint.path_length;
    if (path[0] != 0) {
        buffer[length] = 0;
        length += 1;
    }
    assert(length <= socket_address_length);
    out_length.* = length;
    return 0;
}

//
// Fills `out` from a kernel socket address of `length` bytes in `buffer`, the form
// accept, getsockname and getpeername write. Returns zero, or the errno that refuses
// the address: EINVAL for an address too short for its family and EAFNOSUPPORT for a
// family this interface does not report. An address of no bytes and a Unix domain
// address with no path both give family 0 with no path, the endpoint of a socket with
// no name. The zero byte after a Unix domain path in the file system is not part of the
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
    const family = std.mem.readInt(u16, buffer[0..2], .little);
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
// Returns zero for a system call result that worked, or the negative errno of one that
// failed, in the form the socket functions return.
//
pub fn __socket_result(result: u64) i32 {
    if (is_error(result)) {
        const errno_value = error_number(result);
        assert(errno_value > 0);
        return -errno_value;
    }
    assert(result < (1 << 63));
    return 0;
}

//
// Sets the integer socket option `option` at `level` on descriptor `descriptor` to
// `value` with setsockopt, and returns zero or the negative errno that stopped it.
//
pub fn __socket_set_option(descriptor: u32, level: u64, option: u64, value: i32) i32 {
    assert(descriptor < (1 << 31));
    const result = __file_call(
        numbers.setsockopt,
        descriptor,
        level,
        option,
        @intFromPtr(&value),
        4,
        0,
    );
    return __socket_result(result);
}

//
// Reads the integer socket option `option` at `level` on descriptor `descriptor` with
// getsockopt into `out`, and returns zero or the negative errno that stopped it.
//
pub fn __socket_get_option(descriptor: u32, level: u64, option: u64, out: *i32) i32 {
    assert(descriptor < (1 << 31));
    out.* = 0;
    var length: u32 = 4;
    const result = __file_call(
        numbers.getsockopt,
        descriptor,
        level,
        option,
        @intFromPtr(out),
        @intFromPtr(&length),
        0,
    );
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(length == 4);
    return 0;
}

//
// Returns the family of the socket `handle` names, 0, 4 or 6, read from its local
// endpoint, or the negative errno that stopped the read. The type of service functions
// need it to choose between IP_TOS and IPV6_TCLASS.
//
pub fn __socket_family(handle: i64) i32 {
    var endpoint: platform.SocketEndpoint = undefined;
    const result = socket_local_endpoint(handle, &endpoint);
    if (result != 0) {
        return result;
    }
    assert(endpoint.family <= 6);
    return @intCast(endpoint.family);
}

//
// Opens a nonblocking stream socket of `family` with socket, as platform.socket_open
// describes, with SOCK_NONBLOCK and SOCK_CLOEXEC in the type so the socket is
// nonblocking from the first call on it.
//
pub fn socket_open(family: u32) i64 {
    var kernel_family: u64 = 0;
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
    const socket_type = socket_type_stream | socket_type_nonblocking | socket_type_close_on_exec;
    const result = __file_call(numbers.socket, kernel_family, socket_type, 0, 0, 0, 0);
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(result < (1 << 31));
    return @intCast(result);
}

//
// Binds `handle` to `endpoint` with bind, setting the reuse and IPv6-only options
// first, as platform.socket_bind describes.
//
pub fn socket_bind(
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
            descriptor,
            option_level_ipv6,
            option_ipv6_only,
            1,
        );
        if (option_result != 0) {
            return option_result;
        }
    }
    const result = __file_call(
        numbers.bind,
        descriptor,
        @intFromPtr(&buffer),
        length,
        0,
        0,
        0,
    );
    return __socket_result(result);
}

//
// Listens on `handle` with listen, as platform.socket_listen describes.
//
pub fn socket_listen(handle: i64, backlog: u32) i32 {
    assert(backlog < (1 << 31));
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    const result = __file_call(numbers.listen, descriptor, backlog, 0, 0, 0, 0);
    return __socket_result(result);
}

//
// Accepts one connection on `handle` with accept4, which makes the new socket
// nonblocking and close-on-exec in the same call, as platform.socket_accept describes.
// A peer address this interface cannot report closes the new socket and is the error
// returned, so no accepted socket is lost track of.
//
pub fn socket_accept(handle: i64, out: *platform.SocketEndpoint) i64 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    out.* = std.mem.zeroes(platform.SocketEndpoint);
    var buffer: [socket_address_length]u8 = std.mem.zeroes([socket_address_length]u8);
    var length: u32 = socket_address_length;
    const flags = socket_type_nonblocking | socket_type_close_on_exec;
    const result = __file_call(
        numbers.accept4,
        descriptor,
        @intFromPtr(&buffer),
        @intFromPtr(&length),
        flags,
        0,
        0,
    );
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(result < (1 << 31));
    assert(length <= socket_address_length);
    const endpoint_error = __socket_endpoint_from(&buffer, length, out);
    if (endpoint_error != 0) {
        _ = system_call(numbers.close, result, 0, 0, 0, 0, 0);
        out.* = std.mem.zeroes(platform.SocketEndpoint);
        return -endpoint_error;
    }
    return @intCast(result);
}

//
// Starts connecting `handle` to `endpoint` with connect, as platform.socket_connect
// describes. The call is made once and not again after a signal, because a connection a
// signal interrupted is still being made and a second connect would report EALREADY
// instead of the EINPROGRESS the caller waits on.
//
pub fn socket_connect(handle: i64, endpoint: *const platform.SocketEndpoint) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var buffer: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    const address_error = __socket_address(endpoint, &buffer, &length);
    if (address_error != 0) {
        return -address_error;
    }
    const result = system_call(
        numbers.connect,
        descriptor,
        @intFromPtr(&buffer),
        length,
        0,
        0,
        0,
    );
    return __socket_result(result);
}

//
// Returns the SO_ERROR value of `handle`, negated when it names a failure, as
// platform.socket_connect_error describes.
//
pub fn socket_connect_error(handle: i64) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var value: i32 = 0;
    const result = __socket_get_option(descriptor, option_level_socket, option_error, &value);
    if (result != 0) {
        return result;
    }
    assert(value >= 0);
    return -value;
}

//
// Reads from `handle` with recvfrom and no address, as platform.socket_read describes.
// A signal that interrupts the read is retried, as the file functions retry theirs,
// because the socket is nonblocking and the retry returns EAGAIN at once when no data
// has arrived.
//
pub fn socket_read(handle: i64, buffer: []u8) i64 {
    assert(buffer.len > 0);
    assert(buffer.len < (1 << 32));
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var wanted: u64 = buffer.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    const result = __file_call(
        numbers.recvfrom,
        descriptor,
        @intFromPtr(buffer.ptr),
        wanted,
        0,
        0,
        0,
    );
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(result <= wanted);
    return @intCast(result);
}

//
// Writes to `handle` with sendto and no address, with MSG_NOSIGNAL so a closed socket
// reports EPIPE instead of raising SIGPIPE, as platform.socket_write describes.
//
pub fn socket_write(handle: i64, bytes: []const u8) i64 {
    assert(bytes.len > 0);
    assert(bytes.len < (1 << 32));
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var wanted: u64 = bytes.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    const result = __file_call(
        numbers.sendto,
        descriptor,
        @intFromPtr(bytes.ptr),
        wanted,
        message_no_signal,
        0,
        0,
    );
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(result <= wanted);
    return @intCast(result);
}

//
// Shuts down the sides of `handle` the flags name, with shutdown, as
// platform.socket_shutdown describes.
//
pub fn socket_shutdown(handle: i64, read_side: bool, write_side: bool) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var how: u64 = shutdown_both;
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
    const result = __file_call(numbers.shutdown, descriptor, how, 0, 0, 0, 0);
    return __socket_result(result);
}

//
// Closes `handle` with close, once, as platform.socket_close describes, giving back any
// directory reading state the descriptor held, as file_close does.
//
pub fn socket_close(handle: i64) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    __directory_slot_release(handle);
    const result = system_call(numbers.close, descriptor, 0, 0, 0, 0, 0);
    return __socket_result(result);
}

//
// Fills `out` with the local or remote endpoint of `handle`, with getsockname or
// getpeername chosen by `remote`, for socket_local_endpoint and socket_remote_endpoint.
//
pub fn __socket_endpoint_of(handle: i64, remote: bool, out: *platform.SocketEndpoint) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    out.* = std.mem.zeroes(platform.SocketEndpoint);
    var buffer: [socket_address_length]u8 = std.mem.zeroes([socket_address_length]u8);
    var length: u32 = socket_address_length;
    var number: u64 = numbers.getsockname;
    if (remote) {
        number = numbers.getpeername;
    }
    const result = __file_call(
        number,
        descriptor,
        @intFromPtr(&buffer),
        @intFromPtr(&length),
        0,
        0,
        0,
    );
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(length <= socket_address_length);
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
pub fn socket_local_endpoint(handle: i64, out: *platform.SocketEndpoint) i32 {
    return __socket_endpoint_of(handle, false, out);
}

//
// Fills `out` with the remote endpoint of `handle`, as platform.socket_remote_endpoint
// describes.
//
pub fn socket_remote_endpoint(handle: i64, out: *platform.SocketEndpoint) i32 {
    return __socket_endpoint_of(handle, true, out);
}

//
// Sets TCP_NODELAY on `handle`, as platform.socket_set_no_delay describes.
//
pub fn socket_set_no_delay(handle: i64, enabled: bool) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var value: i32 = 0;
    if (enabled) {
        value = 1;
    }
    return __socket_set_option(descriptor, option_level_tcp, option_tcp_no_delay, value);
}

//
// Sets SO_KEEPALIVE on `handle` and, when `delay_seconds` is above zero, TCP_KEEPIDLE to
// it, as platform.socket_set_keep_alive describes. A delay past the largest value the
// option holds is cut to that value.
//
pub fn socket_set_keep_alive(handle: i64, enabled: bool, delay_seconds: u32) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var value: i32 = 0;
    if (enabled) {
        value = 1;
    }
    const result = __socket_set_option(descriptor, option_level_socket, option_keep_alive, value);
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
        descriptor,
        option_level_tcp,
        option_tcp_keep_idle,
        @intCast(delay),
    );
}

//
// Sets the type of service byte of `handle`, as platform.socket_set_type_of_service
// describes, choosing IP_TOS or IPV6_TCLASS by the socket's family.
//
pub fn socket_set_type_of_service(handle: i64, value: u32) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    if (value > 255) {
        return -error_invalid_argument;
    }
    const family = __socket_family(handle);
    if (family < 0) {
        return family;
    }
    if (family == 0) {
        return -error_operation_not_supported;
    }
    var level: u64 = option_level_ip;
    var option: u64 = option_ip_type_of_service;
    if (family == 6) {
        level = option_level_ipv6;
        option = option_ipv6_traffic_class;
    }
    return __socket_set_option(descriptor, level, option, @intCast(value));
}

//
// Returns the type of service byte of `handle`, as platform.socket_type_of_service
// describes. The unset traffic class of an IPv6 socket reads as -1 from the kernel and
// is reported as zero here.
//
pub fn socket_type_of_service(handle: i64) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    const family = __socket_family(handle);
    if (family < 0) {
        return family;
    }
    if (family == 0) {
        return -error_operation_not_supported;
    }
    var level: u64 = option_level_ip;
    var option: u64 = option_ip_type_of_service;
    if (family == 6) {
        level = option_level_ipv6;
        option = option_ipv6_traffic_class;
    }
    var value: i32 = 0;
    const result = __socket_get_option(descriptor, level, option, &value);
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
// Waits on the sockets in `polls` with ppoll, as platform.socket_poll describes. The
// pollfd array is on the stack for up to 256 sockets and in mapped memory past that, so
// a wait on many sockets allocates no memory from a heap the runtime does not have here.
// A handle outside the descriptor range is left out of the array with a descriptor of
// -1, which ppoll ignores, and gets the error bit when the wait finishes.
//
pub fn socket_poll(polls: []platform.SocketPoll, timeout_milliseconds: i32) i32 {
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
    var stack_records: [256]PollRecord = undefined;
    var records: []PollRecord = stack_records[0..0];
    var mapped: ?[*]u8 = null;
    var mapped_length: u64 = 0;
    if (polls.len <= stack_records.len) {
        records = stack_records[0..polls.len];
    } else {
        mapped_length = std.mem.alignForward(u64, polls.len * @sizeOf(PollRecord), 64 * 1024);
        mapped = map_scratch(mapped_length) orelse return -error_no_memory;
        const pointer: [*]PollRecord = @ptrCast(@alignCast(mapped.?));
        records = pointer[0..polls.len];
    }
    defer {
        if (mapped) |memory| {
            unmap(memory, mapped_length);
        }
    }
    for (polls, 0..) |entry, index| {
        var descriptor: i32 = -1;
        if (__file_descriptor(entry.handle)) |valid| {
            descriptor = @intCast(valid);
        }
        records[index] = .{
            .descriptor = descriptor,
            .events = platform.__socket_poll_events(entry.wanted),
            .revents = 0,
        };
    }
    var timeout: Timespec = .{
        .seconds = 0,
        .nanoseconds = 0,
    };
    var timeout_pointer: u64 = 0;
    if (timeout_milliseconds >= 0) {
        timeout.seconds = @divTrunc(timeout_milliseconds, 1000);
        timeout.nanoseconds = @as(i64, @mod(timeout_milliseconds, 1000)) * std.time.ns_per_ms;
        timeout_pointer = @intFromPtr(&timeout);
    }
    var records_pointer: u64 = 0;
    if (records.len > 0) {
        records_pointer = @intFromPtr(records.ptr);
    }
    const result = system_call(
        numbers.ppoll,
        records_pointer,
        records.len,
        timeout_pointer,
        0,
        8,
        0,
    );
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(result <= records.len);
    for (polls, 0..) |*entry, index| {
        if (records[index].descriptor < 0) {
            entry.ready = platform.socket_poll_error;
        } else {
            entry.ready = platform.__socket_poll_ready(records[index].revents);
        }
    }
    return 0;
}


//
// The name server settings socket_resolve reads from /etc/resolv.conf: up to three name
// servers, as endpoints with port 53, up to six search domains, and the ndots, timeout
// and attempts options with the defaults the C library uses when the file does not set
// them, 1, 5 seconds and 2. Linux has no C library for this runtime to call getaddrinfo
// in, so the lookup is made here from the same files the C library reads.
//
pub const ResolvConfig = struct {
    //
    // The name server endpoints, server_count of them.
    //
    servers: [3]platform.SocketEndpoint,

    //
    // How many name servers the file named, up to three.
    //
    server_count: u32,

    //
    // The search domain texts, search_count of them, each search_lengths bytes.
    //
    search_domains: [6][254]u8,

    //
    // How many bytes each search domain uses.
    //
    search_lengths: [6]u32,

    //
    // How many search domains the file named, up to six.
    //
    search_count: u32,

    //
    // How many dots a name needs before it is tried as written before the search
    // domains, from 0 to 15.
    //
    ndots: u32,

    //
    // How long one name server query waits, in seconds, from 1 to 30.
    //
    timeout_seconds: u32,

    //
    // How many times the name servers are asked, from 1 to 5.
    //
    attempts: u32,
};

//
// The DNS record types socket_resolve asks for: A and AAAA, and CNAME, which it follows
// to the address records of the name a CNAME points at. The class is IN, 1, and the OPT
// type, 41, is the extension record that lets an answer past 512 bytes arrive over UDP.
//
pub const dns_type_address: u32 = 1;
pub const dns_type_canonical_name: u32 = 5;
pub const dns_type_address_six: u32 = 28;
pub const dns_type_option: u32 = 41;
pub const dns_class_internet: u32 = 1;

//
// Returns the next token of a configuration line at or after `start`, the text between
// spaces and tabs, and writes where the token after it starts to `out_next`. Returns an
// empty slice when the line holds no more tokens. The '#' and ';' comment marks of
// /etc/hosts and /etc/resolv.conf end the line, so a token starting with one is no
// token.
//
pub fn __socket_config_token(line: []const u8, start: u32, out_next: *u32) []const u8 {
    assert(start <= line.len);
    var index: u32 = start;
    while (index < line.len and (line[index] == ' ' or line[index] == '\t' or
        line[index] == '\r'))
    {
        index += 1;
    }
    if (index >= line.len or line[index] == '#' or line[index] == ';') {
        out_next.* = @intCast(line.len);
        return "";
    }
    const token_start = index;
    while (index < line.len and line[index] != ' ' and line[index] != '\t' and
        line[index] != '\r' and line[index] != '#' and line[index] != ';')
    {
        index += 1;
    }
    out_next.* = index;
    assert(index > token_start);
    return line[token_start..index];
}

//
// Looks `host` up in the text of /etc/hosts and adds every endpoint it names there to
// `out`, with `port`, keeping the family `family_hint` allows, and returns the new
// count. A line is an address followed by the names it answers to; a name matches
// ignoring case, as host names compare. An address with a zone naming an interface is
// skipped, because /etc/hosts holds no such address and turning the name into a scope
// id is left to the numeric host path of socket_resolve.
//
pub fn __socket_hosts_lookup(
    text: []const u8,
    host: []const u8,
    port: u32,
    family_hint: u32,
    out: []platform.SocketEndpoint,
    count: u32,
) u32 {
    assert(port <= 65535);
    var found = count;
    var line_start: u32 = 0;
    while (line_start < text.len) {
        var line_end: u32 = line_start;
        while (line_end < text.len and text[line_end] != '\n') {
            line_end += 1;
        }
        const line = text[line_start..line_end];
        line_start = line_end + 1;
        var next: u32 = 0;
        const address_text = __socket_config_token(line, 0, &next);
        if (address_text.len == 0) {
            continue;
        }
        const numeric = platform.__socket_parse_numeric(address_text, port) orelse continue;
        if (numeric.scope_name.len > 0) {
            continue;
        }
        if (family_hint != 0 and numeric.endpoint.family != family_hint) {
            continue;
        }
        var name_next: u32 = next;
        while (true) {
            var after: u32 = 0;
            const name = __socket_config_token(line, name_next, &after);
            if (name.len == 0) {
                break;
            }
            name_next = after;
            if (platform.__socket_name_equal(name, host)) {
                found = platform.__socket_endpoint_add(out, found, &numeric.endpoint);
                break;
            }
        }
    }
    assert(found >= count);
    assert(found <= out.len);
    return found;
}

//
// Reads one option value of /etc/resolv.conf, the decimal number after the colon of an
// option such as "ndots:2", cut to the range from `low` to `high` the C library allows
// it. Returns null when the text after the colon is not a number.
//
pub fn __socket_resolv_option(text: []const u8, low: u32, high: u32) ?u32 {
    assert(low <= high);
    if (text.len == 0) {
        return null;
    }
    var value: u64 = 0;
    for (text) |byte| {
        if (byte < '0' or byte > '9') {
            return null;
        }
        value = value * 10 + (byte - '0');
        if (value > high) {
            value = high;
        }
    }
    if (value < low) {
        value = low;
    }
    assert(value >= low);
    assert(value <= high);
    return @intCast(value);
}

//
// Fills `config` from the text of /etc/resolv.conf, starting from the defaults
// ResolvConfig documents: the nameserver lines, in order, the search line, or the
// domain line when there is no search line, and the ndots, timeout and attempts
// options. A nameserver that is not a numeric address, a search domain that is not a
// host name and an option this lookup does not use are passed over, as the C library
// passes over what it cannot use. When the file names no server, the server is the
// loopback address, which is where the C library asks then.
//
pub fn __socket_resolv_parse(text: []const u8, config: *ResolvConfig) void {
    config.* = std.mem.zeroes(ResolvConfig);
    config.ndots = 1;
    config.timeout_seconds = 5;
    config.attempts = 2;
    var domain: [254]u8 = undefined;
    var domain_length: u32 = 0;
    var line_start: u32 = 0;
    while (line_start < text.len) {
        var line_end: u32 = line_start;
        while (line_end < text.len and text[line_end] != '\n') {
            line_end += 1;
        }
        const line = text[line_start..line_end];
        line_start = line_end + 1;
        var next: u32 = 0;
        const keyword = __socket_config_token(line, 0, &next);
        if (std.mem.eql(u8, keyword, "nameserver")) {
            var after: u32 = 0;
            const address_text = __socket_config_token(line, next, &after);
            if (platform.__socket_parse_numeric(address_text, 53)) |numeric| {
                if (numeric.scope_name.len == 0 and config.server_count < 3) {
                    config.servers[config.server_count] = numeric.endpoint;
                    config.server_count += 1;
                }
            }
        } else {
            if (std.mem.eql(u8, keyword, "search")) {
                config.search_count = 0;
                var search_next: u32 = next;
                while (config.search_count < 6) {
                    var after: u32 = 0;
                    const domain_text = __socket_config_token(line, search_next, &after);
                    if (domain_text.len == 0) {
                        break;
                    }
                    search_next = after;
                    if (domain_text.len <= 253 and platform.__socket_name_valid(domain_text)) {
                        const slot = config.search_count;
                        @memcpy(config.search_domains[slot][0..domain_text.len], domain_text);
                        config.search_lengths[slot] = @intCast(domain_text.len);
                        config.search_count += 1;
                    }
                }
            } else {
                if (std.mem.eql(u8, keyword, "domain")) {
                    var after: u32 = 0;
                    const domain_text = __socket_config_token(line, next, &after);
                    if (domain_text.len <= 253 and platform.__socket_name_valid(domain_text)) {
                        @memcpy(domain[0..domain_text.len], domain_text);
                        domain_length = @intCast(domain_text.len);
                    }
                } else {
                    if (std.mem.eql(u8, keyword, "options")) {
                        var option_next: u32 = next;
                        while (true) {
                            var after: u32 = 0;
                            const option = __socket_config_token(line, option_next, &after);
                            if (option.len == 0) {
                                break;
                            }
                            option_next = after;
                            if (std.mem.startsWith(u8, option, "ndots:")) {
                                if (__socket_resolv_option(option[6..], 0, 15)) |value| {
                                    config.ndots = value;
                                }
                            } else {
                                if (std.mem.startsWith(u8, option, "timeout:")) {
                                    if (__socket_resolv_option(option[8..], 1, 30)) |value| {
                                        config.timeout_seconds = value;
                                    }
                                } else {
                                    if (std.mem.startsWith(u8, option, "attempts:")) {
                                        if (__socket_resolv_option(option[9..], 1, 5)) |value| {
                                            config.attempts = value;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    if (config.search_count == 0 and domain_length > 0) {
        @memcpy(config.search_domains[0][0..domain_length], domain[0..domain_length]);
        config.search_lengths[0] = domain_length;
        config.search_count = 1;
    }
    if (config.server_count == 0) {
        var server = std.mem.zeroes(platform.SocketEndpoint);
        server.family = 4;
        server.port = 53;
        server.bytes[0] = 127;
        server.bytes[3] = 1;
        config.servers[0] = server;
        config.server_count = 1;
    }
    assert(config.server_count >= 1);
    assert(config.server_count <= 3);
}

//
// Writes the DNS query for `name` and record type `record_type` into `buffer` with the
// query id `id`, and returns its length in bytes, or zero when the name does not fit.
// The query asks for recursion and carries an OPT record offering a 4096-byte answer, so
// an answer with many addresses arrives over UDP instead of being cut short. The name is
// written as length-prefixed labels with a zero byte at the end, as DNS names are.
//
pub fn __socket_dns_query_packet(
    name: []const u8,
    record_type: u32,
    id: u16,
    buffer: []u8,
) u32 {
    assert(name.len <= 253);
    assert(buffer.len >= 512);
    @memset(buffer[0..12], 0);
    std.mem.writeInt(u16, buffer[0..2], id, .big);
    std.mem.writeInt(u16, buffer[2..4], 0x0100, .big);
    std.mem.writeInt(u16, buffer[4..6], 1, .big);
    std.mem.writeInt(u16, buffer[10..12], 1, .big);
    var written: u32 = 12;
    var label_start: u32 = 0;
    var index: u32 = 0;
    var bare_name = name;
    if (bare_name.len > 0 and bare_name[bare_name.len - 1] == '.') {
        bare_name = bare_name[0 .. bare_name.len - 1];
    }
    while (index <= bare_name.len) {
        if (index == bare_name.len or bare_name[index] == '.') {
            const label = bare_name[label_start..index];
            if (label.len == 0 or label.len > 63) {
                return 0;
            }
            if (written + 1 + label.len + 1 + 4 + 11 > buffer.len) {
                return 0;
            }
            buffer[written] = @intCast(label.len);
            written += 1;
            @memcpy(buffer[written .. written + label.len], label);
            written += @intCast(label.len);
            label_start = index + 1;
        }
        index += 1;
    }
    buffer[written] = 0;
    written += 1;
    std.mem.writeInt(u16, buffer[written..][0..2], @intCast(record_type), .big);
    std.mem.writeInt(u16, buffer[written + 2 ..][0..2], @intCast(dns_class_internet), .big);
    written += 4;
    buffer[written] = 0;
    std.mem.writeInt(u16, buffer[written + 1 ..][0..2], @intCast(dns_type_option), .big);
    std.mem.writeInt(u16, buffer[written + 3 ..][0..2], 4096, .big);
    @memset(buffer[written + 5 .. written + 11], 0);
    written += 11;
    assert(written <= buffer.len);
    return written;
}

//
// Returns the offset just past the DNS name at `offset` in `packet`, following no
// compression pointer, because a pointer is the whole name at the place it stands and
// the record continues after the pointer's two bytes. Returns null for a name that runs
// past the packet, a label past 63 bytes or a pointer that is cut short.
//
pub fn __socket_dns_skip_name(packet: []const u8, offset: u32) ?u32 {
    assert(offset <= packet.len);
    var index: u32 = offset;
    while (true) {
        if (index >= packet.len) {
            return null;
        }
        const length = packet[index];
        if (length == 0) {
            return index + 1;
        }
        if (length & 0xc0 == 0xc0) {
            if (index + 2 > packet.len) {
                return null;
            }
            return index + 2;
        }
        if (length & 0xc0 != 0) {
            return null;
        }
        index += 1 + length;
        if (index > packet.len) {
            return null;
        }
    }
}

//
// Writes the DNS name at `offset` in `packet` into `buffer` as dotted text without a
// trailing dot, following compression pointers, and returns it, or null for a name that
// runs past the packet, a pointer loop, a label past 63 bytes or a name that does not
// fit the buffer. At most sixteen pointers are followed, which bounds the work a
// crafted packet can cause; a real answer uses one or two.
//
pub fn __socket_dns_name(packet: []const u8, offset: u32, buffer: []u8) ?[]u8 {
    assert(offset <= packet.len);
    assert(buffer.len > 253);
    var written: u32 = 0;
    var index: u32 = offset;
    var pointers: u32 = 0;
    while (true) {
        if (index >= packet.len) {
            return null;
        }
        const length = packet[index];
        if (length == 0) {
            break;
        }
        if (length & 0xc0 == 0xc0) {
            if (index + 2 > packet.len) {
                return null;
            }
            pointers += 1;
            if (pointers > 16) {
                return null;
            }
            index = (@as(u32, length & 0x3f) << 8) | packet[index + 1];
            continue;
        }
        if (length & 0xc0 != 0) {
            return null;
        }
        if (index + 1 + length > packet.len) {
            return null;
        }
        if (written > 0) {
            if (written + 1 > buffer.len) {
                return null;
            }
            buffer[written] = '.';
            written += 1;
        }
        if (written + length > buffer.len) {
            return null;
        }
        @memcpy(buffer[written .. written + length], packet[index + 1 .. index + 1 + length]);
        written += length;
        index += 1 + length;
    }
    assert(written <= buffer.len);
    return buffer[0..written];
}

//
// Reads a DNS answer in `packet` to the query with id `id` for `name` and record type
// `record_type`, adding the address endpoints it holds to `out` with `port` and
// returning the new count in `out_count`. Returns zero when the answer holds an address,
// -2 when the server answers that the name is not known, -5 when the name is known with
// no address of the type asked for, -3 for a server failure worth retrying, -4 for an
// answer that does not match the query or cannot be read, and 1 when the answer was cut
// short and the query is to be made again over TCP. When the answer holds a CNAME and no
// address, the name it points at is written to `canonical_buffer` with its length in
// `canonical_length`, for the caller to ask about that name instead.
//
pub fn __socket_dns_parse_answer(
    packet: []const u8,
    id: u16,
    name: []const u8,
    record_type: u32,
    port: u32,
    out: []platform.SocketEndpoint,
    out_count: *u32,
    canonical_buffer: []u8,
    canonical_length: *u32,
) i32 {
    assert(port <= 65535);
    assert(out_count.* <= out.len);
    canonical_length.* = 0;
    if (packet.len < 12) {
        return -4;
    }
    if (std.mem.readInt(u16, packet[0..2], .big) != id) {
        return -4;
    }
    const flags = std.mem.readInt(u16, packet[2..4], .big);
    if (flags & 0x8000 == 0) {
        return -4;
    }
    const response_code = flags & 0x000f;
    if (response_code == 3) {
        return -2;
    }
    if (response_code == 2 or response_code == 5) {
        return -3;
    }
    if (response_code != 0) {
        return -4;
    }
    if (flags & 0x0200 != 0) {
        return 1;
    }
    const question_count = std.mem.readInt(u16, packet[4..6], .big);
    const answer_count = std.mem.readInt(u16, packet[6..8], .big);
    if (question_count != 1) {
        return -4;
    }
    var name_buffer: [512]u8 = undefined;
    const question_name = __socket_dns_name(packet, 12, &name_buffer) orelse return -4;
    if (!platform.__socket_name_equal(question_name, name)) {
        return -4;
    }
    var offset = __socket_dns_skip_name(packet, 12) orelse return -4;
    if (offset + 4 > packet.len) {
        return -4;
    }
    if (std.mem.readInt(u16, packet[offset..][0..2], .big) != record_type) {
        return -4;
    }
    offset += 4;
    const starting_count = out_count.*;
    var answer_index: u32 = 0;
    while (answer_index < answer_count) {
        answer_index += 1;
        offset = __socket_dns_skip_name(packet, offset) orelse return -4;
        if (offset + 10 > packet.len) {
            return -4;
        }
        const answer_type = std.mem.readInt(u16, packet[offset..][0..2], .big);
        const answer_class = std.mem.readInt(u16, packet[offset + 2 ..][0..2], .big);
        const data_length = std.mem.readInt(u16, packet[offset + 8 ..][0..2], .big);
        offset += 10;
        if (offset + data_length > packet.len) {
            return -4;
        }
        const data = packet[offset .. offset + data_length];
        if (answer_class == dns_class_internet and answer_type == record_type) {
            var endpoint = std.mem.zeroes(platform.SocketEndpoint);
            endpoint.port = port;
            if (record_type == dns_type_address and data_length == 4) {
                endpoint.family = 4;
                @memcpy(endpoint.bytes[0..4], data);
                out_count.* = platform.__socket_endpoint_add(out, out_count.*, &endpoint);
            } else {
                if (record_type == dns_type_address_six and data_length == 16) {
                    endpoint.family = 6;
                    @memcpy(&endpoint.bytes, data);
                    out_count.* = platform.__socket_endpoint_add(out, out_count.*, &endpoint);
                }
            }
        } else {
            if (answer_class == dns_class_internet and
                answer_type == dns_type_canonical_name)
            {
                if (__socket_dns_name(packet, offset, canonical_buffer)) |canonical| {
                    canonical_length.* = @intCast(canonical.len);
                }
            }
        }
        offset += data_length;
    }
    if (out_count.* > starting_count) {
        return 0;
    }
    if (canonical_length.* > 0) {
        return -5;
    }
    return -5;
}


//
// Sends the DNS query in `packet` to the name server `server` over TCP and reads the
// answer into `answer`, returning its length, or zero when the connection or the answer
// fails. The two-byte length before the packet and the answer is the framing DNS over
// TCP uses. The wait for each step is bounded by `timeout_milliseconds`, so a server
// that accepts and then sends no answer does not hold the lookup past its time.
//
pub fn __socket_dns_tcp_exchange(
    server: *const platform.SocketEndpoint,
    packet: []const u8,
    answer: []u8,
    timeout_milliseconds: i32,
) u32 {
    assert(packet.len <= 65535);
    assert(answer.len >= 512);
    const handle = socket_open(server.family);
    if (handle < 0) {
        return 0;
    }
    defer _ = socket_close(handle);
    const connect_result = socket_connect(handle, server);
    if (connect_result == -error_in_progress) {
        var polls: [1]platform.SocketPoll = .{.{
            .handle = handle,
            .wanted = platform.socket_poll_write,
            .ready = 0,
        }};
        if (socket_poll(&polls, timeout_milliseconds) != 0) {
            return 0;
        }
        if (polls[0].ready == 0) {
            return 0;
        }
        if (socket_connect_error(handle) != 0) {
            return 0;
        }
    } else {
        if (connect_result != 0) {
            return 0;
        }
    }
    var framed: [2]u8 = undefined;
    std.mem.writeInt(u16, &framed, @intCast(packet.len), .big);
    if (!__socket_dns_tcp_write(handle, &framed, timeout_milliseconds)) {
        return 0;
    }
    if (!__socket_dns_tcp_write(handle, packet, timeout_milliseconds)) {
        return 0;
    }
    var length_bytes: [2]u8 = undefined;
    if (!__socket_dns_tcp_read(handle, &length_bytes, timeout_milliseconds)) {
        return 0;
    }
    const answer_length = std.mem.readInt(u16, &length_bytes, .big);
    if (answer_length > answer.len) {
        return 0;
    }
    if (!__socket_dns_tcp_read(handle, answer[0..answer_length], timeout_milliseconds)) {
        return 0;
    }
    assert(answer_length <= answer.len);
    return answer_length;
}

//
// Writes every byte of `bytes` to the DNS-over-TCP socket `handle`, waiting for it to
// become writable when it can take no more, and returns whether every byte was written
// within `timeout_milliseconds` of waiting in all.
//
pub fn __socket_dns_tcp_write(handle: i64, bytes: []const u8, timeout_milliseconds: i32) bool {
    assert(bytes.len > 0);
    var written: u32 = 0;
    var waits: u32 = 0;
    while (written < bytes.len) {
        const result = socket_write(handle, bytes[written..]);
        if (result > 0) {
            written += @intCast(result);
            continue;
        }
        if (result != -error_again) {
            return false;
        }
        waits += 1;
        if (waits > 100) {
            return false;
        }
        var polls: [1]platform.SocketPoll = .{.{
            .handle = handle,
            .wanted = platform.socket_poll_write,
            .ready = 0,
        }};
        if (socket_poll(&polls, timeout_milliseconds) != 0) {
            return false;
        }
        if (polls[0].ready == 0) {
            return false;
        }
    }
    assert(written == bytes.len);
    return true;
}

//
// Reads exactly buffer.len bytes from the DNS-over-TCP socket `handle` into `buffer`,
// waiting for it to become readable when no data has arrived, and returns whether every
// byte was read. The end of the stream before the buffer fills is a failure.
//
pub fn __socket_dns_tcp_read(handle: i64, buffer: []u8, timeout_milliseconds: i32) bool {
    assert(buffer.len > 0);
    var read_count: u32 = 0;
    var waits: u32 = 0;
    while (read_count < buffer.len) {
        const result = socket_read(handle, buffer[read_count..]);
        if (result > 0) {
            read_count += @intCast(result);
            continue;
        }
        if (result != -error_again) {
            return false;
        }
        waits += 1;
        if (waits > 100) {
            return false;
        }
        var polls: [1]platform.SocketPoll = .{.{
            .handle = handle,
            .wanted = platform.socket_poll_read,
            .ready = 0,
        }};
        if (socket_poll(&polls, timeout_milliseconds) != 0) {
            return false;
        }
        if (polls[0].ready == 0) {
            return false;
        }
    }
    assert(read_count == buffer.len);
    return true;
}

//
// Asks one name server `server` for the `record_type` records of `name` over UDP, and
// over TCP when the answer is cut short, adding the endpoints to `out` with `port`.
// Returns what __socket_dns_parse_answer returns, with 1 turned into the result of the
// TCP exchange, and -3 when the server does not answer within `timeout_seconds` or the
// exchange fails. The query id is drawn from the kernel's random source, and an answer
// that does not match the query is passed over while the wait lasts, so a stray packet
// does not end the lookup.
//
pub fn __socket_dns_ask_server(
    server: *const platform.SocketEndpoint,
    name: []const u8,
    record_type: u32,
    port: u32,
    timeout_seconds: u32,
    out: []platform.SocketEndpoint,
    out_count: *u32,
    canonical_buffer: []u8,
    canonical_length: *u32,
) i32 {
    assert(timeout_seconds >= 1);
    assert(timeout_seconds <= 30);
    var id_bytes: [2]u8 = undefined;
    fill_random(&id_bytes);
    const id = std.mem.readInt(u16, &id_bytes, .little);
    var packet_buffer: [512]u8 = undefined;
    const packet_length = __socket_dns_query_packet(name, record_type, id, &packet_buffer);
    if (packet_length == 0) {
        return -4;
    }
    const packet = packet_buffer[0..packet_length];
    var kernel_family: u64 = address_family_ipv4;
    if (server.family == 6) {
        kernel_family = address_family_ipv6;
    }
    const socket_type = socket_type_datagram | socket_type_nonblocking |
        socket_type_close_on_exec;
    const opened = __file_call(numbers.socket, kernel_family, socket_type, 0, 0, 0, 0);
    if (is_error(opened)) {
        return -3;
    }
    const descriptor: u32 = @intCast(opened);
    defer _ = system_call(numbers.close, descriptor, 0, 0, 0, 0, 0);
    var address_buffer: [socket_address_length]u8 = undefined;
    var address_length: u32 = 0;
    if (__socket_address(server, &address_buffer, &address_length) != 0) {
        return -3;
    }
    const connected = system_call(
        numbers.connect,
        descriptor,
        @intFromPtr(&address_buffer),
        address_length,
        0,
        0,
        0,
    );
    if (is_error(connected)) {
        return -3;
    }
    const sent = __file_call(
        numbers.sendto,
        descriptor,
        @intFromPtr(packet.ptr),
        packet.len,
        message_no_signal,
        0,
        0,
    );
    if (is_error(sent) or sent != packet.len) {
        return -3;
    }
    const deadline = clock_nanoseconds(clock_monotonic) +
        @as(u64, timeout_seconds) * std.time.ns_per_s;
    var answer_buffer: [4096]u8 = undefined;
    var stray_packets: u32 = 0;
    while (stray_packets < 100) {
        const now = clock_nanoseconds(clock_monotonic);
        if (now >= deadline) {
            return -3;
        }
        const remaining_ms: i32 = @intCast((deadline - now) / std.time.ns_per_ms + 1);
        var polls: [1]platform.SocketPoll = .{.{
            .handle = descriptor,
            .wanted = platform.socket_poll_read,
            .ready = 0,
        }};
        if (socket_poll(&polls, remaining_ms) != 0) {
            return -3;
        }
        if (polls[0].ready == 0) {
            return -3;
        }
        const received = __file_call(
            numbers.recvfrom,
            descriptor,
            @intFromPtr(&answer_buffer),
            answer_buffer.len,
            0,
            0,
            0,
        );
        if (is_error(received)) {
            return -3;
        }
        const answer = answer_buffer[0..@intCast(received)];
        const parsed = __socket_dns_parse_answer(
            answer,
            id,
            name,
            record_type,
            port,
            out,
            out_count,
            canonical_buffer,
            canonical_length,
        );
        if (parsed == 1) {
            var tcp_answer: [8192]u8 = undefined;
            const tcp_length = __socket_dns_tcp_exchange(
                server,
                packet,
                &tcp_answer,
                @intCast(timeout_seconds * 1000),
            );
            if (tcp_length == 0) {
                return -3;
            }
            const tcp_parsed = __socket_dns_parse_answer(
                tcp_answer[0..tcp_length],
                id,
                name,
                record_type,
                port,
                out,
                out_count,
                canonical_buffer,
                canonical_length,
            );
            if (tcp_parsed == 1) {
                return -3;
            }
            return tcp_parsed;
        }
        if (parsed == -4) {
            stray_packets += 1;
            continue;
        }
        return parsed;
    }
    assert(stray_packets == 100);
    return -3;
}

//
// Asks the name servers of `config` for the `record_type` records of `name`, each server
// in turn for `attempts` rounds, following a CNAME to the name it points at up to eight
// times, and adds the endpoints to `out` with `port`. Returns zero when an address was
// found, and otherwise the error of the last answer that named one: -2, -5 or -3 as
// platform.socket_resolve documents them, with a temporary failure reported over a
// not-known answer when both were seen, because retrying can still succeed then.
//
pub fn __socket_dns_ask(
    config: *const ResolvConfig,
    name: []const u8,
    record_type: u32,
    port: u32,
    depth: u32,
    out: []platform.SocketEndpoint,
    out_count: *u32,
) i32 {
    assert(depth <= 8);
    assert(config.server_count >= 1);
    var last_error: i32 = -3;
    var attempt: u32 = 0;
    while (attempt < config.attempts) {
        attempt += 1;
        var server_index: u32 = 0;
        while (server_index < config.server_count) {
            const server = &config.servers[server_index];
            server_index += 1;
            var canonical_buffer: [512]u8 = undefined;
            var canonical_length: u32 = 0;
            const result = __socket_dns_ask_server(
                server,
                name,
                record_type,
                port,
                config.timeout_seconds,
                out,
                out_count,
                &canonical_buffer,
                &canonical_length,
            );
            if (result == 0) {
                return 0;
            }
            if (canonical_length > 0 and depth < 8) {
                const canonical = canonical_buffer[0..canonical_length];
                if (platform.__socket_name_valid(canonical)) {
                    const followed = __socket_dns_ask(
                        config,
                        canonical,
                        record_type,
                        port,
                        depth + 1,
                        out,
                        out_count,
                    );
                    if (followed == 0) {
                        return 0;
                    }
                    last_error = followed;
                    continue;
                }
            }
            if (result == -2 or result == -5) {
                if (last_error != -3 or attempt == config.attempts) {
                    last_error = result;
                }
                if (result == -2) {
                    return -2;
                }
                continue;
            }
            last_error = -3;
        }
    }
    assert(last_error < 0);
    return last_error;
}

//
// Returns the scope id of the interface named `name`, read with SIOCGIFINDEX, or zero
// when no interface has that name. Interface names are at most fifteen bytes and a
// longer name names no interface.
//
pub fn __socket_interface_index(name: []const u8) u32 {
    assert(name.len > 0);
    if (name.len >= 16) {
        return 0;
    }
    const descriptor = open_interface_socket() orelse return 0;
    defer _ = system_call(numbers.close, descriptor, 0, 0, 0, 0, 0);
    var request: Ifreq = std.mem.zeroes(Ifreq);
    @memcpy(request.name[0..name.len], name);
    if (!ioctl_request(descriptor, siocgifindex, &request)) {
        return 0;
    }
    const bytes: *const [40]u8 = @ptrCast(&request);
    const index = std.mem.readInt(i32, bytes[16..20], .little);
    if (index <= 0) {
        return 0;
    }
    assert(index > 0);
    return @intCast(index);
}

//
// Returns whether `host` is written as a numeric IPv4 address that failed to read as
// one, such as "999.1.1.1" or "1.2.3.4.5": every dot-separated part reads as an
// inet_aton number and there is more than one part, or the one part is hexadecimal. Such
// a host is a mistyped address, not a name to send to a name server.
//
pub fn __socket_numeric_attempt(host: []const u8) bool {
    assert(host.len > 0);
    var part_count: u32 = 0;
    var start: u32 = 0;
    var index: u32 = 0;
    while (index <= host.len) {
        if (index == host.len or host[index] == '.') {
            if (platform.__socket_aton_part(host[start..index]) == null) {
                return false;
            }
            part_count += 1;
            start = index + 1;
        }
        index += 1;
    }
    if (part_count > 1) {
        return true;
    }
    assert(part_count == 1);
    return host.len > 2 and host[0] == '0' and (host[1] == 'x' or host[1] == 'X');
}

//
// Looks `host` up as platform.socket_resolve describes: a numeric host at once, then
// /etc/hosts, then the loopback addresses for "localhost", then the name servers of
// /etc/resolv.conf with its search domains. The two files are read into mapped memory,
// one mebibyte each, which holds every hosts file a machine ordinarily keeps; a longer
// file is read to that length.
//
pub fn socket_resolve(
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
            endpoint.scope_id = __socket_interface_index(numeric.scope_name);
            if (endpoint.scope_id == 0) {
                return -2;
            }
        }
        out[0] = endpoint;
        out_count.* = 1;
        return 0;
    }
    if (std.mem.indexOfScalar(u8, host, ':') != null) {
        return -2;
    }
    if (std.mem.indexOfScalar(u8, host, '%') != null) {
        return -2;
    }
    if (__socket_numeric_attempt(host)) {
        return -2;
    }
    if (!platform.__socket_name_valid(host)) {
        return -2;
    }
    const scratch_length: u64 = 1024 * 1024;
    const scratch = map_scratch(scratch_length) orelse return -10;
    defer unmap(scratch, scratch_length);
    const hosts_text = read_file("/etc/hosts", scratch[0..scratch_length]);
    if (hosts_text) |text| {
        out_count.* = __socket_hosts_lookup(
            text,
            host,
            service_port,
            family_hint,
            out,
            0,
        );
        if (out_count.* > 0) {
            return 0;
        }
    }
    if (platform.__socket_name_equal(host, "localhost")) {
        if (family_hint != 6) {
            var endpoint = std.mem.zeroes(platform.SocketEndpoint);
            endpoint.family = 4;
            endpoint.port = service_port;
            endpoint.bytes[0] = 127;
            endpoint.bytes[3] = 1;
            out_count.* = platform.__socket_endpoint_add(out, out_count.*, &endpoint);
        }
        if (family_hint != 4) {
            var endpoint = std.mem.zeroes(platform.SocketEndpoint);
            endpoint.family = 6;
            endpoint.port = service_port;
            endpoint.bytes[15] = 1;
            out_count.* = platform.__socket_endpoint_add(out, out_count.*, &endpoint);
        }
        assert(out_count.* > 0);
        return 0;
    }
    var config: ResolvConfig = undefined;
    const resolv_text = read_file("/etc/resolv.conf", scratch[0..scratch_length]);
    if (resolv_text) |text| {
        __socket_resolv_parse(text, &config);
    } else {
        __socket_resolv_parse("", &config);
    }
    var candidate_names: [7][254]u8 = undefined;
    var candidate_lengths: [7]u32 = .{ 0, 0, 0, 0, 0, 0, 0 };
    var candidate_count: u32 = 0;
    var bare_host = host;
    var absolute = false;
    if (bare_host[bare_host.len - 1] == '.') {
        bare_host = bare_host[0 .. bare_host.len - 1];
        absolute = true;
    }
    var dot_count: u32 = 0;
    for (bare_host) |byte| {
        if (byte == '.') {
            dot_count += 1;
        }
    }
    var host_first = absolute or dot_count >= config.ndots;
    if (config.search_count == 0) {
        host_first = true;
    }
    var order_index: u32 = 0;
    while (order_index < 2) {
        order_index += 1;
        const write_host = (order_index == 1) == host_first;
        if (write_host) {
            @memcpy(candidate_names[candidate_count][0..bare_host.len], bare_host);
            candidate_lengths[candidate_count] = @intCast(bare_host.len);
            candidate_count += 1;
        } else {
            if (!absolute) {
                var search_index: u32 = 0;
                while (search_index < config.search_count) {
                    const domain_length = config.search_lengths[search_index];
                    const domain = config.search_domains[search_index][0..domain_length];
                    search_index += 1;
                    if (bare_host.len + 1 + domain.len > 253) {
                        continue;
                    }
                    const slot = candidate_count;
                    @memcpy(candidate_names[slot][0..bare_host.len], bare_host);
                    candidate_names[slot][bare_host.len] = '.';
                    @memcpy(
                        candidate_names[slot][bare_host.len + 1 .. bare_host.len + 1 + domain.len],
                        domain,
                    );
                    candidate_lengths[slot] = @intCast(bare_host.len + 1 + domain.len);
                    candidate_count += 1;
                }
            }
        }
    }
    assert(candidate_count >= 1);
    assert(candidate_count <= 7);
    var last_error: i32 = -2;
    var candidate_index: u32 = 0;
    while (candidate_index < candidate_count) {
        const candidate = candidate_names[candidate_index][0..candidate_lengths[candidate_index]];
        candidate_index += 1;
        const starting_count = out_count.*;
        var candidate_error: i32 = -5;
        if (family_hint != 6) {
            const result = __socket_dns_ask(
                &config,
                candidate,
                dns_type_address,
                service_port,
                0,
                out,
                out_count,
            );
            if (result != 0) {
                candidate_error = result;
            }
        }
        if (family_hint != 4) {
            const result = __socket_dns_ask(
                &config,
                candidate,
                dns_type_address_six,
                service_port,
                0,
                out,
                out_count,
            );
            if (result != 0 and candidate_error == -5) {
                candidate_error = result;
            }
        }
        if (out_count.* > starting_count) {
            return 0;
        }
        if (candidate_error == -3) {
            last_error = -3;
        } else {
            if (last_error != -3) {
                last_error = candidate_error;
            }
        }
    }
    assert(last_error < 0);
    return last_error;
}



//
// The datagram socket options datagram_bind and datagram_set_option set on Linux:
// SO_BROADCAST, SO_SNDBUF, SO_RCVBUF and SO_REUSEPORT at the socket level; IP_TTL,
// IP_MULTICAST_IF, IP_MULTICAST_TTL, IP_MULTICAST_LOOP, IP_ADD_MEMBERSHIP,
// IP_DROP_MEMBERSHIP, IP_ADD_SOURCE_MEMBERSHIP and IP_DROP_SOURCE_MEMBERSHIP at the IPv4
// level; and IPV6_UNICAST_HOPS, IPV6_MULTICAST_IF, IPV6_MULTICAST_HOPS,
// IPV6_MULTICAST_LOOP, IPV6_ADD_MEMBERSHIP, IPV6_DROP_MEMBERSHIP, MCAST_JOIN_SOURCE_GROUP
// and MCAST_LEAVE_SOURCE_GROUP at the IPv6 level.
//
pub const option_broadcast: u64 = 6;
pub const option_send_buffer: u64 = 7;
pub const option_receive_buffer: u64 = 8;
pub const option_reuse_port: u64 = 15;
pub const option_ip_ttl: u64 = 2;
pub const option_ip_multicast_interface: u64 = 32;
pub const option_ip_multicast_ttl: u64 = 33;
pub const option_ip_multicast_loop: u64 = 34;
pub const option_ip_add_membership: u64 = 35;
pub const option_ip_drop_membership: u64 = 36;
pub const option_ip_add_source_membership: u64 = 39;
pub const option_ip_drop_source_membership: u64 = 40;
pub const option_ipv6_unicast_hops: u64 = 16;
pub const option_ipv6_multicast_interface: u64 = 17;
pub const option_ipv6_multicast_hops: u64 = 18;
pub const option_ipv6_multicast_loop: u64 = 19;
pub const option_ipv6_add_membership: u64 = 20;
pub const option_ipv6_drop_membership: u64 = 21;
pub const option_join_source_group: u64 = 46;
pub const option_leave_source_group: u64 = 47;

//
// The size of the group_source_req MCAST_JOIN_SOURCE_GROUP takes on Linux: the interface
// index, padding to the eight-byte alignment of sockaddr_storage, and the group and the
// source as two 128-byte socket addresses.
//
pub const group_source_request_length: u32 = 264;

//
// Sets the socket option `option` at `level` on `descriptor` to the bytes of `value`,
// for the options whose value is not one integer, and returns zero or the negative errno
// that stopped it.
//
pub fn __datagram_set_bytes(descriptor: u32, level: u64, option: u64, value: []const u8) i32 {
    assert(descriptor < (1 << 31));
    assert(value.len > 0);
    const result = __file_call(
        numbers.setsockopt,
        descriptor,
        level,
        option,
        @intFromPtr(value.ptr),
        value.len,
        0,
    );
    return __socket_result(result);
}

//
// Opens a nonblocking datagram socket of `family` with socket, as platform.datagram_open
// describes, with SOCK_NONBLOCK and SOCK_CLOEXEC in the type.
//
pub fn datagram_open(family: u32) i64 {
    var kernel_family: u64 = address_family_ipv4;
    if (family == 6) {
        kernel_family = address_family_ipv6;
    } else {
        if (family != 4) {
            return -error_family_not_supported;
        }
    }
    const socket_type = socket_type_datagram | socket_type_nonblocking | socket_type_close_on_exec;
    const result = __file_call(numbers.socket, kernel_family, socket_type, 0, 0, 0, 0);
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(result < (1 << 31));
    return @intCast(result);
}

//
// Binds the datagram socket `handle` with the reuse and IPv6-only options the flags ask
// for, as platform.datagram_bind describes.
//
pub fn datagram_bind(handle: i64, endpoint: *const platform.SocketEndpoint, flags: u32) i32 {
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
        const result = __socket_set_option(descriptor, option_level_socket, option_reuse_address, 1);
        if (result != 0) {
            return result;
        }
    }
    if (flags & platform.datagram_bind_reuse_port != 0) {
        const result = __socket_set_option(descriptor, option_level_socket, option_reuse_port, 1);
        if (result != 0) {
            return result;
        }
    }
    if (flags & platform.datagram_bind_ipv6_only != 0) {
        const result = __socket_set_option(descriptor, option_level_ipv6, option_ipv6_only, 1);
        if (result != 0) {
            return result;
        }
    }
    const result = __file_call(numbers.bind, descriptor, @intFromPtr(&buffer), length, 0, 0, 0);
    const code = __socket_result(result);
    if (code == -error_family_not_supported) {
        return -error_invalid_argument;
    }
    return code;
}

//
// Sends one datagram on `handle` with sendto, to `endpoint` or to the connected address
// when it is null, as platform.datagram_send describes.
//
pub fn datagram_send(
    handle: i64,
    bytes: []const u8,
    endpoint: ?*const platform.SocketEndpoint,
) i64 {
    assert(bytes.len < (1 << 31));
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var buffer: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    var address: u64 = 0;
    if (endpoint) |destination| {
        const address_error = __socket_address(destination, &buffer, &length);
        if (address_error != 0) {
            return -address_error;
        }
        address = @intFromPtr(&buffer);
    }
    const result = __file_call(
        numbers.sendto,
        descriptor,
        @intFromPtr(bytes.ptr),
        bytes.len,
        message_no_signal,
        address,
        length,
    );
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(result <= bytes.len);
    return @intCast(result);
}

//
// Receives one datagram on `handle` with recvfrom, as platform.datagram_receive
// describes.
//
pub fn datagram_receive(handle: i64, buffer: []u8, out: *platform.SocketEndpoint) i64 {
    assert(buffer.len > 0);
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var address: [socket_address_length]u8 = std.mem.zeroes([socket_address_length]u8);
    var length: u32 = socket_address_length;
    const result = __file_call(
        numbers.recvfrom,
        descriptor,
        @intFromPtr(buffer.ptr),
        buffer.len,
        0,
        @intFromPtr(&address),
        @intFromPtr(&length),
    );
    if (is_error(result)) {
        return -error_number(result);
    }
    assert(result <= buffer.len);
    const endpoint_error = __socket_endpoint_from(&address, @min(length, socket_address_length), out);
    if (endpoint_error != 0) {
        return -endpoint_error;
    }
    return @intCast(result);
}

//
// Disconnects the datagram socket `handle` with a connect to an AF_UNSPEC address, as
// platform.datagram_disconnect describes.
//
pub fn datagram_disconnect(handle: i64) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    const address = std.mem.zeroes([16]u8);
    const result = __file_call(numbers.connect, descriptor, @intFromPtr(&address), 16, 0, 0, 0);
    return __socket_result(result);
}

//
// Sets one integer option of the datagram socket `handle`, as platform.datagram_set_option
// describes.
//
pub fn datagram_set_option(
    handle: i64,
    ipv6: bool,
    option: platform.DatagramOption,
    value: i32,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var level: u64 = option_level_ip;
    if (ipv6) {
        level = option_level_ipv6;
    }
    const name: u64 = switch (option) {
        .broadcast => option_broadcast,
        .ttl => if (ipv6) option_ipv6_unicast_hops else option_ip_ttl,
        .multicast_ttl => if (ipv6) option_ipv6_multicast_hops else option_ip_multicast_ttl,
        .multicast_loop => if (ipv6) option_ipv6_multicast_loop else option_ip_multicast_loop,
    };
    if (option == .broadcast) {
        level = option_level_socket;
    }
    return __socket_set_option(descriptor, level, name, value);
}

//
// Reads or sets a buffer size of the datagram socket `handle`, as
// platform.datagram_buffer_size describes.
//
pub fn datagram_buffer_size(handle: i64, receive: bool, value: *i32) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    var name = option_send_buffer;
    if (receive) {
        name = option_receive_buffer;
    }
    if (value.* == 0) {
        return __socket_get_option(descriptor, option_level_socket, name, value);
    }
    return __socket_set_option(descriptor, option_level_socket, name, value.*);
}

//
// Joins or leaves a multicast group on `handle`, as platform.datagram_membership
// describes. An ip_mreq is the group's four bytes then the interface's; an ipv6_mreq is
// the group's sixteen bytes then the interface's scope id.
//
pub fn datagram_membership(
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
        return __datagram_set_bytes(descriptor, option_level_ip, name, request[0..8]);
    }
    @memcpy(request[0..16], &group.bytes);
    if (interface) |chosen| {
        std.mem.writeInt(u32, request[16..20], chosen.scope_id, .little);
    }
    var name = option_ipv6_drop_membership;
    if (join) {
        name = option_ipv6_add_membership;
    }
    return __datagram_set_bytes(descriptor, option_level_ipv6, name, request[0..20]);
}

//
// Joins or leaves a source-specific multicast group on `handle`, as
// platform.datagram_source_membership describes. Linux lays an ip_mreq_source out as the
// group, the interface and the source, four bytes each, and a group_source_req as the
// interface index, padding, the group's socket address at byte 8 and the source's at
// byte 136.
//
pub fn datagram_source_membership(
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
        if (interface) |chosen| {
            @memcpy(request[4..8], chosen.bytes[0..4]);
        }
        @memcpy(request[8..12], source.bytes[0..4]);
        var name = option_ip_drop_source_membership;
        if (join) {
            name = option_ip_add_source_membership;
        }
        return __datagram_set_bytes(descriptor, option_level_ip, name, &request);
    }
    var request = std.mem.zeroes([group_source_request_length]u8);
    if (interface) |chosen| {
        std.mem.writeInt(u32, request[0..4], chosen.scope_id, .little);
    }
    var length: u32 = 0;
    const group_error = __socket_address(group, request[8 .. 8 + socket_address_length], &length);
    if (group_error != 0) {
        return -group_error;
    }
    const source_error = __socket_address(source, request[136 .. 136 + socket_address_length], &length);
    if (source_error != 0) {
        return -source_error;
    }
    var name = option_leave_source_group;
    if (join) {
        name = option_join_source_group;
    }
    return __datagram_set_bytes(descriptor, option_level_ipv6, name, &request);
}

//
// Sets the interface multicast datagrams of `handle` leave from, as
// platform.datagram_set_multicast_interface describes.
//
pub fn datagram_set_multicast_interface(
    handle: i64,
    interface: *const platform.SocketEndpoint,
) i32 {
    const descriptor = __file_descriptor(handle) orelse return -error_bad_descriptor;
    if (interface.family == 4) {
        return __datagram_set_bytes(
            descriptor,
            option_level_ip,
            option_ip_multicast_interface,
            interface.bytes[0..4],
        );
    }
    var scope: [4]u8 = undefined;
    std.mem.writeInt(u32, &scope, interface.scope_id, .little);
    return __datagram_set_bytes(descriptor, option_level_ipv6, option_ipv6_multicast_interface, &scope);
}


//
// Waits with ppoll until one of the descriptors of `reads` has something to read, or its end, or
// an error, as platform.wait_for_reads describes, and sets its place in `ready`.
//
pub fn wait_for_descriptors(reads: []const *platform.WaitingRead, ready: []bool, timeout_milliseconds: i32) void {
    assert(reads.len == ready.len);
    assert(reads.len <= 64);
    var polls: [64]platform.SocketPoll = undefined;
    for (reads, 0..) |read, index| {
        polls[index] = .{ .handle = read.fd, .wanted = platform.socket_poll_read, .ready = 0 };
    }
    _ = socket_poll(polls[0..reads.len], timeout_milliseconds);
    for (polls[0..reads.len], ready) |poll, *is_ready| {
        is_ready.* = poll.ready != 0;
    }
}

test {
    _ = @import("platform-linux.test.zig");
    _ = @import("platform-linux-datagram.test.zig");
}
