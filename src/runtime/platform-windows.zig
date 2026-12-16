//
// Calls the kernel32.dll and bcryptprimitives.dll functions of the Windows imports table, whose
// addresses the executable's import address table holds, with the Microsoft x64 calling
// convention.
//

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform.zig");

const assert = std.debug.assert;
const windows_index = platform.windows_index;

//
// The calling convention of every Windows function. Windows runs the runtime on x86_64 only; the
// aarch64 image compiles the same code with the C convention and never calls it.
//
pub const windows_call: std.builtin.CallingConvention = switch (builtin.cpu.arch) {
    .x86_64 => .{ .x86_64_win = .{} },
    else => .c,
};

//
// The arguments of GetStdHandle for standard output and standard error: (DWORD)-11 and -12.
//
pub const std_output_handle: u32 = 0xFFFF_FFF5;
pub const std_error_handle: u32 = 0xFFFF_FFF4;

//
// VirtualAlloc's MEM_COMMIT | MEM_RESERVE and PAGE_READWRITE, VirtualFree's MEM_RELEASE and
// VirtualProtect's PAGE_NOACCESS.
//
pub const mem_commit_reserve: u32 = 0x3000;
pub const page_read_write: u32 = 4;
pub const mem_release: u32 = 0x8000;
pub const page_no_access: u32 = 1;

//
// The 100-nanosecond intervals between 1601-01-01, where FILETIME counts from, and 1970-01-01.
//
pub const filetime_epoch_offset: u64 = 116_444_736_000_000_000;

//
// A SYSTEMTIME: a broken-down date and time, each field a WORD.
//
pub const SystemTime = extern struct {
    year: u16,
    month: u16,
    weekday: u16,
    day: u16,
    hour: u16,
    minute: u16,
    second: u16,
    milliseconds: u16,
};

//
// The signature of GetStdHandle.
//
pub const GetStdHandleFunction = *const fn (u32) callconv(windows_call) u64;

//
// The signature of WriteFile.
//
pub const WriteFileFunction = *const fn (u64, [*]const u8, u32, *u32, ?*anyopaque) callconv(windows_call) i32;

//
// The signature of VirtualAlloc.
//
pub const VirtualAllocFunction = *const fn (?*anyopaque, u64, u32, u32) callconv(windows_call) ?[*]u8;

//
// The signature of VirtualFree.
//
pub const VirtualFreeFunction = *const fn ([*]u8, u64, u32) callconv(windows_call) i32;

//
// The signature of VirtualProtect.
//
pub const VirtualProtectFunction = *const fn ([*]u8, u64, u32, *u32) callconv(windows_call) i32;

//
// The signature of ExitProcess.
//
pub const ExitProcessFunction = *const fn (u32) callconv(windows_call) noreturn;

//
// The signature of QueryPerformanceCounter and QueryPerformanceFrequency.
//
pub const QueryPerformanceFunction = *const fn (*i64) callconv(windows_call) i32;

//
// The signature of GetSystemTimePreciseAsFileTime.
//
pub const GetFileTimeFunction = *const fn (*u64) callconv(windows_call) void;

//
// The signature of Sleep.
//
pub const SleepFunction = *const fn (u32) callconv(windows_call) void;

//
// The signature of SystemTimeToTzSpecificLocalTime, called with the current time zone (null).
//
pub const ToLocalTimeFunction = *const fn (?*anyopaque, *const SystemTime, *SystemTime) callconv(windows_call) i32;

//
// The signature of GetCurrentDirectoryW.
//
pub const GetCurrentDirectoryFunction = *const fn (u32, [*]u16) callconv(windows_call) u32;

//
// The signature of GetCurrentProcessId.
//
pub const GetCurrentProcessIdFunction = *const fn () callconv(windows_call) u32;

//
// The signature of ProcessPrng.
//
pub const ProcessPrngFunction = *const fn ([*]u8, u64) callconv(windows_call) i32;

//
// Returns the function at an index of the imports table as a function pointer of type
// `Function`.
//
pub fn imported(comptime Function: type, imports: [*]const u64, index: u32) Function {
    assert(index < platform.windows_imports.len);
    const address = imports[index];
    assert(address != 0);
    return @ptrFromInt(address);
}

//
// Returns the handle of standard output or standard error from GetStdHandle.
//
pub fn standard_handle(imports: [*]const u64, stream: platform.Stream) u64 {
    const function = imported(GetStdHandleFunction, imports, windows_index.GetStdHandle);
    if (stream == .standard_error) {
        return function(std_error_handle);
    }
    return function(std_output_handle);
}

