//
// Calls the libSystem functions of the macOS imports table, whose addresses the executable's
// startup code passes in, with the C calling convention of the processor.
//

const std = @import("std");
const platform = @import("platform.zig");

const assert = std.debug.assert;
const macos_index = platform.macos_index;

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

test {
    _ = @import("platform-macos.test.zig");
}
