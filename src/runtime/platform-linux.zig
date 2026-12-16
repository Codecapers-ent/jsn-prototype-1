//
// Makes the Linux system calls the runtime needs, by inline assembly, on x86_64 (`syscall`) and
// aarch64 (`svc #0`). The executable links no C library, so these calls are the runtime's only
// way to the kernel on Linux.
//

const std = @import("std");
const builtin = @import("builtin");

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

test {
    _ = @import("platform-linux.test.zig");
}
