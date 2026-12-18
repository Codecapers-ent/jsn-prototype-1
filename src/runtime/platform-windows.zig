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
// The arguments of GetStdHandle for the standard streams: (DWORD)-10, -11 and -12.
//
pub const std_input_handle: u32 = 0xFFFF_FFF6;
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
// Returns the handle of a standard stream from GetStdHandle.
//
pub fn standard_handle(imports: [*]const u64, stream: platform.Stream) u64 {
    const function = imported(GetStdHandleFunction, imports, windows_index.GetStdHandle);
    if (stream == .standard_input) {
        return function(std_input_handle);
    }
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
    return wide_to_wtf8(wide[0..length], buffer);
}

//
// Returns the process id with GetCurrentProcessId, which cannot fail.
//
pub fn process_id(imports: [*]const u64) u32 {
    const function = imported(GetCurrentProcessIdFunction, imports, windows_index.GetCurrentProcessId);
    return function();
}


//
// A MEMORYSTATUSEX, which GlobalMemoryStatusEx fills. Its length field must hold its size,
// 64, before the call.
//
pub const MemoryStatusEx = extern struct {
    length: u32,
    memory_load: u32,
    total_physical: u64,
    available_physical: u64,
    total_page_file: u64,
    available_page_file: u64,
    total_virtual: u64,
    available_virtual: u64,
    available_extended_virtual: u64,
};

//
// A SYSTEM_INFO, which GetSystemInfo fills: the processor architecture first, then the page
// size, the application address range, the active processor mask and the processor count.
//
pub const SystemInfo = extern struct {
    architecture: u16,
    reserved: u16,
    page_size: u32,
    minimum_application_address: u64,
    maximum_application_address: u64,
    active_processor_mask: u64,
    number_of_processors: u32,
    processor_type: u32,
    allocation_granularity: u32,
    processor_level: u16,
    processor_revision: u16,
};

//
// An OSVERSIONINFOW, which RtlGetVersion fills. Its size field must hold its size, 276,
// before the call. RtlGetVersion reports the true NT version, where GetVersionEx reports a
// version capped by the executable's manifest, which jsn executables do not carry.
//
pub const OsVersionInfo = extern struct {
    size: u32,
    major_version: u32,
    minor_version: u32,
    build_number: u32,
    platform_id: u32,
    service_pack: [128]u16,
};

//
// One SYSTEM_PROCESSOR_PERFORMANCE_INFORMATION entry, which NtQuerySystemInformation fills
// per processor, its times in 100-nanosecond units. Kernel time includes idle time.
//
pub const ProcessorPerformance = extern struct {
    idle_time: i64,
    kernel_time: i64,
    user_time: i64,
    deferred_call_time: i64,
    interrupt_time: i64,
    interrupt_count: u32,
    padding: u32,
};

comptime {
    assert(@sizeOf(MemoryStatusEx) == 64);
    assert(@sizeOf(SystemInfo) == 48);
    assert(@sizeOf(OsVersionInfo) == 276);
    assert(@sizeOf(ProcessorPerformance) == 48);
}

//
// The predefined registry key HKEY_LOCAL_MACHINE, sign-extended as Windows defines it, and
// the RegGetValueW type restrictions for a string and for a DWORD.
//
pub const hkey_local_machine: u64 = 0xFFFF_FFFF_8000_0002;
pub const registry_type_string: u32 = 0x2;
pub const registry_type_dword: u32 = 0x10;

//
// The process access rights for reading and setting a priority class, and the priority
// classes themselves.
//
pub const process_query_information: u32 = 0x400;
pub const process_set_information: u32 = 0x200;
pub const idle_priority_class: u32 = 0x40;
pub const below_normal_priority_class: u32 = 0x4000;
pub const normal_priority_class: u32 = 0x20;
pub const above_normal_priority_class: u32 = 0x8000;
pub const high_priority_class: u32 = 0x80;
pub const realtime_priority_class: u32 = 0x100;

//
// The signature of GetEnvironmentVariableW.
//
pub const GetEnvironmentVariableFunction = *const fn (
    [*:0]const u16,
    [*]u16,
    u32,
) callconv(windows_call) u32;

//
// The signature of GetComputerNameExW.
//
pub const GetComputerNameFunction = *const fn (u32, [*]u16, *u32) callconv(windows_call) i32;

//
// The signature of GlobalMemoryStatusEx.
//
pub const GlobalMemoryStatusFunction = *const fn (*MemoryStatusEx) callconv(windows_call) i32;

//
// The signature of GetTickCount64.
//
pub const GetTickCountFunction = *const fn () callconv(windows_call) u64;

//
// The signature of GetSystemInfo.
//
pub const GetSystemInfoFunction = *const fn (*SystemInfo) callconv(windows_call) void;

//
// The signature of GetActiveProcessorCount.
//
pub const GetActiveProcessorCountFunction = *const fn (u16) callconv(windows_call) u32;

//
// The signature of OpenProcess.
//
pub const OpenProcessFunction = *const fn (u32, i32, u32) callconv(windows_call) u64;

//
// The signature of CloseHandle.
//
pub const CloseHandleFunction = *const fn (u64) callconv(windows_call) i32;

//
// The signature of GetCurrentProcess.
//
pub const GetCurrentProcessFunction = *const fn () callconv(windows_call) u64;

//
// The signature of GetPriorityClass.
//
pub const GetPriorityClassFunction = *const fn (u64) callconv(windows_call) u32;

//
// The signature of SetPriorityClass.
//
pub const SetPriorityClassFunction = *const fn (u64, u32) callconv(windows_call) i32;

//
// The signature of GetLastError.
//
pub const GetLastErrorFunction = *const fn () callconv(windows_call) u32;

//
// The signature of GetUserNameW.
//
pub const GetUserNameFunction = *const fn ([*]u16, *u32) callconv(windows_call) i32;

//
// The signature of RegGetValueW.
//
pub const RegGetValueFunction = *const fn (
    u64,
    [*:0]const u16,
    [*:0]const u16,
    u32,
    ?*u32,
    ?[*]u8,
    ?*u32,
) callconv(windows_call) i32;

//
// The signature of RtlGetVersion.
//
pub const RtlGetVersionFunction = *const fn (*OsVersionInfo) callconv(windows_call) i32;

//
// The signature of NtQuerySystemInformation.
//
pub const NtQuerySystemInformationFunction = *const fn (
    u32,
    [*]u8,
    u32,
    *u32,
) callconv(windows_call) i32;

//
// The signature of GetAdaptersAddresses.
//
pub const GetAdaptersAddressesFunction = *const fn (
    u32,
    u32,
    ?*anyopaque,
    [*]u8,
    *u32,
) callconv(windows_call) u32;

//
// Returns the error code of the last Windows call that failed on this thread, as the signed
// number the priority functions report.
//
pub fn last_error(imports: [*]const u64) i32 {
    const function = imported(GetLastErrorFunction, imports, windows_index.GetLastError);
    const code = function();
    assert(code != 0);
    return @bitCast(code);
}

