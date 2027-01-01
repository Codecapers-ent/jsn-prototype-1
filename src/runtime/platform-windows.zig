//
// Calls the functions of the Windows imports table, from kernel32.dll, bcryptprimitives.dll,
// advapi32.dll, ntdll.dll, iphlpapi.dll and ws2_32.dll, whose addresses the executable's
// import address table holds, with the Microsoft x64 calling convention.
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
// The DYNAMIC_TIME_ZONE_INFORMATION structure: the machine's time zone. `bias` is the minutes to
// add to local standard time to get UTC, and `key_name` the zone's name in the registry, which is
// the same in every language Windows speaks.
//
pub const DynamicTimeZoneInformation = extern struct {
    bias: i32,
    standard_name: [32]u16,
    standard_date: SystemTime,
    standard_bias: i32,
    daylight_name: [32]u16,
    daylight_date: SystemTime,
    daylight_bias: i32,
    key_name: [128]u16,
    daylight_disabled: u8,
};

//
// The TZI value of a time zone's registry key (REG_TZI_FORMAT).
//
pub const RegistryTimeZone = extern struct {
    bias: i32,
    standard_bias: i32,
    daylight_bias: i32,
    standard_date: SystemTime,
    daylight_date: SystemTime,
};

//
// The signature of GetDynamicTimeZoneInformation, and the answer it gives when it fails.
//
pub const GetDynamicTimeZoneFunction = *const fn (*DynamicTimeZoneInformation) callconv(windows_call) u32;
pub const time_zone_id_invalid: u32 = 0xFFFF_FFFF;

//
// The signatures of GetUserGeoID and GetGeoInfoW, with the class of a nation and the type of an
// ISO 3166 two-letter code.
//
pub const GetUserGeoIdFunction = *const fn (u32) callconv(windows_call) i32;
pub const GetGeoInfoFunction = *const fn (i32, u32, [*]u16, i32, u16) callconv(windows_call) i32;
pub const geoclass_nation: u32 = 16;
pub const geo_iso2: u32 = 4;

//
// The signatures of the registry functions the search for a time zone by its name uses.
//
pub const RegOpenKeyFunction = *const fn (u64, [*:0]const u16, u32, u32, *u64) callconv(windows_call) i32;
pub const RegQueryInfoKeyFunction = *const fn (
    u64,
    ?[*]u16,
    ?*u32,
    ?*u32,
    ?*u32,
    ?*u32,
    ?*u32,
    ?*u32,
    ?*u32,
    ?*u32,
    ?*u32,
    ?*u64,
) callconv(windows_call) i32;
pub const RegEnumKeyFunction = *const fn (u64, u32, [*]u16, *u32, ?*u32, ?[*]u16, ?*u32, ?*u64) callconv(windows_call) i32;
pub const RegQueryValueFunction = *const fn (u64, [*:0]const u16, ?*u32, *u32, [*]u8, *u32) callconv(windows_call) i32;
pub const RegCloseKeyFunction = *const fn (u64) callconv(windows_call) i32;
pub const key_read: u32 = 0x20019;
pub const registry_value_string: u32 = 1;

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
// scanner, can refuse a write that succeeds an instant later. Returns zero, or libuv's negative
// error code for the write that failed.
//
pub fn write(imports: [*]const u64, handle: u64, bytes: []const u8) i32 {
    const function = imported(WriteFileFunction, imports, windows_index.WriteFile);
    var remaining = bytes;
    var failed_attempts: u32 = 0;
    while (remaining.len > 0) {
        var written: u32 = 0;
        const succeeded = function(handle, remaining.ptr, @intCast(remaining.len), &written, null);
        if (succeeded == 0 or written == 0) {
            failed_attempts += 1;
            if (failed_attempts == write_attempts) {
                // A disk with no room left can also take nothing without failing.
                const code = if (succeeded == 0) last_error(imports) else 112;
                return uv_error_of_write(code);
            }
            sleep(imports, std.time.ns_per_ms);
            continue;
        }
        assert(written <= remaining.len);
        remaining = remaining[written..];
    }
    return 0;
}