//
// Writes `bytes` to a handle with WriteFile, calling it again for the rest after a short write.
// A call that fails or writes nothing is tried again after a millisecond, up to write_attempts
// times in all, since a file that another process holds open for a moment, such as a virus
// scanner, can refuse a write that succeeds an instant later. Returns whether every byte was
// written.
//
pub fn write(imports: [*]const u64, handle: u64, bytes: []const u8) bool {
    const function = imported(WriteFileFunction, imports, windows_index.WriteFile);
    var remaining = bytes;
    var failed_attempts: u32 = 0;
    while (remaining.len > 0) {
        var written: u32 = 0;
        const succeeded = function(handle, remaining.ptr, @intCast(remaining.len), &written, null);
        if (succeeded == 0 or written == 0) {
            failed_attempts += 1;
            if (failed_attempts == write_attempts) {
                return false;
            }
            sleep(imports, std.time.ns_per_ms);
            continue;
        }
        assert(written <= remaining.len);
        remaining = remaining[written..];
    }
    return true;
}

//
// The calls of WriteFile that may fail or write nothing before a write is reported as failed.
//
const write_attempts = 3;

//
// Reserves and commits `length` bytes of zeroed memory. Returns null when VirtualAlloc fails.
//
pub fn map(imports: [*]const u64, length: u64) ?[*]u8 {
    assert(length > 0);
    const function = imported(VirtualAllocFunction, imports, windows_index.VirtualAlloc);
    return function(null, length, mem_commit_reserve, page_read_write);
}

//
// Releases the whole reservation that starts at `memory`.
//
pub fn unmap(imports: [*]const u64, memory: [*]u8) void {
    const function = imported(VirtualFreeFunction, imports, windows_index.VirtualFree);
    const succeeded = function(memory, 0, mem_release);
    assert(succeeded != 0);
}

//
// Makes `length` bytes at `memory` inaccessible. Returns whether VirtualProtect did it.
//
pub fn protect_none(imports: [*]const u64, memory: [*]u8, length: u64) bool {
    const function = imported(VirtualProtectFunction, imports, windows_index.VirtualProtect);
    var old_protection: u32 = 0;
    return function(memory, length, page_no_access, &old_protection) != 0;
}

//
// Ends the process with an exit code.
//
pub fn exit(imports: [*]const u64, code: u8) noreturn {
    const function = imported(ExitProcessFunction, imports, windows_index.ExitProcess);
    function(code);
}

//
// Returns nanoseconds of the performance counter.
//
pub fn monotonic_nanoseconds(imports: [*]const u64) u64 {
    const counter = imported(QueryPerformanceFunction, imports, windows_index.QueryPerformanceCounter);
    const frequency = imported(QueryPerformanceFunction, imports, windows_index.QueryPerformanceFrequency);
    var ticks: i64 = 0;
    var ticks_per_second: i64 = 0;
    _ = counter(&ticks);
    _ = frequency(&ticks_per_second);
    assert(ticks >= 0);
    assert(ticks_per_second > 0);
    const wide: u128 = @as(u128, @intCast(ticks)) * std.time.ns_per_s;
    return @intCast(wide / @as(u128, @intCast(ticks_per_second)));
}

//
// Returns nanoseconds since 1970 from GetSystemTimePreciseAsFileTime.
//
pub fn wall_clock_nanoseconds(imports: [*]const u64) u64 {
    const function = imported(GetFileTimeFunction, imports, windows_index.GetSystemTimePreciseAsFileTime);
    var filetime: u64 = 0;
    function(&filetime);
    assert(filetime >= filetime_epoch_offset);
    return (filetime - filetime_epoch_offset) * 100;
}

//
// Sleeps for `nanoseconds`, rounded up to whole milliseconds, Sleep's unit.
//
pub fn sleep(imports: [*]const u64, nanoseconds: u64) void {
    const function = imported(SleepFunction, imports, windows_index.Sleep);
    const milliseconds = std.math.divCeil(u64, nanoseconds, std.time.ns_per_ms) catch unreachable;
    function(@intCast(@min(milliseconds, std.math.maxInt(u32) - 1)));
}

//
// Fills `buffer` with ProcessPrng.
//
pub fn fill_random(imports: [*]const u64, buffer: []u8) void {
    const function = imported(ProcessPrngFunction, imports, windows_index.ProcessPrng);
    const succeeded = function(buffer.ptr, buffer.len);
    assert(succeeded != 0);
}

//
// Returns the offset of local time from UTC in minutes at a moment in milliseconds since the
// epoch, by converting that moment's UTC SYSTEMTIME with SystemTimeToTzSpecificLocalTime, which
// applies the daylight saving rules of the moment's year.
//
pub fn local_offset_minutes(imports: [*]const u64, epoch_milliseconds: i64) i32 {
    const function = imported(ToLocalTimeFunction, imports, windows_index.SystemTimeToTzSpecificLocalTime);
    const utc = system_time_from_epoch_milliseconds(epoch_milliseconds);
    var local: SystemTime = std.mem.zeroes(SystemTime);
    if (function(null, &utc, &local) == 0) {
        return 0;
    }
    const difference = epoch_minutes_of(&local) - epoch_minutes_of(&utc);
    assert(@abs(difference) < 24 * 60);
    return @intCast(difference);
}