//
// Converts UTF-16 text, lone surrogates included, to WTF-8 in `buffer` and returns it, or
// returns null when it does not fit.
//
pub fn wide_to_wtf8(wide: []const u16, buffer: []u8) ?[]u8 {
    var written: u32 = 0;
    var index: u32 = 0;
    while (index < wide.len) {
        var code_point: u21 = wide[index];
        index += 1;
        if (code_point >= 0xD800 and code_point < 0xDC00 and index < wide.len and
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
    assert(written <= buffer.len);
    return buffer[0..written];
}

//
// Converts UTF-16 text to WTF-8 in a fixed array, stopping before a character that does not
// fit, zeroes the rest of the array and returns how many bytes were written, for the fixed
// arrays of CpuInfo, UserInfo and NetworkAddress.
//
pub fn store_wide_string(destination: []u8, wide: []const u16) u32 {
    assert(destination.len > 0);
    @memset(destination, 0);
    var written: u32 = 0;
    var index: u32 = 0;
    while (index < wide.len) {
        var code_point: u21 = wide[index];
        var units: u32 = 1;
        if (code_point >= 0xD800 and code_point < 0xDC00 and index + 1 < wide.len and
            wide[index + 1] >= 0xDC00 and wide[index + 1] < 0xE000)
        {
            code_point = 0x10000 + ((code_point - 0xD800) << 10) + (wide[index + 1] - 0xDC00);
            units = 2;
        }
        const size = std.unicode.utf8CodepointSequenceLength(code_point) catch unreachable;
        if (written + size > destination.len) {
            break;
        }
        _ = std.unicode.wtf8Encode(code_point, destination[written..][0..size]) catch unreachable;
        written += size;
        index += units;
    }
    assert(written <= destination.len);
    return written;
}

//
// Converts WTF-8 text to UTF-16 in `wide`, without a zero unit at the end, and returns how
// many units it used, or null when the text is not WTF-8 or does not fit. A lone surrogate
// in the text becomes the same unit, so a name read from JavaScript reaches Windows as it
// was written.
//
pub fn wtf8_to_wide(text: []const u8, wide: []u16) ?u32 {
    var written: u32 = 0;
    var index: u32 = 0;
    while (index < text.len) {
        const first = text[index];
        var code_point: u32 = 0;
        var length: u32 = 0;
        if (first < 0x80) {
            code_point = first;
            length = 1;
        } else {
            if (first & 0xE0 == 0xC0) {
                code_point = first & 0x1F;
                length = 2;
            } else {
                if (first & 0xF0 == 0xE0) {
                    code_point = first & 0x0F;
                    length = 3;
                } else {
                    if (first & 0xF8 == 0xF0) {
                        code_point = first & 0x07;
                        length = 4;
                    } else {
                        return null;
                    }
                }
            }
        }
        if (index + length > text.len) {
            return null;
        }
        var offset: u32 = 1;
        while (offset < length) {
            const continuation = text[index + offset];
            if (continuation & 0xC0 != 0x80) {
                return null;
            }
            code_point = (code_point << 6) | (continuation & 0x3F);
            offset += 1;
        }
        index += length;
        if (code_point < 0x10000) {
            if (written >= wide.len) {
                return null;
            }
            wide[written] = @intCast(code_point);
            written += 1;
        } else {
            if (code_point > 0x10FFFF or written + 2 > wide.len) {
                return null;
            }
            const shifted = code_point - 0x10000;
            wide[written] = @intCast(0xD800 + (shifted >> 10));
            wide[written + 1] = @intCast(0xDC00 + (shifted & 0x3FF));
            written += 2;
        }
    }
    assert(written <= wide.len);
    return written;
}

//
// Writes ASCII text as UTF-16 with a zero unit at the end into `wide` and returns it, for
// the registry key and value names this file reads. The caller gives room for the zero.
//
pub fn ascii_to_wide(text: []const u8, wide: []u16) [*:0]const u16 {
    assert(text.len < wide.len);
    for (text, 0..) |character, index| {
        assert(character < 0x80);
        wide[index] = character;
    }
    wide[text.len] = 0;
    return @ptrCast(wide.ptr);
}

//
// Copies `text` into `buffer` and returns it, or returns null when it does not fit.
//
pub fn copy_text(buffer: []u8, text: []const u8) ?[]u8 {
    assert(buffer.len > 0);
    if (text.len > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..text.len], text);
    return buffer[0..text.len];
}

//
// Writes `value` in decimal into `buffer` and returns how many bytes it used, for the NT
// version numbers.
//
pub fn write_unsigned_decimal(buffer: []u8, value: u32) u32 {
    assert(buffer.len >= 10);
    var reversed: [10]u8 = undefined;
    var count: u32 = 0;
    var remaining = value;
    while (true) {
        reversed[count] = @intCast('0' + remaining % 10);
        count += 1;
        remaining /= 10;
        if (remaining == 0) {
            break;
        }
    }
    var index: u32 = 0;
    while (index < count) {
        buffer[index] = reversed[count - 1 - index];
        index += 1;
    }
    assert(count >= 1);
    return count;
}

//
// Maps `length` bytes of scratch memory, a multiple of 64 KiB, for a Windows call whose
// answer is too long for the stack, such as the adapter list. Returns null when Windows
// refuses. The caller gives the memory back with unmap.
//
pub fn map_scratch(imports: [*]const u64, length: u64) ?[*]u8 {
    assert(length > 0);
    assert(length % (64 * 1024) == 0);
    return map(imports, length);
}

//
// Writes the value of the environment variable `name` into `buffer` as WTF-8 and returns it,
// or returns null when it is not set or does not fit. The value is read as UTF-16 into mapped
// scratch memory, because a value such as PATH can be far longer than the stack should hold,
// then converted.
//
pub fn environment_variable(imports: [*]const u64, name: []const u8, buffer: []u8) ?[]u8 {
    assert(name.len > 0);
    assert(buffer.len > 0);
    var name_wide: [512]u16 = undefined;
    const name_length = wtf8_to_wide(name, name_wide[0 .. name_wide.len - 1]) orelse return null;
    name_wide[name_length] = 0;
    const scratch_length: u64 = 128 * 1024;
    const scratch = map_scratch(imports, scratch_length) orelse return null;
    defer unmap(imports, scratch);
    const wide: [*]u16 = @ptrCast(@alignCast(scratch));
    const units: u32 = @intCast(scratch_length / 2);
    const function = imported(
        GetEnvironmentVariableFunction,
        imports,
        windows_index.GetEnvironmentVariableW,
    );
    const length = function(@ptrCast(&name_wide), wide, units);
    if (length == 0) {
        const get_error = imported(GetLastErrorFunction, imports, windows_index.GetLastError);
        if (get_error() == 203) {
            return null;
        }
        return buffer[0..0];
    }
    if (length >= units) {
        return null;
    }
    assert(length < units);
    return wide_to_wtf8(wide[0..length], buffer);
}

//
// Writes the host name into `buffer` as WTF-8 and returns it, or returns null when
// GetComputerNameExW fails or the name does not fit. The physical DNS host name is read,
// which is the name node reports on Windows.
//
pub fn host_name(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    var wide: [256]u16 = std.mem.zeroes([256]u16);
    var length: u32 = wide.len;
    const function = imported(GetComputerNameFunction, imports, windows_index.GetComputerNameExW);
    if (function(5, &wide, &length) == 0) {
        return null;
    }
    const text_length = std.mem.indexOfScalar(u16, &wide, 0) orelse return null;
    assert(text_length <= wide.len);
    return wide_to_wtf8(wide[0..text_length], buffer);
}

//
// Fills `info` with the NT version from RtlGetVersion and returns whether it did.
//
pub fn read_version(imports: [*]const u64, info: *OsVersionInfo) bool {
    info.* = std.mem.zeroes(OsVersionInfo);
    info.size = @sizeOf(OsVersionInfo);
    const function = imported(RtlGetVersionFunction, imports, windows_index.RtlGetVersion);
    if (function(info) != 0) {
        return false;
    }
    assert(info.major_version > 0);
    return true;
}

//
// Writes the NT version, such as "10.0.26100", into `buffer` and returns it, or returns null
// when RtlGetVersion fails or the text does not fit.
//
pub fn system_release(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    var info: OsVersionInfo = undefined;
    if (!read_version(imports, &info)) {
        return null;
    }
    var text: [32]u8 = undefined;
    var written: u32 = 0;
    written += write_unsigned_decimal(text[written..], info.major_version);
    text[written] = '.';
    written += 1;
    written += write_unsigned_decimal(text[written..], info.minor_version);
    text[written] = '.';
    written += 1;
    written += write_unsigned_decimal(text[written..], info.build_number);
    assert(written <= text.len);
    return copy_text(buffer, text[0..written]);
}

//
// Reads the registry string `value_name` under HKEY_LOCAL_MACHINE `subkey` as UTF-16 into
// `wide` and returns it without its zero unit, or null when RegGetValueW fails. The key and
// value names are ASCII here, such as the processor name and the Windows product name.
//
pub fn registry_string(
    imports: [*]const u64,
    subkey: []const u8,
    value_name: []const u8,
    wide: []u16,
) ?[]u16 {
    assert(subkey.len > 0);
    assert(value_name.len > 0);
    assert(wide.len > 0);
    var subkey_wide: [256]u16 = undefined;
    var value_wide: [128]u16 = undefined;
    if (subkey.len >= subkey_wide.len or value_name.len >= value_wide.len) {
        return null;
    }
    const subkey_pointer = ascii_to_wide(subkey, &subkey_wide);
    const value_pointer = ascii_to_wide(value_name, &value_wide);
    var byte_length: u32 = @intCast(wide.len * 2);
    const function = imported(RegGetValueFunction, imports, windows_index.RegGetValueW);
    const result = function(
        hkey_local_machine,
        subkey_pointer,
        value_pointer,
        registry_type_string,
        null,
        @ptrCast(wide.ptr),
        &byte_length,
    );
    if (result != 0) {
        return null;
    }
    var units: u32 = byte_length / 2;
    if (units > wide.len) {
        units = @intCast(wide.len);
    }
    if (units > 0 and wide[units - 1] == 0) {
        units -= 1;
    }
    return wide[0..units];
}

//
// Reads the registry DWORD `value_name` under HKEY_LOCAL_MACHINE `subkey` and returns it, or
// null when RegGetValueW fails, for the processor speed in megahertz.
//
pub fn registry_dword(imports: [*]const u64, subkey: []const u8, value_name: []const u8) ?u32 {
    assert(subkey.len > 0);
    assert(value_name.len > 0);
    var subkey_wide: [256]u16 = undefined;
    var value_wide: [128]u16 = undefined;
    if (subkey.len >= subkey_wide.len or value_name.len >= value_wide.len) {
        return null;
    }
    const subkey_pointer = ascii_to_wide(subkey, &subkey_wide);
    const value_pointer = ascii_to_wide(value_name, &value_wide);
    var value: u32 = 0;
    var byte_length: u32 = 4;
    const function = imported(RegGetValueFunction, imports, windows_index.RegGetValueW);
    const result = function(
        hkey_local_machine,
        subkey_pointer,
        value_pointer,
        registry_type_dword,
        null,
        @ptrCast(&value),
        &byte_length,
    );
    if (result != 0) {
        return null;
    }
    assert(byte_length == 4);
    return value;
}

//
// Writes the Windows product name, such as "Windows 11 Pro", from the registry into `buffer`
// as WTF-8 and returns it, as node reports os.version on Windows. When the registry does not
// hold it, "Windows " and the NT version are written instead.
//
pub fn system_version(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    var wide: [256]u16 = undefined;
    const subkey = "SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion";
    if (registry_string(imports, subkey, "ProductName", &wide)) |text| {
        if (text.len > 0) {
            return wide_to_wtf8(text, buffer);
        }
    }
    var release_buffer: [32]u8 = undefined;
    const release = system_release(imports, &release_buffer) orelse return null;
    var text: [64]u8 = undefined;
    @memcpy(text[0..8], "Windows ");
    @memcpy(text[8 .. 8 + release.len], release);
    return copy_text(buffer, text[0 .. 8 + release.len]);
}

//
// Writes the processor architecture name, such as "x86_64" or "arm64", into `buffer` and
// returns it, from the architecture field of GetSystemInfo.
//
pub fn machine_name(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    var info: SystemInfo = std.mem.zeroes(SystemInfo);
    const function = imported(GetSystemInfoFunction, imports, windows_index.GetSystemInfo);
    function(&info);
    var name: []const u8 = "unknown";
    if (info.architecture == 9) {
        name = "x86_64";
    } else {
        if (info.architecture == 12) {
            name = "arm64";
        } else {
            if (info.architecture == 0) {
                name = "x86";
            } else {
                if (info.architecture == 5) {
                    name = "arm";
                } else {
                    if (info.architecture == 6) {
                        name = "ia64";
                    }
                }
            }
        }
    }
    assert(name.len > 0);
    return copy_text(buffer, name);
}

//
// Fills `status` with GlobalMemoryStatusEx and returns whether Windows did it.
//
pub fn read_memory_status(imports: [*]const u64, status: *MemoryStatusEx) bool {
    status.* = std.mem.zeroes(MemoryStatusEx);
    status.length = @sizeOf(MemoryStatusEx);
    const function = imported(
        GlobalMemoryStatusFunction,
        imports,
        windows_index.GlobalMemoryStatusEx,
    );
    if (function(status) == 0) {
        return false;
    }
    assert(status.total_physical > 0);
    return true;
}

//
// Returns the total physical memory in bytes, or zero when GlobalMemoryStatusEx fails.
//
pub fn total_memory(imports: [*]const u64) u64 {
    var status: MemoryStatusEx = undefined;
    if (!read_memory_status(imports, &status)) {
        return 0;
    }
    return status.total_physical;
}

//
// Returns the available physical memory in bytes, which is what node reports as free memory
// on Windows, or zero when GlobalMemoryStatusEx fails.
//
pub fn free_memory(imports: [*]const u64) u64 {
    var status: MemoryStatusEx = undefined;
    if (!read_memory_status(imports, &status)) {
        return 0;
    }
    assert(status.available_physical <= status.total_physical);
    return status.available_physical;
}

//
// Returns how many seconds the system has been running, from GetTickCount64's milliseconds.
//
pub fn uptime_seconds(imports: [*]const u64) f64 {
    const function = imported(GetTickCountFunction, imports, windows_index.GetTickCount64);
    const milliseconds = function();
    assert(milliseconds > 0);
    return @as(f64, @floatFromInt(milliseconds)) / std.time.ms_per_s;
}

//
// Returns zeroes: Windows has no load average, and node returns zeroes there.
//
pub fn load_average(imports: [*]const u64) [3]f64 {
    _ = imports;
    return .{ 0, 0, 0 };
}

//
// Returns how many processors are active in every processor group, from
// GetActiveProcessorCount, then the processor count of GetSystemInfo, then one. The group
// count matters on a machine with more than 64 processors, where GetSystemInfo alone would
// count only one group.
//
pub fn available_parallelism(imports: [*]const u64) u32 {
    const function = imported(
        GetActiveProcessorCountFunction,
        imports,
        windows_index.GetActiveProcessorCount,
    );
    const count = function(0xFFFF);
    if (count > 0) {
        assert(count < (1 << 24));
        return count;
    }
    var info: SystemInfo = std.mem.zeroes(SystemInfo);
    const system_info = imported(GetSystemInfoFunction, imports, windows_index.GetSystemInfo);
    system_info(&info);
    if (info.number_of_processors > 0) {
        return info.number_of_processors;
    }
    return 1;
}

//
// Fills `out` with one entry per processor and returns how many were filled. The model and
// speed come from the registry, ProcessorNameString and ~MHz under
// SYSTEM\Hardware\Description\System\CentralProcessor for each processor number, as node
// reads them, and the times from NtQuerySystemInformation's per-processor performance
// counts, converted from 100-nanosecond units to milliseconds with the idle time taken out
// of the kernel time, as node reports system time. The nice time is zero, as node reports on
// Windows.
//
pub fn cpu_infos(imports: [*]const u64, out: []platform.CpuInfo) u32 {
    assert(out.len > 0);
    var count = available_parallelism(imports);
    if (count > out.len) {
        count = @intCast(out.len);
    }
    assert(count >= 1);
    for (out[0..count], 0..) |*info, index| {
        info.* = std.mem.zeroes(platform.CpuInfo);
        var subkey: [128]u8 = undefined;
        const prefix = "SYSTEM\\Hardware\\Description\\System\\CentralProcessor\\";
        @memcpy(subkey[0..prefix.len], prefix);
        var subkey_length: u32 = prefix.len;
        subkey_length += write_unsigned_decimal(subkey[subkey_length..], @intCast(index));
        var wide: [256]u16 = undefined;
        const model = registry_string(
            imports,
            subkey[0..subkey_length],
            "ProcessorNameString",
            &wide,
        );
        if (model) |text| {
            info.model_length = store_wide_string(&info.model, text);
        }
        if (info.model_length == 0) {
            info.model_length = platform.store_string(&info.model, "unknown");
        }
        if (registry_dword(imports, subkey[0..subkey_length], "~MHz")) |megahertz| {
            info.speed_mhz = megahertz;
        }
        assert(info.model_length > 0);
    }
    const scratch_length: u64 = 64 * 1024;
    const scratch = map_scratch(imports, scratch_length) orelse return count;
    defer unmap(imports, scratch);
    var returned_length: u32 = 0;
    const function = imported(
        NtQuerySystemInformationFunction,
        imports,
        windows_index.NtQuerySystemInformation,
    );
    const status = function(8, scratch, @intCast(scratch_length), &returned_length);
    if (status != 0) {
        return count;
    }
    const entries: u32 = returned_length / @sizeOf(ProcessorPerformance);
    var index: u32 = 0;
    while (index < count and index < entries) {
        const offset = index * @sizeOf(ProcessorPerformance);
        const performance: *const ProcessorPerformance = @ptrCast(@alignCast(scratch + offset));
        var system_time = performance.kernel_time - performance.idle_time;
        if (system_time < 0) {
            system_time = 0;
        }
        out[index].times = .{
            .user = @intCast(@divTrunc(performance.user_time, 10000)),
            .nice = 0,
            .system = @intCast(@divTrunc(system_time, 10000)),
            .idle = @intCast(@divTrunc(performance.idle_time, 10000)),
            .interrupt = @intCast(@divTrunc(performance.interrupt_time, 10000)),
        };
        index += 1;
    }
    assert(count <= out.len);
    return count;
}

//
// Returns the pointer stored at `offset` in the structure at `base`, or null when the stored
// pointer is zero, for walking the adapter and address lists GetAdaptersAddresses returns.
// Their layouts are read by offset because the structures are long and only a few fields of
// each are needed.
//
pub fn pointer_at(base: [*]const u8, offset: u32) ?[*]const u8 {
    assert(offset % 8 == 0);
    const address = std.mem.readInt(u64, base[offset..][0..8], .little);
    if (address == 0) {
        return null;
    }
    return @ptrFromInt(address);
}

//
// Returns the UTF-16 text at `wide`, up to its zero unit, looking at most 512 units, for the
// interface names in the adapter list.
//
pub fn wide_text(wide: [*]const u16) []const u16 {
    var length: u32 = 0;
    while (length < 512 and wide[length] != 0) {
        length += 1;
    }
    assert(length <= 512);
    return wide[0..length];
}

//
// Fills `out` with one entry per unicast address of every adapter that is up, from
// GetAdaptersAddresses, and returns how many were filled. The interface name is the
// adapter's friendly name, such as "Ethernet", the netmask comes from the address's prefix
// length, and a loopback adapter, interface type 24, is internal. The adapter list is read
// into mapped scratch memory, doubled from 64 KiB when Windows reports it does not fit, up
// to 4 MiB.
//
pub fn network_addresses(imports: [*]const u64, out: []platform.NetworkAddress) u32 {
    assert(out.len > 0);
    const function = imported(
        GetAdaptersAddressesFunction,
        imports,
        windows_index.GetAdaptersAddresses,
    );
    var scratch_length: u64 = 64 * 1024;
    var scratch: [*]u8 = undefined;
    while (true) {
        scratch = map_scratch(imports, scratch_length) orelse return 0;
        var size: u32 = @intCast(scratch_length);
        const result = function(0, 14, null, scratch, &size);
        if (result == 0) {
            break;
        }
        unmap(imports, scratch);
        if (result != 111 or scratch_length >= 4 * 1024 * 1024) {
            return 0;
        }
        scratch_length *= 2;
    }
    defer unmap(imports, scratch);
    var filled: u32 = 0;
    var adapter: ?[*]const u8 = scratch;
    var adapter_steps: u32 = 0;
    while (adapter) |current| {
        adapter_steps += 1;
        if (adapter_steps > 1024 or filled >= out.len) {
            break;
        }
        adapter = pointer_at(current, 8);
        const oper_status = std.mem.readInt(i32, current[104..108], .little);
        if (oper_status != 1) {
            continue;
        }
        const interface_type = std.mem.readInt(u32, current[100..104], .little);
        const physical_length = std.mem.readInt(u32, current[88..92], .little);
        var mac_bytes: [6]u8 = std.mem.zeroes([6]u8);
        if (physical_length >= 6) {
            @memcpy(&mac_bytes, current[80..86]);
        }
        var unicast: ?[*]const u8 = pointer_at(current, 24);
        var unicast_steps: u32 = 0;
        while (unicast) |address_entry| {
            unicast_steps += 1;
            if (unicast_steps > 1024 or filled >= out.len) {
                break;
            }
            unicast = pointer_at(address_entry, 8);
            const socket_address = pointer_at(address_entry, 16) orelse continue;
            const family = std.mem.readInt(u16, socket_address[0..2], .little);
            if (family != 2 and family != 23) {
                continue;
            }
            const prefix_length: u32 = address_entry[56];
            var result = &out[filled];
            platform.clear_network_address(result);
            if (pointer_at(current, 72)) |friendly_name| {
                const wide: [*]const u16 = @ptrCast(@alignCast(friendly_name));
                result.interface_name_length = store_wide_string(
                    &result.interface_name,
                    wide_text(wide),
                );
            }
            if (result.interface_name_length == 0) {
                if (pointer_at(current, 16)) |adapter_name| {
                    var name_length: u32 = 0;
                    while (name_length < 256 and adapter_name[name_length] != 0) {
                        name_length += 1;
                    }
                    result.interface_name_length = platform.store_string(
                        &result.interface_name,
                        adapter_name[0..name_length],
                    );
                }
            }
            result.internal = interface_type == 24;
            const mac_text = platform.format_mac(&mac_bytes, &result.mac);
            assert(mac_text.len == 17);
            result.mac[17] = 0;
            if (family == 2) {
                var address_bytes: [4]u8 = undefined;
                @memcpy(&address_bytes, socket_address[4..8]);
                const address_text = platform.format_ipv4(&address_bytes, &result.address);
                result.address_length = @intCast(address_text.len);
                var netmask_bytes: [4]u8 = undefined;
                var prefix = prefix_length;
                if (prefix > 32) {
                    prefix = 32;
                }
                platform.netmask_bytes(prefix, &netmask_bytes);
                const netmask_text = platform.format_ipv4(&netmask_bytes, &result.netmask);
                result.netmask_length = @intCast(netmask_text.len);
                result.family = .ipv4;
                result.scope_id = 0;
            } else {
                var address_bytes: [16]u8 = undefined;
                @memcpy(&address_bytes, socket_address[8..24]);
                const address_text = platform.format_ipv6(&address_bytes, &result.address);
                result.address_length = @intCast(address_text.len);
                var netmask_bytes: [16]u8 = undefined;
                var prefix = prefix_length;
                if (prefix > 128) {
                    prefix = 128;
                }
                platform.netmask_bytes(prefix, &netmask_bytes);
                const netmask_text = platform.format_ipv6(&netmask_bytes, &result.netmask);
                result.netmask_length = @intCast(netmask_text.len);
                result.family = .ipv6;
                result.scope_id = std.mem.readInt(u32, socket_address[24..28], .little);
            }
            assert(result.address_length > 0);
            filled += 1;
        }
    }
    assert(filled <= out.len);
    return filled;
}

//
// Fills `out` with the user the process runs as and returns whether Windows named one. The
// user name comes from GetUserNameW, the home directory from the USERPROFILE environment
// variable, then HOMEDRIVE and HOMEPATH together, and uid, gid and the shell are -1, -1 and
// absent, as node reports on Windows.
//
pub fn user_info(imports: [*]const u64, out: *platform.UserInfo) bool {
    var wide: [256]u16 = std.mem.zeroes([256]u16);
    var length: u32 = wide.len;
    const function = imported(GetUserNameFunction, imports, windows_index.GetUserNameW);
    if (function(&wide, &length) == 0) {
        return false;
    }
    const name_length = std.mem.indexOfScalar(u16, &wide, 0) orelse return false;
    out.* = std.mem.zeroes(platform.UserInfo);
    out.uid = -1;
    out.gid = -1;
    out.username_length = store_wide_string(&out.username, wide[0..name_length]);
    out.has_shell = false;
    if (environment_variable(imports, "USERPROFILE", &out.home_directory)) |home| {
        out.home_directory_length = @intCast(home.len);
    } else {
        var drive_buffer: [512]u8 = undefined;
        var path_buffer: [512]u8 = undefined;
        const drive = environment_variable(imports, "HOMEDRIVE", &drive_buffer);
        const path = environment_variable(imports, "HOMEPATH", &path_buffer);
        if (drive != null and path != null) {
            var combined: [1024]u8 = undefined;
            @memcpy(combined[0..drive.?.len], drive.?);
            @memcpy(combined[drive.?.len .. drive.?.len + path.?.len], path.?);
            const total = drive.?.len + path.?.len;
            out.home_directory_length = platform.store_string(
                &out.home_directory,
                combined[0..total],
            );
        }
    }
    assert(out.username_length > 0);
    return true;
}

//
// Returns the Windows priority class a priority from -20 to 19 maps to: below -14 the
// realtime class, -14 to -8 high, -7 to -1 above normal, 0 to 9 normal, 10 to 18 below
// normal and 19 idle, so each of node's six priority constants, -20, -14, -7, 0, 10 and 19,
// reads back as itself through priority_value_of_class.
//
pub fn priority_class_of(priority: i32) u32 {
    assert(priority >= -20);
    assert(priority <= 19);
    if (priority < -14) {
        return realtime_priority_class;
    }
    if (priority < -7) {
        return high_priority_class;
    }
    if (priority < 0) {
        return above_normal_priority_class;
    }
    if (priority < 10) {
        return normal_priority_class;
    }
    if (priority < 19) {
        return below_normal_priority_class;
    }
    return idle_priority_class;
}

//
// Returns the priority a Windows priority class reads back as, one of node's six priority
// constants, or zero for a class value Windows does not define.
//
pub fn priority_value_of_class(priority_class: u32) i32 {
    if (priority_class == realtime_priority_class) {
        return -20;
    }
    if (priority_class == high_priority_class) {
        return -14;
    }
    if (priority_class == above_normal_priority_class) {
        return -7;
    }
    if (priority_class == below_normal_priority_class) {
        return 10;
    }
    if (priority_class == idle_priority_class) {
        return 19;
    }
    assert(priority_class == normal_priority_class or priority_class != 0);
    return 0;
}

//
// A process handle for a priority call, and whether the caller must close it: the current
// process handle is a pseudo-handle that must not be closed, an opened handle must.
//
pub const ProcessHandle = struct {
    handle: u64,
    must_close: bool,
};

//
// Returns a handle to the process `pid`, or to this process when pid is zero, opened with
// `access`, or null when OpenProcess fails, in which case last_error holds the reason.
//
pub fn process_handle(imports: [*]const u64, pid: i64, access: u32) ?ProcessHandle {
    assert(pid >= 0);
    if (pid == 0) {
        const function = imported(
            GetCurrentProcessFunction,
            imports,
            windows_index.GetCurrentProcess,
        );
        return .{
            .handle = function(),
            .must_close = false,
        };
    }
    if (pid > std.math.maxInt(u32)) {
        return null;
    }
    const function = imported(OpenProcessFunction, imports, windows_index.OpenProcess);
    const handle = function(access, 0, @intCast(pid));
    if (handle == 0) {
        return null;
    }
    return .{
        .handle = handle,
        .must_close = true,
    };
}

//
// Closes `process` when its handle was opened, and does nothing for the current process
// pseudo-handle.
//
pub fn close_process_handle(imports: [*]const u64, process: ProcessHandle) void {
    if (process.must_close) {
        const function = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
        _ = function(process.handle);
    }
}

//
// Returns the scheduling priority of the process `pid`, or of this process when pid is zero,
// as one of node's six priority constants for its priority class, or the Windows error code
// that stopped the read.
//
pub fn priority_of(imports: [*]const u64, pid: i64) platform.PriorityResult {
    assert(pid >= 0);
    const process = process_handle(imports, pid, process_query_information) orelse {
        return .{
            .system_error = last_error(imports),
        };
    };
    defer close_process_handle(imports, process);
    const function = imported(GetPriorityClassFunction, imports, windows_index.GetPriorityClass);
    const priority_class = function(process.handle);
    if (priority_class == 0) {
        return .{
            .system_error = last_error(imports),
        };
    }
    return .{
        .value = priority_value_of_class(priority_class),
    };
}

//
// Sets the scheduling priority of the process `pid`, or of this process when pid is zero, by
// setting its priority class to the class `priority` maps to. Returns null when Windows set
// it, or the Windows error code that stopped it. A priority outside -20 to 19 is
// ERROR_INVALID_PARAMETER, 87.
//
pub fn set_priority(imports: [*]const u64, pid: i64, priority: i32) ?i32 {
    assert(pid >= 0);
    if (priority < -20 or priority > 19) {
        return 87;
    }
    const process = process_handle(imports, pid, process_set_information) orelse {
        return last_error(imports);
    };
    defer close_process_handle(imports, process);
    const function = imported(SetPriorityClassFunction, imports, windows_index.SetPriorityClass);
    if (function(process.handle, priority_class_of(priority)) == 0) {
        return last_error(imports);
    }
    return null;
}

//
// The signature of GetCommandLineW.
//
pub const GetCommandLineFunction = *const fn () callconv(windows_call) [*:0]const u16;

//
// The signature of GetEnvironmentStringsW.
//
pub const GetEnvironmentStringsFunction = *const fn () callconv(windows_call) [*]u16;

//
// The signature of FreeEnvironmentStringsW.
//
pub const FreeEnvironmentStringsFunction = *const fn ([*]u16) callconv(windows_call) i32;

//
// The signature of GetModuleFileNameW.
//
pub const GetModuleFileNameFunction = *const fn (
    u64,
    [*]u16,
    u32,
) callconv(windows_call) u32;

//
// The signature of SetEnvironmentVariableW. A null value removes the variable.
//
pub const SetEnvironmentVariableFunction = *const fn (
    [*:0]const u16,
    ?[*:0]const u16,
) callconv(windows_call) i32;

//
// The signature of SetCurrentDirectoryW.
//
pub const SetCurrentDirectoryFunction = *const fn ([*:0]const u16) callconv(windows_call) i32;

//
// The signature of TerminateProcess.
//
pub const TerminateProcessFunction = *const fn (u64, u32) callconv(windows_call) i32;

//
// The signature of GetProcessTimes. The four times are FILETIME counts of 100-nanosecond
// intervals, read as u64 words.
//
pub const GetProcessTimesFunction = *const fn (
    u64,
    *u64,
    *u64,
    *u64,
    *u64,
) callconv(windows_call) i32;

//
// The signature of K32GetProcessMemoryInfo.
//
pub const GetProcessMemoryInfoFunction = *const fn (
    u64,
    *ProcessMemoryCounters,
    u32,
) callconv(windows_call) i32;

//
// The signature of ReadFile.
//
pub const ReadFileFunction = *const fn (
    u64,
    [*]u8,
    u32,
    *u32,
    ?*anyopaque,
) callconv(windows_call) i32;

//
// The signature of GetConsoleMode.
//
pub const GetConsoleModeFunction = *const fn (u64, *u32) callconv(windows_call) i32;

//
// The signature of SetConsoleCtrlHandler. The handler is passed as its address.
//
pub const SetConsoleCtrlHandlerFunction = *const fn (u64, i32) callconv(windows_call) i32;

//
// The signature of GetExitCodeProcess.
//
pub const GetExitCodeProcessFunction = *const fn (u64, *u32) callconv(windows_call) i32;

//
// The signature of NtQueryInformationProcess.
//
pub const NtQueryInformationProcessFunction = *const fn (
    u64,
    u32,
    [*]u8,
    u32,
    *u32,
) callconv(windows_call) i32;

//
// A PROCESS_MEMORY_COUNTERS_EX, which K32GetProcessMemoryInfo fills. Its cb field must
// hold its size before the call. Sizes are in bytes.
//
pub const ProcessMemoryCounters = extern struct {
    cb: u32,
    page_fault_count: u32,
    peak_working_set_size: u64,
    working_set_size: u64,
    quota_peak_paged_pool_usage: u64,
    quota_paged_pool_usage: u64,
    quota_peak_non_paged_pool_usage: u64,
    quota_non_paged_pool_usage: u64,
    pagefile_usage: u64,
    peak_pagefile_usage: u64,
    private_usage: u64,
};

comptime {
    assert(@sizeOf(ProcessMemoryCounters) == 80);
}

//
// The process access rights for ending a process and for asking whether it still runs,
// and the exit code GetExitCodeProcess gives a process that is still running.
//
pub const process_terminate: u32 = 0x0001;
pub const process_query_limited_information: u32 = 0x1000;
pub const still_active: u32 = 259;

//
// Where one parsed command line argument is written: the caller's buffer, how much of it
// is used, whether the argument did not fit, and a high surrogate waiting for its pair so
// the argument comes out as WTF-8.
//
pub const CommandLineWriter = struct {
    //
    // The buffer to write into.
    //
    buffer: []u8,

    //
    // How many bytes have been written.
    //
    written: u32,

    //
    // Whether the argument did not fit, in which case writing stops but parsing goes on
    // so the next argument is still found.
    //
    overflow: bool,

    //
    // A high surrogate unit waiting for the next unit, or zero when none waits.
    //
    pending_high: u16,
};

//
// Writes one code point to the writer as WTF-8, or marks the overflow when it does not
// fit.
//
pub fn __command_line_write_code_point(writer: *CommandLineWriter, code_point: u21) void {
    const size = std.unicode.utf8CodepointSequenceLength(code_point) catch unreachable;
    if (writer.written + size > writer.buffer.len) {
        writer.overflow = true;
        return;
    }
    _ = std.unicode.wtf8Encode(
        code_point,
        writer.buffer[writer.written..][0..size],
    ) catch unreachable;
    writer.written += size;
    assert(writer.written <= writer.buffer.len);
}

//
// Writes one UTF-16 unit to the writer, joining a surrogate pair into one code point and
// keeping a lone surrogate as its own WTF-8 sequence.
//
pub fn __command_line_write_unit(writer: *CommandLineWriter, unit: u16) void {
    if (writer.pending_high != 0) {
        const high = writer.pending_high;
        writer.pending_high = 0;
        if (unit >= 0xDC00 and unit < 0xE000) {
            const code_point: u21 = 0x10000 +
                ((@as(u21, high) - 0xD800) << 10) + (@as(u21, unit) - 0xDC00);
            __command_line_write_code_point(writer, code_point);
            return;
        }
        __command_line_write_code_point(writer, high);
    }
    if (unit >= 0xD800 and unit < 0xDC00) {
        writer.pending_high = unit;
        return;
    }
    __command_line_write_code_point(writer, unit);
}

//
// Writes a waiting high surrogate at the end of an argument, as a lone surrogate.
//
pub fn __command_line_flush(writer: *CommandLineWriter) void {
    if (writer.pending_high != 0) {
        const high = writer.pending_high;
        writer.pending_high = 0;
        __command_line_write_code_point(writer, high);
    }
}

//
// Parses the next argument of the command line `command_line` starting at `position`,
// with the rules CommandLineToArgvW uses, writes it into `buffer` as WTF-8, moves
// `position` past it and returns how many bytes were written. Returns null when no
// argument is left, and the largest u32 when the argument did not fit, in which case
// `position` still moves past it. Spaces and tabs separate arguments. A quote starts or
// ends a quoted part, in which spaces are part of the argument; two quotes inside a
// quoted part are one literal quote. Backslashes are literal unless they stand before a
// quote: 2n backslashes before a quote are n literal backslashes and the quote starts or
// ends a quoted part, and 2n+1 are n literal backslashes and one literal quote. The
// first argument, when `first` is set and it starts with a quote, ends at the next
// quote with no backslash handling, as CommandLineToArgvW treats the program name.
//
pub fn __next_command_line_argument(
    command_line: []const u16,
    position: *u32,
    first: bool,
    buffer: []u8,
) ?u32 {
    var index = position.*;
    while (index < command_line.len) {
        if (command_line[index] != ' ' and command_line[index] != '\t') {
            break;
        }
        index += 1;
    }
    if (index >= command_line.len) {
        position.* = index;
        return null;
    }
    var writer: CommandLineWriter = .{
        .buffer = buffer,
        .written = 0,
        .overflow = false,
        .pending_high = 0,
    };
    if (first and command_line[index] == '"') {
        index += 1;
        while (index < command_line.len and command_line[index] != '"') {
            __command_line_write_unit(&writer, command_line[index]);
            index += 1;
        }
        if (index < command_line.len) {
            index += 1;
        }
        __command_line_flush(&writer);
        position.* = index;
        if (writer.overflow) {
            return std.math.maxInt(u32);
        }
        return writer.written;
    }
    var in_quotes = false;
    while (index < command_line.len) {
        const unit = command_line[index];
        if (!in_quotes and (unit == ' ' or unit == '\t')) {
            break;
        }
        if (unit == '\\') {
            var backslashes: u32 = 0;
            while (index < command_line.len and command_line[index] == '\\') {
                backslashes += 1;
                index += 1;
            }
            if (index < command_line.len and command_line[index] == '"') {
                var written_backslashes: u32 = 0;
                while (written_backslashes < backslashes / 2) {
                    __command_line_write_unit(&writer, '\\');
                    written_backslashes += 1;
                }
                if (backslashes % 2 == 1) {
                    __command_line_write_unit(&writer, '"');
                } else {
                    in_quotes = !in_quotes;
                }
                index += 1;
            } else {
                var written_backslashes: u32 = 0;
                while (written_backslashes < backslashes) {
                    __command_line_write_unit(&writer, '\\');
                    written_backslashes += 1;
                }
            }
            continue;
        }
        if (unit == '"') {
            if (in_quotes) {
                if (index + 1 < command_line.len and command_line[index + 1] == '"') {
                    __command_line_write_unit(&writer, '"');
                    index += 2;
                    continue;
                }
            }
            in_quotes = !in_quotes;
            index += 1;
            continue;
        }
        __command_line_write_unit(&writer, unit);
        index += 1;
    }
    __command_line_flush(&writer);
    position.* = index;
    if (writer.overflow) {
        return std.math.maxInt(u32);
    }
    return writer.written;
}

//
// Returns how many arguments the command line holds, by the CommandLineToArgvW rules
// __next_command_line_argument parses with. An empty command line holds none here;
// GetCommandLineW never returns an empty one for a started process.
//
pub fn command_line_argument_count(command_line: []const u16) u32 {
    var position: u32 = 0;
    var count: u32 = 0;
    var scratch: [1]u8 = undefined;
    while (__next_command_line_argument(command_line, &position, count == 0, &scratch)) |_| {
        count += 1;
        assert(count <= command_line.len + 1);
    }
    return count;
}

//
// Writes argument `index` of the command line into `buffer` as WTF-8 and returns it, or
// returns null when the index is out of range or the argument does not fit.
//
pub fn command_line_argument_at(
    command_line: []const u16,
    index: u32,
    buffer: []u8,
) ?[]u8 {
    var position: u32 = 0;
    var count: u32 = 0;
    var scratch: [1]u8 = undefined;
    while (count < index) {
        _ = __next_command_line_argument(
            command_line,
            &position,
            count == 0,
            &scratch,
        ) orelse return null;
        count += 1;
    }
    const length = __next_command_line_argument(
        command_line,
        &position,
        index == 0,
        buffer,
    ) orelse return null;
    if (length == std.math.maxInt(u32)) {
        return null;
    }
    assert(length <= buffer.len);
    return buffer[0..length];
}

//
// Returns the command line GetCommandLineW gives, as UTF-16 units without the zero unit
// at the end, looking at most a million units.
//
pub fn current_command_line(imports: [*]const u64) []const u16 {
    const function = imported(GetCommandLineFunction, imports, windows_index.GetCommandLineW);
    const text = function();
    var length: u32 = 0;
    if (@intFromPtr(text) == 0) {
        return text[0..0];
    }
    while (length < 1_000_000 and text[length] != 0) {
        length += 1;
    }
    assert(length <= 1_000_000);
    return text[0..length];
}

//
// Returns how many arguments the program was started with, from its command line.
//
pub fn argument_count(imports: [*]const u64) u32 {
    return command_line_argument_count(current_command_line(imports));
}

//
// Writes argument `index` into `buffer` as WTF-8 and returns it, or returns null when
// the index is out of range or the argument does not fit.
//
pub fn argument_at(imports: [*]const u64, index: u32, buffer: []u8) ?[]u8 {
    return command_line_argument_at(current_command_line(imports), index, buffer);
}

//
// Returns the length of the environment block entry at `start`, in UTF-16 units without
// its zero unit, looking at most a million units.
//
pub fn __environment_entry_length(block: [*]const u16, start: u32) u32 {
    var length: u32 = 0;
    while (length < 1_000_000 and block[start + length] != 0) {
        length += 1;
    }
    assert(length <= 1_000_000);
    return length;
}

//
// Returns how many environment variables the process has, from the block
// GetEnvironmentStringsW gives. Entries that start with '=', which hold each drive's
// current directory, are not counted, as node does not report them as variables.
//
pub fn environment_count(imports: [*]const u64) u32 {
    const get_block = imported(
        GetEnvironmentStringsFunction,
        imports,
        windows_index.GetEnvironmentStringsW,
    );
    const block = get_block();
    if (@intFromPtr(block) == 0) {
        return 0;
    }
    defer {
        const free_block = imported(
            FreeEnvironmentStringsFunction,
            imports,
            windows_index.FreeEnvironmentStringsW,
        );
        _ = free_block(block);
    }
    var count: u32 = 0;
    var start: u32 = 0;
    while (block[start] != 0) {
        const length = __environment_entry_length(block, start);
        if (block[start] != '=') {
            count += 1;
        }
        start += length + 1;
        assert(count <= 1_000_000);
    }
    return count;
}

//
// Writes environment entry `index`, the whole "NAME=value" text, into `buffer` as WTF-8
// and returns it, or returns null when the index is out of range or the entry does not
// fit. Entries that start with '=' are skipped, as in environment_count.
//
pub fn environment_at(imports: [*]const u64, index: u32, buffer: []u8) ?[]u8 {
    const get_block = imported(
        GetEnvironmentStringsFunction,
        imports,
        windows_index.GetEnvironmentStringsW,
    );
    const block = get_block();
    if (@intFromPtr(block) == 0) {
        return null;
    }
    defer {
        const free_block = imported(
            FreeEnvironmentStringsFunction,
            imports,
            windows_index.FreeEnvironmentStringsW,
        );
        _ = free_block(block);
    }
    var count: u32 = 0;
    var start: u32 = 0;
    while (block[start] != 0) {
        const length = __environment_entry_length(block, start);
        if (block[start] != '=') {
            if (count == index) {
                return wide_to_wtf8(block[start..][0..length], buffer);
            }
            count += 1;
        }
        start += length + 1;
    }
    return null;
}

//
// Converts WTF-8 `text` to UTF-16 with a zero unit after it, in `wide` when it fits or
// in mapped scratch memory when it does not, and returns it with the scratch to give
// back, or null when the text is not WTF-8, holds a zero byte, or no memory is given.
// The caller gives the scratch back with unmap when scratch_length is not zero.
//
pub const WideText = struct {
    //
    // The zero-terminated UTF-16 text.
    //
    text: [*:0]const u16,

    //
    // The mapped scratch holding the text, or null when `wide` held it.
    //
    scratch: ?[*]u8,

    //
    // The length of the scratch mapping, or zero when there is none.
    //
    scratch_length: u64,
};

//
// Converts `text` as WideText describes, using `wide` first.
//
pub fn __wide_text(imports: [*]const u64, text: []const u8, wide: []u16) ?WideText {
    if (std.mem.indexOfScalar(u8, text, 0) != null) {
        return null;
    }
    if (wtf8_to_wide(text, wide[0 .. wide.len - 1])) |length| {
        wide[length] = 0;
        return .{
            .text = @ptrCast(wide.ptr),
            .scratch = null,
            .scratch_length = 0,
        };
    }
    const scratch_length = std.mem.alignForward(u64, (text.len + 1) * 2, 64 * 1024);
    const scratch = map_scratch(imports, scratch_length) orelse return null;
    const scratch_wide: [*]u16 = @ptrCast(@alignCast(scratch));
    const units: u32 = @intCast(scratch_length / 2);
    const length = wtf8_to_wide(text, scratch_wide[0 .. units - 1]) orelse {
        unmap(imports, scratch);
        return null;
    };
    scratch_wide[length] = 0;
    return .{
        .text = @ptrCast(scratch_wide),
        .scratch = scratch,
        .scratch_length = scratch_length,
    };
}

//
// Gives back the scratch a WideText holds, when it holds any.
//
pub fn __wide_text_release(imports: [*]const u64, converted: WideText) void {
    if (converted.scratch) |scratch| {
        assert(converted.scratch_length > 0);
        unmap(imports, scratch);
    }
}

//
// Sets variable `name` to `value` with SetEnvironmentVariableW, or removes it when
// `value` is null. Returns whether Windows accepted the change.
//
pub fn set_environment(imports: [*]const u64, name: []const u8, value: ?[]const u8) bool {
    var name_wide: [512]u16 = undefined;
    const name_text = __wide_text(imports, name, &name_wide) orelse return false;
    defer __wide_text_release(imports, name_text);
    const function = imported(
        SetEnvironmentVariableFunction,
        imports,
        windows_index.SetEnvironmentVariableW,
    );
    if (value == null) {
        return function(name_text.text, null) != 0;
    }
    var value_wide: [4096]u16 = undefined;
    const value_text = __wide_text(imports, value.?, &value_wide) orelse return false;
    defer __wide_text_release(imports, value_text);
    return function(name_text.text, value_text.text) != 0;
}

//
// Writes the absolute path of the executable into `buffer` as WTF-8 and returns it, or
// returns null when it does not fit or GetModuleFileNameW fails. The path is read as
// UTF-16 into mapped scratch memory first, because it can be far longer than the stack
// should hold.
//
pub fn executable_path(imports: [*]const u64, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    const scratch_length: u64 = 128 * 1024;
    const scratch = map_scratch(imports, scratch_length) orelse return null;
    defer unmap(imports, scratch);
    const wide: [*]u16 = @ptrCast(@alignCast(scratch));
    const units: u32 = @intCast(scratch_length / 2);
    const function = imported(
        GetModuleFileNameFunction,
        imports,
        windows_index.GetModuleFileNameW,
    );
    const length = function(0, wide, units);
    if (length == 0 or length >= units) {
        return null;
    }
    assert(length < units);
    return wide_to_wtf8(wide[0..length], buffer);
}

//
// Returns the id of the process that started this one, from NtQueryInformationProcess
// with ProcessBasicInformation, 0, whose record holds the parent id as the sixth word,
// or zero when the query fails.
//
pub fn parent_process_id(imports: [*]const u64) u32 {
    var record: [48]u8 = std.mem.zeroes([48]u8);
    var returned: u32 = 0;
    const get_current = imported(
        GetCurrentProcessFunction,
        imports,
        windows_index.GetCurrentProcess,
    );
    const function = imported(
        NtQueryInformationProcessFunction,
        imports,
        windows_index.NtQueryInformationProcess,
    );
    const status = function(get_current(), 0, &record, record.len, &returned);
    if (status != 0) {
        return 0;
    }
    const parent = std.mem.readInt(u64, record[40..48], .little);
    assert(parent <= std.math.maxInt(u32));
    return @intCast(parent);
}

//
// Returns the errno value node reports for a Windows error code, as libuv's
// uv_translate_sys_error maps it, for the calls whose platform result is an
// errno on every system, such as changing directory and killing a process.
//
pub fn errno_of_windows_error(code: i32) i32 {
    assert(code > 0);
    const value: i32 = switch (code) {
        2, 3, 18 => 2,
        5 => 1,
        6 => 9,
        32, 33 => 16,
        80, 183 => 17,
        87 => 22,
        112 => 28,
        145 => 39,
        206 => 38,
        267 => 20,
        else => code,
    };
    assert(value > 0);
    return value;
}

//
// Changes the current directory to `path` with SetCurrentDirectoryW. Returns null when
// Windows changed it, or the errno value for the Windows error that stopped it.
//
pub fn change_directory(imports: [*]const u64, path: []const u8) ?i32 {
    assert(path.len > 0);
    var path_wide: [1024]u16 = undefined;
    const path_text = __wide_text(imports, path, &path_wide) orelse return 2;
    defer __wide_text_release(imports, path_text);
    const function = imported(
        SetCurrentDirectoryFunction,
        imports,
        windows_index.SetCurrentDirectoryW,
    );
    if (function(path_text.text) != 0) {
        return null;
    }
    return errno_of_windows_error(last_error(imports));
}

//
// The file mode creation mask kept for process.umask, which Windows has no system mask
// for. It starts at 0o022, the usual mask, and file_mode_mask returns the previous kept
// value. A global because the Platform record is copied by value and the mask must be
// the one value for the process; no file creation reads it on Windows.
//
pub var kept_file_mode_mask: u32 = 0o022;

//
// Keeps the low nine bits of `mask` as the file mode creation mask and returns the mask
// it replaced. No file creation on Windows reads the kept value.
//
pub fn file_mode_mask(mask: u32) u32 {
    const previous = kept_file_mode_mask;
    kept_file_mode_mask = mask & 0o777;
    assert(previous <= 0o777);
    return previous;
}

//
// Returns the errno value node reports for a Windows error from opening or
// ending a process: ERROR_INVALID_PARAMETER, 87, is how Windows reports a
// pid that names no process, which node gives as ESRCH.
//
pub fn kill_errno_of_windows_error(code: i32) i32 {
    assert(code > 0);
    if (code == 87) {
        return 3;
    }
    return errno_of_windows_error(code);
}

//
// Sends signal `signal` to process `pid`. Signal zero only checks the process: it
// returns null when the process is still running, or the errno value for the Windows
// error that stopped the check, ESRCH when there is no such process or it has ended.
// SIGKILL, 9, and SIGTERM, 15, end the process with TerminateProcess and exit code 1.
// Any other signal returns EINVAL, because Windows has no way to deliver it. A pid
// that names no process, zero and negative pids included, returns ESRCH.
//
pub fn kill_process(imports: [*]const u64, pid: i64, signal: u32) ?i32 {
    if (pid <= 0 or pid > std.math.maxInt(u32)) {
        return 3;
    }
    if (signal == 0) {
        const process = process_handle(
            imports,
            pid,
            process_query_limited_information,
        ) orelse return kill_errno_of_windows_error(last_error(imports));
        defer close_process_handle(imports, process);
        var exit_code: u32 = 0;
        const function = imported(
            GetExitCodeProcessFunction,
            imports,
            windows_index.GetExitCodeProcess,
        );
        if (function(process.handle, &exit_code) == 0) {
            return kill_errno_of_windows_error(last_error(imports));
        }
        if (exit_code != still_active) {
            return 3;
        }
        return null;
    }
    if (signal != 9 and signal != 15) {
        return 22;
    }
    const process = process_handle(imports, pid, process_terminate) orelse {
        return kill_errno_of_windows_error(last_error(imports));
    };
    defer close_process_handle(imports, process);
    const function = imported(
        TerminateProcessFunction,
        imports,
        windows_index.TerminateProcess,
    );
    if (function(process.handle, 1) == 0) {
        return kill_errno_of_windows_error(last_error(imports));
    }
    return null;
}

//
// Returns the resource use of this process: the user and system times from
// GetProcessTimes, whose FILETIME counts of 100-nanosecond intervals become
// microseconds, and the peak working set and page fault count from
// K32GetProcessMemoryInfo. The fields Windows does not report are zero.
//
pub fn resource_usage(imports: [*]const u64) platform.ResourceUsage {
    var usage = std.mem.zeroes(platform.ResourceUsage);
    const get_current = imported(
        GetCurrentProcessFunction,
        imports,
        windows_index.GetCurrentProcess,
    );
    const handle = get_current();
    var creation_time: u64 = 0;
    var exit_time: u64 = 0;
    var kernel_time: u64 = 0;
    var user_time: u64 = 0;
    const times = imported(GetProcessTimesFunction, imports, windows_index.GetProcessTimes);
    if (times(handle, &creation_time, &exit_time, &kernel_time, &user_time) != 0) {
        usage.user_microseconds = @divFloor(user_time, 10);
        usage.system_microseconds = @divFloor(kernel_time, 10);
    }
    var counters: ProcessMemoryCounters = std.mem.zeroes(ProcessMemoryCounters);
    counters.cb = @sizeOf(ProcessMemoryCounters);
    const memory = imported(
        GetProcessMemoryInfoFunction,
        imports,
        windows_index.K32GetProcessMemoryInfo,
    );
    if (memory(handle, &counters, counters.cb) != 0) {
        usage.max_rss_kilobytes = @divFloor(counters.peak_working_set_size, 1024);
        usage.minor_page_faults = counters.page_fault_count;
    }
    return usage;
}

//
// Reads up to buffer.len bytes from the standard input `handle` with ReadFile, waiting
// for input. Returns how many bytes were read, zero at the end of the input, which
// ReadFile reports as ERROR_HANDLE_EOF, 38, or ERROR_BROKEN_PIPE, 109, for a closed
// pipe, or the negative of the Windows error code that stopped the read.
//
pub fn read_standard_input(imports: [*]const u64, handle: u64, buffer: []u8) i64 {
    assert(buffer.len > 0);
    assert(buffer.len <= std.math.maxInt(u32));
    var read_count: u32 = 0;
    const function = imported(ReadFileFunction, imports, windows_index.ReadFile);
    const succeeded = function(
        handle,
        buffer.ptr,
        @intCast(buffer.len),
        &read_count,
        null,
    );
    if (succeeded == 0) {
        const get_error = imported(GetLastErrorFunction, imports, windows_index.GetLastError);
        const code = get_error();
        if (code == 38 or code == 109) {
            return 0;
        }
        assert(code != 0);
        return -@as(i64, @intCast(code));
    }
    assert(read_count <= buffer.len);
    return read_count;
}

//
// Returns whether the standard stream `handle` is a console, by asking for its console
// mode with GetConsoleMode, which fails on a file or a pipe.
//
pub fn stream_is_tty(imports: [*]const u64, handle: u64) bool {
    if (handle == 0 or handle == std.math.maxInt(u64)) {
        return false;
    }
    var mode: u32 = 0;
    const function = imported(GetConsoleModeFunction, imports, windows_index.GetConsoleMode);
    return function(handle, &mode) != 0;
}

//
// The console control handler SetConsoleCtrlHandler installs: Ctrl+C, control type 0,
// records SIGINT, 2, and Ctrl+Break, control type 1, records SIGBREAK, 21, for the event
// loop, and returns true so the system does not end the process. Any other control type
// returns false and the system handles it as it would without the handler. It runs on a
// thread the system makes, so its whole work is setting the signal's bit.
//
pub fn __console_control_handler(control_type: u32) callconv(windows_call) i32 {
    if (control_type == 0) {
        platform.record_pending_signal(2);
        return 1;
    }
    if (control_type == 1) {
        platform.record_pending_signal(21);
        return 1;
    }
    return 0;
}

//
// Installs the console control handler for signal `signal`, which only SIGINT, 2, and
// SIGBREAK, 21, can be on Windows. Returns whether SetConsoleCtrlHandler installed it.
// Installing again adds the handler again, which records the same bit twice and is
// harmless.
//
pub fn install_signal_handler(imports: [*]const u64, signal: u32) bool {
    if (signal != 2 and signal != 21) {
        return false;
    }
    const function = imported(
        SetConsoleCtrlHandlerFunction,
        imports,
        windows_index.SetConsoleCtrlHandler,
    );
    return function(@intFromPtr(&__console_control_handler), 1) != 0;
}

//
// The Windows error codes the file functions below return without calling Windows, and
// the ones they compare a failed call against: ERROR_FILE_NOT_FOUND,
// ERROR_TOO_MANY_OPEN_FILES, ERROR_ACCESS_DENIED, ERROR_INVALID_HANDLE,
// ERROR_NOT_ENOUGH_MEMORY, ERROR_HANDLE_EOF, ERROR_NOT_SUPPORTED, ERROR_BROKEN_PIPE,
// ERROR_INVALID_PARAMETER, ERROR_FILENAME_EXCED_RANGE, ERROR_DIRECTORY and
// ERROR_NOT_A_REPARSE_POINT. Windows reports the same numbers for the calls it refuses,
// so a caller sees one set of numbers.
//
pub const error_file_not_found: i32 = 2;
pub const error_too_many_open_files: i32 = 4;
pub const error_access_denied: i32 = 5;
pub const error_invalid_handle: i32 = 6;
pub const error_not_enough_memory: i32 = 8;
pub const error_handle_eof: i32 = 38;
pub const error_not_supported: i32 = 50;
pub const error_broken_pipe: i32 = 109;
pub const error_invalid_parameter: i32 = 87;
pub const error_filename_too_long: i32 = 206;
pub const error_directory_name: i32 = 267;
pub const error_not_a_reparse_point: i32 = 4390;
pub const error_no_more_files: i32 = 18;

//
// The file attribute bits the file functions use: FILE_ATTRIBUTE_READONLY,
// FILE_ATTRIBUTE_DIRECTORY, FILE_ATTRIBUTE_NORMAL and FILE_ATTRIBUTE_REPARSE_POINT.
//
pub const attribute_readonly: u32 = 0x0000_0001;
pub const attribute_directory: u32 = 0x0000_0010;
pub const attribute_normal: u32 = 0x0000_0080;
pub const attribute_reparse_point: u32 = 0x0000_0400;

//
// The access bits CreateFileW takes in the file functions: GENERIC_READ, GENERIC_WRITE,
// FILE_APPEND_DATA, FILE_WRITE_ATTRIBUTES and SYNCHRONIZE. Appending uses
// FILE_APPEND_DATA instead of GENERIC_WRITE, so every write goes to the end of the file
// whatever offset it is given, as O_APPEND does on Linux and macOS.
//
pub const access_generic_read: u32 = 0x8000_0000;
pub const access_generic_write: u32 = 0x4000_0000;
pub const access_append_data: u32 = 0x0000_0004;
pub const access_write_attributes: u32 = 0x0000_0100;
pub const access_synchronize: u32 = 0x0010_0000;

//
// The sharing bits CreateFileW takes: FILE_SHARE_READ, FILE_SHARE_WRITE and
// FILE_SHARE_DELETE together, so a file this program holds open can still be read,
// written and removed by another process, as on Linux and macOS.
//
pub const share_read_write_delete: u32 = 0x0000_0007;

//
// The creation dispositions CreateFileW takes in the file functions: CREATE_NEW,
// CREATE_ALWAYS, OPEN_EXISTING, OPEN_ALWAYS and TRUNCATE_EXISTING.
//
pub const create_new: u32 = 1;
pub const create_always: u32 = 2;
pub const open_existing: u32 = 3;
pub const open_always: u32 = 4;
pub const truncate_existing: u32 = 5;

//
// The flag bits CreateFileW takes in the file functions: FILE_FLAG_WRITE_THROUGH,
// FILE_FLAG_BACKUP_SEMANTICS, which is what lets a directory be opened, and
// FILE_FLAG_OPEN_REPARSE_POINT, which opens a symbolic link itself instead of its
// target.
//
pub const flag_write_through: u32 = 0x8000_0000;
pub const flag_backup_semantics: u32 = 0x0200_0000;
pub const flag_open_reparse_point: u32 = 0x0020_0000;

//
// The reparse tags that name a symbolic link and a junction, IO_REPARSE_TAG_SYMLINK and
// IO_REPARSE_TAG_MOUNT_POINT. A junction is reported as a directory, as node reports
// it, and a symbolic link as a link.
//
pub const reparse_tag_symlink: u32 = 0xa000_000c;
pub const reparse_tag_mount_point: u32 = 0xa000_0003;

//
// The GetFileType values the file functions use: FILE_TYPE_DISK, FILE_TYPE_CHAR and
// FILE_TYPE_PIPE, so a descriptor that names a terminal or a pipe is reported with the
// character device or fifo type bits node reports for it.
//
pub const file_type_disk: u32 = 1;
pub const file_type_char: u32 = 2;
pub const file_type_pipe: u32 = 3;

//
// The information classes GetFileInformationByHandleEx and SetFileInformationByHandle
// take in the file functions: FileEndOfFileInfo, to set the length of a file, and
// FileAttributeTagInfo, to read the reparse tag of a link.
//
pub const information_end_of_file: u32 = 6;
pub const information_attribute_tag: u32 = 9;

//
// The control code DeviceIoControl takes to read a reparse point, FSCTL_GET_REPARSE_POINT,
// which is how the target of a symbolic link is read on Windows.
//
pub const control_get_reparse_point: u32 = 0x0009_00a8;

//
// The MoveFileExW flag bits the file functions use: MOVEFILE_REPLACE_EXISTING and
// MOVEFILE_COPY_ALLOWED, so a rename replaces a file that is there and can cross
// volumes by copying, as a rename within one volume does on Linux and macOS and a
// rename across volumes does not.
//
pub const move_replace_existing: u32 = 0x0000_0001;
pub const move_copy_allowed: u32 = 0x0000_0002;

//
// The CreateSymbolicLinkW flag bits: SYMBOLIC_LINK_FLAG_DIRECTORY, for a link to a
// directory, and SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE, which lets a user
// without the symbolic link privilege make a link when developer mode is on.
//
pub const symbolic_link_directory: u32 = 0x0000_0001;
pub const symbolic_link_unprivileged: u32 = 0x0000_0002;

//
// The most bytes one read or write call moves, 0x7ffff000, the limit Linux applies to
// a single call, kept the same here so a caller sees one limit on every operating
// system. A longer buffer is cut to this length for one call.
//
pub const file_transfer_length_max: u64 = 0x7ffff000;

//
// The handle value Windows returns when CreateFileW and FindFirstFileW fail,
// INVALID_HANDLE_VALUE, which is -1 as a handle.
//
pub const invalid_handle: u64 = std.math.maxInt(u64);

//
// A BY_HANDLE_FILE_INFORMATION, which GetFileInformationByHandle fills: the attributes,
// the creation, access and write times as FILETIME counts, the volume serial number,
// the size in two words, the link count and the file index in two words. A FILETIME is
// two 4-byte words, so the times are aligned to 4 and nothing pads the record.
//
pub const FileInformation = extern struct {
    //
    // The file attributes.
    //
    attributes: u32,

    //
    // The creation time, a FILETIME count of 100-nanosecond units from 1601.
    //
    creation_time: u64 align(4),

    //
    // The last access time, a FILETIME count.
    //
    access_time: u64 align(4),

    //
    // The last write time, a FILETIME count.
    //
    write_time: u64 align(4),

    //
    // The serial number of the volume the file is on.
    //
    volume_serial_number: u32,

    //
    // The high word of the file size.
    //
    size_high: u32,

    //
    // The low word of the file size.
    //
    size_low: u32,

    //
    // How many hard links name the file.
    //
    link_count: u32,

    //
    // The high word of the file index.
    //
    index_high: u32,

    //
    // The low word of the file index.
    //
    index_low: u32,
};

comptime {
    assert(@sizeOf(FileInformation) == 52);
    assert(@offsetOf(FileInformation, "creation_time") == 4);
    assert(@offsetOf(FileInformation, "size_high") == 32);
}

//
// A FILE_ATTRIBUTE_TAG_INFO, which GetFileInformationByHandleEx fills for the
// FileAttributeTagInfo class: the attributes and the reparse tag.
//
pub const AttributeTagInformation = extern struct {
    //
    // The file attributes.
    //
    attributes: u32,

    //
    // The reparse tag, when the reparse point attribute is set.
    //
    reparse_tag: u32,
};

comptime {
    assert(@sizeOf(AttributeTagInformation) == 8);
}

//
// A FILE_END_OF_FILE_INFO, which SetFileInformationByHandle takes for the
// FileEndOfFileInfo class to set the length of a file.
//
pub const EndOfFileInformation = extern struct {
    //
    // The new length of the file in bytes.
    //
    end_of_file: i64,
};

comptime {
    assert(@sizeOf(EndOfFileInformation) == 8);
}

//
// An OVERLAPPED, which ReadFile and WriteFile take to read and write at a byte offset
// without moving the handle's own offset. The offset is in two words; the other fields
// are the system's and start at zero for a synchronous handle.
//
pub const Overlapped = extern struct {
    //
    // Reserved for the system.
    //
    internal: u64,

    //
    // Reserved for the system.
    //
    internal_high: u64,

    //
    // The low word of the byte offset.
    //
    offset: u32,

    //
    // The high word of the byte offset.
    //
    offset_high: u32,

    //
    // The event handle, which a synchronous call does not use.
    //
    event: u64,
};

comptime {
    assert(@sizeOf(Overlapped) == 32);
    assert(@offsetOf(Overlapped, "offset") == 16);
}

//
// A WIN32_FIND_DATAW, which FindFirstFileW and FindNextFileW fill with one directory
// entry: the attributes, the times, the size, the reparse tag in the first reserved
// word when the entry is a reparse point, and the name as UTF-16 with a zero unit after
// it. The alternate name is the short 8.3 name, which this interface does not report.
// A FILETIME is two 4-byte words, so the times are aligned to 4 and the name starts at
// byte 44.
//
pub const FindData = extern struct {
    //
    // The file attributes.
    //
    attributes: u32,

    //
    // The creation time, a FILETIME count.
    //
    creation_time: u64 align(4),

    //
    // The last access time, a FILETIME count.
    //
    access_time: u64 align(4),

    //
    // The last write time, a FILETIME count.
    //
    write_time: u64 align(4),

    //
    // The high word of the file size.
    //
    size_high: u32,

    //
    // The low word of the file size.
    //
    size_low: u32,

    //
    // The reparse tag, when the reparse point attribute is set.
    //
    reserved_zero: u32,

    //
    // Reserved for the system.
    //
    reserved_one: u32,

    //
    // The entry name as UTF-16, ended by a zero unit.
    //
    name: [260]u16,

    //
    // The alternate short name as UTF-16, ended by a zero unit.
    //
    alternate_name: [14]u16,
};

comptime {
    assert(@sizeOf(FindData) == 592);
    assert(@offsetOf(FindData, "size_high") == 28);
    assert(@offsetOf(FindData, "name") == 44);
}

//
// The signature of CreateFileW.
//
pub const CreateFileFunction = *const fn (
    [*:0]const u16,
    u32,
    u32,
    ?*anyopaque,
    u32,
    u32,
    u64,
) callconv(windows_call) u64;

//
// The signature of GetFileInformationByHandle.
//
pub const GetFileInformationFunction = *const fn (
    u64,
    *FileInformation,
) callconv(windows_call) i32;

//
// The signature of GetFileInformationByHandleEx and SetFileInformationByHandle, which
// take an information class and a record of the class's form.
//
pub const FileInformationClassFunction = *const fn (
    u64,
    u32,
    *anyopaque,
    u32,
) callconv(windows_call) i32;

//
// The signature of GetFileAttributesW.
//
pub const GetFileAttributesFunction = *const fn ([*:0]const u16) callconv(windows_call) u32;

//
// The signature of CreateDirectoryW, whose second argument is a security descriptor
// this interface leaves null.
//
pub const CreateDirectoryFunction = *const fn (
    [*:0]const u16,
    ?*anyopaque,
) callconv(windows_call) i32;

//
// The signature of RemoveDirectoryW and DeleteFileW, which take one path and report
// whether they worked.
//
pub const PathBoolFunction = *const fn ([*:0]const u16) callconv(windows_call) i32;

//
// The signature of FlushFileBuffers and FindClose, which take one handle and report
// whether they worked.
//
pub const HandleBoolFunction = *const fn (u64) callconv(windows_call) i32;

//
// The signature of MoveFileExW.
//
pub const MoveFileFunction = *const fn (
    [*:0]const u16,
    [*:0]const u16,
    u32,
) callconv(windows_call) i32;

//
// The signature of CreateHardLinkW, which takes the new name first and the existing
// file second, the other way round from link on Linux and macOS.
//
pub const CreateHardLinkFunction = *const fn (
    [*:0]const u16,
    [*:0]const u16,
    ?*anyopaque,
) callconv(windows_call) i32;

//
// The signature of CreateSymbolicLinkW, which returns a byte, not the whole register.
//
pub const CreateSymbolicLinkFunction = *const fn (
    [*:0]const u16,
    [*:0]const u16,
    u32,
) callconv(windows_call) u8;

//
// The signature of GetFinalPathNameByHandleW.
//
pub const GetFinalPathFunction = *const fn (
    u64,
    [*]u16,
    u32,
    u32,
) callconv(windows_call) u32;

//
// The signature of SetFileAttributesW.
//
pub const SetFileAttributesFunction = *const fn (
    [*:0]const u16,
    u32,
) callconv(windows_call) i32;

//
// The signature of SetFileTime, whose time arguments are addresses of FILETIME counts,
// or null for a time to leave as it is.
//
pub const SetFileTimeFunction = *const fn (
    u64,
    ?*const u64,
    ?*const u64,
    ?*const u64,
) callconv(windows_call) i32;

//
// The signature of FindFirstFileW.
//
pub const FindFirstFileFunction = *const fn (
    [*:0]const u16,
    *FindData,
) callconv(windows_call) u64;

//
// The signature of FindNextFileW.
//
pub const FindNextFileFunction = *const fn (u64, *FindData) callconv(windows_call) i32;

//
// The signature of GetDiskFreeSpaceExW, whose counts are byte counts of the volume the
// path is on, the first of them cut by the user's quota.
//
pub const GetDiskFreeSpaceExFunction = *const fn (
    [*:0]const u16,
    *u64,
    *u64,
    *u64,
) callconv(windows_call) i32;

//
// The signature of GetDiskFreeSpaceW, which reports the cluster size of a volume.
//
pub const GetDiskFreeSpaceFunction = *const fn (
    [*:0]const u16,
    *u32,
    *u32,
    *u32,
    *u32,
) callconv(windows_call) i32;

//
// The signature of GetFileType.
//
pub const GetFileTypeFunction = *const fn (u64) callconv(windows_call) u32;

//
// The signature of DeviceIoControl.
//
pub const DeviceIoControlFunction = *const fn (
    u64,
    u32,
    ?*anyopaque,
    u32,
    [*]u8,
    u32,
    *u32,
    ?*anyopaque,
) callconv(windows_call) i32;

//
// The signature of ReadFile and WriteFile with an OVERLAPPED offset. The existing
// ReadFileFunction and WriteFileFunction take no offset record, so the positioned
// forms are declared here with one.
//
pub const PositionedTransferFunction = *const fn (
    u64,
    [*]u8,
    u32,
    *u32,
    *Overlapped,
) callconv(windows_call) i32;

//
// Returns the error code of the last Windows call that failed, in the form the file
// functions return. A code of zero, which Windows leaves when a call failed without
// setting one, becomes ERROR_INVALID_PARAMETER, so a failure never reads as success.
//
pub fn __file_last_error(imports: [*]const u64) i32 {
    const function = imported(GetLastErrorFunction, imports, windows_index.GetLastError);
    const code = function();
    if (code == 0) {
        return error_invalid_parameter;
    }
    assert(code != 0);
    return @bitCast(code);
}

//
// Returns zero when a Windows call reported that it worked, or its error code when it
// did not, in the form the file functions return.
//
pub fn __file_result(imports: [*]const u64, succeeded: i32) i32 {
    if (succeeded != 0) {
        return 0;
    }
    return __file_last_error(imports);
}

//
// Converts `path` to UTF-16 with a zero unit after it for a Windows call, in `wide`
// when it fits or in mapped scratch memory when it does not. Returns the converted
// text, or null with the error code in `out_error`: the file name too long error when
// the path is past the length this interface accepts, ERROR_FILE_NOT_FOUND when it is
// empty or holds a zero byte, and ERROR_INVALID_PARAMETER when it is not WTF-8. The
// caller gives the scratch back with __wide_text_release.
//
pub fn __file_path_wide(
    imports: [*]const u64,
    path: []const u8,
    wide: []u16,
    out_error: *i32,
) ?WideText {
    assert(wide.len > 0);
    assert(path.len < (1 << 32));
    out_error.* = 0;
    if (path.len >= platform.file_path_buffer_length) {
        out_error.* = error_filename_too_long;
        return null;
    }
    if (path.len == 0) {
        out_error.* = error_file_not_found;
        return null;
    }
    if (std.mem.indexOfScalar(u8, path, 0) != null) {
        out_error.* = error_file_not_found;
        return null;
    }
    const converted = __wide_text(imports, path, wide);
    if (converted == null) {
        out_error.* = error_invalid_parameter;
        return null;
    }
    assert(converted.?.text[0] != 0);
    return converted;
}

//
// Returns the handle `fd` names, or null when it cannot be a handle, so the caller
// reports ERROR_INVALID_HANDLE. A directory descriptor made up by file_open is not a
// handle and the functions that take one check for it before calling here.
//
pub fn __file_handle(fd: i64) ?u64 {
    if (fd <= 0) {
        return null;
    }
    assert(fd > 0);
    return @bitCast(fd);
}

//
// Converts a FILETIME count of 100-nanosecond units from 1601 to nanoseconds since the
// epoch, cut to the range an i64 of nanoseconds holds at both ends.
//
pub fn __file_time_nanoseconds(file_time: u64) i64 {
    const wide = (@as(i128, file_time) - filetime_epoch_offset) * 100;
    if (wide > std.math.maxInt(i64)) {
        return std.math.maxInt(i64);
    }
    if (wide < std.math.minInt(i64)) {
        return std.math.minInt(i64);
    }
    assert(wide <= std.math.maxInt(i64));
    return @intCast(wide);
}

//
// Converts nanoseconds since the epoch to a FILETIME count, rounded down to the
// 100-nanosecond unit Windows keeps. The count is never zero, because SetFileTime
// reads a zero count as a time to leave as it is, so a time before 1601 becomes the
// first unit Windows holds.
//
pub fn __nanoseconds_file_time(nanoseconds: i64) u64 {
    const units = @divFloor(@as(i128, nanoseconds), 100);
    const wide = @as(i128, filetime_epoch_offset) + units;
    if (wide < 1) {
        return 1;
    }
    if (wide > std.math.maxInt(u64)) {
        return std.math.maxInt(u64);
    }
    assert(wide >= 1);
    return @intCast(wide);
}

//
// Returns the mode in POSIX form for a file with the Windows `attributes` and
// `reparse_tag` and the GetFileType value `file_type`: the type bits of a directory, a
// symbolic link, a character device, a fifo or a regular file, with 0o777 permission
// bits, or 0o555 when the read-only attribute is set. A reparse point that is not a
// symbolic link, a junction among them, is a directory when the directory attribute is
// set and a regular file when it is not.
//
pub fn __file_mode_from_attributes(attributes: u32, reparse_tag: u32, file_type: u32) u32 {
    var type_mode: u32 = 0o100000;
    if (attributes & attribute_reparse_point != 0 and reparse_tag == reparse_tag_symlink) {
        type_mode = 0o120000;
    } else {
        if (attributes & attribute_directory != 0) {
            type_mode = 0o040000;
        } else {
            if (file_type == file_type_char) {
                type_mode = 0o020000;
            } else {
                if (file_type == file_type_pipe) {
                    type_mode = 0o010000;
                }
            }
        }
    }
    var permission_mode: u32 = 0o777;
    if (attributes & attribute_readonly != 0) {
        permission_mode = 0o555;
    }
    const mode = type_mode | permission_mode;
    assert(mode & 0o170000 == type_mode);
    return mode;
}

//
// The reading state of one open directory: the path FindFirstFileW reads it by, kept in
// mapped memory, the find handle of a reading in progress, and one entry read but not
// yet given to the caller. The state is named by a descriptor file_open makes up,
// because FindFirstFileW reads a directory by its path and a handle to the directory
// cannot be read entry by entry.
//
pub const DirectorySlot = struct {
    //
    // Whether the entry is in use.
    //
    in_use: bool,

    //
    // The index of the entry in the table, which the descriptor encodes.
    //
    index: u32,

    //
    // The mapped memory holding the directory path, or null when the entry is free.
    //
    path_memory: ?[*]u8,

    //
    // How many bytes of the path memory the directory path uses.
    //
    path_length: u32,

    //
    // The find handle of a reading in progress, or the invalid handle when no reading
    // has started or the last one ended.
    //
    find_handle: u64,

    //
    // The entry read but not yet given to the caller.
    //
    pending: FindData,

    //
    // Whether an entry is kept for the next call.
    //
    has_pending: bool,

    //
    // Whether the directory has been read to its end.
    //
    done: bool,
};

//
// How many directories can be open at once. The table is a global because the file
// interface passes only the descriptor between calls, with nowhere to keep the path
// and reading state of each directory; the state belongs to the descriptor, and a
// program has one set of descriptors. Opening one more directory than the table holds
// fails with ERROR_TOO_MANY_OPEN_FILES rather than losing entries.
//
pub const directory_slot_count: u32 = 32;

//
// The bits a directory descriptor is made up with: a tag in the high bits no handle
// Windows gives out carries, with the table index and one in the low bits. The value
// is positive, so it reads as a descriptor and not as an error, and no real handle is
// mistaken for it.
//
pub const directory_descriptor_tag: i64 = 0x4000_0000_0000_0000;

//
// The directory table, one entry per open directory.
//
pub var directory_slots: [directory_slot_count]DirectorySlot = [_]DirectorySlot{.{
    .in_use = false,
    .index = 0,
    .path_memory = null,
    .path_length = 0,
    .find_handle = invalid_handle,
    .pending = std.mem.zeroes(FindData),
    .has_pending = false,
    .done = false,
}} ** directory_slot_count;

//
// Returns the descriptor that names the directory in table entry `index`.
//
pub fn __directory_descriptor(index: u32) i64 {
    assert(index < directory_slot_count);
    const descriptor = directory_descriptor_tag | @as(i64, index + 1);
    assert(descriptor > 0);
    return descriptor;
}

//
// Returns the directory table entry descriptor `fd` names, or null when `fd` is not a
// directory descriptor of an open directory.
//
pub fn __directory_slot_of(fd: i64) ?*DirectorySlot {
    if (fd & directory_descriptor_tag == 0) {
        return null;
    }
    const encoded = fd & ~directory_descriptor_tag;
    if (encoded < 1 or encoded > directory_slot_count) {
        return null;
    }
    const slot = &directory_slots[@intCast(encoded - 1)];
    if (!slot.in_use) {
        return null;
    }
    assert(slot.index == encoded - 1);
    return slot;
}

//
// Reserves a free directory table entry and returns it, or null when every entry is in
// use. The entry is marked in use with no path yet; the caller fills the path in or
// gives the entry back with __directory_slot_release.
//
pub fn __directory_slot_reserve() ?*DirectorySlot {
    for (&directory_slots, 0..) |*slot, index| {
        if (!slot.in_use) {
            slot.in_use = true;
            slot.index = @intCast(index);
            slot.path_memory = null;
            slot.path_length = 0;
            slot.find_handle = invalid_handle;
            slot.has_pending = false;
            slot.done = false;
            assert(slot.in_use);
            return slot;
        }
    }
    return null;
}

//
// Gives a directory table entry back: the find handle is closed when a reading is in
// progress, the path memory is unmapped and the entry is marked free, with the kept
// entry zeroed so no name is left in the table.
//
pub fn __directory_slot_release(imports: [*]const u64, slot: *DirectorySlot) void {
    assert(slot.in_use);
    if (slot.find_handle != invalid_handle) {
        const function = imported(HandleBoolFunction, imports, windows_index.FindClose);
        _ = function(slot.find_handle);
    }
    if (slot.path_memory) |memory| {
        unmap(imports, memory);
    }
    slot.in_use = false;
    slot.path_memory = null;
    slot.path_length = 0;
    slot.find_handle = invalid_handle;
    slot.pending = std.mem.zeroes(FindData);
    slot.has_pending = false;
    slot.done = false;
    assert(!slot.in_use);
}

//
// Returns the directory path a table entry keeps.
//
pub fn __directory_slot_path(slot: *const DirectorySlot) []const u8 {
    assert(slot.in_use);
    assert(slot.path_memory != null);
    return slot.path_memory.?[0..slot.path_length];
}

//
// Opens the file at the converted path `path_text` with CreateFileW, sharing it for
// reading, writing and deleting, and writes the handle to `out_handle`. Returns zero
// or the error code CreateFileW reported.
//
pub fn __file_create(
    imports: [*]const u64,
    path_text: [*:0]const u16,
    access: u32,
    disposition: u32,
    flags_and_attributes: u32,
    out_handle: *u64,
) i32 {
    assert(access != 0 or disposition == open_existing);
    const function = imported(CreateFileFunction, imports, windows_index.CreateFileW);
    const handle = function(
        path_text,
        access,
        share_read_write_delete,
        null,
        disposition,
        flags_and_attributes,
        0,
    );
    if (handle == invalid_handle) {
        return __file_last_error(imports);
    }
    assert(handle != 0);
    out_handle.* = handle;
    return 0;
}

//
// Closes a handle with CloseHandle and returns zero or the error code it reported.
//
pub fn __file_close_handle(imports: [*]const u64, handle: u64) i32 {
    assert(handle != invalid_handle);
    const function = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
    return __file_result(imports, function(handle));
}

//
// Opens the file at `path` for its status and its times: with no access asked for,
// which Windows allows for reading the attributes, with backup semantics so a directory
// opens, and opening a symbolic link itself when `follow` is not set. Writes the handle
// to `out_handle`, which the caller closes.
//
pub fn __file_open_for_status(
    imports: [*]const u64,
    path: []const u8,
    follow: bool,
    access: u32,
    out_handle: *u64,
) i32 {
    assert(path.len < (1 << 32));
    var path_wide: [2048]u16 = undefined;
    var path_error: i32 = 0;
    const converted = __file_path_wide(imports, path, &path_wide, &path_error) orelse {
        return path_error;
    };
    defer __wide_text_release(imports, converted);
    var flags: u32 = flag_backup_semantics;
    if (!follow) {
        flags |= flag_open_reparse_point;
    }
    return __file_create(imports, converted.text, access, open_existing, flags, out_handle);
}

//
// Translates the file_open flags of platform.zig into the access, disposition and flag
// bits CreateFileW takes. The three values are written to the out parameters. Returns
// zero, or ERROR_INVALID_PARAMETER for a flag bit the interface does not define, for
// neither reading nor writing, and for exclusive without create, which POSIX leaves
// undefined and the caller must not ask for. A created file is read-only when `mode`
// has no owner write bit, which is the one permission bit Windows keeps.
//
pub fn __file_open_parameters(
    flags: u32,
    mode: u32,
    out_access: *u32,
    out_disposition: *u32,
    out_flags: *u32,
) i32 {
    if (flags & ~platform.file_open_flags_all != 0) {
        return error_invalid_parameter;
    }
    const reading = flags & platform.file_open_read != 0;
    const writing = flags & platform.file_open_write != 0;
    if (!reading and !writing) {
        return error_invalid_parameter;
    }
    if (flags & platform.file_open_exclusive != 0) {
        if (flags & platform.file_open_create == 0) {
            return error_invalid_parameter;
        }
    }
    var access: u32 = 0;
    if (reading) {
        access |= access_generic_read;
    }
    if (flags & platform.file_open_append != 0) {
        access |= access_append_data | access_synchronize;
    } else {
        if (writing) {
            access |= access_generic_write;
        }
    }
    var disposition: u32 = open_existing;
    if (flags & platform.file_open_create != 0) {
        if (flags & platform.file_open_exclusive != 0) {
            disposition = create_new;
        } else {
            if (flags & platform.file_open_truncate != 0) {
                disposition = create_always;
            } else {
                disposition = open_always;
            }
        }
    } else {
        if (flags & platform.file_open_truncate != 0) {
            disposition = truncate_existing;
        }
    }
    var flag_bits: u32 = flag_backup_semantics;
    if (flags & platform.file_open_sync != 0 or flags & platform.file_open_datasync != 0) {
        flag_bits |= flag_write_through;
    }
    if (flags & platform.file_open_nofollow != 0) {
        flag_bits |= flag_open_reparse_point;
    }
    if (flags & platform.file_open_create != 0 and mode & 0o200 == 0) {
        flag_bits |= attribute_readonly;
    } else {
        flag_bits |= attribute_normal;
    }
    out_access.* = access;
    out_disposition.* = disposition;
    out_flags.* = flag_bits;
    assert(access != 0);
    return 0;
}

//
// Opens the directory at `path` for reading and writes its made-up descriptor to
// `out_fd`, keeping the directory's full path in a directory table entry for
// FindFirstFileW to read by, so a later change of working directory cannot move the
// descriptor to another directory. The directory is opened once first to check that
// it is there and is a directory, and that a symbolic link is not being followed when
// the flags refuse to follow one, which Windows reports as access denied. A path that
// names a file is ERROR_DIRECTORY, the error Windows gives for a directory name that
// is not one.
//
pub fn __file_open_directory(
    imports: [*]const u64,
    path: []const u8,
    flags: u32,
    out_fd: *i64,
) i32 {
    assert(path.len < (1 << 32));
    assert(flags & platform.file_open_directory != 0);
    const follow = flags & platform.file_open_nofollow == 0;
    var handle: u64 = 0;
    const opened = __file_open_for_status(imports, path, follow, 0, &handle);
    if (opened != 0) {
        return opened;
    }
    var status: platform.FileStat = std.mem.zeroes(platform.FileStat);
    const stated = __file_stat_handle(imports, handle, &status);
    var wide: [4096]u16 = undefined;
    var final_error: i32 = 0;
    const path_wide = __file_final_path_wide(imports, handle, &wide, &final_error);
    var full_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var full_path: ?[]u8 = null;
    if (path_wide) |wide_path| {
        full_path = wide_to_wtf8(wide_path, &full_buffer);
    }
    _ = __file_close_handle(imports, handle);
    if (stated != 0) {
        return stated;
    }
    if (status.mode & 0o170000 == 0o120000) {
        return error_access_denied;
    }
    if (status.mode & 0o170000 != 0o040000) {
        return error_directory_name;
    }
    var kept_path = path;
    if (full_path) |resolved_path| {
        if (resolved_path.len > 0) {
            kept_path = resolved_path;
        }
    }
    const slot = __directory_slot_reserve() orelse return error_too_many_open_files;
    const memory = map(imports, 64 * 1024) orelse {
        __directory_slot_release(imports, slot);
        return error_not_enough_memory;
    };
    assert(kept_path.len < 64 * 1024);
    @memcpy(memory[0..kept_path.len], kept_path);
    slot.path_memory = memory;
    slot.path_length = @intCast(kept_path.len);
    out_fd.* = __directory_descriptor(slot.index);
    assert(out_fd.* > 0);
    return 0;
}

//
// Opens the file or directory at `path` with CreateFileW, as platform.file_open
// describes. A directory opened for reading is kept by its path and given a made-up
// descriptor, as __file_open_directory describes; every other open is a handle. With
// file_open_nofollow a symbolic link is refused with access denied, because opening
// the link itself would give a handle whose reads and writes go nowhere a caller
// expects, and Windows has no error number for a link it was told not to follow. A
// directory opened with the directory flag for writing, creating or truncating is
// refused by CreateFileW itself, and a file opened with the directory flag is
// ERROR_DIRECTORY.
//
pub fn file_open(
    imports: [*]const u64,
    path: []const u8,
    flags: u32,
    mode: u32,
    out_fd: *i64,
) i32 {
    assert(path.len < (1 << 32));
    var access: u32 = 0;
    var disposition: u32 = 0;
    var flag_bits: u32 = 0;
    const parameters = __file_open_parameters(flags, mode, &access, &disposition, &flag_bits);
    if (parameters != 0) {
        return parameters;
    }
    const directory_reading = flags & platform.file_open_directory != 0 and
        flags & (platform.file_open_write | platform.file_open_append |
            platform.file_open_create | platform.file_open_truncate |
            platform.file_open_exclusive) == 0;
    if (directory_reading) {
        return __file_open_directory(imports, path, flags, out_fd);
    }
    if (flags & platform.file_open_nofollow != 0) {
        var attributes: u32 = 0;
        const checked = __file_attributes(imports, path, &attributes);
        if (checked == 0 and attributes & attribute_reparse_point != 0) {
            return error_access_denied;
        }
    }
    var path_wide: [2048]u16 = undefined;
    var path_error: i32 = 0;
    const converted = __file_path_wide(imports, path, &path_wide, &path_error) orelse {
        return path_error;
    };
    defer __wide_text_release(imports, converted);
    var handle: u64 = 0;
    const created = __file_create(
        imports,
        converted.text,
        access,
        disposition,
        flag_bits,
        &handle,
    );
    if (created != 0) {
        return created;
    }
    if (flags & platform.file_open_directory != 0) {
        var status: platform.FileStat = std.mem.zeroes(platform.FileStat);
        const stated = __file_stat_handle(imports, handle, &status);
        if (stated != 0 or status.mode & 0o170000 != 0o040000) {
            _ = __file_close_handle(imports, handle);
            if (stated != 0) {
                return stated;
            }
            return error_directory_name;
        }
    }
    out_fd.* = @bitCast(handle);
    assert(out_fd.* > 0);
    return 0;
}

//
// Closes descriptor `fd`, as platform.file_close describes: a directory descriptor
// gives back its table entry and a handle is closed with CloseHandle.
//
pub fn file_close(imports: [*]const u64, fd: i64) i32 {
    if (__directory_slot_of(fd)) |slot| {
        __directory_slot_release(imports, slot);
        return 0;
    }
    const handle = __file_handle(fd) orelse return error_invalid_handle;
    return __file_close_handle(imports, handle);
}

//
// Reads from descriptor `fd` with ReadFile, at `position` through an OVERLAPPED offset
// when a position is given, as platform.file_read describes. Reading a directory
// descriptor is access denied, as reading a directory is on Linux and macOS, and the
// end of a file or a pipe read at a position, which ReadFile reports as an error, is a
// read of no bytes.
//
pub fn file_read(
    imports: [*]const u64,
    fd: i64,
    buffer: []u8,
    position: i64,
    out_count: *u32,
) i32 {
    assert(buffer.len < (1 << 32));
    if (__directory_slot_of(fd) != null) {
        return error_access_denied;
    }
    const handle = __file_handle(fd) orelse return error_invalid_handle;
    if (position < -1) {
        return error_invalid_parameter;
    }
    var wanted: u64 = buffer.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    var read_count: u32 = 0;
    var succeeded: i32 = 0;
    if (position == -1) {
        const function = imported(ReadFileFunction, imports, windows_index.ReadFile);
        succeeded = function(handle, buffer.ptr, @intCast(wanted), &read_count, null);
    } else {
        var overlapped = std.mem.zeroes(Overlapped);
        overlapped.offset = @truncate(@as(u64, @bitCast(position)));
        overlapped.offset_high = @truncate(@as(u64, @bitCast(position)) >> 32);
        const function = imported(
            PositionedTransferFunction,
            imports,
            windows_index.ReadFile,
        );
        succeeded = function(handle, buffer.ptr, @intCast(wanted), &read_count, &overlapped);
    }
    if (succeeded == 0) {
        const code = __file_last_error(imports);
        if (code == error_handle_eof or code == error_broken_pipe) {
            out_count.* = 0;
            return 0;
        }
        return code;
    }
    assert(read_count <= wanted);
    out_count.* = read_count;
    return 0;
}

//
// Writes to descriptor `fd` with WriteFile, at `position` through an OVERLAPPED offset
// when a position is given, as platform.file_write describes. A handle opened for
// appending writes at the end of the file whatever offset it is given. Writing a
// directory descriptor is access denied.
//
pub fn file_write(
    imports: [*]const u64,
    fd: i64,
    bytes: []const u8,
    position: i64,
    out_count: *u32,
) i32 {
    assert(bytes.len < (1 << 32));
    if (__directory_slot_of(fd) != null) {
        return error_access_denied;
    }
    const handle = __file_handle(fd) orelse return error_invalid_handle;
    if (position < -1) {
        return error_invalid_parameter;
    }
    var wanted: u64 = bytes.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    var written: u32 = 0;
    var succeeded: i32 = 0;
    const writable: [*]u8 = @constCast(bytes.ptr);
    if (position == -1) {
        const function = imported(WriteFileFunction, imports, windows_index.WriteFile);
        succeeded = function(handle, bytes.ptr, @intCast(wanted), &written, null);
    } else {
        var overlapped = std.mem.zeroes(Overlapped);
        overlapped.offset = @truncate(@as(u64, @bitCast(position)));
        overlapped.offset_high = @truncate(@as(u64, @bitCast(position)) >> 32);
        const function = imported(
            PositionedTransferFunction,
            imports,
            windows_index.WriteFile,
        );
        succeeded = function(handle, writable, @intCast(wanted), &written, &overlapped);
    }
    if (succeeded == 0) {
        return __file_last_error(imports);
    }
    assert(written <= wanted);
    out_count.* = written;
    return 0;
}

//
// Reads the attributes of the file at `path` with GetFileAttributesW into `out`, or
// returns the error code it reported. The attributes of a symbolic link are the link's
// own, which is what the checks that use them ask about.
//
pub fn __file_attributes(imports: [*]const u64, path: []const u8, out: *u32) i32 {
    assert(path.len < (1 << 32));
    var path_wide: [2048]u16 = undefined;
    var path_error: i32 = 0;
    const converted = __file_path_wide(imports, path, &path_wide, &path_error) orelse {
        return path_error;
    };
    defer __wide_text_release(imports, converted);
    const function = imported(
        GetFileAttributesFunction,
        imports,
        windows_index.GetFileAttributesW,
    );
    const attributes = function(converted.text);
    if (attributes == std.math.maxInt(u32)) {
        return __file_last_error(imports);
    }
    out.* = attributes;
    assert(out.* != std.math.maxInt(u32));
    return 0;
}

//
// Fills `out` with the status of the open file `handle` names, from
// GetFileInformationByHandle, the reparse tag GetFileInformationByHandleEx reports and
// the kind GetFileType reports, in the form platform.FileStat describes for Windows.
// The size of a symbolic link is the length of its target, read from the reparse point
// when the handle is the link itself, as POSIX reports it; when that read fails the
// size Windows reported stands.
//
pub fn __file_stat_handle(imports: [*]const u64, handle: u64, out: *platform.FileStat) i32 {
    assert(handle != invalid_handle);
    const function = imported(
        GetFileInformationFunction,
        imports,
        windows_index.GetFileInformationByHandle,
    );
    var information: FileInformation = std.mem.zeroes(FileInformation);
    if (function(handle, &information) == 0) {
        return __file_last_error(imports);
    }
    var reparse_tag: u32 = 0;
    if (information.attributes & attribute_reparse_point != 0) {
        var tag_information: AttributeTagInformation = std.mem.zeroes(AttributeTagInformation);
        const tag_function = imported(
            FileInformationClassFunction,
            imports,
            windows_index.GetFileInformationByHandleEx,
        );
        const tagged = tag_function(
            handle,
            information_attribute_tag,
            @ptrCast(&tag_information),
            @sizeOf(AttributeTagInformation),
        );
        if (tagged != 0) {
            reparse_tag = tag_information.reparse_tag;
        }
    }
    const type_function = imported(GetFileTypeFunction, imports, windows_index.GetFileType);
    const file_type = type_function(handle);
    const size_wide = (@as(u64, information.size_high) << 32) | information.size_low;
    var size: i64 = std.math.maxInt(i64);
    if (size_wide <= std.math.maxInt(i64)) {
        size = @intCast(size_wide);
    }
    const mode = __file_mode_from_attributes(information.attributes, reparse_tag, file_type);
    if (mode & 0o170000 == 0o120000) {
        var target_buffer: [platform.file_path_buffer_length]u8 = undefined;
        var target_length: u32 = 0;
        const read = __reparse_target(imports, handle, &target_buffer, &target_length);
        if (read == 0) {
            size = target_length;
        }
    }
    var blocks: i64 = 0;
    if (size > 0) {
        blocks = @divFloor(size + 511, 512);
    }
    out.* = .{
        .dev = information.volume_serial_number,
        .ino = (@as(u64, information.index_high) << 32) | information.index_low,
        .mode = mode,
        .nlink = information.link_count,
        .uid = 0,
        .gid = 0,
        .rdev = 0,
        .size = size,
        .blksize = 4096,
        .blocks = blocks,
        .atime_ns = __file_time_nanoseconds(information.access_time),
        .mtime_ns = __file_time_nanoseconds(information.write_time),
        .ctime_ns = __file_time_nanoseconds(information.write_time),
        .birthtime_ns = __file_time_nanoseconds(information.creation_time),
        .has_birthtime = true,
    };
    assert(out.mode != 0);
    assert(out.blksize == 4096);
    return 0;
}

//
// Fills `out` with the status of the file at `path`, as platform.file_stat_path
// describes, by opening it for its status and reading the handle's status.
//
pub fn file_stat_path(
    imports: [*]const u64,
    path: []const u8,
    follow: bool,
    out: *platform.FileStat,
) i32 {
    assert(path.len < (1 << 32));
    var handle: u64 = 0;
    const opened = __file_open_for_status(imports, path, follow, 0, &handle);
    if (opened != 0) {
        return opened;
    }
    const stated = __file_stat_handle(imports, handle, out);
    _ = __file_close_handle(imports, handle);
    assert(stated == 0 or out.mode == 0);
    return stated;
}

//
// Fills `out` with the status of the open file `fd` names, as platform.file_stat_fd
// describes. A directory descriptor is stated by its path.
//
pub fn file_stat_fd(imports: [*]const u64, fd: i64, out: *platform.FileStat) i32 {
    if (__directory_slot_of(fd)) |slot| {
        return file_stat_path(imports, __directory_slot_path(slot), true, out);
    }
    const handle = __file_handle(fd) orelse return error_invalid_handle;
    return __file_stat_handle(imports, handle, out);
}

//
// Checks access to the file at `path` from its attributes, as platform.file_access
// describes. A mode bit outside existence, reading, writing and executing is
// ERROR_INVALID_PARAMETER.
//
pub fn file_access(imports: [*]const u64, path: []const u8, mode: u32) i32 {
    assert(path.len < (1 << 32));
    if (mode & ~@as(u32, 7) != 0) {
        return error_invalid_parameter;
    }
    var attributes: u32 = 0;
    const checked = __file_attributes(imports, path, &attributes);
    if (checked != 0) {
        return checked;
    }
    if (mode & 2 != 0 and attributes & attribute_readonly != 0) {
        if (attributes & attribute_directory == 0) {
            return error_access_denied;
        }
    }
    assert(attributes != std.math.maxInt(u32));
    return 0;
}

//
// Makes the directory at `path` with CreateDirectoryW, as platform.file_mkdir
// describes. Windows keeps no permission bits for a directory, so the mode is not
// used.
//
pub fn file_mkdir(imports: [*]const u64, path: []const u8, mode: u32) i32 {
    assert(path.len < (1 << 32));
    _ = mode;
    var path_wide: [2048]u16 = undefined;
    var path_error: i32 = 0;
    const converted = __file_path_wide(imports, path, &path_wide, &path_error) orelse {
        return path_error;
    };
    defer __wide_text_release(imports, converted);
    const function = imported(CreateDirectoryFunction, imports, windows_index.CreateDirectoryW);
    return __file_result(imports, function(converted.text, null));
}

//
// Removes the empty directory at `path` with RemoveDirectoryW, as platform.file_rmdir
// describes.
//
pub fn file_rmdir(imports: [*]const u64, path: []const u8) i32 {
    assert(path.len < (1 << 32));
    var path_wide: [2048]u16 = undefined;
    var path_error: i32 = 0;
    const converted = __file_path_wide(imports, path, &path_wide, &path_error) orelse {
        return path_error;
    };
    defer __wide_text_release(imports, converted);
    const function = imported(PathBoolFunction, imports, windows_index.RemoveDirectoryW);
    return __file_result(imports, function(converted.text));
}

//
// Sets or clears the read-only attribute of the file at `path`, keeping its other
// attributes, for file_unlink and file_rename to remove or replace a read-only file
// and for file_chmod to set the one permission bit Windows keeps. Returns zero or the
// error code the call reported.
//
pub fn __file_set_readonly(imports: [*]const u64, path: []const u8, readonly: bool) i32 {
    assert(path.len < (1 << 32));
    var attributes: u32 = 0;
    const checked = __file_attributes(imports, path, &attributes);
    if (checked != 0) {
        return checked;
    }
    var updated = attributes & ~attribute_readonly;
    if (readonly) {
        updated |= attribute_readonly;
    }
    if (updated == 0) {
        updated = attribute_normal;
    }
    var path_wide: [2048]u16 = undefined;
    var path_error: i32 = 0;
    const converted = __file_path_wide(imports, path, &path_wide, &path_error) orelse {
        return path_error;
    };
    defer __wide_text_release(imports, converted);
    const function = imported(
        SetFileAttributesFunction,
        imports,
        windows_index.SetFileAttributesW,
    );
    return __file_result(imports, function(converted.text, updated));
}

//
// Removes the file or symbolic link at `path` with DeleteFileW, as
// platform.file_unlink describes. A read-only file is made writable first and the
// delete made again, because unlink removes a read-only file from a writable directory
// on Linux and macOS and DeleteFileW refuses one. A directory is refused by
// DeleteFileW with access denied.
//
pub fn file_unlink(imports: [*]const u64, path: []const u8) i32 {
    assert(path.len < (1 << 32));
    var path_wide: [2048]u16 = undefined;
    var path_error: i32 = 0;
    const converted = __file_path_wide(imports, path, &path_wide, &path_error) orelse {
        return path_error;
    };
    defer __wide_text_release(imports, converted);
    const function = imported(PathBoolFunction, imports, windows_index.DeleteFileW);
    const first = __file_result(imports, function(converted.text));
    if (first != error_access_denied) {
        return first;
    }
    var attributes: u32 = 0;
    if (__file_attributes(imports, path, &attributes) != 0) {
        return first;
    }
    if (attributes & attribute_directory != 0) {
        return first;
    }
    if (attributes & attribute_readonly == 0) {
        return first;
    }
    if (__file_set_readonly(imports, path, false) != 0) {
        return first;
    }
    const second = __file_result(imports, function(converted.text));
    if (second != 0) {
        _ = __file_set_readonly(imports, path, true);
    }
    assert(second != error_access_denied or attributes & attribute_readonly != 0);
    return second;
}

//
// Renames `old_path` to `new_path` with MoveFileExW, replacing a file that is there
// and copying across volumes, as platform.file_rename describes. A read-only file at
// new_path is made writable and the rename made again, for the reason file_unlink
// gives. Replacing a directory is refused where POSIX replaces an empty one.
//
pub fn file_rename(imports: [*]const u64, old_path: []const u8, new_path: []const u8) i32 {
    assert(old_path.len < (1 << 32));
    assert(new_path.len < (1 << 32));
    var old_wide: [2048]u16 = undefined;
    var old_error: i32 = 0;
    const old_converted = __file_path_wide(imports, old_path, &old_wide, &old_error) orelse {
        return old_error;
    };
    defer __wide_text_release(imports, old_converted);
    var new_wide: [2048]u16 = undefined;
    var new_error: i32 = 0;
    const new_converted = __file_path_wide(imports, new_path, &new_wide, &new_error) orelse {
        return new_error;
    };
    defer __wide_text_release(imports, new_converted);
    const function = imported(MoveFileFunction, imports, windows_index.MoveFileExW);
    const flags = move_replace_existing | move_copy_allowed;
    const first = __file_result(
        imports,
        function(old_converted.text, new_converted.text, flags),
    );
    if (first != error_access_denied) {
        return first;
    }
    var attributes: u32 = 0;
    if (__file_attributes(imports, new_path, &attributes) != 0) {
        return first;
    }
    if (attributes & attribute_readonly == 0) {
        return first;
    }
    if (attributes & attribute_directory != 0) {
        return first;
    }
    if (__file_set_readonly(imports, new_path, false) != 0) {
        return first;
    }
    const second = __file_result(
        imports,
        function(old_converted.text, new_converted.text, flags),
    );
    if (second != 0) {
        _ = __file_set_readonly(imports, new_path, true);
    }
    assert(second != first or second == error_access_denied);
    return second;
}

//
// Makes `new_path` a hard link to the file at `old_path` with CreateHardLinkW, as
// platform.file_link describes. CreateHardLinkW takes the new name first.
//
pub fn file_link(imports: [*]const u64, old_path: []const u8, new_path: []const u8) i32 {
    assert(old_path.len < (1 << 32));
    assert(new_path.len < (1 << 32));
    var old_wide: [2048]u16 = undefined;
    var old_error: i32 = 0;
    const old_converted = __file_path_wide(imports, old_path, &old_wide, &old_error) orelse {
        return old_error;
    };
    defer __wide_text_release(imports, old_converted);
    var new_wide: [2048]u16 = undefined;
    var new_error: i32 = 0;
    const new_converted = __file_path_wide(imports, new_path, &new_wide, &new_error) orelse {
        return new_error;
    };
    defer __wide_text_release(imports, new_converted);
    const function = imported(CreateHardLinkFunction, imports, windows_index.CreateHardLinkW);
    const result = function(new_converted.text, old_converted.text, null);
    return __file_result(imports, result);
}

//
// Makes the symbolic link at `path` pointing at `target` with CreateSymbolicLinkW, as
// platform.file_symlink describes. The unprivileged flag is asked for first, so a link
// can be made without the symbolic link privilege when developer mode is on; a Windows
// that does not know the flag refuses it with ERROR_INVALID_PARAMETER and the call is
// made again without it.
//
pub fn file_symlink(
    imports: [*]const u64,
    target: []const u8,
    path: []const u8,
    is_directory: bool,
) i32 {
    assert(target.len < (1 << 32));
    assert(path.len < (1 << 32));
    var target_wide: [2048]u16 = undefined;
    var target_error: i32 = 0;
    const target_converted = __file_path_wide(
        imports,
        target,
        &target_wide,
        &target_error,
    ) orelse {
        return target_error;
    };
    defer __wide_text_release(imports, target_converted);
    var path_wide: [2048]u16 = undefined;
    var path_error: i32 = 0;
    const path_converted = __file_path_wide(imports, path, &path_wide, &path_error) orelse {
        return path_error;
    };
    defer __wide_text_release(imports, path_converted);
    var flags: u32 = symbolic_link_unprivileged;
    if (is_directory) {
        flags |= symbolic_link_directory;
    }
    const function = imported(
        CreateSymbolicLinkFunction,
        imports,
        windows_index.CreateSymbolicLinkW,
    );
    if (function(path_converted.text, target_converted.text, flags) != 0) {
        return 0;
    }
    const first = __file_last_error(imports);
    if (first != error_invalid_parameter) {
        return first;
    }
    const retry_flags = flags & ~symbolic_link_unprivileged;
    if (function(path_converted.text, target_converted.text, retry_flags) != 0) {
        return 0;
    }
    const second = __file_last_error(imports);
    assert(second != 0);
    return second;
}

//
// Copies `source` into the caller's `buffer` and writes its length to `out_length`, or
// fails with the file name too long error and the length the source needs in out_length
// when it does not fit.
//
pub fn __file_copy_path_result(source: []const u8, buffer: []u8, out_length: *u32) i32 {
    assert(source.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    out_length.* = @intCast(source.len);
    if (source.len > buffer.len) {
        return error_filename_too_long;
    }
    @memcpy(buffer[0..source.len], source);
    assert(out_length.* == source.len);
    return 0;
}

//
// Writes the target of the reparse point the open file `handle` names into `buffer`,
// without a zero byte, and its length to `out_length`, reading the reparse data with
// DeviceIoControl. The print name Windows keeps for the target is the name as it was
// written, so it is the one reported; a junction keeps one too, and its target is
// reported the same way. When there is no print name the substitute name is reported
// with the prefix Windows puts on it dropped. A file that is not a reparse point is
// ERROR_INVALID_PARAMETER, the error a readlink of a regular file is on Linux and
// macOS in the form Windows reports such errors. The reparse data and the converted
// target are read into mapped scratch memory, because a target can be far longer than
// the stack should hold.
//
pub fn __reparse_target(
    imports: [*]const u64,
    handle: u64,
    buffer: []u8,
    out_length: *u32,
) i32 {
    assert(handle != invalid_handle);
    assert(buffer.len < (1 << 32));
    const scratch_length: u64 = 128 * 1024;
    const scratch = map_scratch(imports, scratch_length) orelse {
        return error_not_enough_memory;
    };
    defer unmap(imports, scratch);
    const data_length_max: u32 = 32 * 1024;
    const function = imported(DeviceIoControlFunction, imports, windows_index.DeviceIoControl);
    var returned: u32 = 0;
    const succeeded = function(
        handle,
        control_get_reparse_point,
        null,
        0,
        scratch,
        data_length_max,
        &returned,
        null,
    );
    if (succeeded == 0) {
        const code = __file_last_error(imports);
        if (code == error_not_a_reparse_point) {
            return error_invalid_parameter;
        }
        return code;
    }
    if (returned < 16) {
        return error_invalid_parameter;
    }
    const data = scratch[0..returned];
    const tag = std.mem.readInt(u32, data[0..4], .little);
    if (tag != reparse_tag_symlink and tag != reparse_tag_mount_point) {
        return error_invalid_parameter;
    }
    const substitute_offset = std.mem.readInt(u16, data[8..10], .little);
    const substitute_length = std.mem.readInt(u16, data[10..12], .little);
    const print_offset = std.mem.readInt(u16, data[12..14], .little);
    const print_length = std.mem.readInt(u16, data[14..16], .little);
    var path_buffer_offset: u32 = 16;
    if (tag == reparse_tag_symlink) {
        path_buffer_offset = 20;
    }
    var name_offset: u32 = print_offset;
    var name_length: u32 = print_length;
    var substitute = false;
    if (name_length == 0) {
        name_offset = substitute_offset;
        name_length = substitute_length;
        substitute = true;
    }
    const name_start = path_buffer_offset + name_offset;
    const name_end = name_start + name_length;
    if (name_end > returned or name_length % 2 != 0) {
        return error_invalid_parameter;
    }
    const name_bytes = data[name_start..name_end];
    const name_wide: []const u16 = @ptrCast(@alignCast(name_bytes));
    var target_wide = name_wide;
    if (substitute) {
        target_wide = __reparse_substitute_name(name_wide);
    }
    const converted_buffer = scratch[data_length_max..scratch_length];
    const converted = wide_to_wtf8(target_wide, converted_buffer) orelse {
        return error_filename_too_long;
    };
    assert(converted.len > 0);
    return __file_copy_path_result(converted, buffer, out_length);
}

//
// Returns the substitute name of a reparse point with the prefix Windows puts on it
// dropped: the four units of the long path prefix, and the UNC form of it becomes the
// two backslashes a UNC path starts with, which the caller reads in place of the
// prefix. The returned name borrows `name`, except that a UNC name is shortened from
// the front and its first two units are the backslashes of the prefix itself.
//
pub fn __reparse_substitute_name(name: []const u16) []const u16 {
    assert(name.len < (1 << 32));
    const unc_prefix = [_]u16{ '\\', '?', '?', '\\', 'U', 'N', 'C', '\\' };
    if (name.len > unc_prefix.len and std.mem.eql(u16, name[0..unc_prefix.len], &unc_prefix)) {
        return name[unc_prefix.len - 2 ..];
    }
    const prefix = [_]u16{ '\\', '?', '?', '\\' };
    if (name.len > prefix.len and std.mem.eql(u16, name[0..prefix.len], &prefix)) {
        return name[prefix.len..];
    }
    const dos_prefix = [_]u16{ '\\', '\\', '?', '\\' };
    if (name.len > dos_prefix.len and std.mem.eql(u16, name[0..dos_prefix.len], &dos_prefix)) {
        return name[dos_prefix.len..];
    }
    return name;
}

//
// Writes the target of the symbolic link at `path` into `buffer`, as
// platform.file_readlink describes, by opening the link itself and reading its reparse
// point.
//
pub fn file_readlink(
    imports: [*]const u64,
    path: []const u8,
    buffer: []u8,
    out_length: *u32,
) i32 {
    assert(path.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    var handle: u64 = 0;
    const opened = __file_open_for_status(imports, path, false, 0, &handle);
    if (opened != 0) {
        return opened;
    }
    const read = __reparse_target(imports, handle, buffer, out_length);
    _ = __file_close_handle(imports, handle);
    assert(read == 0 or out_length.* == 0 or read == error_filename_too_long);
    return read;
}

//
// Writes the final path of the open file `handle` names, as UTF-16 with a zero unit
// after it, into `wide` and returns it without the zero unit, or null with the error
// code in `out_error`. The long path prefix GetFinalPathNameByHandleW puts on the path
// is dropped, and its UNC form becomes the two backslashes a UNC path starts with, by
// moving the rest of the path to the front of `wide`.
//
pub fn __file_final_path_wide(
    imports: [*]const u64,
    handle: u64,
    wide: []u16,
    out_error: *i32,
) ?[]u16 {
    assert(handle != invalid_handle);
    assert(wide.len > 0);
    out_error.* = 0;
    const function = imported(
        GetFinalPathFunction,
        imports,
        windows_index.GetFinalPathNameByHandleW,
    );
    const length = function(handle, wide.ptr, @intCast(wide.len), 0);
    if (length == 0) {
        out_error.* = __file_last_error(imports);
        return null;
    }
    if (length >= wide.len) {
        out_error.* = error_filename_too_long;
        return null;
    }
    var path_wide = wide[0..length];
    const unc_prefix = [_]u16{ '\\', '\\', '?', '\\', 'U', 'N', 'C', '\\' };
    const prefix = [_]u16{ '\\', '\\', '?', '\\' };
    if (path_wide.len > unc_prefix.len and
        std.mem.eql(u16, path_wide[0..unc_prefix.len], &unc_prefix))
    {
        path_wide = wide[unc_prefix.len - 2 .. length];
        path_wide[0] = '\\';
        path_wide[1] = '\\';
    } else {
        if (path_wide.len > prefix.len and
            std.mem.eql(u16, path_wide[0..prefix.len], &prefix))
        {
            path_wide = wide[prefix.len..length];
        }
    }
    assert(path_wide.len > 0);
    return path_wide;
}

//
// Writes the resolved absolute path of `path` into `buffer`, as platform.file_realpath
// describes, by opening the file and reading its final path. The converted path is
// built in mapped scratch memory, because it can be longer than the stack should hold.
//
pub fn file_realpath(
    imports: [*]const u64,
    path: []const u8,
    buffer: []u8,
    out_length: *u32,
) i32 {
    assert(path.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    var handle: u64 = 0;
    const opened = __file_open_for_status(imports, path, true, 0, &handle);
    if (opened != 0) {
        return opened;
    }
    defer {
        _ = __file_close_handle(imports, handle);
    }
    var wide: [4096]u16 = undefined;
    var final_error: i32 = 0;
    const path_wide = __file_final_path_wide(imports, handle, &wide, &final_error) orelse {
        return final_error;
    };
    const scratch_length: u64 = 64 * 1024;
    const scratch = map_scratch(imports, scratch_length) orelse {
        return error_not_enough_memory;
    };
    defer unmap(imports, scratch);
    const converted = wide_to_wtf8(path_wide, scratch[0..scratch_length]) orelse {
        return error_filename_too_long;
    };
    assert(converted.len > 0);
    return __file_copy_path_result(converted, buffer, out_length);
}

//
// Sets the permission bits of the file at `path`, as platform.file_chmod describes:
// the owner write bit of `mode` clears the read-only attribute and its absence sets
// it, and the other bits are dropped because Windows keeps no others. Without
// following a symbolic link the link's own bits cannot be set on Windows, which is the
// not supported error, as node reports lchmod there.
//
pub fn file_chmod(imports: [*]const u64, path: []const u8, mode: u32, follow: bool) i32 {
    assert(path.len < (1 << 32));
    if (!follow) {
        var attributes: u32 = 0;
        const checked = __file_attributes(imports, path, &attributes);
        if (checked != 0) {
            return checked;
        }
        if (attributes & attribute_reparse_point != 0) {
            return error_not_supported;
        }
    }
    const readonly = mode & 0o200 == 0;
    return __file_set_readonly(imports, path, readonly);
}

//
// Sets the permission bits of the open file `fd` names, as platform.file_fchmod
// describes, by setting the attributes of its final path. A directory descriptor is
// set by its path.
//
pub fn file_fchmod(imports: [*]const u64, fd: i64, mode: u32) i32 {
    if (__directory_slot_of(fd)) |slot| {
        return file_chmod(imports, __directory_slot_path(slot), mode, true);
    }
    const handle = __file_handle(fd) orelse return error_invalid_handle;
    var wide: [4096]u16 = undefined;
    var final_error: i32 = 0;
    const path_wide = __file_final_path_wide(imports, handle, &wide, &final_error) orelse {
        return final_error;
    };
    var path_buffer: [platform.file_path_buffer_length]u8 = undefined;
    const path = wide_to_wtf8(path_wide, &path_buffer) orelse {
        return error_filename_too_long;
    };
    assert(path.len > 0);
    return file_chmod(imports, path, mode, true);
}

//
// Reports the not supported error for setting the owner of the file at `path`, as
// platform.file_chown describes. Windows has no user or group ids to set, so the path
// is not read.
//
pub fn file_chown(
    imports: [*]const u64,
    path: []const u8,
    uid: i64,
    gid: i64,
    follow: bool,
) i32 {
    _ = imports;
    assert(path.len < (1 << 32));
    _ = uid;
    _ = gid;
    _ = follow;
    return error_not_supported;
}

//
// Reports the not supported error for setting the owner of the open file `fd` names,
// as platform.file_fchown describes.
//
pub fn file_fchown(imports: [*]const u64, fd: i64, uid: i64, gid: i64) i32 {
    _ = imports;
    assert(fd != std.math.minInt(i64));
    _ = uid;
    _ = gid;
    return error_not_supported;
}

//
// Cuts the open file `handle` names to `length` bytes with SetFileInformationByHandle
// and the FileEndOfFileInfo class, which sets the length without moving the handle's
// offset.
//
pub fn __file_truncate_handle(imports: [*]const u64, handle: u64, length: i64) i32 {
    assert(handle != invalid_handle);
    assert(length >= 0);
    var information: EndOfFileInformation = .{
        .end_of_file = length,
    };
    const function = imported(
        FileInformationClassFunction,
        imports,
        windows_index.SetFileInformationByHandle,
    );
    const succeeded = function(
        handle,
        information_end_of_file,
        @ptrCast(&information),
        @sizeOf(EndOfFileInformation),
    );
    return __file_result(imports, succeeded);
}

//
// Cuts the file at `path` to `length` bytes, as platform.file_truncate_path describes,
// by opening it for writing and setting its length. A read-only file is refused when
// it is opened, as it is on Linux and macOS.
//
pub fn file_truncate_path(imports: [*]const u64, path: []const u8, length: i64) i32 {
    assert(path.len < (1 << 32));
    if (length < 0) {
        return error_invalid_parameter;
    }
    var handle: u64 = 0;
    const opened = __file_open_for_status(imports, path, true, access_generic_write, &handle);
    if (opened != 0) {
        return opened;
    }
    const truncated = __file_truncate_handle(imports, handle, length);
    _ = __file_close_handle(imports, handle);
    assert(truncated == 0 or length >= 0);
    return truncated;
}

//
// Cuts the open file `fd` names to `length` bytes, as platform.file_ftruncate
// describes. A directory descriptor is access denied, as truncating a directory is on
// Linux and macOS.
//
pub fn file_ftruncate(imports: [*]const u64, fd: i64, length: i64) i32 {
    if (__directory_slot_of(fd) != null) {
        return error_access_denied;
    }
    const handle = __file_handle(fd) orelse return error_invalid_handle;
    if (length < 0) {
        return error_invalid_parameter;
    }
    return __file_truncate_handle(imports, handle, length);
}

//
// Sets the access and modification times of the open file `handle` names with
// SetFileTime, leaving the creation time as it is, from the times in nanoseconds since
// the epoch.
//
pub fn __file_set_times(
    imports: [*]const u64,
    handle: u64,
    atime_ns: i64,
    mtime_ns: i64,
) i32 {
    assert(handle != invalid_handle);
    const access_time = __nanoseconds_file_time(atime_ns);
    const write_time = __nanoseconds_file_time(mtime_ns);
    assert(access_time > 0);
    assert(write_time > 0);
    const function = imported(SetFileTimeFunction, imports, windows_index.SetFileTime);
    const succeeded = function(handle, null, &access_time, &write_time);
    return __file_result(imports, succeeded);
}

//
// Sets the times of the file at `path`, as platform.file_utimes describes, by opening
// it for writing its attributes, opening a symbolic link itself when `follow` is not
// set so the link's own times are set.
//
pub fn file_utimes(
    imports: [*]const u64,
    path: []const u8,
    atime_ns: i64,
    mtime_ns: i64,
    follow: bool,
) i32 {
    assert(path.len < (1 << 32));
    var handle: u64 = 0;
    const opened = __file_open_for_status(
        imports,
        path,
        follow,
        access_write_attributes,
        &handle,
    );
    if (opened != 0) {
        return opened;
    }
    const set = __file_set_times(imports, handle, atime_ns, mtime_ns);
    _ = __file_close_handle(imports, handle);
    assert(set == 0 or atime_ns != mtime_ns or atime_ns == mtime_ns);
    return set;
}

//
// Sets the times of the open file `fd` names, as platform.file_futimes describes. A
// directory descriptor is set by its path.
//
pub fn file_futimes(imports: [*]const u64, fd: i64, atime_ns: i64, mtime_ns: i64) i32 {
    if (__directory_slot_of(fd)) |slot| {
        return file_utimes(imports, __directory_slot_path(slot), atime_ns, mtime_ns, true);
    }
    const handle = __file_handle(fd) orelse return error_invalid_handle;
    return __file_set_times(imports, handle, atime_ns, mtime_ns);
}

//
// Writes the data of the open file `fd` names through with FlushFileBuffers, as
// platform.file_fsync describes. Windows separates data and metadata nowhere in this
// call, so `data_only` makes no difference. A directory descriptor holds no data to
// write through and succeeds.
//
pub fn file_fsync(imports: [*]const u64, fd: i64, data_only: bool) i32 {
    _ = data_only;
    if (__directory_slot_of(fd) != null) {
        return 0;
    }
    const handle = __file_handle(fd) orelse return error_invalid_handle;
    const function = imported(HandleBoolFunction, imports, windows_index.FlushFileBuffers);
    return __file_result(imports, function(handle));
}

//
// Returns the type bits of a directory entry with the Windows `attributes` and
// `reparse_tag`, in POSIX form, or the regular file bits for an entry that is neither
// a directory nor a symbolic link. A junction is a directory, as node reports it.
//
pub fn __directory_entry_type_mode(attributes: u32, reparse_tag: u32) u32 {
    if (attributes & attribute_reparse_point != 0 and reparse_tag == reparse_tag_symlink) {
        return 0o120000;
    }
    if (attributes & attribute_directory != 0) {
        return 0o040000;
    }
    assert(attributes & attribute_directory == 0);
    return 0o100000;
}

//
// Builds the search pattern FindFirstFileW reads the directory at `path` by, the path
// with a separator and a star after it, in `buffer` and returns it. A path that ends
// with a separator needs no second one. The buffer must hold the path and three more
// bytes.
//
pub fn __directory_pattern(path: []const u8, buffer: []u8) []u8 {
    assert(path.len > 0);
    assert(buffer.len >= path.len + 3);
    @memcpy(buffer[0..path.len], path);
    var written: u32 = @intCast(path.len);
    const last = path[path.len - 1];
    if (last != '\\' and last != '/' and last != ':') {
        buffer[written] = '\\';
        written += 1;
    }
    buffer[written] = '*';
    written += 1;
    assert(buffer[written - 1] == '*');
    return buffer[0..written];
}

//
// Reads one entry of the directory `fd` names with FindFirstFileW and FindNextFileW,
// as platform.file_read_directory describes. The descriptor is the made-up one
// file_open gave the directory, because the entries are read by the directory's path;
// a handle is ERROR_INVALID_HANDLE here. The entry read ahead is kept in the
// directory's state, so an entry the caller's buffer was too short for is given to the
// next call.
//
pub fn file_read_directory(
    imports: [*]const u64,
    fd: i64,
    name_buffer: []u8,
    out_entry: *platform.DirectoryEntry,
    out_done: *bool,
) i32 {
    assert(name_buffer.len < (1 << 32));
    const slot = __directory_slot_of(fd) orelse return error_invalid_handle;
    var skipped: u32 = 0;
    while (skipped < 1000000) {
        if (!slot.has_pending) {
            if (slot.done) {
                out_done.* = true;
                return 0;
            }
            const started = __directory_read_next(imports, slot);
            if (started != 0) {
                return started;
            }
            if (!slot.has_pending) {
                out_done.* = true;
                return 0;
            }
        }
        var name_buffer_temp: [1024]u8 = undefined;
        const name_end = std.mem.indexOfScalar(u16, &slot.pending.name, 0) orelse
            slot.pending.name.len;
        const name_wide = slot.pending.name[0..name_end];
        const name = wide_to_wtf8(name_wide, &name_buffer_temp) orelse {
            return error_filename_too_long;
        };
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) {
            slot.has_pending = false;
            skipped += 1;
            continue;
        }
        out_entry.name_length = @intCast(name.len);
        out_entry.type_mode = __directory_entry_type_mode(
            slot.pending.attributes,
            slot.pending.reserved_zero,
        );
        if (name.len > name_buffer.len) {
            return error_filename_too_long;
        }
        @memcpy(name_buffer[0..name.len], name);
        slot.has_pending = false;
        assert(!slot.has_pending);
        return 0;
    }
    assert(skipped == 1000000);
    return error_invalid_parameter;
}

//
// Reads the next entry of a directory into its state's kept entry, starting the
// reading with FindFirstFileW on the directory's path when it has not started and
// continuing it with FindNextFileW after that. Returns zero when an entry was kept or
// the directory ended, which the state's done flag records, or the error code the call
// reported. An empty directory, which FindFirstFileW reports as no file found, ends
// the reading with no entries.
//
pub fn __directory_read_next(imports: [*]const u64, slot: *DirectorySlot) i32 {
    assert(slot.in_use);
    assert(!slot.has_pending);
    if (slot.find_handle == invalid_handle) {
        const path = __directory_slot_path(slot);
        var pattern_buffer: [platform.file_path_buffer_length + 4]u8 = undefined;
        const pattern = __directory_pattern(path, &pattern_buffer);
        var pattern_wide: [2048]u16 = undefined;
        var pattern_error: i32 = 0;
        const converted = __file_path_wide(
            imports,
            pattern,
            &pattern_wide,
            &pattern_error,
        ) orelse {
            return pattern_error;
        };
        defer __wide_text_release(imports, converted);
        const function = imported(FindFirstFileFunction, imports, windows_index.FindFirstFileW);
        var found: FindData = std.mem.zeroes(FindData);
        const handle = function(converted.text, &found);
        if (handle == invalid_handle) {
            const code = __file_last_error(imports);
            if (code == error_file_not_found) {
                slot.done = true;
                return 0;
            }
            return code;
        }
        slot.find_handle = handle;
        slot.pending = found;
        slot.has_pending = true;
        assert(slot.find_handle != invalid_handle);
        return 0;
    }
    const function = imported(FindNextFileFunction, imports, windows_index.FindNextFileW);
    var found: FindData = std.mem.zeroes(FindData);
    if (function(slot.find_handle, &found) == 0) {
        const code = __file_last_error(imports);
        const close_function = imported(HandleBoolFunction, imports, windows_index.FindClose);
        _ = close_function(slot.find_handle);
        slot.find_handle = invalid_handle;
        if (code == error_no_more_files) {
            slot.done = true;
            return 0;
        }
        return code;
    }
    slot.pending = found;
    slot.has_pending = true;
    assert(slot.has_pending);
    return 0;
}

//
// Returns the root of the volume the path is on, in `buffer`, for GetDiskFreeSpaceW,
// which takes a root directory: the drive letter and a backslash for a drive path,
// the server and share for a UNC path, and the path itself for any other path, which
// GetDiskFreeSpaceW may still answer for. The returned text borrows `buffer` or `path`.
//
pub fn __file_volume_root(path: []const u8, buffer: []u8) []const u8 {
    assert(buffer.len >= 4);
    assert(path.len < (1 << 32));
    if (path.len >= 3 and path[1] == ':' and (path[2] == '\\' or path[2] == '/')) {
        buffer[0] = path[0];
        buffer[1] = ':';
        buffer[2] = '\\';
        assert(buffer[1] == ':');
        return buffer[0..3];
    }
    if (path.len > 2 and (path[0] == '\\' or path[0] == '/') and path[1] == path[0]) {
        var separators: u32 = 0;
        var index: u32 = 2;
        while (index < path.len) {
            if (path[index] == '\\' or path[index] == '/') {
                separators += 1;
                if (separators == 2) {
                    break;
                }
            }
            index += 1;
        }
        if (separators == 2 and index + 1 <= buffer.len) {
            @memcpy(buffer[0 .. index + 1], path[0 .. index + 1]);
            assert(buffer[index] == '\\' or buffer[index] == '/');
            return buffer[0 .. index + 1];
        }
        if (separators < 2 and path.len + 1 <= buffer.len) {
            @memcpy(buffer[0..path.len], path);
            buffer[path.len] = '\\';
            return buffer[0 .. path.len + 1];
        }
    }
    return path;
}

//
// Returns `value` divided by `block_size` as an i64 count, cut to the largest i64 when
// the result is more than an i64 holds, for the statfs counts.
//
pub fn __file_block_count(value: u64, block_size: u64) i64 {
    assert(block_size > 0);
    const blocks = @divFloor(value, block_size);
    if (blocks > std.math.maxInt(i64)) {
        return std.math.maxInt(i64);
    }
    assert(blocks <= std.math.maxInt(i64));
    return @intCast(blocks);
}

//
// Fills `out` with the status of the file system at `path`, as platform.file_statfs
// describes: the byte counts GetDiskFreeSpaceExW reports, in units of the cluster size
// GetDiskFreeSpaceW reports for the volume's root, or 4096 when it does not answer.
// Windows reports no type and no file counts, so those are zero, as node reports them.
//
pub fn file_statfs(imports: [*]const u64, path: []const u8, out: *platform.StatFs) i32 {
    assert(path.len < (1 << 32));
    var path_wide: [2048]u16 = undefined;
    var path_error: i32 = 0;
    const converted = __file_path_wide(imports, path, &path_wide, &path_error) orelse {
        return path_error;
    };
    defer __wide_text_release(imports, converted);
    var available: u64 = 0;
    var total: u64 = 0;
    var free: u64 = 0;
    const function = imported(
        GetDiskFreeSpaceExFunction,
        imports,
        windows_index.GetDiskFreeSpaceExW,
    );
    if (function(converted.text, &available, &total, &free) == 0) {
        return __file_last_error(imports);
    }
    var block_size: u64 = 4096;
    var root_buffer: [platform.file_path_buffer_length]u8 = undefined;
    const root = __file_volume_root(path, &root_buffer);
    var root_wide: [2048]u16 = undefined;
    var root_error: i32 = 0;
    const root_converted = __file_path_wide(imports, root, &root_wide, &root_error);
    if (root_converted != null) {
        defer __wide_text_release(imports, root_converted.?);
        var sectors_per_cluster: u32 = 0;
        var bytes_per_sector: u32 = 0;
        var free_clusters: u32 = 0;
        var total_clusters: u32 = 0;
        const space_function = imported(
            GetDiskFreeSpaceFunction,
            imports,
            windows_index.GetDiskFreeSpaceW,
        );
        const answered = space_function(
            root_converted.?.text,
            &sectors_per_cluster,
            &bytes_per_sector,
            &free_clusters,
            &total_clusters,
        );
        if (answered != 0 and sectors_per_cluster > 0 and bytes_per_sector > 0) {
            block_size = @as(u64, sectors_per_cluster) * bytes_per_sector;
        }
    }
    assert(block_size > 0);
    out.* = .{
        .type = 0,
        .bsize = @intCast(block_size),
        .blocks = __file_block_count(total, block_size),
        .bfree = __file_block_count(free, block_size),
        .bavail = __file_block_count(available, block_size),
        .files = 0,
        .ffree = 0,
    };
    assert(out.bsize > 0);
    return 0;
}

test {
    _ = @import("platform-windows.test.zig");
}