//
// libuv's error code for the Windows error `code` of a failed WriteFile, as its
// uv_translate_sys_error maps it: EPERM, EBADF, ENOSPC, EOF, EPIPE or UNKNOWN.
//
fn uv_error_of_write(code: i32) i32 {
    assert(code != 0);
    return switch (code) {
        5 => -4048,
        6 => -4083,
        112 => -4055,
        109 => -4095,
        230, 232, 233 => -4047,
        else => -4094,
    };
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
// The machine's time zone, as ICU's uprv_detectWindowsTimeZone reads it before it looks the zone
// up in its own table: the name Windows gives the zone, or the ID of a zone with no daylight
// saving time when the user has turned that off. `offset_seconds` is the zone's standard offset
// east of UTC. The text is in the caller's buffer.
//
pub const MachineTimeZone = struct {
    name: union(enum) { windows: []const u8, id: []const u8, unknown },
    offset_seconds: i32,
};

pub fn machine_time_zone(imports: [*]const u64, buffer: []u8) MachineTimeZone {
    const function = imported(GetDynamicTimeZoneFunction, imports, windows_index.GetDynamicTimeZoneInformation);
    var information = std.mem.zeroes(DynamicTimeZoneInformation);
    if (function(&information) == time_zone_id_invalid) {
        return .{ .name = .unknown, .offset_seconds = 0 };
    }
    const offset_seconds = -information.bias * 60;
    const no_date = std.mem.zeroes(SystemTime);
    const named = information.key_name[0] != 0;
    const dated = !std.meta.eql(information.standard_date, no_date);
    if (information.daylight_disabled != 0 and
        std.meta.eql(information.standard_date, information.daylight_date) and named != dated)
    {
        if (information.bias == 0) {
            return .{ .name = .{ .id = "Etc/UTC" }, .offset_seconds = 0 };
        }
        // A zone of the Etc area has whole hours, with the sign Windows' bias has.
        if (@rem(information.bias, 60) == 0) {
            const hours = @divExact(information.bias, 60);
            const sign: u8 = if (hours < 0) '-' else '+';
            const id = std.fmt.bufPrint(buffer, "Etc/GMT{c}{d}", .{ sign, @abs(hours) }) catch unreachable;
            return .{ .name = .{ .id = id }, .offset_seconds = offset_seconds };
        }
    }
    var subkey: [256]u16 = undefined;
    const wide = if (named)
        until_zero(&information.key_name)
    else
        time_zone_subkey(imports, &information, &subkey) orelse return .{ .name = .unknown, .offset_seconds = offset_seconds };
    const name = wide_to_wtf8(wide, buffer) orelse return .{ .name = .unknown, .offset_seconds = offset_seconds };
    return .{ .name = .{ .windows = name }, .offset_seconds = offset_seconds };
}

fn until_zero(wide: []const u16) []const u16 {
    return wide[0 .. std.mem.indexOfScalar(u16, wide, 0) orelse wide.len];
}

//
// The registry key of a time zone whose key name a remote desktop client did not send: the key
// whose standard name, bias and dates are the ones it did send.
//
fn time_zone_subkey(imports: [*]const u64, information: *const DynamicTimeZoneInformation, subkey: *[256]u16) ?[]const u16 {
    const open = imported(RegOpenKeyFunction, imports, windows_index.RegOpenKeyExW);
    const close = imported(RegCloseKeyFunction, imports, windows_index.RegCloseKey);
    const query = imported(RegQueryValueFunction, imports, windows_index.RegQueryValueExW);
    const query_info = imported(RegQueryInfoKeyFunction, imports, windows_index.RegQueryInfoKeyW);
    const enumerate = imported(RegEnumKeyFunction, imports, windows_index.RegEnumKeyExW);
    const path = std.unicode.utf8ToUtf16LeStringLiteral("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Time Zones");
    var all: u64 = 0;
    if (open(hkey_local_machine, path, 0, key_read, &all) != 0) {
        return null;
    }
    defer _ = close(all);
    var count: u32 = 0;
    if (query_info(all, null, null, null, &count, null, null, null, null, null, null, null) != 0) {
        return null;
    }
    for (0..count) |position| {
        var length: u32 = subkey.len;
        if (enumerate(all, @intCast(position), subkey, &length, null, null, null, null) != 0) {
            return null;
        }
        var key: u64 = 0;
        if (open(all, @ptrCast(subkey), 0, key_read, &key) != 0) {
            return null;
        }
        defer _ = close(key);
        var standard_name = std.mem.zeroes([256]u16);
        var value_type: u32 = 0;
        var size: u32 = @sizeOf(@TypeOf(standard_name));
        if (query(key, std.unicode.utf8ToUtf16LeStringLiteral("Std"), null, &value_type, @ptrCast(&standard_name), &size) != 0 or
            value_type != registry_value_string)
        {
            return null;
        }
        if (!std.mem.eql(u16, until_zero(&standard_name), until_zero(&information.standard_name))) {
            continue;
        }
        var zone = std.mem.zeroes(RegistryTimeZone);
        size = @sizeOf(RegistryTimeZone);
        if (query(key, std.unicode.utf8ToUtf16LeStringLiteral("TZI"), null, &value_type, @ptrCast(&zone), &size) == 0 and
            zone.bias == information.bias and
            std.meta.eql(zone.standard_date, information.standard_date) and
            std.meta.eql(zone.daylight_date, information.daylight_date))
        {
            return until_zero(subkey);
        }
    }
    // As ICU's search leaves it: with no match, the name stays the empty one it was given.
    return &.{};
}

//
// The two-letter code of the nation the user chose in Windows' settings, or null when there is
// none.
//
pub fn user_region(imports: [*]const u64) ?[2]u8 {
    const user_geo_id = imported(GetUserGeoIdFunction, imports, windows_index.GetUserGeoID);
    const geo_info = imported(GetGeoInfoFunction, imports, windows_index.GetGeoInfoW);
    var wide = std.mem.zeroes([3]u16);
    if (geo_info(user_geo_id(geoclass_nation), geo_iso2, &wide, wide.len, 0) == 0) {
        return null;
    }
    return .{ @truncate(wide[0]), @truncate(wide[1]) };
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
// The signature of SetConsoleMode.
//
pub const SetConsoleModeFunction = *const fn (u64, u32) callconv(windows_call) i32;

//
// The signature of GetConsoleScreenBufferInfo, whose second argument points
// at a CONSOLE_SCREEN_BUFFER_INFO.
//
pub const GetConsoleScreenBufferInfoFunction = *const fn (
    u64,
    [*]u8,
) callconv(windows_call) i32;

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
// Changes the current directory to `path` with SetCurrentDirectoryW, and keeps it in the hidden
// environment variable of its drive, such as `=C:`, which SetCurrentDirectoryW leaves alone, as
// libuv's uv_chdir does. Returns null when Windows changed it, or the errno value for the Windows
// error that stopped it.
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
    if (function(path_text.text) == 0) {
        return errno_of_windows_error(last_error(imports));
    }
    var current: [4096]u8 = undefined;
    const directory = current_directory(imports, &current) orelse return null;
    if (directory.len >= 2 and directory[1] == ':' and std.ascii.isAlphabetic(directory[0])) {
        const name = [_]u8{ '=', std.ascii.toUpper(directory[0]), ':' };
        _ = set_environment(imports, &name, directory);
    }
    return null;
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
// Reads the console size of `handle` into `columns` and `rows` with
// GetConsoleScreenBufferInfo, whose dwSize holds the buffer's columns and
// rows first. Returns zero, or -25, the ENOTTY node gives, where the
// handle is no console.
//
pub fn terminal_size(imports: [*]const u64, handle: u64, columns: *u32, rows: *u32) i32 {
    if (handle == 0 or handle == std.math.maxInt(u64)) {
        return -25;
    }
    var info: [24]u8 = std.mem.zeroes([24]u8);
    const function = imported(
        GetConsoleScreenBufferInfoFunction,
        imports,
        windows_index.GetConsoleScreenBufferInfo,
    );
    if (function(handle, &info) == 0) {
        return -25;
    }
    columns.* = @intCast(std.mem.readInt(i16, info[0..2], .little));
    rows.* = @intCast(std.mem.readInt(i16, info[2..4], .little));
    assert(columns.* <= 32767);
    assert(rows.* <= 32767);
    return 0;
}

//
// Changes a console input mode to the mode node's tty handle gives for
// mode 2, called io, and mode 3, called raw: line input, echo and
// processed input are cleared, and mode 3 sets virtual terminal input.
//
pub fn apply_terminal_mode(mode_value: u32, mode: u32) u32 {
    assert(mode >= 1);
    assert(mode <= 3);
    var changed = mode_value & ~@as(u32, 0x0001 | 0x0002 | 0x0004);
    if (mode == 3) {
        changed |= 0x0200;
    }
    assert(changed & 0x0002 == 0);
    return changed;
}

//
// Puts console `handle` in mode `mode` with GetConsoleMode and
// SetConsoleMode: zero restores the mode in the first four bytes of
// `saved` where `saved_valid` holds, and does no work where it does not,
// and modes 2 and 3 save the current mode first where none is saved and
// write the changed mode. Returns zero, or -25, the ENOTTY node gives,
// where the handle is no console.
//
pub fn terminal_set_mode(
    imports: [*]const u64,
    handle: u64,
    mode: u32,
    saved: []u8,
    saved_valid: *bool,
) i32 {
    assert(saved.len >= 4);
    assert(mode <= 3);
    if (mode == 0 and !saved_valid.*) {
        return 0;
    }
    if (handle == 0 or handle == std.math.maxInt(u64)) {
        return -25;
    }
    const set = imported(SetConsoleModeFunction, imports, windows_index.SetConsoleMode);
    if (mode == 0) {
        const held = std.mem.readInt(u32, saved[0..4], .little);
        if (set(handle, held) == 0) {
            return -25;
        }
        return 0;
    }
    var current: u32 = 0;
    const get = imported(GetConsoleModeFunction, imports, windows_index.GetConsoleMode);
    if (get(handle, &current) == 0) {
        return -25;
    }
    if (!saved_valid.*) {
        std.mem.writeInt(u32, saved[0..4], current, .little);
        saved_valid.* = true;
    }
    if (set(handle, apply_terminal_mode(current, mode)) == 0) {
        return -25;
    }
    return 0;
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
    const name_wide: []u16 = @ptrCast(@alignCast(name_bytes));
    var target_wide: []const u16 = name_wide;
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
// prefix. The returned name borrows `name`; a UNC name is shortened from the front and its
// first two units are overwritten with the two backslashes.
//
pub fn __reparse_substitute_name(name: []u16) []const u16 {
    assert(name.len < (1 << 32));
    const unc_prefix = [_]u16{ '\\', '?', '?', '\\', 'U', 'N', 'C', '\\' };
    if (name.len > unc_prefix.len and std.mem.eql(u16, name[0..unc_prefix.len], &unc_prefix)) {
        // \??\UNC\server\share names \\server\share: the two units before the server
        // name become the two backslashes.
        const unc = name[unc_prefix.len - 2 ..];
        unc[0] = '\\';
        unc[1] = '\\';
        return unc;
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

//
// The socket family numbers of Windows, AF_INET and AF_INET6, and the datagram socket
// type, SOCK_DGRAM, for dns_exchange. AF_INET6 is 23 on Windows where Linux has 10 and
// macOS has 30.
//
pub const address_family_ipv4: i32 = 2;
pub const address_family_ipv6: i32 = 23;
pub const socket_datagram: i32 = 2;

//
// The socket value socket returns when it fails, INVALID_SOCKET, for dns_exchange.
//
pub const invalid_socket: u64 = std.math.maxInt(u64);

//
// The Winsock error codes dns_exchange compares a failed call against: WSAEINTR,
// WSAEWOULDBLOCK, WSAEMSGSIZE and WSAECONNRESET, which Windows reports on a receive
// after an unreachable port report where Linux and macOS report no error for an
// unconnected socket.
//
pub const error_wsa_interrupted: i32 = 10004;
pub const error_wsa_would_block: i32 = 10035;
pub const error_wsa_message_too_long: i32 = 10040;
pub const error_wsa_connection_reset: i32 = 10054;

//
// The WSADATA structure WSAStartup fills. dns_exchange reads none of it; the fields are
// here so the buffer it passes has the size and alignment Winsock writes.
//
pub const WsaData = extern struct {
    version: u16,
    high_version: u16,
    description: [257]u8,
    system_status: [129]u8,
    max_sockets: u16,
    max_datagram: u16,
    vendor_info: ?[*]u8,
};

comptime {
    assert(@sizeOf(WsaData) == 408);
}

//
// An fd_set for select, holding the one socket dns_exchange waits on. The array holds
// FD_SETSIZE sockets, 64, which is the size Winsock reads.
//
pub const FdSet = extern struct {
    count: u32,
    sockets: [64]u64,
};

comptime {
    assert(@sizeOf(FdSet) == 520);
}

//
// A struct timeval, as select reads it on Windows, where each field is a 32-bit long.
//
pub const Timeval = extern struct {
    seconds: i32,
    microseconds: i32,
};

comptime {
    assert(@sizeOf(Timeval) == 8);
}

//
// The signature of WSAStartup.
//
pub const WsaStartupFunction = *const fn (u16, *WsaData) callconv(windows_call) i32;

//
// The signature of socket.
//
pub const SocketFunction = *const fn (i32, i32, i32) callconv(windows_call) u64;

//
// The signature of sendto.
//
pub const SendtoFunction = *const fn (
    u64,
    [*]const u8,
    i32,
    i32,
    [*]const u8,
    i32,
) callconv(windows_call) i32;

//
// The signature of recvfrom.
//
pub const RecvfromFunction = *const fn (
    u64,
    [*]u8,
    i32,
    i32,
    [*]u8,
    *i32,
) callconv(windows_call) i32;

//
// The signature of closesocket.
//
pub const ClosesocketFunction = *const fn (u64) callconv(windows_call) i32;

//
// The signature of select, called with a read set and no write or exception set.
//
pub const SelectFunction = *const fn (
    i32,
    *FdSet,
    ?*FdSet,
    ?*FdSet,
    *const Timeval,
) callconv(windows_call) i32;

//
// The signature of WSAGetLastError.
//
pub const WsaGetLastErrorFunction = *const fn () callconv(windows_call) i32;

//
// Returns the Windows socket family number of a parsed DNS server address.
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
// Returns the negative error number dns_exchange reports for a Winsock error code, as
// platform.dns_exchange describes: the negative of the errno number the code maps to,
// in the numbers Linux gives those errors, or the negative of the code itself when it
// has no mapping here. The mapped codes are WSAEINTR, WSAEACCES, WSAEFAULT, WSAEINVAL,
// WSAEMFILE, WSAEWOULDBLOCK, WSAENOTSOCK, WSAEDESTADDRREQ, WSAEMSGSIZE,
// WSAEPROTONOSUPPORT, WSAESOCKTNOSUPPORT, WSAEAFNOSUPPORT, WSAEADDRNOTAVAIL,
// WSAENETDOWN, WSAENETUNREACH, WSAECONNRESET, WSAENOBUFS, WSAEISCONN, WSAENOTCONN,
// WSAESHUTDOWN, WSAETIMEDOUT, WSAECONNREFUSED, WSAEHOSTDOWN and WSAEHOSTUNREACH.
//
pub fn __dns_error_number(wsa_code: i32) i64 {
    assert(wsa_code != 0);
    const errno_value: i64 = switch (wsa_code) {
        10004 => 4,
        10013 => 13,
        10014 => 14,
        10022 => 22,
        10024 => 24,
        10035 => 11,
        10038 => 88,
        10039 => 89,
        10040 => 90,
        10043 => 93,
        10044 => 94,
        10047 => 97,
        10049 => 99,
        10050 => 100,
        10051 => 101,
        10054 => 104,
        10055 => 105,
        10056 => 106,
        10057 => 107,
        10058 => 108,
        10060 => 110,
        10061 => 111,
        10064 => 112,
        10065 => 113,
        else => wsa_code,
    };
    assert(errno_value != 0);
    return -errno_value;
}

//
// Sends one UDP datagram to a DNS server and waits for one response datagram from it,
// as platform.dns_exchange describes, with the ws2_32.dll functions of the imports
// table. WSAStartup is called once for the exchange, asking for Winsock 2.2, and is
// never paired with a cleanup call, because the imports table has none and the process
// keeps Winsock for its life; each call raises the count Winsock keeps, which no code
// here lowers. A response from another address or port, an interrupted wait and a
// connection reset report from an unreachable port all leave the wait running until
// the deadline, which the monotonic clock measures.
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
    assert(query.len <= std.math.maxInt(i32));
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
        monotonic_nanoseconds(imports),
        timeout_milliseconds,
    );
    const startup_function = imported(
        WsaStartupFunction,
        imports,
        windows_index.WSAStartup,
    );
    var startup_data: WsaData = std.mem.zeroes(WsaData);
    const started = startup_function(0x0202, &startup_data);
    if (started != 0) {
        return __dns_error_number(started);
    }
    assert(started == 0);
    const socket_function = imported(SocketFunction, imports, windows_index.socket);
    const socket_value = socket_function(family_value, socket_datagram, 0);
    const error_function = imported(
        WsaGetLastErrorFunction,
        imports,
        windows_index.WSAGetLastError,
    );
    if (socket_value == invalid_socket) {
        return __dns_error_number(error_function());
    }
    assert(socket_value != invalid_socket);
    const close_function = imported(
        ClosesocketFunction,
        imports,
        windows_index.closesocket,
    );
    defer _ = close_function(socket_value);
    const send_function = imported(SendtoFunction, imports, windows_index.sendto);
    var send_attempts: u32 = 0;
    while (send_attempts < 1000000) {
        send_attempts += 1;
        const sent = send_function(
            socket_value,
            query.ptr,
            @intCast(query.len),
            0,
            &address,
            @intCast(address_length),
        );
        if (sent >= 0) {
            if (sent != @as(i32, @intCast(query.len))) {
                return __dns_error_number(error_wsa_message_too_long);
            }
            break;
        }
        if (error_function() != error_wsa_interrupted) {
            return __dns_error_number(error_function());
        }
        if (send_attempts == 1000000) {
            return __dns_error_number(error_wsa_interrupted);
        }
    }
    var response_length = response.len;
    if (response_length > 65535) {
        response_length = 65535;
    }
    const select_function = imported(SelectFunction, imports, windows_index.select);
    const receive_function = imported(RecvfromFunction, imports, windows_index.recvfrom);
    var waited = false;
    var attempts: u32 = 0;
    while (attempts < 1000000) {
        attempts += 1;
        const remaining = platform.dns_remaining_nanoseconds(
            deadline,
            monotonic_nanoseconds(imports),
        );
        if (waited and remaining == 0) {
            return -1;
        }
        waited = true;
        const wait_microseconds = std.math.divCeil(
            u64,
            remaining,
            std.time.ns_per_us,
        ) catch unreachable;
        const wait: Timeval = .{
            .seconds = @intCast(wait_microseconds / std.time.us_per_s),
            .microseconds = @intCast(wait_microseconds % std.time.us_per_s),
        };
        var read_set: FdSet = .{
            .count = 1,
            .sockets = std.mem.zeroes([64]u64),
        };
        read_set.sockets[0] = socket_value;
        const ready = select_function(0, &read_set, null, null, &wait);
        if (ready < 0) {
            if (error_function() == error_wsa_interrupted) {
                continue;
            }
            return __dns_error_number(error_function());
        }
        if (ready == 0) {
            return -1;
        }
        assert(ready == 1);
        var source: [28]u8 = undefined;
        var source_length: i32 = source.len;
        const received = receive_function(
            socket_value,
            response.ptr,
            @intCast(response_length),
            0,
            &source,
            &source_length,
        );
        if (received < 0) {
            const wsa_code = error_function();
            if (wsa_code == error_wsa_interrupted or wsa_code == error_wsa_would_block) {
                continue;
            }
            if (wsa_code == error_wsa_connection_reset) {
                continue;
            }
            return __dns_error_number(wsa_code);
        }
        assert(received <= @as(i32, @intCast(response_length)));
        var source_count: u32 = 0;
        if (source_length > 0) {
            source_count = @intCast(source_length);
        }
        if (source_count > source.len) {
            source_count = source.len;
        }
        const matches = platform.dns_source_matches(
            server,
            port,
            @intCast(family_value),
            false,
            source[0..source_count],
        );
        if (matches) {
            return received;
        }
    }
    assert(attempts == 1000000);
    return -1;
}

//
// The error code and flag values the child process functions below use:
// ERROR_NO_DATA, which a nowait pipe read with no data ready reports; the handle
// inheritance flag SetHandleInformation sets and clears; the CreateProcessW creation
// flags CREATE_NEW_PROCESS_GROUP, DETACHED_PROCESS, CREATE_UNICODE_ENVIRONMENT and
// CREATE_NO_WINDOW; the STARTUPINFOW flags STARTF_USESHOWWINDOW and
// STARTF_USESTDHANDLES with SW_HIDE; the pipe modes PIPE_WAIT and PIPE_NOWAIT
// SetNamedPipeHandleState takes; DUPLICATE_SAME_ACCESS for DuplicateHandle; the
// SYNCHRONIZE access WaitForSingleObject needs; and the WaitForSingleObject results
// WAIT_OBJECT_0, WAIT_TIMEOUT and WAIT_FAILED.
//
pub const error_no_data: i32 = 232;
pub const handle_flag_inherit: u32 = 0x0000_0001;
pub const create_new_process_group: u32 = 0x0000_0200;
pub const detached_process: u32 = 0x0000_0008;
pub const create_unicode_environment: u32 = 0x0000_0400;
pub const create_no_window: u32 = 0x0800_0000;
pub const startf_use_show_window: u32 = 0x0000_0001;
pub const startf_use_std_handles: u32 = 0x0000_0100;
pub const show_window_hide: u16 = 0;
pub const pipe_wait: u32 = 0;
pub const pipe_nowait: u32 = 1;
pub const duplicate_same_access: u32 = 0x0000_0002;
pub const process_synchronize: u32 = 0x0010_0000;
pub const wait_object_zero: u32 = 0;
pub const wait_timeout: u32 = 258;
pub const wait_failed: u32 = 0xffff_ffff;

//
// The C runtime descriptor flag bits written into the STARTUPINFOW reserved area, so a
// child built with the Microsoft C runtime finds its descriptors past the standard
// three: _FOPEN for a descriptor that is open, _FPIPE for a pipe and _FDEV for a
// character device such as the null device or a console.
//
pub const crt_descriptor_open: u8 = 0x01;
pub const crt_descriptor_pipe: u8 = 0x08;
pub const crt_descriptor_device: u8 = 0x40;

//
// A SECURITY_ATTRIBUTES, which CreatePipe, CreateFileW and CreateProcessW take to say
// whether the handle they make can be inherited by a child process.
//
pub const SecurityAttributes = extern struct {
    //
    // The size of this record, in bytes.
    //
    length: u32,

    //
    // The security descriptor, or null for the default one.
    //
    descriptor: ?*anyopaque,

    //
    // Whether the handle can be inherited.
    //
    inherit_handle: i32,
};

comptime {
    assert(@sizeOf(SecurityAttributes) == 24);
    assert(@offsetOf(SecurityAttributes, "inherit_handle") == 16);
}

//
// A STARTUPINFOW, which CreateProcessW takes: the standard handles for the child, how
// its window is shown and the reserved area the C runtime reads its descriptor table
// from. The desktop and title are null, so the child shares this process's desktop and
// takes its title from the command line.
//
pub const StartupInfo = extern struct {
    //
    // The size of this record, in bytes.
    //
    size: u32,

    //
    // Reserved, and null.
    //
    reserved: ?[*:0]u16,

    //
    // The desktop name, or null for this process's desktop.
    //
    desktop: ?[*:0]u16,

    //
    // The window title, or null.
    //
    title: ?[*:0]u16,

    //
    // The window position and size and the console size and fill, which this interface
    // does not set.
    //
    x: u32,
    y: u32,
    x_size: u32,
    y_size: u32,
    x_count_chars: u32,
    y_count_chars: u32,
    fill_attribute: u32,

    //
    // The STARTF_ flags: which of the other fields CreateProcessW reads.
    //
    flags: u32,

    //
    // How the child's window is shown, when the flags request it.
    //
    show_window: u16,

    //
    // How many bytes reserved_two holds.
    //
    reserved_two_length: u16,

    //
    // The C runtime descriptor table: a count, a flag byte for each descriptor and a
    // handle for each descriptor, in that order with no padding between the flag bytes
    // and the handles.
    //
    reserved_two: ?[*]u8,

    //
    // The child's standard input handle.
    //
    standard_input: u64,

    //
    // The child's standard output handle.
    //
    standard_output: u64,

    //
    // The child's standard error handle.
    //
    standard_error: u64,
};

comptime {
    assert(@sizeOf(StartupInfo) == 104);
    assert(@offsetOf(StartupInfo, "flags") == 60);
    assert(@offsetOf(StartupInfo, "reserved_two") == 72);
    assert(@offsetOf(StartupInfo, "standard_input") == 80);
}

//
// A PROCESS_INFORMATION, which CreateProcessW fills with the child's process and
// thread handles and ids.
//
pub const ProcessInformation = extern struct {
    //
    // The child's process handle.
    //
    process: u64,

    //
    // The child's first thread handle.
    //
    thread: u64,

    //
    // The child's process id.
    //
    process_id: u32,

    //
    // The child's first thread id.
    //
    thread_id: u32,
};

comptime {
    assert(@sizeOf(ProcessInformation) == 24);
    assert(@offsetOf(ProcessInformation, "process_id") == 16);
}

//
// The signature of CreateProcessW.
//
pub const CreateProcessFunction = *const fn (
    ?[*:0]const u16,
    ?[*]u16,
    ?*SecurityAttributes,
    ?*SecurityAttributes,
    i32,
    u32,
    ?*anyopaque,
    ?[*:0]const u16,
    *StartupInfo,
    *ProcessInformation,
) callconv(windows_call) i32;

//
// The signature of CreateNamedPipeW.
//
pub const CreateNamedPipeFunction = *const fn (
    [*:0]const u16,
    u32,
    u32,
    u32,
    u32,
    u32,
    u32,
    ?*anyopaque,
) callconv(windows_call) u64;

//
// The signature of GetStartupInfoW.
//
pub const GetStartupInfoFunction = *const fn (*StartupInfo) callconv(windows_call) void;

//
// The flags CreateNamedPipeW takes for the IPC pipe: PIPE_ACCESS_DUPLEX with
// FILE_FLAG_FIRST_PIPE_INSTANCE, so no other process can have made a pipe of the name first,
// and a byte pipe that rejects remote clients.
//
pub const pipe_access_duplex: u32 = 0x0000_0003;
pub const file_flag_first_pipe_instance: u32 = 0x0008_0000;
pub const pipe_reject_remote_clients: u32 = 0x0000_0008;

//
// The count of two-way pipes this process has made, which makes each pipe's name unique
// with the process id.
//
pub var duplex_pipe_count: u32 = 0;

//
// Makes a two-way pipe for a stdio index past the standard streams, as libuv makes one for
// node's 'ipc' and extra 'pipe' entries, since an anonymous pipe runs one way: a named pipe
// \\.\pipe\jsn-<pid>-<count> opened for both directions, whose server end the parent keeps,
// not inheritable, and whose client end, opened for reading and writing and inheritable,
// the child gets. Returns zero with both handles set, or the error code that stopped it with
// no handle held.
//
pub fn __child_duplex_pipe(
    imports: [*]const u64,
    security: *SecurityAttributes,
    parent_end: *u64,
    child_end: *u64,
) i32 {
    var name_text: [64]u8 = undefined;
    const name = std.fmt.bufPrint(&name_text, "\\\\.\\pipe\\jsn-{d}-{d}", .{
        process_id(imports),
        duplex_pipe_count,
    }) catch unreachable;
    duplex_pipe_count +%= 1;
    var wide: [64]u16 = undefined;
    const length = wtf8_to_wide(name, wide[0 .. wide.len - 1]) orelse return error_invalid_parameter;
    wide[length] = 0;
    const wide_name: [*:0]const u16 = @ptrCast(&wide);
    const create_pipe = imported(CreateNamedPipeFunction, imports, windows_index.CreateNamedPipeW);
    const server = create_pipe(
        wide_name,
        pipe_access_duplex | file_flag_first_pipe_instance,
        pipe_reject_remote_clients,
        1,
        65536,
        65536,
        0,
        null,
    );
    if (server == invalid_handle or server == 0) {
        return __file_last_error(imports);
    }
    const create_file = imported(CreateFileFunction, imports, windows_index.CreateFileW);
    const client = create_file(
        wide_name,
        access_generic_read | access_generic_write,
        0,
        security,
        open_existing,
        0,
        0,
    );
    if (client == invalid_handle or client == 0) {
        const code = __file_last_error(imports);
        const close = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
        _ = close(server);
        return code;
    }
    parent_end.* = server;
    child_end.* = client;
    return 0;
}

//
// Returns the handle this process inherited as C runtime descriptor `index`, from the
// descriptor table its parent put in the startup information, as the Microsoft C runtime
// reads it, or null when the table holds no open handle at the index.
//
pub fn inherited_handle(imports: [*]const u64, index: u32) ?u64 {
    var info = std.mem.zeroes(StartupInfo);
    info.size = @sizeOf(StartupInfo);
    const get_info = imported(GetStartupInfoFunction, imports, windows_index.GetStartupInfoW);
    get_info(&info);
    const table = info.reserved_two orelse return null;
    if (info.reserved_two_length < 4) {
        return null;
    }
    const count = std.mem.readInt(i32, table[0..4], .little);
    if (count <= 0 or index >= count) {
        return null;
    }
    const total: u64 = 4 + @as(u64, @intCast(count)) * 9;
    if (total > info.reserved_two_length) {
        return null;
    }
    if (table[4 + index] & crt_descriptor_open == 0) {
        return null;
    }
    const handle_offset = 4 + @as(u64, @intCast(count)) + @as(u64, index) * 8;
    const handle = std.mem.readInt(u64, table[handle_offset..][0..8], .little);
    if (handle == 0 or handle == invalid_handle) {
        return null;
    }
    return handle;
}

//
// The signature of CreatePipe.
//
pub const CreatePipeFunction = *const fn (
    *u64,
    *u64,
    ?*SecurityAttributes,
    u32,
) callconv(windows_call) i32;

//
// The signature of SetHandleInformation.
//
pub const SetHandleInformationFunction = *const fn (
    u64,
    u32,
    u32,
) callconv(windows_call) i32;

//
// The signature of WaitForSingleObject.
//
pub const WaitForSingleObjectFunction = *const fn (
    u64,
    u32,
) callconv(windows_call) u32;

//
// The signature of DuplicateHandle.
//
pub const DuplicateHandleFunction = *const fn (
    u64,
    u64,
    u64,
    *u64,
    u32,
    i32,
    u32,
) callconv(windows_call) i32;

//
// The signature of SetNamedPipeHandleState.
//
pub const SetNamedPipeHandleStateFunction = *const fn (
    u64,
    ?*u32,
    ?*u32,
    ?*u32,
) callconv(windows_call) i32;

//
// One child process handle child_spawn kept for child_wait, named by the child's
// process id. A process id of zero marks a free entry.
//
pub const ChildHandleSlot = struct {
    //
    // The child's process id, or zero when the entry is free.
    //
    pid: i64,

    //
    // The child's process handle, which child_wait closes when the child has ended.
    //
    handle: u64,
};

//
// How many child process handles are kept at once. The table is a global because the
// child interface passes only the process id between child_spawn and child_wait, with
// nowhere to keep the handle; keeping it is what lets child_wait report the exit code
// of a child that ended before the wait, where opening the process by id again could
// fail because the process object went away with the last handle. A spawn past the
// table size closes its handle at once and child_wait opens that child by id, which
// works while the child is still running. Sixty-four is past the children a program
// holds unwaited at once in practice.
//
pub const child_handle_slot_count: u32 = 64;

//
// The child process handle table, one entry per child spawned and not yet waited for.
//
pub var child_handle_slots: [child_handle_slot_count]ChildHandleSlot =
    [_]ChildHandleSlot{.{
        .pid = 0,
        .handle = 0,
    }} ** child_handle_slot_count;

//
// Keeps the process `handle` of child `pid` for child_wait and returns whether it was
// kept. When every entry is in use the caller closes the handle itself.
//
pub fn __child_handle_remember(pid: i64, handle: u64) bool {
    assert(pid > 0);
    assert(handle != 0);
    for (&child_handle_slots) |*slot| {
        if (slot.pid == 0) {
            slot.pid = pid;
            slot.handle = handle;
            assert(slot.handle == handle);
            return true;
        }
    }
    return false;
}

//
// Returns the process handle kept for child `pid`, or null when none was kept. The
// entry stays in the table, for a nonblocking wait that finds the child still running
// to wait on again.
//
pub fn __child_handle_peek(pid: i64) ?u64 {
    assert(pid > 0);
    for (&child_handle_slots) |*slot| {
        if (slot.pid == pid) {
            assert(slot.handle != 0);
            return slot.handle;
        }
    }
    return null;
}

//
// Takes the process handle kept for child `pid` out of the table and returns it, or
// returns null when none was kept. The caller closes the handle it gets, because the
// child has ended and no later wait can report it again.
//
pub fn __child_handle_take(pid: i64) ?u64 {
    assert(pid > 0);
    for (&child_handle_slots) |*slot| {
        if (slot.pid == pid) {
            const handle = slot.handle;
            slot.pid = 0;
            slot.handle = 0;
            assert(handle != 0);
            return handle;
        }
    }
    return null;
}

//
// Returns whether `first` and `second` are the same text with ASCII letters compared
// without regard to case, which is how Windows compares environment names, file
// extensions and the PATH name.
//
pub fn __child_equal_ignore_case(first: []const u8, second: []const u8) bool {
    assert(first.len < (1 << 32));
    assert(second.len < (1 << 32));
    if (first.len != second.len) {
        return false;
    }
    for (first, second) |first_character, second_character| {
        var first_folded = first_character;
        var second_folded = second_character;
        if (first_folded >= 'A' and first_folded <= 'Z') {
            first_folded += 'a' - 'A';
        }
        if (second_folded >= 'A' and second_folded <= 'Z') {
            second_folded += 'a' - 'A';
        }
        if (first_folded != second_folded) {
            return false;
        }
    }
    return true;
}

//
// Returns the value of the first entry of `entries` whose name is `name`, compared
// without regard to case as Windows compares environment names, or null when no entry
// sets it. An entry is "NAME=value"; an entry with no equals sign sets no name here.
//
pub fn __child_environment_value(entries: []const []const u8, name: []const u8) ?[]const u8 {
    assert(name.len > 0);
    assert(entries.len <= 8192);
    for (entries) |entry| {
        const equals = std.mem.indexOfScalar(u8, entry, '=') orelse continue;
        if (__child_equal_ignore_case(entry[0..equals], name)) {
            return entry[equals + 1 ..];
        }
    }
    return null;
}

//
// Returns whether `file` has an extension: a dot in its last path element that is not
// the element's first character. The file lookup tries the extensions of
// __child_extension_at only for a name with no extension of its own.
//
pub fn __child_has_extension(file: []const u8) bool {
    assert(file.len > 0);
    var element_start: u32 = 0;
    for (file, 0..) |character, index| {
        if (character == '/' or character == '\\') {
            element_start = @intCast(index + 1);
        }
    }
    var index = element_start + 1;
    while (index < file.len) {
        if (file[index] == '.') {
            return true;
        }
        index += 1;
    }
    assert(element_start <= file.len);
    return false;
}

//
// Returns whether `file` names a batch file, ending in .bat or .cmd without regard to
// case. A batch file is not a program CreateProcessW can start, so child_spawn runs it
// through the command interpreter, as node and libuv do.
//
pub fn __child_is_batch_file(file: []const u8) bool {
    assert(file.len > 0);
    if (file.len < 4) {
        return false;
    }
    const ending = file[file.len - 4 ..];
    if (__child_equal_ignore_case(ending, ".bat")) {
        return true;
    }
    return __child_equal_ignore_case(ending, ".cmd");
}

//
// Returns extension `index` of the file lookup, in the order of the default PATHEXT
// list, or null past the last one. The lookup tries each extension on a file name with
// no extension of its own, so spawn of "npm" finds "npm.cmd" as node finds it.
//
pub fn __child_extension_at(index: u32) ?[]const u8 {
    assert(index < 16);
    const extensions = [_][]const u8{ ".com", ".exe", ".bat", ".cmd" };
    if (index >= extensions.len) {
        return null;
    }
    const extension = extensions[index];
    assert(extension[0] == '.');
    return extension;
}

//
// Writes `argument` into `buffer` in the form a Windows command line takes it in, and
// returns the written text, or null when it does not fit. An argument with no space,
// tab, newline, carriage return or quote and at least one character is written as it
// is. Any other argument is wrapped in quotes, a quote inside it is escaped with a
// backslash and a run of backslashes before a quote or the closing quote is doubled,
// which is the quoting the Microsoft C runtime command line reader undoes and the
// quoting libuv writes for node. The buffer needs at most twice the argument length
// plus three bytes.
//
pub fn __child_quote_argument(argument: []const u8, buffer: []u8) ?[]u8 {
    assert(argument.len < (1 << 32));
    assert(buffer.len < (1 << 32));
    var needs_quotes = argument.len == 0;
    for (argument) |character| {
        if (character == ' ' or character == '\t' or character == '"' or
            character == '\n' or character == '\r')
        {
            needs_quotes = true;
        }
    }
    if (!needs_quotes) {
        if (argument.len > buffer.len) {
            return null;
        }
        @memcpy(buffer[0..argument.len], argument);
        assert(buffer.len >= argument.len);
        return buffer[0..argument.len];
    }
    var written: u32 = 0;
    if (!__child_append_byte(buffer, &written, '"')) {
        return null;
    }
    var backslashes: u32 = 0;
    for (argument) |character| {
        if (character == '\\') {
            backslashes += 1;
            continue;
        }
        if (character == '"') {
            var count: u32 = 0;
            while (count < backslashes * 2 + 1) {
                if (!__child_append_byte(buffer, &written, '\\')) {
                    return null;
                }
                count += 1;
            }
            if (!__child_append_byte(buffer, &written, '"')) {
                return null;
            }
            backslashes = 0;
            continue;
        }
        var count: u32 = 0;
        while (count < backslashes) {
            if (!__child_append_byte(buffer, &written, '\\')) {
                return null;
            }
            count += 1;
        }
        backslashes = 0;
        if (!__child_append_byte(buffer, &written, character)) {
            return null;
        }
    }
    var count: u32 = 0;
    while (count < backslashes * 2) {
        if (!__child_append_byte(buffer, &written, '\\')) {
            return null;
        }
        count += 1;
    }
    if (!__child_append_byte(buffer, &written, '"')) {
        return null;
    }
    assert(written >= 2);
    assert(buffer[0] == '"');
    return buffer[0..written];
}

//
// Appends `byte` to `buffer` at `written` and moves `written` past it, returning
// whether there was room. The quoting and command line building below write through
// it, so a buffer that is too short is reported and never overrun.
//
pub fn __child_append_byte(buffer: []u8, written: *u32, byte: u8) bool {
    assert(written.* <= buffer.len);
    if (written.* >= buffer.len) {
        return false;
    }
    buffer[written.*] = byte;
    written.* += 1;
    assert(written.* <= buffer.len);
    return true;
}

//
// Appends `text` to `buffer` at `written` and moves `written` past it, returning
// whether there was room for the whole text.
//
pub fn __child_append_text(buffer: []u8, written: *u32, text: []const u8) bool {
    assert(written.* <= buffer.len);
    assert(text.len < (1 << 32));
    if (written.* + text.len > buffer.len) {
        return false;
    }
    @memcpy(buffer[written.*..][0..text.len], text);
    written.* += @intCast(text.len);
    assert(written.* <= buffer.len);
    return true;
}

//
// Appends `argument` to `buffer` at `written` in command line form, through
// __child_quote_argument, and moves `written` past it, returning whether there was
// room.
//
pub fn __child_append_quoted(buffer: []u8, written: *u32, argument: []const u8) bool {
    assert(written.* <= buffer.len);
    assert(argument.len < (1 << 32));
    const quoted = __child_quote_argument(argument, buffer[written.*..]) orelse return false;
    written.* += @intCast(quoted.len);
    assert(written.* <= buffer.len);
    return true;
}


//
// Returns whether `candidate` names a file that is there and is not a directory, by
// reading its attributes. A candidate too long to convert, or with a zero byte in it,
// is not a file the lookup can start.
//
pub fn __child_candidate_exists(imports: [*]const u64, candidate: []const u8) bool {
    assert(candidate.len > 0);
    assert(candidate.len < platform.file_path_buffer_length);
    var wide: [4096]u16 = undefined;
    var path_error: i32 = 0;
    const converted = __file_path_wide(imports, candidate, &wide, &path_error) orelse {
        return false;
    };
    defer __wide_text_release(imports, converted);
    const function = imported(GetFileAttributesFunction, imports, windows_index.GetFileAttributesW);
    const attributes = function(converted.text);
    if (attributes == 0xffff_ffff) {
        return false;
    }
    assert(attributes != 0xffff_ffff);
    return attributes & attribute_directory == 0;
}

//
// Writes one candidate of the file lookup into `buffer`: the directory `directory`,
// which may be empty for the working directory, joined to `file` and `extension`, and
// returns it, or null when it does not fit. A directory already ending in a slash or
// backslash is joined without another one, and a quoted PATH element has its quotes
// taken off, as Windows takes them off when it reads PATH.
//
pub fn __child_candidate_text(
    directory: []const u8,
    file: []const u8,
    extension: []const u8,
    buffer: []u8,
) ?[]u8 {
    assert(file.len > 0);
    assert(buffer.len > 0);
    var element = directory;
    if (element.len >= 2 and element[0] == '"' and element[element.len - 1] == '"') {
        element = element[1 .. element.len - 1];
    }
    var written: u32 = 0;
    if (element.len == 0) {
        if (!__child_append_text(buffer, &written, ".\\")) {
            return null;
        }
    } else {
        if (!__child_append_text(buffer, &written, element)) {
            return null;
        }
        const last = element[element.len - 1];
        if (last != '\\' and last != '/') {
            if (!__child_append_byte(buffer, &written, '\\')) {
                return null;
            }
        }
    }
    if (!__child_append_text(buffer, &written, file)) {
        return null;
    }
    if (!__child_append_text(buffer, &written, extension)) {
        return null;
    }
    assert(written > file.len);
    return buffer[0..written];
}

//
// Resolves `file` to the program path child_spawn starts, writing it into `buffer` and
// the path to `out_candidate` with whether it is a batch file in `out_is_batch`.
// Returns zero, or ERROR_FILE_NOT_FOUND when no candidate is there. A file name holding
// a slash, a backslash or a colon is used as written, and CreateProcessW reports a
// missing one itself. Any other name is looked up in the working directory first and
// then in each element of the PATH value `path_value`, trying the extensions of
// __child_extension_at on a name with no extension of its own, as CreateProcessW and
// libuv look a name up. A null PATH value looks in the working directory only.
//
pub fn __child_resolve_file(
    imports: [*]const u64,
    file: []const u8,
    path_value: ?[]const u8,
    buffer: []u8,
    out_candidate: *[]u8,
    out_is_batch: *bool,
) i32 {
    assert(file.len > 0);
    assert(buffer.len >= platform.file_path_buffer_length);
    out_is_batch.* = __child_is_batch_file(file);
    if (std.mem.indexOfAny(u8, file, "/\\:") != null) {
        if (file.len > buffer.len) {
            return error_filename_too_long;
        }
        @memcpy(buffer[0..file.len], file);
        out_candidate.* = buffer[0..file.len];
        assert(out_candidate.len == file.len);
        return 0;
    }
    const path = path_value orelse "";
    var element_start: u32 = 0;
    var first_element = true;
    while (true) {
        var element: []const u8 = "";
        if (first_element) {
            first_element = false;
        } else {
            if (element_start > path.len) {
                break;
            }
            var element_end: u32 = element_start;
            while (element_end < path.len and path[element_end] != ';') {
                element_end += 1;
            }
            element = path[element_start..element_end];
            element_start = element_end + 1;
            if (element.len == 0) {
                if (element_end >= path.len) {
                    break;
                }
                continue;
            }
        }
        var extension_index: u32 = 0;
        while (true) {
            var extension: []const u8 = "";
            if (!__child_has_extension(file)) {
                extension = __child_extension_at(extension_index) orelse break;
            }
            const candidate = __child_candidate_text(element, file, extension, buffer);
            if (candidate) |text| {
                if (text.len < platform.file_path_buffer_length) {
                    if (__child_candidate_exists(imports, text)) {
                        out_candidate.* = text;
                        out_is_batch.* = __child_is_batch_file(text);
                        assert(out_candidate.len > 0);
                        return 0;
                    }
                }
            }
            if (__child_has_extension(file)) {
                break;
            }
            extension_index += 1;
            assert(extension_index <= 4);
        }
        if (path.len == 0) {
            break;
        }
    }
    return error_file_not_found;
}

//
// The entries an environment block is sorted from: the entries the caller gave and the
// SystemRoot entry child_spawn adds when the caller gave none, because programs that
// load Winsock fail without it and libuv adds it for node the same way.
//
pub const ChildEnvironmentSort = struct {
    //
    // The entries the caller gave.
    //
    entries: []const []const u8,

    //
    // The added SystemRoot entry, or null when the caller gave one or this process has
    // none to add.
    //
    extra: ?[]const u8,
};

//
// Returns entry `index` of the environment being sorted, which is the added entry at
// the index past the caller's entries.
//
pub fn __child_environment_entry(sort: ChildEnvironmentSort, index: u32) []const u8 {
    assert(index <= sort.entries.len);
    if (index < sort.entries.len) {
        return sort.entries[index];
    }
    assert(sort.extra != null);
    return sort.extra.?;
}

//
// Returns whether environment entry `first` sorts before entry `second`, comparing the
// names without regard to case, which is the order an environment block is sorted in
// for CreateProcessW. The whole entry breaks a tie of names, so two entries of one
// name keep a fixed order.
//
pub fn __child_environment_less_than(
    sort: ChildEnvironmentSort,
    first: u32,
    second: u32,
) bool {
    assert(first <= sort.entries.len);
    assert(second <= sort.entries.len);
    const first_entry = __child_environment_entry(sort, first);
    const second_entry = __child_environment_entry(sort, second);
    const first_name = __child_environment_name(first_entry);
    const second_name = __child_environment_name(second_entry);
    const shared = @min(first_name.len, second_name.len);
    var index: u32 = 0;
    while (index < shared) {
        var first_character = first_name[index];
        var second_character = second_name[index];
        if (first_character >= 'A' and first_character <= 'Z') {
            first_character += 'a' - 'A';
        }
        if (second_character >= 'A' and second_character <= 'Z') {
            second_character += 'a' - 'A';
        }
        if (first_character != second_character) {
            return first_character < second_character;
        }
        index += 1;
    }
    if (first_name.len != second_name.len) {
        return first_name.len < second_name.len;
    }
    return first < second;
}

//
// Returns the name of an environment entry, the part before its first equals sign, or
// the whole entry when it has none. An entry starting with an equals sign, which holds
// a drive's working directory, has the name up to its second equals sign.
//
pub fn __child_environment_name(entry: []const u8) []const u8 {
    assert(entry.len < (1 << 32));
    var start: u32 = 0;
    if (entry.len > 0 and entry[0] == '=') {
        start = 1;
    }
    var index = start;
    while (index < entry.len) {
        if (entry[index] == '=') {
            return entry[0..index];
        }
        index += 1;
    }
    assert(index == entry.len);
    return entry;
}

//
// Builds the UTF-16 environment block CreateProcessW takes from `entries`, sorted by
// name, with a SystemRoot entry added from this process when `entries` sets none, and
// writes the block and the mapped memory holding it to the out parameters. Returns
// zero, or the error code that stopped it with no memory held. The caller gives the
// memory back with unmap after CreateProcessW, which copies the block into the child.
//
pub fn __child_environment_block(
    imports: [*]const u64,
    entries: []const []const u8,
    out_block: *[*]u16,
    out_memory: *?[*]u8,
) i32 {
    assert(entries.len <= 8192);
    assert(out_memory.* == null);
    var extra_buffer: [2048]u8 = undefined;
    var extra: ?[]const u8 = null;
    if (__child_environment_value(entries, "SystemRoot") == null) {
        var value_buffer: [1024]u8 = undefined;
        if (environment_variable(imports, "SystemRoot", &value_buffer)) |value| {
            var written: u32 = 0;
            if (__child_append_text(&extra_buffer, &written, "SystemRoot=")) {
                if (__child_append_text(&extra_buffer, &written, value)) {
                    extra = extra_buffer[0..written];
                }
            }
        }
    }
    var count: u32 = @intCast(entries.len);
    if (extra != null) {
        count += 1;
    }
    var units: u64 = 1;
    for (entries) |entry| {
        units += entry.len + 1;
    }
    if (extra) |entry| {
        units += entry.len + 1;
    }
    const index_bytes = @as(u64, count) * 4;
    const length = std.mem.alignForward(u64, index_bytes + units * 2 + 8, 64 * 1024);
    const memory = map_scratch(imports, length) orelse return error_not_enough_memory;
    const indexes: [*]u32 = @ptrCast(@alignCast(memory));
    var index: u32 = 0;
    while (index < count) {
        indexes[index] = index;
        index += 1;
    }
    const sort: ChildEnvironmentSort = .{
        .entries = entries,
        .extra = extra,
    };
    std.sort.block(u32, indexes[0..count], sort, __child_environment_less_than);
    const block_offset = std.mem.alignForward(u64, index_bytes, 2);
    const block: [*]u16 = @ptrCast(@alignCast(memory + block_offset));
    var written: u64 = 0;
    index = 0;
    while (index < count) {
        const entry = __child_environment_entry(sort, indexes[index]);
        const converted = wtf8_to_wide(entry, block[written..][0..units - written - 1]);
        if (converted == null) {
            unmap(imports, memory);
            return error_invalid_parameter;
        }
        written += converted.?;
        block[written] = 0;
        written += 1;
        index += 1;
    }
    block[written] = 0;
    written += 1;
    assert(written <= units);
    out_block.* = block;
    out_memory.* = memory;
    return 0;
}

//
// Builds the UTF-16 command line CreateProcessW takes and writes it and the mapped
// memory holding it to the out parameters. Returns zero, or the error code that
// stopped it with no memory held. The command line is the request's arguments quoted
// through __child_quote_argument and joined with spaces. A batch file is run through
// the command interpreter instead: the interpreter named by `comspec`, or cmd.exe when
// there is none, with /d /s /c and the batch path and the arguments after the first
// inside one pair of quotes, which is the form libuv builds for node. The caller gives
// the memory back with unmap after CreateProcessW, which copies the command line.
//
pub fn __child_command_line(
    imports: [*]const u64,
    request: *const platform.ChildRequest,
    candidate: []const u8,
    is_batch: bool,
    comspec: ?[]const u8,
    out_text: *[*]u16,
    out_memory: *?[*]u8,
) i32 {
    assert(candidate.len > 0);
    assert(out_memory.* == null);
    const child_argument_count = platform.__child_argument_count(request);
    var capacity: u64 = 256 + candidate.len * 2;
    var index: u32 = 0;
    while (index < child_argument_count) {
        capacity += platform.__child_argument_at(request, index).len * 2 + 4;
        index += 1;
    }
    if (comspec) |text| {
        capacity += text.len * 2 + 4;
    }
    capacity = std.mem.alignForward(u64, capacity, 8);
    const length = std.mem.alignForward(u64, capacity * 3 + 8, 64 * 1024);
    const memory = map_scratch(imports, length) orelse return error_not_enough_memory;
    const text_buffer = memory[0..capacity];
    var written: u32 = 0;
    var built = true;
    if (is_batch) {
        var interpreter: []const u8 = "cmd.exe";
        if (comspec) |text| {
            interpreter = text;
        }
        built = __child_append_quoted(text_buffer, &written, interpreter);
        if (built) {
            built = __child_append_text(text_buffer, &written, " /d /s /c \"");
        }
        if (built) {
            built = __child_append_quoted(text_buffer, &written, candidate);
        }
        index = 1;
        while (built and index < child_argument_count) {
            built = __child_append_byte(text_buffer, &written, ' ');
            if (built) {
                built = __child_append_quoted(
                    text_buffer,
                    &written,
                    platform.__child_argument_at(request, index),
                );
            }
            index += 1;
        }
        if (built) {
            built = __child_append_byte(text_buffer, &written, '"');
        }
    } else {
        index = 0;
        while (built and index < child_argument_count) {
            if (index > 0) {
                built = __child_append_byte(text_buffer, &written, ' ');
            }
            if (built and request.windows_verbatim_arguments) {
                built = __child_append_text(
                    text_buffer,
                    &written,
                    platform.__child_argument_at(request, index),
                );
            } else if (built) {
                built = __child_append_quoted(
                    text_buffer,
                    &written,
                    platform.__child_argument_at(request, index),
                );
            }
            index += 1;
        }
    }
    if (!built) {
        unmap(imports, memory);
        return error_not_enough_memory;
    }
    assert(written > 0);
    assert(written <= capacity);
    const wide: [*]u16 = @ptrCast(@alignCast(memory + capacity));
    const wide_capacity: u64 = @divFloor(length - capacity, 2);
    const converted = wtf8_to_wide(
        text_buffer[0..written],
        wide[0 .. wide_capacity - 1],
    ) orelse {
        unmap(imports, memory);
        return error_invalid_parameter;
    };
    wide[converted] = 0;
    out_text.* = wide;
    out_memory.* = memory;
    return 0;
}

//
// The handles child_spawn set up before CreateProcessW: the handle for each stdio
// index in the child, whether child_spawn made that handle and so closes it after the
// child starts, and the parent end of each pipe. A parent end of -1 is an index with
// no pipe.
//
pub const ChildSetup = struct {
    //
    // The handle for each stdio index in the child.
    //
    child_handles: [64]u64,

    //
    // Whether child_spawn made the handle at each index, as a pipe end, the null
    // device or a duplicate, rather than naming a standard handle of this process.
    //
    child_owned: [64]bool,

    //
    // The parent end of the pipe at each stdio index, as the descriptor file_read and
    // file_write take, or -1 where there is no pipe.
    //
    parent_ends: [64]i64,
};

//
// Closes the child handles of `setup` that child_spawn made, after CreateProcessW has
// copied them into the child or after a failed setup. The parent pipe ends stay open
// for the caller on the success path and are closed by __child_close_parent_ends on a
// failure path.
//
pub fn __child_close_child_handles(imports: [*]const u64, setup: *const ChildSetup) void {
    assert(setup.parent_ends[0] >= -1);
    const function = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
    for (setup.child_handles, setup.child_owned) |handle, owned| {
        if (owned and handle != 0) {
            _ = function(handle);
        }
    }
}

//
// Closes the parent pipe ends of `setup`, for a failed spawn where no caller receives
// them.
//
pub fn __child_close_parent_ends(imports: [*]const u64, setup: *const ChildSetup) void {
    assert(setup.child_handles[0] != invalid_handle);
    const function = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
    for (setup.parent_ends) |descriptor| {
        if (descriptor > 0) {
            _ = function(@bitCast(descriptor));
        }
    }
}

//
// Sets up stdio index `index` of `setup` for the entry `entry`, with the standard
// handles of this process in `standard_handles` for inherit: makes the pipe and
// records its parent end, with the parent end made non-inheritable so no later child
// inherits it, opens the null device for ignore and duplicates the named handle for
// descriptor. Returns zero, or the error code that stopped it. Inherit past index two
// is ERROR_NOT_SUPPORTED, because Windows has no descriptor there to inherit, and a
// pipe past index two is a two-way named pipe, which __child_duplex_pipe makes, since an
// anonymous pipe runs one way and an IPC channel runs both.
//
pub fn __child_setup_stdio(
    imports: [*]const u64,
    standard_handles: *const [3]u64,
    index: u32,
    entry: platform.ChildStdio,
    setup: *ChildSetup,
) i32 {
    assert(index < platform.child_stdio_max);
    assert(setup.child_handles[index] == 0);
    var security: SecurityAttributes = .{
        .length = @sizeOf(SecurityAttributes),
        .descriptor = null,
        .inherit_handle = 1,
    };
    switch (entry.kind) {
        .pipe => {
            if (index >= 3) {
                var parent_duplex: u64 = 0;
                var child_duplex: u64 = 0;
                const code = __child_duplex_pipe(imports, &security, &parent_duplex, &child_duplex);
                if (code != 0) {
                    return code;
                }
                setup.child_handles[index] = child_duplex;
                setup.child_owned[index] = true;
                setup.parent_ends[index] = @bitCast(parent_duplex);
                assert(setup.parent_ends[index] > 0);
                return 0;
            }
            var read_end: u64 = 0;
            var write_end: u64 = 0;
            const create_pipe = imported(CreatePipeFunction, imports, windows_index.CreatePipe);
            if (create_pipe(&read_end, &write_end, &security, 0) == 0) {
                return __file_last_error(imports);
            }
            assert(read_end != 0);
            assert(write_end != 0);
            var parent_end = read_end;
            var child_end = write_end;
            if (index == 0) {
                parent_end = write_end;
                child_end = read_end;
            }
            const set_information = imported(
                SetHandleInformationFunction,
                imports,
                windows_index.SetHandleInformation,
            );
            if (set_information(parent_end, handle_flag_inherit, 0) == 0) {
                const code = __file_last_error(imports);
                const close = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
                _ = close(read_end);
                _ = close(write_end);
                return code;
            }
            setup.child_handles[index] = child_end;
            setup.child_owned[index] = true;
            setup.parent_ends[index] = @bitCast(parent_end);
            assert(setup.parent_ends[index] > 0);
            return 0;
        },
        .inherit => {
            if (index >= 3) {
                return error_not_supported;
            }
            const handle = standard_handles[index];
            if (handle == 0 or handle == invalid_handle) {
                return error_invalid_handle;
            }
            setup.child_handles[index] = handle;
            assert(setup.child_handles[index] != 0);
            return 0;
        },
        .ignore => {
            var access: u32 = access_generic_write;
            if (index == 0) {
                access = access_generic_read;
            }
            const name = [_]u16{ 'N', 'U', 'L', 0 };
            const create_file = imported(CreateFileFunction, imports, windows_index.CreateFileW);
            const handle = create_file(
                @ptrCast(&name),
                access,
                share_read_write_delete,
                @ptrCast(&security),
                open_existing,
                attribute_normal,
                0,
            );
            if (handle == invalid_handle) {
                return __file_last_error(imports);
            }
            assert(handle != 0);
            setup.child_handles[index] = handle;
            setup.child_owned[index] = true;
            return 0;
        },
        .descriptor => {
            if (__directory_slot_of(entry.descriptor) != null) {
                return error_invalid_handle;
            }
            const handle = __file_handle(entry.descriptor) orelse return error_invalid_handle;
            const get_current = imported(
                GetCurrentProcessFunction,
                imports,
                windows_index.GetCurrentProcess,
            );
            const duplicate = imported(
                DuplicateHandleFunction,
                imports,
                windows_index.DuplicateHandle,
            );
            var copy: u64 = 0;
            const current = get_current();
            const made = duplicate(
                current,
                handle,
                current,
                &copy,
                0,
                1,
                duplicate_same_access,
            );
            if (made == 0) {
                return __file_last_error(imports);
            }
            assert(copy != 0);
            setup.child_handles[index] = copy;
            setup.child_owned[index] = true;
            return 0;
        },
    }
}


//
// Starts the child `request` describes, as platform.child_spawn describes, with
// CreateProcessW. The standard handles of this process are given for inherit entries
// and for standard indexes past the request's stdio list. The program name is resolved
// through __child_resolve_file, a batch file is run through the command interpreter,
// the environment block and command line are built as UTF-16 and the child's process
// handle is kept in the handle table for child_wait. The user and group ids of the
// request are ignored, as Windows has none to set and node ignores them there.
//
pub fn child_spawn(
    imports: [*]const u64,
    standard_input: u64,
    standard_output: u64,
    standard_error: u64,
    request: *const platform.ChildRequest,
    out: *platform.ChildSpawned,
) i32 {
    assert(request.file.len < (1 << 32));
    assert(request.stdio.len < (1 << 32));
    if (!platform.__child_request_valid(request)) {
        return error_invalid_parameter;
    }
    const standard_handles = [3]u64{ standard_input, standard_output, standard_error };
    var path_scratch: ?[*]u8 = null;
    defer {
        if (path_scratch) |memory| {
            unmap(imports, memory);
        }
    }
    var path_value: ?[]const u8 = null;
    var comspec_value: ?[]const u8 = null;
    var comspec_buffer: [4096]u8 = undefined;
    if (request.environment) |entries| {
        path_value = __child_environment_value(entries, "PATH");
        comspec_value = __child_environment_value(entries, "COMSPEC");
    } else {
        const scratch = map_scratch(imports, 64 * 1024) orelse {
            return error_not_enough_memory;
        };
        path_scratch = scratch;
        path_value = environment_variable(imports, "PATH", scratch[0 .. 32 * 1024]);
        comspec_value = environment_variable(imports, "COMSPEC", &comspec_buffer);
    }
    var candidate_buffer: [platform.file_path_buffer_length]u8 = undefined;
    var candidate: []u8 = undefined;
    var is_batch = false;
    const resolved = __child_resolve_file(
        imports,
        request.file,
        path_value,
        &candidate_buffer,
        &candidate,
        &is_batch,
    );
    if (resolved != 0) {
        return resolved;
    }
    assert(candidate.len > 0);
    var setup: ChildSetup = .{
        .child_handles = [_]u64{0} ** 64,
        .child_owned = [_]bool{false} ** 64,
        .parent_ends = [_]i64{-1} ** 64,
    };
    var index: u32 = 0;
    while (index < request.stdio.len) {
        const made = __child_setup_stdio(
            imports,
            &standard_handles,
            index,
            request.stdio[index],
            &setup,
        );
        if (made != 0) {
            __child_close_child_handles(imports, &setup);
            __child_close_parent_ends(imports, &setup);
            return made;
        }
        index += 1;
    }
    var environment_block: [*]u16 = undefined;
    var environment_memory: ?[*]u8 = null;
    defer {
        if (environment_memory) |memory| {
            unmap(imports, memory);
        }
    }
    var environment_pointer: ?*anyopaque = null;
    if (request.environment) |entries| {
        const built = __child_environment_block(
            imports,
            entries,
            &environment_block,
            &environment_memory,
        );
        if (built != 0) {
            __child_close_child_handles(imports, &setup);
            __child_close_parent_ends(imports, &setup);
            return built;
        }
        environment_pointer = @ptrCast(environment_block);
    }
    var command_line: [*]u16 = undefined;
    var command_memory: ?[*]u8 = null;
    defer {
        if (command_memory) |memory| {
            unmap(imports, memory);
        }
    }
    const command_built = __child_command_line(
        imports,
        request,
        candidate,
        is_batch,
        comspec_value,
        &command_line,
        &command_memory,
    );
    if (command_built != 0) {
        __child_close_child_handles(imports, &setup);
        __child_close_parent_ends(imports, &setup);
        return command_built;
    }
    var application_wide: [4096]u16 = undefined;
    var application: ?[*:0]const u16 = null;
    var application_text: ?WideText = null;
    defer {
        if (application_text) |converted| {
            __wide_text_release(imports, converted);
        }
    }
    var application_name: ?[]const u8 = candidate;
    if (is_batch) {
        application_name = comspec_value;
    }
    if (application_name) |name| {
        application_text = __wide_text(imports, name, &application_wide);
        if (application_text == null) {
            __child_close_child_handles(imports, &setup);
            __child_close_parent_ends(imports, &setup);
            return error_invalid_parameter;
        }
        application = application_text.?.text;
    }
    var cwd_wide: [2048]u16 = undefined;
    var cwd_text: ?WideText = null;
    defer {
        if (cwd_text) |converted| {
            __wide_text_release(imports, converted);
        }
    }
    var cwd_pointer: ?[*:0]const u16 = null;
    if (request.cwd) |cwd| {
        cwd_text = __wide_text(imports, cwd, &cwd_wide);
        if (cwd_text == null) {
            __child_close_child_handles(imports, &setup);
            __child_close_parent_ends(imports, &setup);
            return error_invalid_parameter;
        }
        cwd_pointer = cwd_text.?.text;
    }
    var startup: StartupInfo = std.mem.zeroes(StartupInfo);
    startup.size = @sizeOf(StartupInfo);
    startup.flags = startf_use_std_handles;
    if (request.windows_hide) {
        startup.flags |= startf_use_show_window;
        startup.show_window = show_window_hide;
    }
    startup.standard_input = __child_standard_handle(&setup, &standard_handles, 0);
    startup.standard_output = __child_standard_handle(&setup, &standard_handles, 1);
    startup.standard_error = __child_standard_handle(&setup, &standard_handles, 2);
    var descriptor_table: [128]u8 align(8) = std.mem.zeroes([128]u8);
    const descriptor_count = __child_descriptor_table(
        imports,
        request,
        &setup,
        &standard_handles,
        &descriptor_table,
    );
    startup.reserved_two = &descriptor_table;
    startup.reserved_two_length = @intCast(4 + descriptor_count + descriptor_count * 8);
    var creation_flags: u32 = create_unicode_environment;
    if (request.detached) {
        creation_flags |= create_new_process_group | detached_process;
    }
    if (request.windows_hide) {
        creation_flags |= create_no_window;
    }
    var process_information: ProcessInformation = std.mem.zeroes(ProcessInformation);
    const create_process = imported(CreateProcessFunction, imports, windows_index.CreateProcessW);
    const created = create_process(
        application,
        command_line,
        null,
        null,
        1,
        creation_flags,
        environment_pointer,
        cwd_pointer,
        &startup,
        &process_information,
    );
    if (created == 0) {
        const code = __file_last_error(imports);
        __child_close_child_handles(imports, &setup);
        __child_close_parent_ends(imports, &setup);
        return code;
    }
    assert(process_information.process != 0);
    assert(process_information.process_id != 0);
    const close = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
    _ = close(process_information.thread);
    __child_close_child_handles(imports, &setup);
    const pid: i64 = process_information.process_id;
    if (!__child_handle_remember(pid, process_information.process)) {
        _ = close(process_information.process);
    }
    out.pid = pid;
    out.descriptors = setup.parent_ends;
    assert(out.pid > 0);
    return 0;
}

//
// Returns the handle for standard index `index` of the child: the handle the setup
// made for that index, or this process's standard handle when the request's stdio
// list does not reach the index.
//
pub fn __child_standard_handle(
    setup: *const ChildSetup,
    standard_handles: *const [3]u64,
    index: u32,
) u64 {
    assert(index < 3);
    assert(setup.parent_ends[index] >= -1);
    if (setup.child_handles[index] != 0) {
        return setup.child_handles[index];
    }
    return standard_handles[index];
}

//
// Writes the C runtime descriptor table for the child into `table` and returns how
// many descriptors it holds: the count, a flag byte for each descriptor and a handle
// for each descriptor, with no padding between the flag bytes and the handles, which
// is the form the Microsoft C runtime reads from the STARTUPINFOW reserved area. The
// count covers the three standard descriptors and every stdio index past them, so a
// child built with that runtime finds a pipe at index three as descriptor three. A
// descriptor with no handle has a flag byte of zero.
//
pub fn __child_descriptor_table(
    imports: [*]const u64,
    request: *const platform.ChildRequest,
    setup: *const ChildSetup,
    standard_handles: *const [3]u64,
    table: []u8,
) u32 {
    assert(table.len >= 4 + 8 + 8 * 8);
    assert(request.stdio.len <= platform.child_stdio_max);
    var count: u32 = 3;
    if (request.stdio.len > count) {
        count = @intCast(request.stdio.len);
    }
    std.mem.writeInt(i32, table[0..4], @intCast(count), .little);
    const get_file_type = imported(GetFileTypeFunction, imports, windows_index.GetFileType);
    var index: u32 = 0;
    while (index < count) {
        var handle: u64 = 0;
        if (index < request.stdio.len) {
            handle = setup.child_handles[index];
        } else {
            if (index < 3) {
                handle = standard_handles[index];
            }
        }
        var flag: u8 = 0;
        if (handle != 0 and handle != invalid_handle) {
            flag = crt_descriptor_open;
            const file_type = get_file_type(handle);
            if (file_type == file_type_pipe) {
                flag |= crt_descriptor_pipe;
            } else {
                if (file_type == file_type_char) {
                    flag |= crt_descriptor_device;
                }
            }
        }
        table[4 + index] = flag;
        const handle_offset = 4 + count + index * 8;
        std.mem.writeInt(u64, table[handle_offset..][0..8], handle, .little);
        index += 1;
    }
    assert(count >= 3);
    assert(count <= platform.child_stdio_max);
    return count;
}

//
// Waits for the child `pid` with WaitForSingleObject, as platform.child_wait
// describes. The process handle child_spawn kept for the pid is waited on when there
// is one, and a handle opened by pid with the access the wait and the exit code need
// when there is none, for a child spawned past the handle table size. The handle is
// closed and taken out of the table when the child has ended, so waiting again for the
// same pid opens it by id and reports the error Windows gives for a process that is
// gone. The signal of the result is always zero, because Windows ends a process with
// an exit code and not with a signal.
//
pub fn child_wait(
    imports: [*]const u64,
    pid: i64,
    blocking: bool,
    out: *platform.ChildExit,
) i32 {
    assert(pid != std.math.minInt(i64));
    assert(out.signal < (1 << 31));
    if (pid <= 0 or pid > std.math.maxInt(u32)) {
        return error_invalid_parameter;
    }
    var handle: u64 = 0;
    var kept = false;
    if (__child_handle_peek(pid)) |kept_handle| {
        handle = kept_handle;
        kept = true;
    } else {
        const open_process = imported(OpenProcessFunction, imports, windows_index.OpenProcess);
        const access = process_synchronize | process_query_limited_information;
        handle = open_process(access, 0, @intCast(pid));
        if (handle == 0) {
            return __file_last_error(imports);
        }
    }
    assert(handle != 0);
    var timeout: u32 = 0;
    if (blocking) {
        timeout = 0xffff_ffff;
    }
    const wait = imported(WaitForSingleObjectFunction, imports, windows_index.WaitForSingleObject);
    const waited = wait(handle, timeout);
    if (waited == wait_timeout) {
        assert(!blocking);
        if (!kept) {
            const close = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
            _ = close(handle);
        }
        return 1;
    }
    if (waited != wait_object_zero) {
        var code: i32 = error_invalid_parameter;
        if (waited == wait_failed) {
            code = __file_last_error(imports);
        }
        if (!kept) {
            const close = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
            _ = close(handle);
        }
        return code;
    }
    var exit_code: u32 = 0;
    const get_exit_code = imported(
        GetExitCodeProcessFunction,
        imports,
        windows_index.GetExitCodeProcess,
    );
    const read_code = get_exit_code(handle, &exit_code);
    var code: i32 = 0;
    if (read_code == 0) {
        code = __file_last_error(imports);
    }
    if (kept) {
        _ = __child_handle_take(pid);
    }
    const close = imported(CloseHandleFunction, imports, windows_index.CloseHandle);
    _ = close(handle);
    if (code != 0) {
        return code;
    }
    out.* = .{
        .exited = true,
        .code = @bitCast(exit_code),
        .signal = 0,
    };
    assert(out.exited);
    return 0;
}

//
// Sets the pipe at descriptor `descriptor` to nowait or wait mode with
// SetNamedPipeHandleState, as platform.child_set_nonblocking describes. A read of a
// nowait pipe with no data ready fails through file_read with ERROR_NO_DATA, 232, and
// the end of the pipe is still a read of no bytes. A descriptor that is not a pipe is
// refused with the error Windows gives for it.
//
pub fn child_set_nonblocking(imports: [*]const u64, descriptor: i64, nonblocking: bool) i32 {
    assert(descriptor != std.math.minInt(i64));
    if (__directory_slot_of(descriptor) != null) {
        return error_invalid_handle;
    }
    const handle = __file_handle(descriptor) orelse return error_invalid_handle;
    var mode: u32 = pipe_wait;
    if (nonblocking) {
        mode = pipe_nowait;
    }
    const function = imported(
        SetNamedPipeHandleStateFunction,
        imports,
        windows_index.SetNamedPipeHandleState,
    );
    if (function(handle, &mode, null, null) == 0) {
        return __file_last_error(imports);
    }
    assert(mode == pipe_wait or mode == pipe_nowait);
    return 0;
}


//
// The Linux errno values the socket functions below return, negated, without calling
// Windows, and the ones they compare a failed call against: EBADF, ENOMEM, EINVAL,
// EAGAIN, EOPNOTSUPP, EAFNOSUPPORT, ENAMETOOLONG and EINPROGRESS. Windows socket errors
// are mapped to the Linux errno of the same meaning, as platform.socket_open describes,
// so a caller sees the Linux numbers on Windows. The file functions return the positive
// Windows error code instead, which node:fs translates; the socket functions do not,
// because node:net reads the same numbers on Linux and Windows then.
//
pub const socket_error_bad_descriptor: i32 = 9;
pub const socket_error_no_memory: i32 = 12;
pub const socket_error_invalid_argument: i32 = 22;
pub const socket_error_name_too_long: i32 = 36;
pub const socket_error_again: i32 = 11;
pub const socket_error_operation_not_supported: i32 = 95;
pub const socket_error_family_not_supported: i32 = 97;
pub const socket_error_in_progress: i32 = 115;
pub const socket_error_interrupted: i32 = 4;

//
// The Windows socket error codes the socket functions compare against: WSAEINTR,
// WSAEWOULDBLOCK, which a nonblocking call reports when it can do no work yet and a
// connect reports while the connection is being made, and WSANOTINITIALISED, which no
// call here should report because __socket_start starts the socket library first.
//
pub const wsa_error_interrupted: i32 = 10004;
pub const wsa_error_would_block: i32 = 10035;
pub const wsa_error_not_initialised: i32 = 10093;

//
// The address families socket_open passes to Windows: AF_UNIX, AF_INET and AF_INET6,
// which Windows numbers 23 where Linux numbers it 10 and macOS 30.
//
pub const address_family_unix: i32 = 1;

//
// The socket type and protocol socket_open asks for: SOCK_STREAM, IPPROTO_TCP for an
// Internet socket and no protocol for a Unix domain socket, which takes the one protocol
// it has. The creation flags are WSA_FLAG_OVERLAPPED, so the socket can be used with
// overlapped input and output, and WSA_FLAG_NO_HANDLE_INHERIT, so a child process never
// inherits it.
//
pub const socket_type_stream: i32 = 1;
pub const protocol_tcp: i32 = 6;
pub const socket_flag_overlapped: u32 = 0x01;
pub const socket_flag_no_inherit: u32 = 0x80;

//
// The ioctlsocket command that sets nonblocking mode, FIONBIO, and the WSAIoctl command
// that sets the keepalive times, SIO_KEEPALIVE_VALS. The handle flag SetHandleInformation
// clears on an accepted socket, HANDLE_FLAG_INHERIT, so a child process never inherits
// it, as WSA_FLAG_NO_HANDLE_INHERIT does for a socket socket_open makes.
//
pub const ioctl_nonblocking: i32 = @bitCast(@as(u32, 0x8004_667e));
pub const ioctl_keepalive_values: u32 = 0x9800_0004;

//
// The option levels setsockopt and getsockopt take: SOL_SOCKET, IPPROTO_IP, IPPROTO_TCP
// and IPPROTO_IPV6.
//
pub const option_level_socket: i32 = 0xffff;
pub const option_level_ip: i32 = 0;
pub const option_level_tcp: i32 = 6;
pub const option_level_ipv6: i32 = 41;

//
// The socket options: SO_REUSEADDR, SO_ERROR and SO_KEEPALIVE at the socket level, IP_TOS
// at the IP level, TCP_NODELAY at the TCP level, and IPV6_V6ONLY and IPV6_TCLASS at the
// IPv6 level.
//
pub const option_reuse_address: i32 = 0x0004;
pub const option_error: i32 = 0x1007;
pub const option_keep_alive: i32 = 0x0008;
pub const option_ip_type_of_service: i32 = 3;
pub const option_tcp_no_delay: i32 = 0x0001;
pub const option_ipv6_only: i32 = 27;
pub const option_ipv6_traffic_class: i32 = 39;

//
// The shutdown sides: SD_RECEIVE, SD_SEND and SD_BOTH.
//
pub const shutdown_read: i32 = 0;
pub const shutdown_write: i32 = 1;
pub const shutdown_both: i32 = 2;

//
// The size of the buffer a socket address is written into: a SOCKADDR_STORAGE, which
// holds the longest address, a Unix domain path of 108 bytes and its family and zero
// byte, with room to spare.
//
pub const socket_address_length: u32 = 128;

//
// The socket handle Windows returns when a call that makes a socket fails,
// INVALID_SOCKET, which is -1 as a handle.
//

//
// One WSAPOLLFD WSAPoll takes: the socket handle, the events wanted and the events
// found, in the layout of Windows, whose poll event bits differ from the POSIX ones.
//
pub const PollRecord = extern struct {
    //
    // The socket handle.
    //
    handle: u64,

    //
    // The events wanted, the POLLRDNORM, POLLRDBAND and POLLWRNORM bits.
    //
    events: i16,

    //
    // The events found, filled by WSAPoll.
    //
    revents: i16,

    //
    // Padding to the size Windows lays the record out at.
    //
    padding: u32,
};

comptime {
    assert(@sizeOf(PollRecord) == 16);
    assert(socket_address_length > 2 + 108);
}

//
// The keepalive times WSAIoctl takes for SIO_KEEPALIVE_VALS: whether keepalive probes
// are on, the idle time before the first probe in milliseconds and the time between
// probes in milliseconds.
//
pub const KeepaliveValues = extern struct {
    //
    // Whether keepalive probes are on, as a Windows BOOL.
    //
    enabled: u32,

    //
    // The idle time before the first probe, in milliseconds.
    //
    idle_milliseconds: u32,

    //
    // The time between probes, in milliseconds.
    //
    interval_milliseconds: u32,
};

comptime {
    assert(@sizeOf(KeepaliveValues) == 12);
}

//
// The struct ADDRINFOW GetAddrInfoW fills, as Windows lays it out: the flags, family,
// socket type and protocol, the address length as a size_t, and the canonical name,
// address and next entry pointers. The address is read as bytes.
//
pub const Addrinfo = extern struct {
    //
    // The AI_ flag bits.
    //
    flags: i32,

    //
    // The address family, AF_INET or AF_INET6 in the values of Windows.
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
    address_length: u64,

    //
    // The canonical name, which socket_resolve does not ask for.
    //
    canonical_name: ?[*:0]const u16,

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
    assert(@offsetOf(Addrinfo, "address_length") == 16);
    assert(@offsetOf(Addrinfo, "address") == 32);
}

//
// The signature of WSAStartup, which fills a WSADATA record this interface does not read
// past the call, so the record is a byte buffer of the size Windows lays it out at with
// room to spare.
//

//
// The signature of WSAGetLastError.
//

//
// The signature of WSASocketW.
//
pub const WsaSocketFunction = *const fn (
    i32,
    i32,
    i32,
    ?*anyopaque,
    u32,
    u32,
) callconv(windows_call) u64;

//
// The signature of bind and connect, which take a socket address and its length.
//
pub const AddressFunction = *const fn (u64, [*]const u8, i32) callconv(windows_call) i32;

//
// The signature of listen and shutdown, which take a socket and a number.
//
pub const SocketNumberFunction = *const fn (u64, i32) callconv(windows_call) i32;

//
// The signature of accept, getsockname and getpeername, which fill a socket address and
// its length; accept returns the new socket and the other two a success value, both in
// the whole register, so the caller reads the low part for those two.
//
pub const AcceptFunction = *const fn (u64, [*]u8, *i32) callconv(windows_call) u64;

//
// The signature of setsockopt, which takes the option value by address and its length.
//
pub const SetsockoptFunction = *const fn (
    u64,
    i32,
    i32,
    [*]const u8,
    i32,
) callconv(windows_call) i32;

//
// The signature of getsockopt, which fills the option value and its length.
//
pub const GetsockoptFunction = *const fn (u64, i32, i32, [*]u8, *i32) callconv(windows_call) i32;

//
// The signature of recv and send, which move bytes with flag bits this interface leaves
// at zero.
//
pub const TransferFunction = *const fn (u64, [*]u8, i32, i32) callconv(windows_call) i32;

//
// The signature of closesocket.
//

//
// The signature of WSAPoll.
//
pub const PollFunction = *const fn ([*]PollRecord, u32, i32) callconv(windows_call) i32;

//
// The signature of ioctlsocket, whose argument is the address of the value the command
// takes, a nonzero word for FIONBIO.
//
pub const IoctlsocketFunction = *const fn (u64, i32, *u32) callconv(windows_call) i32;

//
// The signature of WSAIoctl, called here with an input record and no output record, no
// overlapped record and no completion routine, so it finishes before it returns.
//
pub const WsaIoctlFunction = *const fn (
    u64,
    u32,
    ?*anyopaque,
    u32,
    ?*anyopaque,
    u32,
    *u32,
    ?*anyopaque,
    ?*anyopaque,
) callconv(windows_call) i32;

//
// The signature of GetAddrInfoW, called with no service text, because the port is the
// caller's number and is written into the endpoints here.
//
pub const GetAddrInfoFunction = *const fn (
    [*:0]const u16,
    ?[*:0]const u16,
    *const Addrinfo,
    *?*Addrinfo,
) callconv(windows_call) i32;

//
// The signature of FreeAddrInfoW.
//
pub const FreeAddrInfoFunction = *const fn (*Addrinfo) callconv(windows_call) void;

//
// The signature of GetNameInfoW: the address and its length, the host name buffer and its
// length in UTF-16 units, the service buffer and its length, and the flags.
//
pub const GetNameInfoFunction = *const fn (
    [*]const u8,
    i32,
    ?[*]u16,
    u32,
    ?[*]u16,
    u32,
    i32,
) callconv(windows_call) i32;

//
// The signature of if_nametoindex, which returns the interface index of a name as an
// ASCII string, or zero when no interface has that name.
//
pub const IfNametoindexFunction = *const fn ([*:0]const u8) callconv(windows_call) u32;

//
// The signature of SetHandleInformation.
//

//
// Whether WSAStartup has started the socket library: 0 not started, 1 a thread is
// starting it and 2 started. The state is a global because the socket interface passes
// no state of its own between calls and Windows needs the library started once for the
// process; the library is then kept for the whole life of the process and WSACleanup is
// never called, as a program that has opened a socket has no point where it can know no
// other part of it will open another.
//
pub var socket_library_state: std.atomic.Value(u32) = .init(0);

//
// Starts the Windows socket library with WSAStartup when it is not started yet, and
// returns zero, or the negative errno the failure maps to. A thread that finds another
// thread starting it waits for that thread, a millisecond at a time for up to a hundred
// seconds, which bounds the wait a stuck start can cause; the start itself is a call
// Windows finishes at once in ordinary use.
//
pub fn __socket_start(imports: [*]const u64) i32 {
    var waits: u32 = 0;
    while (waits < 100000) {
        const state = socket_library_state.load(.seq_cst);
        if (state == 2) {
            return 0;
        }
        if (state == 0) {
            const claimed = socket_library_state.cmpxchgStrong(0, 1, .seq_cst, .seq_cst);
            if (claimed == null) {
                var data: WsaData = std.mem.zeroes(WsaData);
                const function = imported(WsaStartupFunction, imports, windows_index.WSAStartup);
                const result = function(0x0202, &data);
                if (result != 0) {
                    socket_library_state.store(0, .seq_cst);
                    return -__socket_errno_from_wsa(result);
                }
                socket_library_state.store(2, .seq_cst);
                assert(socket_library_state.load(.seq_cst) == 2);
                return 0;
            }
        }
        sleep(imports, std.time.ns_per_ms);
        waits += 1;
    }
    assert(waits == 100000);
    return -socket_error_again;
}

//
// Returns the Linux errno of the same meaning as a Windows socket error code, for the
// mapping platform.socket_open documents. A code with no Linux errno of the same meaning
// is EIO, 5, so a failure never reads as success and never as a number a caller would
// compare against for another meaning.
//
pub fn __socket_errno_from_wsa(code: i32) i32 {
    assert(code != 0);
    switch (code) {
        10004 => {
            return 4;
        },
        10009 => {
            return 9;
        },
        10013 => {
            return 13;
        },
        10014 => {
            return 14;
        },
        10022 => {
            return 22;
        },
        10024 => {
            return 24;
        },
        10035 => {
            return 11;
        },
        10036 => {
            return 115;
        },
        10037 => {
            return 114;
        },
        10038 => {
            return 88;
        },
        10039 => {
            return 89;
        },
        10040 => {
            return 90;
        },
        10041 => {
            return 91;
        },
        10042 => {
            return 92;
        },
        10043, 10092 => {
            return 93;
        },
        10044 => {
            return 94;
        },
        10045 => {
            return 95;
        },
        10046 => {
            return 96;
        },
        10047 => {
            return 97;
        },
        10048 => {
            return 98;
        },
        10049 => {
            return 99;
        },
        10050, 10091 => {
            return 100;
        },
        10051 => {
            return 101;
        },
        10052 => {
            return 102;
        },
        10053 => {
            return 103;
        },
        10054, 10101 => {
            return 104;
        },
        10055 => {
            return 105;
        },
        10056 => {
            return 106;
        },
        10057 => {
            return 107;
        },
        10058 => {
            return 108;
        },
        10060 => {
            return 110;
        },
        10061 => {
            return 111;
        },
        10062 => {
            return 40;
        },
        10063 => {
            return 36;
        },
        10064 => {
            return 112;
        },
        10065 => {
            return 113;
        },
        10066 => {
            return 39;
        },
        10067 => {
            return 11;
        },
        10068 => {
            return 87;
        },
        10069 => {
            return 122;
        },
        10070 => {
            return 116;
        },
        10093 => {
            return 22;
        },
        else => {
            return 5;
        },
    }
}

//
// Returns the Linux errno of the same meaning as a Windows error code from a kernel32
// call the socket functions make, SetHandleInformation: the file not found and path not
// found codes are ENOENT, access denied is EACCES, the invalid handle code is EBADF, not
// enough memory is ENOMEM and the invalid parameter code is EINVAL. Another code is EIO,
// 5, for the reason __socket_errno_from_wsa gives.
//
pub fn __socket_errno_from_windows(code: i32) i32 {
    assert(code != 0);
    switch (code) {
        2, 3 => {
            return 2;
        },
        5 => {
            return 13;
        },
        6 => {
            return 9;
        },
        8 => {
            return 12;
        },
        87 => {
            return 22;
        },
        else => {
            return 5;
        },
    }
}

//
// Returns the negative Linux errno for the Windows socket error the last call on this
// thread reported, through WSAGetLastError. A code of zero, which Windows leaves when a
// call failed without setting one, becomes EINVAL, so a failure never reads as success.
//
pub fn __socket_last_error(imports: [*]const u64) i32 {
    const function = imported(WsaGetLastErrorFunction, imports, windows_index.WSAGetLastError);
    const code = function();
    if (code == 0) {
        return -socket_error_invalid_argument;
    }
    assert(code != 0);
    return -__socket_errno_from_wsa(code);
}

//
// Returns zero for a Windows socket result that worked, or the negative Linux errno of
// one that failed, in the form the socket functions return. Windows reports a failure
// as -1, SOCKET_ERROR, for the calls this reads.
//
pub fn __socket_result(imports: [*]const u64, result: i32) i32 {
    if (result == 0) {
        return 0;
    }
    assert(result == -1);
    return __socket_last_error(imports);
}

//
// Returns the socket handle `handle` names, or null when it cannot be one, so the caller
// reports EBADF instead of passing Windows a value it would refuse as a socket.
//
pub fn __socket_handle(handle: i64) ?u64 {
    if (handle <= 0) {
        return null;
    }
    assert(handle > 0);
    return @bitCast(handle);
}

//
// Writes `endpoint` as a Windows socket address into `buffer`, which must hold
// socket_address_length bytes, and its length in bytes to `out_length`. Returns zero, or
// the Linux errno that refuses the endpoint, in the positive form the file functions
// return their codes: EINVAL for an endpoint __socket_endpoint_valid refuses and for an
// abstract Unix domain path, which Windows has no form of, and ENAMETOOLONG for a Unix
// domain path past 107 bytes, which leaves no room for its zero byte. The whole buffer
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
        return socket_error_invalid_argument;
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
    if (path[0] == 0) {
        return socket_error_invalid_argument;
    }
    if (path.len > 107) {
        return socket_error_name_too_long;
    }
    std.mem.writeInt(u16, buffer[0..2], @intCast(address_family_unix), .little);
    @memcpy(buffer[2 .. 2 + path.len], path);
    buffer[2 + path.len] = 0;
    out_length.* = 2 + endpoint.path_length + 1;
    assert(out_length.* <= socket_address_length);
    return 0;
}

//
// Fills `out` from a Windows socket address of `length` bytes in `buffer`, the form
// accept, getsockname, getpeername and GetAddrInfoW write. Returns zero, or the Linux
// errno that refuses the address: EINVAL for an address too short for its family and
// EAFNOSUPPORT for a family this interface does not report. An address of no bytes and a
// Unix domain address with no path both give family 0 with no path, the endpoint of a
// socket with no name. The zero byte after a Unix domain path is not part of the path
// and is left out of it.
//
pub fn __socket_endpoint_from(buffer: []const u8, length: u32, out: *platform.SocketEndpoint) i32 {
    assert(length <= buffer.len);
    out.* = std.mem.zeroes(platform.SocketEndpoint);
    if (length == 0) {
        return 0;
    }
    if (length < 2) {
        return socket_error_invalid_argument;
    }
    const family = std.mem.readInt(u16, buffer[0..2], .little);
    if (family == address_family_ipv4) {
        if (length < 16) {
            return socket_error_invalid_argument;
        }
        out.family = 4;
        out.port = (@as(u32, buffer[2]) << 8) | buffer[3];
        @memcpy(out.bytes[0..4], buffer[4..8]);
        return 0;
    }
    if (family == address_family_ipv6) {
        if (length < 28) {
            return socket_error_invalid_argument;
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
        if (path.len > 0 and path[path.len - 1] == 0) {
            path = path[0 .. path.len - 1];
        }
        if (path.len > 108) {
            return socket_error_name_too_long;
        }
        out.family = 0;
        @memcpy(out.path[0..path.len], path);
        out.path_length = @intCast(path.len);
        assert(out.path_length <= 108);
        return 0;
    }
    return socket_error_family_not_supported;
}

//
// Sets the integer socket option `option` at `level` on socket `handle` to `value` with
// setsockopt, and returns zero or the negative errno that stopped it.
//
pub fn __socket_set_option(
    imports: [*]const u64,
    handle: u64,
    level: i32,
    option: i32,
    value: i32,
) i32 {
    assert(handle != invalid_socket);
    const bytes: *const [4]u8 = @ptrCast(&value);
    const function = imported(SetsockoptFunction, imports, windows_index.setsockopt);
    return __socket_result(imports, function(handle, level, option, bytes, 4));
}

//
// Reads the integer socket option `option` at `level` on socket `handle` with
// getsockopt into `out`, and returns zero or the negative errno that stopped it.
//
pub fn __socket_get_option(
    imports: [*]const u64,
    handle: u64,
    level: i32,
    option: i32,
    out: *i32,
) i32 {
    assert(handle != invalid_socket);
    out.* = 0;
    var length: i32 = 4;
    const bytes: [*]u8 = @ptrCast(out);
    const function = imported(GetsockoptFunction, imports, windows_index.getsockopt);
    const result = function(handle, level, option, bytes, &length);
    if (result != 0) {
        return __socket_result(imports, result);
    }
    assert(length == 4);
    return 0;
}

//
// Makes socket `handle` nonblocking with ioctlsocket and FIONBIO, and returns zero or
// the negative errno that stopped it. WSASocketW and accept leave a socket blocking, so
// every socket this interface hands out passes through here first.
//
pub fn __socket_make_nonblocking(imports: [*]const u64, handle: u64) i32 {
    assert(handle != invalid_socket);
    var value: u32 = 1;
    const function = imported(IoctlsocketFunction, imports, windows_index.ioctlsocket);
    const result = function(handle, ioctl_nonblocking, &value);
    assert(value == 1);
    return __socket_result(imports, result);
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
// Opens a nonblocking stream socket of `family` with WSASocketW and ioctlsocket, as
// platform.socket_open describes. A socket that cannot be made nonblocking is closed
// and the error is returned, so no blocking socket reaches the caller.
//
pub fn socket_open(imports: [*]const u64, family: u32) i64 {
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    var kernel_family: i32 = 0;
    var protocol: i32 = protocol_tcp;
    if (family == 4) {
        kernel_family = address_family_ipv4;
    } else {
        if (family == 6) {
            kernel_family = address_family_ipv6;
        } else {
            if (family == 0) {
                kernel_family = address_family_unix;
                protocol = 0;
            } else {
                return -socket_error_family_not_supported;
            }
        }
    }
    const flags = socket_flag_overlapped | socket_flag_no_inherit;
    const function = imported(WsaSocketFunction, imports, windows_index.WSASocketW);
    const handle = function(kernel_family, socket_type_stream, protocol, null, 0, flags);
    if (handle == invalid_socket) {
        return __socket_last_error(imports);
    }
    const setup_result = __socket_make_nonblocking(imports, handle);
    if (setup_result != 0) {
        const close_function = imported(ClosesocketFunction, imports, windows_index.closesocket);
        _ = close_function(handle);
        return setup_result;
    }
    assert(handle != invalid_socket);
    return @bitCast(handle);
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
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var buffer: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    const address_error = __socket_address(endpoint, &buffer, &length);
    if (address_error != 0) {
        return -address_error;
    }
    if (reuse_address) {
        const option_result = __socket_set_option(
            imports,
            socket_handle,
            option_level_socket,
            option_reuse_address,
            1,
        );
        if (option_result != 0) {
            return option_result;
        }
    }
    // libuv's uv__tcp_try_bind (src/win/tcp.c) sets IPV6_V6ONLY on every IPv6 socket it binds,
    // to 1 for UV_TCP_IPV6ONLY and to 0 otherwise, since Windows makes an IPv6 socket IPv6-only
    // by default, and ignores the result: so a server on "::" takes IPv4 connections too, as on
    // Linux and macOS, where an IPv6 socket is dual-stack by default.
    if (endpoint.family == 6) {
        _ = __socket_set_option(
            imports,
            socket_handle,
            option_level_ipv6,
            option_ipv6_only,
            if (ipv6_only) 1 else 0,
        );
    }
    const function = imported(AddressFunction, imports, windows_index.bind);
    return __socket_result(imports, function(socket_handle, &buffer, @intCast(length)));
}

//
// Listens on `handle` with listen, as platform.socket_listen describes.
//
pub fn socket_listen(imports: [*]const u64, handle: i64, backlog: u32) i32 {
    assert(backlog < (1 << 31));
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    const function = imported(SocketNumberFunction, imports, windows_index.listen);
    return __socket_result(imports, function(socket_handle, @intCast(backlog)));
}

//
// Accepts one connection on `handle` with accept and makes the new socket nonblocking
// and not inherited, as platform.socket_accept describes. A peer address this interface
// cannot report, or a socket that cannot be made nonblocking or not inherited, closes
// the new socket and is the error returned.
//
pub fn socket_accept(
    imports: [*]const u64,
    handle: i64,
    out: *platform.SocketEndpoint,
) i64 {
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    out.* = std.mem.zeroes(platform.SocketEndpoint);
    var buffer: [socket_address_length]u8 = std.mem.zeroes([socket_address_length]u8);
    var length: i32 = socket_address_length;
    const function = imported(AcceptFunction, imports, windows_index.accept);
    const accepted = function(socket_handle, &buffer, &length);
    if (accepted == invalid_socket) {
        return __socket_last_error(imports);
    }
    const close_function = imported(ClosesocketFunction, imports, windows_index.closesocket);
    if (length < 0 or length > socket_address_length) {
        _ = close_function(accepted);
        return -socket_error_name_too_long;
    }
    const endpoint_error = __socket_endpoint_from(&buffer, @intCast(length), out);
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
    const inherit_function = imported(
        SetHandleInformationFunction,
        imports,
        windows_index.SetHandleInformation,
    );
    if (inherit_function(accepted, handle_flag_inherit, 0) == 0) {
        const code = __file_last_error(imports);
        _ = close_function(accepted);
        out.* = std.mem.zeroes(platform.SocketEndpoint);
        return -__socket_errno_from_windows(code);
    }
    assert(accepted != invalid_socket);
    return @bitCast(accepted);
}

//
// Starts connecting `handle` to `endpoint` with connect, as platform.socket_connect
// describes. Windows reports a connection being made as WSAEWOULDBLOCK, which is the
// negative EINPROGRESS here, as on Linux, and not the EAGAIN a read or write reports.
//
pub fn socket_connect(
    imports: [*]const u64,
    handle: i64,
    endpoint: *const platform.SocketEndpoint,
) i32 {
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var buffer: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    const address_error = __socket_address(endpoint, &buffer, &length);
    if (address_error != 0) {
        return -address_error;
    }
    const function = imported(AddressFunction, imports, windows_index.connect);
    const result = function(socket_handle, &buffer, @intCast(length));
    if (result == 0) {
        return 0;
    }
    const error_function = imported(
        WsaGetLastErrorFunction,
        imports,
        windows_index.WSAGetLastError,
    );
    const code = error_function();
    if (code == wsa_error_would_block) {
        return -socket_error_in_progress;
    }
    if (code == 0) {
        return -socket_error_invalid_argument;
    }
    assert(code != 0);
    return -__socket_errno_from_wsa(code);
}

//
// Returns the SO_ERROR value of `handle`, mapped from its Windows socket error code to
// the Linux errno of the same meaning and negated, as platform.socket_connect_error
// describes.
//
pub fn socket_connect_error(imports: [*]const u64, handle: i64) i32 {
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var value: i32 = 0;
    const result = __socket_get_option(
        imports,
        socket_handle,
        option_level_socket,
        option_error,
        &value,
    );
    if (result != 0) {
        return result;
    }
    if (value == 0) {
        return 0;
    }
    assert(value > 0);
    return -__socket_errno_from_wsa(value);
}

//
// Moves bytes on `handle` with recv or send, chosen by `writing`, for socket_read and
// socket_write, making the call again when Windows reports it interrupted, as the file
// functions make theirs again after an interruption.
//
pub fn __socket_transfer(
    imports: [*]const u64,
    handle: i64,
    buffer: []u8,
    writing: bool,
) i64 {
    assert(buffer.len > 0);
    assert(buffer.len < (1 << 32));
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var wanted: u64 = buffer.len;
    if (wanted > file_transfer_length_max) {
        wanted = file_transfer_length_max;
    }
    var index: u32 = windows_index.recv;
    if (writing) {
        index = windows_index.send;
    }
    const function = imported(TransferFunction, imports, index);
    const error_function = imported(
        WsaGetLastErrorFunction,
        imports,
        windows_index.WSAGetLastError,
    );
    var attempts: u32 = 0;
    while (attempts < 1000) {
        const result = function(socket_handle, buffer.ptr, @intCast(wanted), 0);
        if (result >= 0) {
            assert(@as(u64, @intCast(result)) <= wanted);
            return result;
        }
        const code = error_function();
        if (code != wsa_error_interrupted) {
            if (code == 0) {
                return -socket_error_invalid_argument;
            }
            return -__socket_errno_from_wsa(code);
        }
        attempts += 1;
    }
    assert(attempts == 1000);
    return -socket_error_interrupted;
}

//
// Reads from `handle` with recv, as platform.socket_read describes.
//
pub fn socket_read(imports: [*]const u64, handle: i64, buffer: []u8) i64 {
    return __socket_transfer(imports, handle, buffer, false);
}

//
// Writes to `handle` with send, as platform.socket_write describes. Windows raises no
// signal for a closed socket, so the write reports the broken pipe error the mapping
// gives EPIPE for.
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
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var how: i32 = shutdown_both;
    if (read_side and !write_side) {
        how = shutdown_read;
    } else {
        if (write_side and !read_side) {
            how = shutdown_write;
        } else {
            if (!read_side and !write_side) {
                return -socket_error_invalid_argument;
            }
        }
    }
    const function = imported(SocketNumberFunction, imports, windows_index.shutdown);
    return __socket_result(imports, function(socket_handle, how));
}

//
// Closes `handle` with closesocket, once, as platform.socket_close describes.
//
pub fn socket_close(imports: [*]const u64, handle: i64) i32 {
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    const function = imported(ClosesocketFunction, imports, windows_index.closesocket);
    return __socket_result(imports, function(socket_handle));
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
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    out.* = std.mem.zeroes(platform.SocketEndpoint);
    var buffer: [socket_address_length]u8 = std.mem.zeroes([socket_address_length]u8);
    var length: i32 = socket_address_length;
    var index: u32 = windows_index.getsockname;
    if (remote) {
        index = windows_index.getpeername;
    }
    const function = imported(AcceptFunction, imports, index);
    const result: i32 = @bitCast(@as(u32, @truncate(function(socket_handle, &buffer, &length))));
    if (result != 0) {
        return __socket_result(imports, result);
    }
    if (length < 0 or length > socket_address_length) {
        return -socket_error_name_too_long;
    }
    const endpoint_error = __socket_endpoint_from(&buffer, @intCast(length), out);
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
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var value: i32 = 0;
    if (enabled) {
        value = 1;
    }
    return __socket_set_option(
        imports,
        socket_handle,
        option_level_tcp,
        option_tcp_no_delay,
        value,
    );
}

//
// Sets SO_KEEPALIVE on `handle` and, when `delay_seconds` is above zero, the keepalive
// idle time with WSAIoctl and SIO_KEEPALIVE_VALS, with one second between probes, as
// platform.socket_set_keep_alive describes. A delay whose milliseconds pass a 32-bit
// field is cut to that field.
//
pub fn socket_set_keep_alive(
    imports: [*]const u64,
    handle: i64,
    enabled: bool,
    delay_seconds: u32,
) i32 {
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var value: i32 = 0;
    if (enabled) {
        value = 1;
    }
    const result = __socket_set_option(
        imports,
        socket_handle,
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
    var idle_milliseconds: u64 = @as(u64, delay_seconds) * 1000;
    if (idle_milliseconds > std.math.maxInt(u32)) {
        idle_milliseconds = std.math.maxInt(u32);
    }
    var values: KeepaliveValues = .{
        .enabled = @intCast(value),
        .idle_milliseconds = @intCast(idle_milliseconds),
        .interval_milliseconds = 1000,
    };
    var returned: u32 = 0;
    const function = imported(WsaIoctlFunction, imports, windows_index.WSAIoctl);
    const ioctl_result = function(
        socket_handle,
        ioctl_keepalive_values,
        &values,
        @sizeOf(KeepaliveValues),
        null,
        0,
        &returned,
        null,
        null,
    );
    assert(values.interval_milliseconds == 1000);
    return __socket_result(imports, ioctl_result);
}

//
// Sets the type of service byte of `handle`, as platform.socket_set_type_of_service
// describes, choosing IP_TOS or IPV6_TCLASS by the socket's family.
//
pub fn socket_set_type_of_service(imports: [*]const u64, handle: i64, value: u32) i32 {
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    if (value > 255) {
        return -socket_error_invalid_argument;
    }
    const family = __socket_family(imports, handle);
    if (family < 0) {
        return family;
    }
    if (family == 0) {
        return -socket_error_operation_not_supported;
    }
    var level: i32 = option_level_ip;
    var option: i32 = option_ip_type_of_service;
    if (family == 6) {
        level = option_level_ipv6;
        option = option_ipv6_traffic_class;
    }
    return __socket_set_option(imports, socket_handle, level, option, @intCast(value));
}

//
// Returns the type of service byte of `handle`, as platform.socket_type_of_service
// describes. A value past 255 from Windows is cut to 255, the largest the byte holds,
// and a negative value is reported as zero.
//
pub fn socket_type_of_service(imports: [*]const u64, handle: i64) i32 {
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    const family = __socket_family(imports, handle);
    if (family < 0) {
        return family;
    }
    if (family == 0) {
        return -socket_error_operation_not_supported;
    }
    var level: i32 = option_level_ip;
    var option: i32 = option_ip_type_of_service;
    if (family == 6) {
        level = option_level_ipv6;
        option = option_ipv6_traffic_class;
    }
    var value: i32 = 0;
    const result = __socket_get_option(imports, socket_handle, level, option, &value);
    if (result != 0) {
        return result;
    }
    if (value < 0) {
        return 0;
    }
    if (value > 255) {
        return 255;
    }
    assert(value <= 255);
    return value;
}

//
// Translates the socket_poll bits wanted into the events field of a Windows poll record:
// POLLRDNORM and POLLRDBAND together, 0x0300, for reading, which is the POLLIN of
// Windows, and POLLWRNORM, 0x0010, for writing, its POLLOUT. The error bit asks for no
// event, because WSAPoll reports POLLERR, POLLHUP and POLLNVAL without being asked.
//
pub fn __socket_poll_events(wanted: u32) i16 {
    assert(wanted & ~platform.socket_poll_bits_all == 0);
    var events: i16 = 0;
    if (wanted & platform.socket_poll_read != 0) {
        events |= 0x0300;
    }
    if (wanted & platform.socket_poll_write != 0) {
        events |= 0x0010;
    }
    assert(events & ~@as(i16, 0x0310) == 0);
    return events;
}

//
// Translates the revents field of a Windows poll record into socket_poll bits: the
// POLLIN bits, 0x0300, and POLLPRI, 0x0400, are readable, POLLWRNORM, 0x0010, is
// writable, and POLLERR, 0x0001, POLLHUP, 0x0002, and POLLNVAL, 0x0004, are the error
// bit, with a hangup also readable so the caller reads the end of the stream.
//
pub fn __socket_poll_ready(revents: i16) u32 {
    var ready: u32 = 0;
    if (revents & 0x0700 != 0) {
        ready |= platform.socket_poll_read;
    }
    if (revents & 0x0010 != 0) {
        ready |= platform.socket_poll_write;
    }
    if (revents & 0x0002 != 0) {
        ready |= platform.socket_poll_read;
    }
    if (revents & 0x0007 != 0) {
        ready |= platform.socket_poll_error;
    }
    assert(ready & ~platform.socket_poll_bits_all == 0);
    return ready;
}

//
// Sleeps for `timeout_milliseconds` with no socket to wait on, for socket_poll with no
// valid socket in its list, and returns zero, or the negative EINTR when a signal is
// waiting to be delivered during a wait without a limit. A wait without a limit sleeps
// a hundred milliseconds at a time and checks the pending signal mask, because Sleep
// does not end when the console control handler records a signal, and the event loop
// waiting with no sockets is waiting for a signal or a timer it set the timeout from.
//
pub fn __socket_poll_sleep(imports: [*]const u64, timeout_milliseconds: i32) i32 {
    assert(timeout_milliseconds >= -1);
    if (timeout_milliseconds >= 0) {
        sleep(imports, @as(u64, @intCast(timeout_milliseconds)) * std.time.ns_per_ms);
        return 0;
    }
    var waits: u32 = 0;
    while (waits < 1000000) {
        if (platform.pending_signal_mask.load(.seq_cst) != 0) {
            return -socket_error_interrupted;
        }
        sleep(imports, 100 * std.time.ns_per_ms);
        waits += 1;
    }
    assert(waits == 1000000);
    return -socket_error_interrupted;
}

//
// Waits on the sockets in `polls` with WSAPoll, as platform.socket_poll describes. The
// poll record array and the array of the entry each record belongs to are on the stack
// for up to 256 sockets and in mapped memory past that. A handle of zero or below is
// left out of the array, because WSAPoll refuses the whole wait for a handle that is not
// a socket, and gets the error bit when the wait finishes; a positive handle that is not
// a socket fails the whole wait, which is what WSAPoll reports for it. With no valid
// socket to wait on, the wait is a sleep for the timeout.
//
pub fn socket_poll(
    imports: [*]const u64,
    polls: []platform.SocketPoll,
    timeout_milliseconds: i32,
) i32 {
    assert(polls.len < (1 << 32));
    if (timeout_milliseconds < -1) {
        return -socket_error_invalid_argument;
    }
    for (polls) |*entry| {
        entry.ready = 0;
        if (entry.wanted & ~platform.socket_poll_bits_all != 0) {
            return -socket_error_invalid_argument;
        }
    }
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    var stack_records: [256]PollRecord = undefined;
    var stack_indexes: [256]u32 = undefined;
    var records: []PollRecord = stack_records[0..0];
    var indexes: []u32 = stack_indexes[0..0];
    var mapped: ?[*]u8 = null;
    if (polls.len <= stack_records.len) {
        records = stack_records[0..polls.len];
        indexes = stack_indexes[0..polls.len];
    } else {
        const records_length = polls.len * @sizeOf(PollRecord);
        const indexes_length = polls.len * @sizeOf(u32);
        const mapped_length = std.mem.alignForward(
            u64,
            records_length + indexes_length,
            64 * 1024,
        );
        mapped = map_scratch(imports, mapped_length) orelse return -socket_error_no_memory;
        const records_pointer: [*]PollRecord = @ptrCast(@alignCast(mapped.?));
        records = records_pointer[0..polls.len];
        const indexes_pointer: [*]u32 = @ptrCast(@alignCast(mapped.? + records_length));
        indexes = indexes_pointer[0..polls.len];
    }
    defer {
        if (mapped) |memory| {
            unmap(imports, memory);
        }
    }
    var record_count: u32 = 0;
    for (polls, 0..) |entry, index| {
        if (__socket_handle(entry.handle)) |socket_handle| {
            records[record_count] = .{
                .handle = socket_handle,
                .events = __socket_poll_events(entry.wanted),
                .revents = 0,
                .padding = 0,
            };
            indexes[record_count] = @intCast(index);
            record_count += 1;
        }
    }
    if (record_count == 0) {
        const sleep_result = __socket_poll_sleep(imports, timeout_milliseconds);
        for (polls) |*entry| {
            entry.ready = platform.socket_poll_error;
        }
        return sleep_result;
    }
    const function = imported(PollFunction, imports, windows_index.WSAPoll);
    const result = function(records.ptr, record_count, timeout_milliseconds);
    if (result < 0) {
        return __socket_last_error(imports);
    }
    assert(result <= record_count);
    for (polls) |*entry| {
        if (__socket_handle(entry.handle) == null) {
            entry.ready = platform.socket_poll_error;
        }
    }
    var record_index: u32 = 0;
    while (record_index < record_count) {
        const entry = &polls[indexes[record_index]];
        entry.ready = __socket_poll_ready(records[record_index].revents);
        record_index += 1;
    }
    return 0;
}

//
// Translates a Windows socket error code from GetAddrInfoW into the negative EAI code
// platform.socket_resolve returns on every operating system: WSAHOST_NOT_FOUND is the
// name-not-known error, WSATRY_AGAIN the temporary failure, WSANO_RECOVERY the failure
// retrying will not fix, WSANO_DATA the no-address error, WSA_NOT_ENOUGH_MEMORY the
// out-of-memory error and WSAEINVAL and WSAEAFNOSUPPORT the family error. Another code
// is the system error.
//
pub fn __socket_resolve_error(code: i32) i32 {
    assert(code != 0);
    switch (code) {
        11001 => {
            return -2;
        },
        11002 => {
            return -3;
        },
        11003 => {
            return -4;
        },
        11004 => {
            return -5;
        },
        8, 10055 => {
            return -10;
        },
        10022, 10047 => {
            return -6;
        },
        else => {
            return -11;
        },
    }
}

//
// Writes the host name GetNameInfoW gives for `endpoint`'s address into `buffer` as WTF-8 and
// returns it, as platform.socket_name_info describes, or returns null where the address is
// not one GetNameInfoW takes or it fails.
//
pub fn socket_name_info(imports: [*]const u64, endpoint: *const platform.SocketEndpoint, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    if (__socket_start(imports) != 0) {
        return null;
    }
    var address: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    if (__socket_address(endpoint, &address, &length) != 0) {
        return null;
    }
    var wide: [1025]u16 = std.mem.zeroes([1025]u16);
    const function = imported(GetNameInfoFunction, imports, windows_index.GetNameInfoW);
    if (function(&address, @intCast(length), &wide, wide.len, null, 0, 0) != 0) {
        return null;
    }
    const text_length = std.mem.indexOfScalar(u16, &wide, 0) orelse return null;
    return wide_to_wtf8(wide[0..text_length], buffer);
}

//
// Looks `host` up with GetAddrInfoW, as platform.socket_resolve describes. A numeric
// host is answered here, with if_nametoindex turning a zone name into a scope id, so the
// numeric forms and errors match the other operating systems; a name goes to
// GetAddrInfoW as UTF-16 text, with hints asking for a TCP stream socket of the family
// the hint names, and the list it returns is read into `out` in its order, each endpoint
// given `service_port`, and freed with FreeAddrInfoW. At most 1024 entries are read,
// which bounds the work a list can cause; `out` fills long before that.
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
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return -11;
    }
    if (platform.__socket_parse_numeric(host, service_port)) |numeric| {
        if (family_hint != 0 and numeric.endpoint.family != family_hint) {
            return -2;
        }
        var endpoint = numeric.endpoint;
        if (numeric.scope_name.len > 0) {
            if (numeric.scope_name.len >= 256) {
                return -2;
            }
            var name_buffer: [256]u8 = std.mem.zeroes([256]u8);
            @memcpy(name_buffer[0..numeric.scope_name.len], numeric.scope_name);
            const name_text: [*:0]const u8 = @ptrCast(&name_buffer);
            const function = imported(IfNametoindexFunction, imports, windows_index.if_nametoindex);
            endpoint.scope_id = function(name_text);
            if (endpoint.scope_id == 0) {
                return -2;
            }
        }
        out[0] = endpoint;
        out_count.* = 1;
        return 0;
    }
    var host_wide: [1024]u16 = undefined;
    const converted = __wide_text(imports, host, &host_wide) orelse return -2;
    defer __wide_text_release(imports, converted);
    var hints = std.mem.zeroes(Addrinfo);
    if (family_hint == 4) {
        hints.family = address_family_ipv4;
    } else {
        if (family_hint == 6) {
            hints.family = address_family_ipv6;
        }
    }
    hints.socket_type = socket_type_stream;
    hints.protocol = protocol_tcp;
    var list: ?*Addrinfo = null;
    const function = imported(GetAddrInfoFunction, imports, windows_index.GetAddrInfoW);
    const result = function(converted.text, null, &hints, &list);
    if (result != 0) {
        return __socket_resolve_error(result);
    }
    const entries = list orelse return -5;
    defer {
        const free_function = imported(FreeAddrInfoFunction, imports, windows_index.FreeAddrInfoW);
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
            address[0..@intCast(current.address_length)],
            @intCast(current.address_length),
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
// The datagram socket type and protocol datagram_open asks for, SOCK_DGRAM and
// IPPROTO_UDP.
//
pub const socket_type_datagram: i32 = 2;
pub const protocol_udp: i32 = 17;

//
// The Linux numbers of the reset errors a Windows receive reports after a datagram was
// sent to a port with no socket, ECONNRESET and ENETRESET, which datagram_receive skips
// as libuv skips WSAECONNRESET and WSAENETRESET.
//
pub const socket_error_connection_reset: i32 = 104;
pub const socket_error_network_reset: i32 = 102;

//
// The datagram socket options datagram_bind and datagram_set_option set on Windows:
// SO_BROADCAST, SO_SNDBUF and SO_RCVBUF at the socket level; IP_TTL, IP_MULTICAST_IF,
// IP_MULTICAST_TTL, IP_MULTICAST_LOOP, IP_ADD_MEMBERSHIP, IP_DROP_MEMBERSHIP,
// IP_ADD_SOURCE_MEMBERSHIP and IP_DROP_SOURCE_MEMBERSHIP at the IPv4 level; and
// IPV6_HOPLIMIT, which libuv sets for the unicast hop limit on Windows,
// IPV6_MULTICAST_IF, IPV6_MULTICAST_HOPS, IPV6_MULTICAST_LOOP, IPV6_ADD_MEMBERSHIP,
// IPV6_DROP_MEMBERSHIP, MCAST_JOIN_SOURCE_GROUP and MCAST_LEAVE_SOURCE_GROUP at the IPv6
// level.
//
pub const option_broadcast: i32 = 0x20;
pub const option_send_buffer: i32 = 0x1001;
pub const option_receive_buffer: i32 = 0x1002;
pub const option_ip_ttl: i32 = 4;
pub const option_ip_multicast_interface: i32 = 9;
pub const option_ip_multicast_ttl: i32 = 10;
pub const option_ip_multicast_loop: i32 = 11;
pub const option_ip_add_membership: i32 = 12;
pub const option_ip_drop_membership: i32 = 13;
pub const option_ip_add_source_membership: i32 = 15;
pub const option_ip_drop_source_membership: i32 = 16;
pub const option_ipv6_hop_limit: i32 = 21;
pub const option_ipv6_multicast_interface: i32 = 9;
pub const option_ipv6_multicast_hops: i32 = 10;
pub const option_ipv6_multicast_loop: i32 = 11;
pub const option_ipv6_add_membership: i32 = 12;
pub const option_ipv6_drop_membership: i32 = 13;
pub const option_join_source_group: i32 = 45;
pub const option_leave_source_group: i32 = 46;

//
// The size of the GROUP_SOURCE_REQ MCAST_JOIN_SOURCE_GROUP takes: the interface index,
// padding to the eight-byte alignment of SOCKADDR_STORAGE, and the group and the source
// as two 128-byte socket addresses.
//
pub const group_source_request_length: u32 = 264;

//
// Sets the socket option `option` at `level` on socket `handle` to the bytes of `value`,
// for the options whose value is not one integer, and returns zero or the negative errno
// that stopped it.
//
pub fn __datagram_set_bytes(
    imports: [*]const u64,
    handle: u64,
    level: i32,
    option: i32,
    value: []const u8,
) i32 {
    assert(handle != invalid_socket);
    assert(value.len > 0);
    const function = imported(SetsockoptFunction, imports, windows_index.setsockopt);
    return __socket_result(imports, function(handle, level, option, value.ptr, @intCast(value.len)));
}

//
// Opens a nonblocking datagram socket of `family` with WSASocketW and ioctlsocket, as
// platform.datagram_open describes.
//
pub fn datagram_open(imports: [*]const u64, family: u32) i64 {
    const start_result = __socket_start(imports);
    if (start_result != 0) {
        return start_result;
    }
    var kernel_family: i32 = address_family_ipv4;
    if (family == 6) {
        kernel_family = address_family_ipv6;
    } else {
        if (family != 4) {
            return -socket_error_family_not_supported;
        }
    }
    const flags = socket_flag_overlapped | socket_flag_no_inherit;
    const function = imported(WsaSocketFunction, imports, windows_index.WSASocketW);
    const handle = function(kernel_family, socket_type_datagram, protocol_udp, null, 0, flags);
    if (handle == invalid_socket) {
        return __socket_last_error(imports);
    }
    const setup_result = __socket_make_nonblocking(imports, handle);
    if (setup_result != 0) {
        const close_function = imported(ClosesocketFunction, imports, windows_index.closesocket);
        _ = close_function(handle);
        return setup_result;
    }
    assert(handle != invalid_socket);
    return @bitCast(handle);
}

//
// Binds the datagram socket `handle` with the options the flags ask for, as
// platform.datagram_bind describes: the reuse-port flag is ENOTSUP, the reuse-address
// flag sets SO_REUSEADDR, and an IPv6 socket bound without the IPv6-only flag has
// IPV6_V6ONLY turned off, with any error from that ignored as libuv ignores it.
//
pub fn datagram_bind(
    imports: [*]const u64,
    handle: i64,
    endpoint: *const platform.SocketEndpoint,
    flags: u32,
) i32 {
    if (flags & ~platform.datagram_bind_flags_all != 0) {
        return -socket_error_invalid_argument;
    }
    if (flags & platform.datagram_bind_reuse_port != 0) {
        return -socket_error_operation_not_supported;
    }
    if (flags & platform.datagram_bind_ipv6_only != 0 and endpoint.family != 6) {
        return -socket_error_invalid_argument;
    }
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var buffer: [socket_address_length]u8 = undefined;
    var length: u32 = 0;
    const address_error = __socket_address(endpoint, &buffer, &length);
    if (address_error != 0) {
        return -address_error;
    }
    if (flags & platform.datagram_bind_reuse_address != 0) {
        const result = __socket_set_option(
            imports,
            socket_handle,
            option_level_socket,
            option_reuse_address,
            1,
        );
        if (result != 0) {
            return result;
        }
    }
    if (endpoint.family == 6 and flags & platform.datagram_bind_ipv6_only == 0) {
        _ = __socket_set_option(imports, socket_handle, option_level_ipv6, option_ipv6_only, 0);
    }
    const function = imported(AddressFunction, imports, windows_index.bind);
    return __socket_result(imports, function(socket_handle, &buffer, @intCast(length)));
}

//
// Sends one datagram on `handle` with sendto, or with send to the connected address
// when `endpoint` is null, as platform.datagram_send describes.
//
pub fn datagram_send(
    imports: [*]const u64,
    handle: i64,
    bytes: []const u8,
    endpoint: ?*const platform.SocketEndpoint,
) i64 {
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var result: i32 = 0;
    if (endpoint) |destination| {
        var buffer: [socket_address_length]u8 = undefined;
        var length: u32 = 0;
        const address_error = __socket_address(destination, &buffer, &length);
        if (address_error != 0) {
            return -address_error;
        }
        const function = imported(SendtoFunction, imports, windows_index.sendto);
        result = function(socket_handle, bytes.ptr, @intCast(bytes.len), 0, &buffer, @intCast(length));
    } else {
        const function = imported(TransferFunction, imports, windows_index.send);
        result = function(socket_handle, @constCast(bytes.ptr), @intCast(bytes.len), 0);
    }
    if (result < 0) {
        return __socket_last_error(imports);
    }
    assert(@as(u64, @intCast(result)) <= bytes.len);
    return result;
}

//
// Receives one datagram on `handle` with recvfrom, skipping the reset reports a datagram
// to a closed port leaves, as platform.datagram_receive describes. At most a thousand
// reports are skipped in one call, so a flood of them returns EAGAIN for the loop to
// come back to instead of holding it.
//
pub fn datagram_receive(
    imports: [*]const u64,
    handle: i64,
    buffer: []u8,
    out: *platform.SocketEndpoint,
) i64 {
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    const function = imported(RecvfromFunction, imports, windows_index.recvfrom);
    var address: [socket_address_length]u8 = std.mem.zeroes([socket_address_length]u8);
    var attempts: u32 = 0;
    while (attempts < 1000) {
        var length: i32 = socket_address_length;
        const result = function(socket_handle, buffer.ptr, @intCast(buffer.len), 0, &address, &length);
        if (result >= 0) {
            assert(@as(u64, @intCast(result)) <= buffer.len);
            const used: u32 = @intCast(@max(0, @min(length, socket_address_length)));
            const endpoint_error = __socket_endpoint_from(&address, used, out);
            if (endpoint_error != 0) {
                return -endpoint_error;
            }
            return result;
        }
        const code = __socket_last_error(imports);
        if (code != -socket_error_connection_reset and code != -socket_error_network_reset) {
            return code;
        }
        attempts += 1;
    }
    return -socket_error_again;
}

//
// Disconnects the datagram socket `handle` with a connect to a zeroed address, as
// platform.datagram_disconnect describes and libuv does on Windows.
//
pub fn datagram_disconnect(imports: [*]const u64, handle: i64) i32 {
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    const address = std.mem.zeroes([socket_address_length]u8);
    const function = imported(AddressFunction, imports, windows_index.connect);
    return __socket_result(imports, function(socket_handle, &address, socket_address_length));
}

//
// Sets one integer option of the datagram socket `handle`, as
// platform.datagram_set_option describes, as the DWORD Windows takes.
//
pub fn datagram_set_option(
    imports: [*]const u64,
    handle: i64,
    ipv6: bool,
    option: platform.DatagramOption,
    value: i32,
) i32 {
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var level: i32 = option_level_ip;
    if (ipv6) {
        level = option_level_ipv6;
    }
    const name: i32 = switch (option) {
        .broadcast => option_broadcast,
        .ttl => if (ipv6) option_ipv6_hop_limit else option_ip_ttl,
        .multicast_ttl => if (ipv6) option_ipv6_multicast_hops else option_ip_multicast_ttl,
        .multicast_loop => if (ipv6) option_ipv6_multicast_loop else option_ip_multicast_loop,
    };
    if (option == .broadcast) {
        level = option_level_socket;
    }
    return __socket_set_option(imports, socket_handle, level, name, value);
}

//
// Reads or sets a buffer size of the datagram socket `handle`, as
// platform.datagram_buffer_size describes.
//
pub fn datagram_buffer_size(imports: [*]const u64, handle: i64, receive: bool, value: *i32) i32 {
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    var name = option_send_buffer;
    if (receive) {
        name = option_receive_buffer;
    }
    if (value.* == 0) {
        return __socket_get_option(imports, socket_handle, option_level_socket, name, value);
    }
    return __socket_set_option(imports, socket_handle, option_level_socket, name, value.*);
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
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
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
        return __datagram_set_bytes(imports, socket_handle, option_level_ip, name, request[0..8]);
    }
    @memcpy(request[0..16], &group.bytes);
    if (interface) |chosen| {
        std.mem.writeInt(u32, request[16..20], chosen.scope_id, .little);
    }
    var name = option_ipv6_drop_membership;
    if (join) {
        name = option_ipv6_add_membership;
    }
    return __datagram_set_bytes(imports, socket_handle, option_level_ipv6, name, request[0..20]);
}

//
// Joins or leaves a source-specific multicast group on `handle`, as
// platform.datagram_source_membership describes. Windows lays an ip_mreq_source out as
// the group, the source and the interface, four bytes each, and a GROUP_SOURCE_REQ as
// the interface index, padding, the group's socket address at byte 8 and the source's at
// byte 136.
//
pub fn datagram_source_membership(
    imports: [*]const u64,
    handle: i64,
    group: *const platform.SocketEndpoint,
    source: *const platform.SocketEndpoint,
    interface: ?*const platform.SocketEndpoint,
    join: bool,
) i32 {
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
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
        return __datagram_set_bytes(imports, socket_handle, option_level_ip, name, &request);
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
    return __datagram_set_bytes(imports, socket_handle, option_level_ipv6, name, &request);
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
    const socket_handle = __socket_handle(handle) orelse return -socket_error_bad_descriptor;
    if (interface.family == 4) {
        return __datagram_set_bytes(
            imports,
            socket_handle,
            option_level_ip,
            option_ip_multicast_interface,
            interface.bytes[0..4],
        );
    }
    var scope: [4]u8 = undefined;
    std.mem.writeInt(u32, &scope, interface.scope_id, .little);
    return __datagram_set_bytes(
        imports,
        socket_handle,
        option_level_ipv6,
        option_ipv6_multicast_interface,
        &scope,
    );
}


//
// The signature of CreateThread. The thread's function is passed as its address.
//
pub const CreateThreadFunction = *const fn (?*anyopaque, u64, u64, *anyopaque, u32, ?*u32) callconv(windows_call) u64;

//
// Makes the thread that makes a waiting read, as platform.start_waiting_read describes. When the
// system gives no thread, the read is done with the error that stopped it.
//
pub fn start_read_thread(read: *platform.WaitingRead) void {
    assert(read.thread == 0);
    const imports = read.platform.imports;
    const function = imported(CreateThreadFunction, imports, windows_index.CreateThread);
    read.thread = function(null, 0, @intFromPtr(&read_thread), read, 0, null);
    if (read.thread == 0) {
        read.failed = __file_last_error(imports);
        read.done = true;
    }
}

//
// What the thread of a waiting read runs: the read, whose result the main thread takes once the
// thread has ended. It touches nothing else of the program's.
//
fn read_thread(read: *platform.WaitingRead) callconv(windows_call) u32 {
    read.failed = platform.fd_read(read.platform, read.fd, &read.buffer, &read.count);
    return 0;
}

//
// The signature of CancelSynchronousIo.
//
pub const CancelSynchronousIoFunction = *const fn (u64) callconv(windows_call) i32;

//
// Calls off the read its thread makes, as platform.cancel_waiting_read describes. A thread that has
// not begun its read has nothing to cancel yet, so this asks again each millisecond until it ends.
//
pub fn cancel_read_thread(imports: [*]const u64, read: *platform.WaitingRead) void {
    assert(read.thread != 0);
    const cancel = imported(CancelSynchronousIoFunction, imports, windows_index.CancelSynchronousIo);
    const wait = imported(WaitForSingleObjectFunction, imports, windows_index.WaitForSingleObject);
    while (true) {
        _ = cancel(read.thread);
        if (wait(read.thread, 1) == 0) {
            break;
        }
    }
    _ = __file_close_handle(imports, read.thread);
    read.thread = 0;
}

//
// Waits for the threads of `reads`, as platform.wait_for_reads describes. With more than one, it
// looks at each in turn a millisecond at a time.
//
pub fn wait_for_read_threads(imports: [*]const u64, reads: []const *platform.WaitingRead, timeout_milliseconds: i32) void {
    const wait_function = imported(WaitForSingleObjectFunction, imports, windows_index.WaitForSingleObject);
    const infinite: u32 = 0xFFFFFFFF;
    var left = timeout_milliseconds;
    while (true) {
        var some_done = false;
        for (reads, 0..) |read, index| {
            if (!read.done) {
                var wait: u32 = 0;
                if (index == 0 and !some_done) {
                    if (reads.len == 1) {
                        wait = if (left < 0) infinite else @intCast(left);
                        left = 0;
                    } else if (left != 0) {
                        wait = 1;
                        left = if (left < 0) left else left - 1;
                    }
                }
                if (wait_function(read.thread, wait) != 0) {
                    continue;
                }
                _ = __file_close_handle(imports, read.thread);
                read.thread = 0;
                read.done = true;
            }
            some_done = true;
        }
        if (some_done or left == 0) {
            return;
        }
    }
}

test {
    _ = @import("platform-windows.test.zig");
    _ = @import("platform-windows-system.test.zig");
    _ = @import("platform-windows-files.test.zig");
    _ = @import("platform-windows-child.test.zig");
    _ = @import("platform-windows-sockets.test.zig");
    _ = @import("platform-windows-datagram.test.zig");
}