//
// Converts milliseconds since the epoch to a UTC SYSTEMTIME, with the civil-from-days algorithm
// of the proleptic Gregorian calendar. Years before 1601 are clamped to 1601, the first year
// SYSTEMTIME conversion accepts.
//
pub fn system_time_from_epoch_milliseconds(epoch_milliseconds: i64) SystemTime {
    const days = @divFloor(epoch_milliseconds, std.time.ms_per_day);
    const day_milliseconds: i64 = epoch_milliseconds - days * std.time.ms_per_day;
    const shifted = days + 719_468;
    const era = @divFloor(shifted, 146_097);
    const day_of_era = shifted - era * 146_097;
    const year_of_era = @divFloor(
        day_of_era - @divFloor(day_of_era, 1460) + @divFloor(day_of_era, 36_524) - @divFloor(day_of_era, 146_096),
        365,
    );
    const day_of_year = day_of_era - (365 * year_of_era + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100));
    const month_index = @divFloor(5 * day_of_year + 2, 153);
    const day = day_of_year - @divFloor(153 * month_index + 2, 5) + 1;
    var month = month_index + 3;
    var year = year_of_era + era * 400;
    if (month > 12) {
        month -= 12;
    }
    if (month <= 2) {
        year += 1;
    }
    year = std.math.clamp(year, 1601, 30827);
    assert(day >= 1);
    assert(day <= 31);
    return .{
        .year = @intCast(year),
        .month = @intCast(month),
        .weekday = 0,
        .day = @intCast(day),
        .hour = @intCast(@divFloor(day_milliseconds, std.time.ms_per_hour)),
        .minute = @intCast(@mod(@divFloor(day_milliseconds, std.time.ms_per_min), 60)),
        .second = @intCast(@mod(@divFloor(day_milliseconds, std.time.ms_per_s), 60)),
        .milliseconds = @intCast(@mod(day_milliseconds, std.time.ms_per_s)),
    };
}

//
// Returns the minutes since the epoch of a SYSTEMTIME, with the days-from-civil algorithm, so two
// SYSTEMTIMEs can be subtracted.
//
pub fn epoch_minutes_of(time: *const SystemTime) i64 {
    assert(time.month >= 1);
    assert(time.month <= 12);
    var year: i64 = time.year;
    const month: i64 = time.month;
    if (month <= 2) {
        year -= 1;
    }
    const era = @divFloor(year, 400);
    const year_of_era = year - era * 400;
    var month_from_march = month - 3;
    if (month <= 2) {
        month_from_march = month + 9;
    }
    const day_of_year = @divFloor(153 * month_from_march + 2, 5) + time.day - 1;
    const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100) + day_of_year;
    const days = era * 146_097 + day_of_era - 719_468;
    return days * 24 * 60 + @as(i64, time.hour) * 60 + time.minute;
}

//
// Writes the current directory's absolute path into `buffer` as WTF-8 and returns it, or returns
// null when it does not fit or cannot be read. GetCurrentDirectoryW writes UTF-16 into a part of
// the stack, which is then converted, lone surrogates included, into `buffer`.
//
pub fn current_directory(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    var wide: [1024]u16 = undefined;
    const function = imported(GetCurrentDirectoryFunction, imports, windows_index.GetCurrentDirectoryW);
    const length = function(wide.len, &wide);
    if (length == 0 or length >= wide.len) {
        return null;
    }
    var written: usize = 0;
    var index: usize = 0;
    while (index < length) {
        var code_point: u21 = wide[index];
        index += 1;
        if (code_point >= 0xD800 and code_point < 0xDC00 and index < length and
            wide[index] >= 0xDC00 and wide[index] < 0xE000)
        {
            code_point = 0x10000 + ((code_point - 0xD800) << 10) + (wide[index] - 0xDC00);
            index += 1;
        }
        const size = std.unicode.utf8CodepointSequenceLength(code_point) catch unreachable;
        if (written + size > buffer.len) {
            return null;
        }
        _ = std.unicode.wtf8Encode(code_point, buffer[written..][0..size]) catch unreachable;
        written += size;
    }
    return buffer[0..written];
}

//
// Returns the process id with GetCurrentProcessId, which cannot fail.
//
pub fn process_id(imports: [*]const u64) u32 {
    const function = imported(GetCurrentProcessIdFunction, imports, windows_index.GetCurrentProcessId);
    return function();
}

test {
    _ = @import("platform-windows.test.zig");
}
