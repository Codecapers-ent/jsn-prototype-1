//
// Tests the system, memory, environment, version and process functions of
// platform-windows.zig through a stand-in imports table, so each wrapper's handling of
// Windows answers runs without Windows.
//

const std = @import("std");
const platform = @import("platform.zig");
const platform_windows = @import("platform-windows.zig");
const fakes = @import("platform-fakes.test.zig");

const testing = std.testing;
const index = platform.windows_index;

//
// Returns a stand-in table for the Windows imports with VirtualAlloc and VirtualFree giving
// real memory, after clearing the stand-ins.
//
pub fn windows_table() [platform.windows_imports.len]u64 {
    fakes.reset();
    fakes.handlers[index.VirtualAlloc] = virtual_alloc;
    fakes.handlers[index.VirtualFree] = virtual_free;
    fakes.handlers[index.VirtualProtect] = fakes.succeed;
    return fakes.table(platform.windows_imports.len, platform_windows.windows_call);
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
// The mappings VirtualAlloc gave, by address, so VirtualFree can give them back.
//
var mapped_addresses: [128]u64 = @splat(0);
var mapped_lengths: [128]u64 = @splat(0);

//
// Maps zeroed memory of the asked length, as VirtualAlloc does.
//
fn virtual_alloc(arguments: *const fakes.Arguments) u64 {
    const length = arguments[1];
    const memory = mapping_allocator.alignedAlloc(u8, mapping_alignment, length) catch return 0;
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

//
// Gives back a mapping VirtualAlloc gave.
//
fn virtual_free(arguments: *const fakes.Arguments) u64 {
    for (&mapped_addresses, &mapped_lengths) |*address, *mapped_length| {
        if (address.* == arguments[0]) {
            const memory: [*]u8 = @ptrFromInt(address.*);
            mapping_allocator.free(@as([]align(mapping_alignment.toByteUnits()) u8, @alignCast(memory[0..mapped_length.*])));
            address.* = 0;
            return 1;
        }
    }
    unreachable;
}

//
// The bytes WriteFile took and how many it takes a call, zero to refuse.
//
var written_bytes: [64]u8 = undefined;
var written_count: usize = 0;
var write_limit: u32 = 0;

//
// Takes up to write_limit bytes, as WriteFile does.
//
fn write_file(arguments: *const fakes.Arguments) u64 {
    const length: u32 = @intCast(arguments[2]);
    const taken = @min(length, write_limit);
    const source = fakes.many(u8, arguments[1]);
    @memcpy(written_bytes[written_count .. written_count + taken], source[0..taken]);
    written_count += taken;
    fakes.pointer(u32, arguments[3]).* = taken;
    return @intFromBool(taken > 0);
}

test "standard handles, writes, memory, clocks and randomness call through the imports" {
    var imports = windows_table();
    fakes.handlers[index.GetStdHandle] = struct {
        fn get(arguments: *const fakes.Arguments) u64 {
            return arguments[0] & 0xFF;
        }
    }.get;
    try testing.expectEqual(@as(u64, 0xF6), platform_windows.standard_handle(&imports, .standard_input));
    try testing.expectEqual(@as(u64, 0xF5), platform_windows.standard_handle(&imports, .standard_output));
    try testing.expectEqual(@as(u64, 0xF4), platform_windows.standard_handle(&imports, .standard_error));

    fakes.handlers[index.WriteFile] = write_file;
    written_count = 0;
    write_limit = 3;
    try testing.expectEqual(0, platform_windows.write(&imports, 7, "hello"));
    try testing.expectEqualStrings("hello", written_bytes[0..written_count]);
    try testing.expectEqual(@as(u32, 2), fakes.calls[index.WriteFile]);
    write_limit = 0;
    fakes.results[index.GetLastError] = 232;
    try testing.expectEqual(-4047, platform_windows.write(&imports, 7, "x"));
    try testing.expectEqual(@as(u32, 2), fakes.calls[index.Sleep]);

    const memory = platform_windows.map(&imports, 4096).?;
    try testing.expectEqual(@as(u8, 0), memory[4095]);
    try testing.expect(platform_windows.protect_none(&imports, memory, 4096));
    platform_windows.unmap(&imports, memory);
    const scratch = platform_windows.map_scratch(&imports, 65536).?;
    platform_windows.unmap(&imports, scratch);

    fakes.handlers[index.QueryPerformanceCounter] = struct {
        fn counter(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(i64, arguments[0]).* = 3_000_000;
            return 1;
        }
    }.counter;
    fakes.handlers[index.QueryPerformanceFrequency] = struct {
        fn frequency(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(i64, arguments[0]).* = 10_000_000;
            return 1;
        }
    }.frequency;
    try testing.expectEqual(@as(u64, 300_000_000), platform_windows.monotonic_nanoseconds(&imports));
    fakes.handlers[index.GetSystemTimePreciseAsFileTime] = struct {
        fn now(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(u64, arguments[0]).* = 116_444_736_000_000_000 + 15;
            return 0;
        }
    }.now;
    try testing.expectEqual(@as(u64, 1500), platform_windows.wall_clock_nanoseconds(&imports));
    platform_windows.sleep(&imports, 2_500_000);
    try testing.expectEqual(@as(u64, 3), fakes.latest[index.Sleep][0] & 0xFFFF_FFFF);

    fakes.handlers[index.ProcessPrng] = struct {
        fn fill(arguments: *const fakes.Arguments) u64 {
            @memset(fakes.many(u8, arguments[0])[0..arguments[1]], 0xAB);
            return 1;
        }
    }.fill;
    var random: [4]u8 = undefined;
    platform_windows.fill_random(&imports, &random);
    try testing.expectEqualSlices(u8, &.{ 0xAB, 0xAB, 0xAB, 0xAB }, &random);
}

//
// The time zone the fake GetDynamicTimeZoneInformation gives, and the registry's list of zones
// the search by name reads: their key, their name in the machine's language and their bias.
//
var time_zone: platform_windows.DynamicTimeZoneInformation = undefined;
var time_zone_fails = false;
var region_length: u64 = 3;

const registry_zones = [_]struct { key: []const u8, name: []const u8, bias: i32 }{
    .{ .key = "E. Australia Standard Time", .name = "Shared name", .bias = -600 },
    .{ .key = "Tasmania Standard Time", .name = "Shared name", .bias = -601 },
};

fn get_time_zone(arguments: *const fakes.Arguments) u64 {
    if (time_zone_fails) {
        return platform_windows.time_zone_id_invalid;
    }
    fakes.pointer(platform_windows.DynamicTimeZoneInformation, arguments[0]).* = time_zone;
    return 1;
}

fn get_geo_info(arguments: *const fakes.Arguments) u64 {
    _ = fakes.store_wide(arguments[2], "AU");
    return region_length;
}

fn reg_open_key(arguments: *const fakes.Arguments) u64 {
    var buffer: [128]u8 = undefined;
    const name = fakes.wide_text(arguments[1], &buffer);
    for (registry_zones, 0..) |zone, position| {
        if (std.mem.eql(u8, zone.key, name)) {
            fakes.pointer(u64, arguments[4]).* = 101 + position;
            return 0;
        }
    }
    fakes.pointer(u64, arguments[4]).* = 100;
    return 0;
}

fn reg_query_info_key(arguments: *const fakes.Arguments) u64 {
    fakes.pointer(u32, arguments[4]).* = registry_zones.len;
    return 0;
}

fn reg_enum_key(arguments: *const fakes.Arguments) u64 {
    _ = fakes.store_wide(arguments[2], registry_zones[@as(u32, @truncate(arguments[1]))].key);
    return 0;
}

fn reg_query_value(arguments: *const fakes.Arguments) u64 {
    const zone = registry_zones[arguments[0] - 101];
    var buffer: [8]u8 = undefined;
    if (std.mem.eql(u8, fakes.wide_text(arguments[1], &buffer), "Std")) {
        fakes.pointer(u32, arguments[3]).* = platform_windows.registry_value_string;
        _ = fakes.store_wide(arguments[4], zone.name);
    } else {
        fakes.pointer(platform_windows.RegistryTimeZone, arguments[4]).bias = zone.bias;
    }
    return 0;
}

//
// Puts ASCII text in a wide field of the time zone.
//
fn set_wide(field: []u16, text: []const u8) void {
    @memset(field, 0);
    for (text, 0..) |byte, position| {
        field[position] = byte;
    }
}

test "the machine's time zone" {
    var imports = windows_table();
    fakes.handlers[index.GetDynamicTimeZoneInformation] = get_time_zone;
    fakes.handlers[index.GetGeoInfoW] = get_geo_info;
    fakes.handlers[index.RegOpenKeyExW] = reg_open_key;
    fakes.handlers[index.RegQueryInfoKeyW] = reg_query_info_key;
    fakes.handlers[index.RegEnumKeyExW] = reg_enum_key;
    fakes.handlers[index.RegQueryValueExW] = reg_query_value;
    var buffer: [384]u8 = undefined;

    time_zone = std.mem.zeroes(platform_windows.DynamicTimeZoneInformation);
    time_zone.bias = -600;
    set_wide(&time_zone.key_name, "E. Australia Standard Time");
    time_zone_fails = false;
    const named = platform_windows.machine_time_zone(&imports, &buffer);
    try testing.expectEqualStrings("E. Australia Standard Time", named.name.windows);
    try testing.expectEqual(@as(i32, 36_000), named.offset_seconds);

    // Daylight saving time turned off gives a zone of the Etc area.
    time_zone.daylight_disabled = 1;
    try testing.expectEqualStrings("Etc/GMT-10", platform_windows.machine_time_zone(&imports, &buffer).name.id);
    time_zone.bias = 180;
    try testing.expectEqualStrings("Etc/GMT+3", platform_windows.machine_time_zone(&imports, &buffer).name.id);
    time_zone.bias = 0;
    try testing.expectEqualStrings("Etc/UTC", platform_windows.machine_time_zone(&imports, &buffer).name.id);
    time_zone.bias = -570;
    try testing.expectEqualStrings("E. Australia Standard Time", platform_windows.machine_time_zone(&imports, &buffer).name.windows);

    // A remote desktop client that sent no key name: the registry's zone with the same name in
    // the machine's language and the same bias.
    time_zone = std.mem.zeroes(platform_windows.DynamicTimeZoneInformation);
    time_zone.bias = -601;
    set_wide(&time_zone.standard_name, "Shared name");
    try testing.expectEqualStrings("Tasmania Standard Time", platform_windows.machine_time_zone(&imports, &buffer).name.windows);
    set_wide(&time_zone.standard_name, "Another name");
    try testing.expectEqualStrings("", platform_windows.machine_time_zone(&imports, &buffer).name.windows);

    time_zone_fails = true;
    try testing.expect(platform_windows.machine_time_zone(&imports, &buffer).name == .unknown);

    region_length = 3;
    try testing.expectEqualStrings("AU", &platform_windows.user_region(&imports).?);
    region_length = 0;
    try testing.expect(platform_windows.user_region(&imports) == null);
}

//
// The environment the GetEnvironmentVariableW stand-in answers from: NAME=value pairs.
//
const environment = [_][2][]const u8{
    .{ "PATH", "C:\\bin" },
    .{ "EMPTY", "" },
    .{ "USERPROFILE", "C:\\Users\\ada" },
    .{ "HOMEDRIVE", "D:" },
    .{ "HOMEPATH", "\\home" },
};

//
// Names the GetEnvironmentVariableW stand-in treats as unset, so user_info falls back.
//
var unset_profile = false;
var environment_error: u32 = 203;

fn get_environment_variable(arguments: *const fakes.Arguments) u64 {
    var name_buffer: [64]u8 = undefined;
    const name = fakes.wide_text(arguments[0], &name_buffer);
    for (environment) |entry| {
        if (!std.mem.eql(u8, entry[0], name)) {
            continue;
        }
        if (unset_profile and std.mem.eql(u8, name, "USERPROFILE")) {
            break;
        }
        if (entry[1].len == 0) {
            environment_error = 0;
            return 0;
        }
        return fakes.store_wide(arguments[1], entry[1]);
    }
    environment_error = 203;
    return 0;
}

fn get_last_error(_: *const fakes.Arguments) u64 {
    return environment_error;
}

test "environment variables, host name and the current directory" {
    var imports = windows_table();
    fakes.handlers[index.GetEnvironmentVariableW] = get_environment_variable;
    fakes.handlers[index.GetLastError] = get_last_error;
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("C:\\bin", platform_windows.environment_variable(&imports, "PATH", &buffer).?);
    try testing.expectEqualStrings("", platform_windows.environment_variable(&imports, "EMPTY", &buffer).?);
    try testing.expect(platform_windows.environment_variable(&imports, "NOPE", &buffer) == null);
    try testing.expect(platform_windows.environment_variable(&imports, "\xff", &buffer) == null);
    try testing.expectEqual(@as(i32, 203), platform_windows.last_error(&imports));

    fakes.handlers[index.GetComputerNameExW] = struct {
        fn name(arguments: *const fakes.Arguments) u64 {
            _ = fakes.store_wide(arguments[1], "builder");
            return 1;
        }
    }.name;
    try testing.expectEqualStrings("builder", platform_windows.host_name(&imports, &buffer).?);
    fakes.handlers[index.GetComputerNameExW] = null;
    try testing.expect(platform_windows.host_name(&imports, &buffer) == null);

    fakes.handlers[index.GetCurrentDirectoryW] = struct {
        fn directory(arguments: *const fakes.Arguments) u64 {
            return fakes.store_wide(arguments[1], "C:\\work");
        }
    }.directory;
    try testing.expectEqualStrings("C:\\work", platform_windows.current_directory(&imports, &buffer).?);
    fakes.handlers[index.GetCurrentDirectoryW] = null;
    try testing.expect(platform_windows.current_directory(&imports, &buffer) == null);
    fakes.results[index.GetCurrentProcessId] = 4321;
    try testing.expectEqual(@as(u32, 4321), platform_windows.process_id(&imports));
}

//
// Answers RtlGetVersion with 10.0.26100, or fails when version_fails is set.
//
var version_fails = false;

fn rtl_get_version(arguments: *const fakes.Arguments) u64 {
    if (version_fails) {
        return 0xC0000001;
    }
    const info = fakes.pointer(platform_windows.OsVersionInfo, arguments[0]);
    info.major_version = 10;
    info.minor_version = 0;
    info.build_number = 26100;
    return 0;
}

//
// Answers RegGetValueW with a product name, a processor name and a speed, or fails for any
// other value or when registry_fails is set.
//
var registry_fails = false;

fn reg_get_value(arguments: *const fakes.Arguments) u64 {
    if (registry_fails) {
        return 2;
    }
    var value_buffer: [64]u8 = undefined;
    const value_name = fakes.wide_text(arguments[2], &value_buffer);
    const length = fakes.pointer(u32, arguments[6]);
    if (std.mem.eql(u8, value_name, "ProductName")) {
        length.* = 2 * (1 + fakes.store_wide(arguments[5], "Windows 11 Pro"));
        return 0;
    }
    if (std.mem.eql(u8, value_name, "ProcessorNameString")) {
        length.* = 2 * (1 + fakes.store_wide(arguments[5], "Test CPU"));
        return 0;
    }
    if (std.mem.eql(u8, value_name, "~MHz")) {
        fakes.pointer(u32, arguments[5]).* = 3200;
        return 0;
    }
    return 2;
}

test "versions, registry values, machine names and memory" {
    var imports = windows_table();
    fakes.handlers[index.RtlGetVersion] = rtl_get_version;
    fakes.handlers[index.RegGetValueW] = reg_get_value;
    version_fails = false;
    registry_fails = false;
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("10.0.26100", platform_windows.system_release(&imports, &buffer).?);
    try testing.expectEqualStrings("Windows 11 Pro", platform_windows.system_version(&imports, &buffer).?);
    registry_fails = true;
    try testing.expectEqualStrings("Windows 10.0.26100", platform_windows.system_version(&imports, &buffer).?);
    version_fails = true;
    try testing.expect(platform_windows.system_release(&imports, &buffer) == null);
    try testing.expect(platform_windows.system_version(&imports, &buffer) == null);
    registry_fails = false;
    var wide: [8]u16 = undefined;
    try testing.expect(platform_windows.registry_string(&imports, "K", "Nope", &wide) == null);
    try testing.expect(platform_windows.registry_dword(&imports, "K", "Nope") == null);
    try testing.expectEqual(@as(?u32, 3200), platform_windows.registry_dword(&imports, "K", "~MHz"));
    const long_name = "x" ** 300;
    try testing.expect(platform_windows.registry_string(&imports, long_name, "v", &wide) == null);
    try testing.expect(platform_windows.registry_dword(&imports, long_name, "v") == null);

    const architectures = [_]struct { code: u16, name: []const u8 }{
        .{ .code = 9, .name = "x86_64" },
        .{ .code = 12, .name = "arm64" },
        .{ .code = 0, .name = "x86" },
        .{ .code = 5, .name = "arm" },
        .{ .code = 6, .name = "ia64" },
        .{ .code = 99, .name = "unknown" },
    };
    for (architectures) |architecture| {
        machine_architecture = architecture.code;
        fakes.handlers[index.GetSystemInfo] = system_info;
        try testing.expectEqualStrings(architecture.name, platform_windows.machine_name(&imports, &buffer).?);
    }

    fakes.handlers[index.GlobalMemoryStatusEx] = struct {
        fn status(arguments: *const fakes.Arguments) u64 {
            const memory = fakes.pointer(platform_windows.MemoryStatusEx, arguments[0]);
            memory.total_physical = 8 << 30;
            memory.available_physical = 3 << 30;
            return 1;
        }
    }.status;
    try testing.expectEqual(@as(u64, 8 << 30), platform_windows.total_memory(&imports));
    try testing.expectEqual(@as(u64, 3 << 30), platform_windows.free_memory(&imports));
    fakes.handlers[index.GlobalMemoryStatusEx] = null;
    try testing.expectEqual(@as(u64, 0), platform_windows.total_memory(&imports));
    try testing.expectEqual(@as(u64, 0), platform_windows.free_memory(&imports));
    fakes.results[index.GetTickCount64] = 2500;
    try testing.expectEqual(@as(f64, 2.5), platform_windows.uptime_seconds(&imports));
    try testing.expectEqual([3]f64{ 0, 0, 0 }, platform_windows.load_average(&imports));
}

//
// The architecture and processor count the GetSystemInfo stand-in reports.
//
var machine_architecture: u16 = 9;
var machine_processors: u32 = 0;

fn system_info(arguments: *const fakes.Arguments) u64 {
    const info = fakes.pointer(platform_windows.SystemInfo, arguments[0]);
    info.architecture = machine_architecture;
    info.number_of_processors = machine_processors;
    return 0;
}

//
// Answers NtQuerySystemInformation with two processors' times, or fails when
// performance_fails is set.
//
var performance_fails = false;

fn query_system_information(arguments: *const fakes.Arguments) u64 {
    if (performance_fails) {
        return 0xC0000004;
    }
    const entries = fakes.many(platform_windows.ProcessorPerformance, arguments[1]);
    entries[0] = std.mem.zeroes(platform_windows.ProcessorPerformance);
    entries[0].idle_time = 50_000;
    entries[0].kernel_time = 80_000;
    entries[0].user_time = 120_000;
    entries[0].interrupt_time = 10_000;
    entries[1] = std.mem.zeroes(platform_windows.ProcessorPerformance);
    entries[1].idle_time = 90_000;
    entries[1].kernel_time = 20_000;
    fakes.pointer(u32, arguments[3]).* = 2 * @sizeOf(platform_windows.ProcessorPerformance);
    return 0;
}

test "processor counts and processor information" {
    var imports = windows_table();
    fakes.handlers[index.GetSystemInfo] = system_info;
    fakes.results[index.GetActiveProcessorCount] = 0;
    machine_processors = 0;
    try testing.expectEqual(@as(u32, 1), platform_windows.available_parallelism(&imports));
    machine_processors = 6;
    try testing.expectEqual(@as(u32, 6), platform_windows.available_parallelism(&imports));
    fakes.results[index.GetActiveProcessorCount] = 2;
    try testing.expectEqual(@as(u32, 2), platform_windows.available_parallelism(&imports));

    fakes.handlers[index.RegGetValueW] = reg_get_value;
    fakes.handlers[index.NtQuerySystemInformation] = query_system_information;
    registry_fails = false;
    performance_fails = false;
    var infos: [4]platform.CpuInfo = undefined;
    try testing.expectEqual(@as(u32, 2), platform_windows.cpu_infos(&imports, &infos));
    try testing.expectEqualStrings("Test CPU", infos[0].model[0..infos[0].model_length]);
    try testing.expectEqual(@as(u32, 3200), infos[0].speed_mhz);
    try testing.expectEqual(@as(u64, 12), infos[0].times.user);
    try testing.expectEqual(@as(u64, 3), infos[0].times.system);
    try testing.expectEqual(@as(u64, 5), infos[0].times.idle);
    try testing.expectEqual(@as(u64, 1), infos[0].times.interrupt);
    try testing.expectEqual(@as(u64, 0), infos[1].times.system);
    registry_fails = true;
    performance_fails = true;
    var one: [1]platform.CpuInfo = undefined;
    try testing.expectEqual(@as(u32, 1), platform_windows.cpu_infos(&imports, &one));
    try testing.expectEqualStrings("unknown", one[0].model[0..one[0].model_length]);
    try testing.expectEqual(@as(u32, 0), one[0].speed_mhz);
}

//
// Builds a GetAdaptersAddresses answer in the buffer it is given: an adapter that is up with
// an IPv4 and an IPv6 address and a friendly name, a loopback adapter that is up with only
// an adapter name and an address of another family, and an adapter that is down. The first
// call reports the buffer too small when adapters_too_small is set.
//
var adapters_too_small = false;
var adapters_fail = false;

fn write_pointer(base: [*]u8, offset: usize, address: u64) void {
    std.mem.writeInt(u64, base[offset..][0..8], address, .little);
}

fn get_adapters_addresses(arguments: *const fakes.Arguments) u64 {
    if (adapters_fail) {
        return 87;
    }
    if (adapters_too_small) {
        adapters_too_small = false;
        return 111;
    }
    const base = fakes.many(u8, arguments[3]);
    const first = base;
    const second = base + 512;
    const third = base + 1024;
    const unicast_four = base + 2048;
    const unicast_six = base + 2112;
    const unicast_other = base + 2176;
    const address_four = base + 2304;
    const address_six = base + 2368;
    const address_other = base + 2432;
    const friendly = base + 2560;
    const adapter_name = base + 2688;
    write_pointer(first, 8, @intFromPtr(second));
    std.mem.writeInt(i32, first[104..108], 1, .little);
    std.mem.writeInt(u32, first[100..104], 6, .little);
    std.mem.writeInt(u32, first[88..92], 6, .little);
    @memcpy(first[80..86], &[_]u8{ 0x02, 0x42, 0xAC, 0x11, 0x00, 0x02 });
    write_pointer(first, 24, @intFromPtr(unicast_four));
    _ = fakes.store_wide(@intFromPtr(friendly), "Ethernet");
    write_pointer(first, 72, @intFromPtr(friendly));
    write_pointer(unicast_four, 8, @intFromPtr(unicast_six));
    write_pointer(unicast_four, 16, @intFromPtr(address_four));
    unicast_four[56] = 24;
    std.mem.writeInt(u16, address_four[0..2], 2, .little);
    @memcpy(address_four[4..8], &[_]u8{ 192, 168, 1, 20 });
    write_pointer(unicast_six, 16, @intFromPtr(address_six));
    unicast_six[56] = 200;
    std.mem.writeInt(u16, address_six[0..2], 23, .little);
    address_six[8] = 0xfe;
    address_six[9] = 0x80;
    address_six[23] = 1;
    std.mem.writeInt(u32, address_six[24..28], 5, .little);
    write_pointer(second, 8, @intFromPtr(third));
    std.mem.writeInt(i32, second[104..108], 1, .little);
    std.mem.writeInt(u32, second[100..104], 24, .little);
    write_pointer(second, 24, @intFromPtr(unicast_other));
    @memcpy(adapter_name[0..3], "lo0");
    write_pointer(second, 16, @intFromPtr(adapter_name));
    write_pointer(unicast_other, 8, @intFromPtr(unicast_four + 1536));
    write_pointer(unicast_other, 16, @intFromPtr(address_other));
    std.mem.writeInt(u16, address_other[0..2], 17, .little);
    std.mem.writeInt(i32, third[104..108], 2, .little);
    const extra = unicast_four + 1536;
    write_pointer(extra, 16, @intFromPtr(address_four));
    extra[56] = 40;
    return 0;
}

test "network addresses walk the adapter list" {
    var imports = windows_table();
    fakes.handlers[index.GetAdaptersAddresses] = get_adapters_addresses;
    adapters_too_small = true;
    adapters_fail = false;
    var addresses: [8]platform.NetworkAddress = undefined;
    const count = platform_windows.network_addresses(&imports, &addresses);
    try testing.expectEqual(@as(u32, 3), count);
    try testing.expectEqualStrings("Ethernet", addresses[0].interface_name[0..addresses[0].interface_name_length]);
    try testing.expectEqualStrings("192.168.1.20", addresses[0].address[0..addresses[0].address_length]);
    try testing.expectEqualStrings("255.255.255.0", addresses[0].netmask[0..addresses[0].netmask_length]);
    try testing.expectEqualStrings("02:42:ac:11:00:02", addresses[0].mac[0..17]);
    try testing.expect(!addresses[0].internal);
    try testing.expectEqual(platform.AddressFamily.ipv6, addresses[1].family);
    try testing.expectEqual(@as(u32, 5), addresses[1].scope_id);
    try testing.expectEqualStrings("fe80::1", addresses[1].address[0..addresses[1].address_length]);
    try testing.expectEqualStrings("lo0", addresses[2].interface_name[0..addresses[2].interface_name_length]);
    try testing.expect(addresses[2].internal);
    try testing.expectEqualStrings("255.255.255.255", addresses[2].netmask[0..addresses[2].netmask_length]);
    var one: [1]platform.NetworkAddress = undefined;
    try testing.expectEqual(@as(u32, 1), platform_windows.network_addresses(&imports, &one));
    adapters_fail = true;
    try testing.expectEqual(@as(u32, 0), platform_windows.network_addresses(&imports, &addresses));
}

fn get_user_name(arguments: *const fakes.Arguments) u64 {
    _ = fakes.store_wide(arguments[0], "ada");
    return 1;
}

test "user information, priorities and process handles" {
    var imports = windows_table();
    fakes.handlers[index.GetEnvironmentVariableW] = get_environment_variable;
    fakes.handlers[index.GetLastError] = get_last_error;
    fakes.handlers[index.GetUserNameW] = get_user_name;
    var user: platform.UserInfo = undefined;
    unset_profile = false;
    try testing.expect(platform_windows.user_info(&imports, &user));
    try testing.expectEqualStrings("ada", user.username[0..user.username_length]);
    try testing.expectEqualStrings("C:\\Users\\ada", user.home_directory[0..user.home_directory_length]);
    try testing.expectEqual(@as(i64, -1), user.uid);
    unset_profile = true;
    try testing.expect(platform_windows.user_info(&imports, &user));
    try testing.expectEqualStrings("D:\\home", user.home_directory[0..user.home_directory_length]);
    unset_profile = false;
    fakes.handlers[index.GetUserNameW] = null;
    try testing.expect(!platform_windows.user_info(&imports, &user));

    fakes.results[index.GetCurrentProcess] = 0xFFFF_FFFF_FFFF_FFFF;
    const current = platform_windows.process_handle(&imports, 0, 0).?;
    try testing.expect(!current.must_close);
    try testing.expect(platform_windows.process_handle(&imports, 1 << 40, 0) == null);
    fakes.results[index.OpenProcess] = 0;
    try testing.expect(platform_windows.process_handle(&imports, 12, 0) == null);
    fakes.results[index.OpenProcess] = 900;
    const opened = platform_windows.process_handle(&imports, 12, 0).?;
    try testing.expect(opened.must_close);
    platform_windows.close_process_handle(&imports, opened);
    platform_windows.close_process_handle(&imports, current);
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.CloseHandle]);

    fakes.results[index.GetPriorityClass] = platform_windows.below_normal_priority_class;
    try testing.expectEqual(platform.PriorityResult{ .value = 10 }, platform_windows.priority_of(&imports, 12));
    fakes.results[index.GetPriorityClass] = 0;
    environment_error = 5;
    try testing.expectEqual(platform.PriorityResult{ .system_error = 5 }, platform_windows.priority_of(&imports, 0));
    fakes.results[index.OpenProcess] = 0;
    try testing.expectEqual(platform.PriorityResult{ .system_error = 5 }, platform_windows.priority_of(&imports, 12));
    try testing.expectEqual(@as(?i32, 5), platform_windows.set_priority(&imports, 12, 0));
    try testing.expectEqual(@as(?i32, 87), platform_windows.set_priority(&imports, 0, 40));
    fakes.results[index.SetPriorityClass] = 1;
    try testing.expectEqual(@as(?i32, null), platform_windows.set_priority(&imports, 0, -20));
    fakes.results[index.SetPriorityClass] = 0;
    try testing.expectEqual(@as(?i32, 5), platform_windows.set_priority(&imports, 0, -20));
}

//
// The command line the GetCommandLineW stand-in answers with, in UTF-16 with a zero unit.
//
var command_line: [64]u16 = undefined;

fn get_command_line(_: *const fakes.Arguments) u64 {
    _ = fakes.store_wide(@intFromPtr(&command_line), "C:\\jsn.exe \"two words\" last");
    return @intFromPtr(&command_line);
}

//
// The environment block the GetEnvironmentStringsW stand-in answers with: a drive entry
// that starts with '=', then two variables, each with a zero unit, and a zero unit to end.
//
var environment_block: [64]u16 = undefined;

fn get_environment_strings(_: *const fakes.Arguments) u64 {
    const entries = [_][]const u8{ "=C:=C:\\", "A=1", "B=two" };
    var position: usize = 0;
    for (entries) |entry| {
        position += fakes.store_wide(@intFromPtr(&environment_block[position]), entry) + 1;
    }
    environment_block[position] = 0;
    return @intFromPtr(&environment_block);
}

test "command line, environment block, executable path and parent" {
    var imports = windows_table();
    fakes.handlers[index.GetCommandLineW] = get_command_line;
    try testing.expectEqual(@as(u32, 3), platform_windows.argument_count(&imports));
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("two words", platform_windows.argument_at(&imports, 1, &buffer).?);
    try testing.expect(platform_windows.argument_at(&imports, 5, &buffer) == null);
    var tiny: [2]u8 = undefined;
    try testing.expect(platform_windows.argument_at(&imports, 2, &tiny) == null);
    fakes.handlers[index.GetCommandLineW] = null;
    try testing.expectEqual(@as(usize, 0), platform_windows.current_command_line(&imports).len);

    fakes.handlers[index.GetEnvironmentStringsW] = get_environment_strings;
    fakes.results[index.FreeEnvironmentStringsW] = 1;
    try testing.expectEqual(@as(u32, 2), platform_windows.environment_count(&imports));
    try testing.expectEqualStrings("B=two", platform_windows.environment_at(&imports, 1, &buffer).?);
    try testing.expect(platform_windows.environment_at(&imports, 2, &buffer) == null);
    fakes.handlers[index.GetEnvironmentStringsW] = null;
    try testing.expectEqual(@as(u32, 0), platform_windows.environment_count(&imports));
    try testing.expect(platform_windows.environment_at(&imports, 0, &buffer) == null);

    fakes.results[index.SetEnvironmentVariableW] = 1;
    try testing.expect(platform_windows.set_environment(&imports, "A", "2"));
    try testing.expect(platform_windows.set_environment(&imports, "A", null));
    try testing.expect(!platform_windows.set_environment(&imports, "A\x00", "2"));
    try testing.expect(!platform_windows.set_environment(&imports, "A", "\xff"));
    const long_value = "v" ** 5000;
    try testing.expect(platform_windows.set_environment(&imports, "A", long_value));
    var wide: [4]u16 = undefined;
    try testing.expect(platform_windows.__wide_text(&imports, "\xff\xff\xff\xff\xff", &wide) == null);

    fakes.handlers[index.GetModuleFileNameW] = struct {
        fn name(arguments: *const fakes.Arguments) u64 {
            return fakes.store_wide(arguments[1], "C:\\bin\\app.exe");
        }
    }.name;
    try testing.expectEqualStrings("C:\\bin\\app.exe", platform_windows.executable_path(&imports, &buffer).?);
    fakes.handlers[index.GetModuleFileNameW] = null;
    try testing.expect(platform_windows.executable_path(&imports, &buffer) == null);

    fakes.handlers[index.NtQueryInformationProcess] = struct {
        fn query(arguments: *const fakes.Arguments) u64 {
            std.mem.writeInt(u64, fakes.many(u8, arguments[2])[40..48], 777, .little);
            return 0;
        }
    }.query;
    try testing.expectEqual(@as(u32, 777), platform_windows.parent_process_id(&imports));
    fakes.handlers[index.NtQueryInformationProcess] = null;
    fakes.results[index.NtQueryInformationProcess] = 0xC0000005;
    try testing.expectEqual(@as(u32, 0), platform_windows.parent_process_id(&imports));
}

//
// Answers GetExitCodeProcess with exit_code, or fails when it is null.
//
var exit_code: ?u32 = null;

fn get_exit_code_process(arguments: *const fakes.Arguments) u64 {
    const code = exit_code orelse return 0;
    fakes.pointer(u32, arguments[1]).* = code;
    return 1;
}

test "directories, signals, kills and resource use" {
    var imports = windows_table();
    fakes.handlers[index.GetLastError] = get_last_error;
    fakes.results[index.SetCurrentDirectoryW] = 1;
    fakes.handlers[index.GetCurrentDirectoryW] = struct {
        fn get(arguments: *const fakes.Arguments) u64 {
            return fakes.store_wide(arguments[1], "c:\\work");
        }
    }.get;
    try testing.expectEqual(@as(?i32, null), platform_windows.change_directory(&imports, "C:\\"));
    // The drive's hidden variable, =C:, follows.
    try testing.expectEqual(1, fakes.calls[index.SetEnvironmentVariableW]);
    fakes.results[index.SetCurrentDirectoryW] = 0;
    environment_error = 3;
    try testing.expectEqual(@as(?i32, 2), platform_windows.change_directory(&imports, "C:\\nope"));
    try testing.expectEqual(@as(?i32, 2), platform_windows.change_directory(&imports, "a\x00"));
    const errors = [_][2]i32{
        .{ 5, 1 },   .{ 6, 9 },   .{ 32, 16 }, .{ 80, 17 },  .{ 87, 22 },
        .{ 112, 28 }, .{ 145, 39 }, .{ 206, 38 }, .{ 267, 20 }, .{ 999, 999 },
    };
    for (errors) |pair| {
        try testing.expectEqual(pair[1], platform_windows.errno_of_windows_error(pair[0]));
    }
    try testing.expectEqual(@as(i32, 3), platform_windows.kill_errno_of_windows_error(87));
    try testing.expectEqual(@as(i32, 1), platform_windows.kill_errno_of_windows_error(5));

    try testing.expectEqual(@as(?i32, 3), platform_windows.kill_process(&imports, 0, 9));
    environment_error = 87;
    fakes.results[index.OpenProcess] = 0;
    try testing.expectEqual(@as(?i32, 3), platform_windows.kill_process(&imports, 10, 0));
    try testing.expectEqual(@as(?i32, 3), platform_windows.kill_process(&imports, 10, 15));
    fakes.results[index.OpenProcess] = 50;
    fakes.handlers[index.GetExitCodeProcess] = get_exit_code_process;
    exit_code = null;
    environment_error = 5;
    try testing.expectEqual(@as(?i32, 1), platform_windows.kill_process(&imports, 10, 0));
    exit_code = 0;
    try testing.expectEqual(@as(?i32, 3), platform_windows.kill_process(&imports, 10, 0));
    exit_code = platform_windows.still_active;
    try testing.expectEqual(@as(?i32, null), platform_windows.kill_process(&imports, 10, 0));
    try testing.expectEqual(@as(?i32, 22), platform_windows.kill_process(&imports, 10, 1));
    fakes.results[index.TerminateProcess] = 1;
    try testing.expectEqual(@as(?i32, null), platform_windows.kill_process(&imports, 10, 9));
    fakes.results[index.TerminateProcess] = 0;
    try testing.expectEqual(@as(?i32, 1), platform_windows.kill_process(&imports, 10, 9));

    fakes.handlers[index.GetProcessTimes] = struct {
        fn times(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(u64, arguments[3]).* = 50;
            fakes.pointer(u64, arguments[4]).* = 120;
            return 1;
        }
    }.times;
    fakes.handlers[index.K32GetProcessMemoryInfo] = struct {
        fn memory(arguments: *const fakes.Arguments) u64 {
            const counters = fakes.pointer(platform_windows.ProcessMemoryCounters, arguments[1]);
            counters.peak_working_set_size = 4096;
            counters.page_fault_count = 9;
            return 1;
        }
    }.memory;
    const usage = platform_windows.resource_usage(&imports);
    try testing.expectEqual(@as(u64, 12), usage.user_microseconds);
    try testing.expectEqual(@as(u64, 5), usage.system_microseconds);
    try testing.expectEqual(@as(u64, 4), usage.max_rss_kilobytes);
    try testing.expectEqual(@as(u64, 9), usage.minor_page_faults);
    fakes.handlers[index.GetProcessTimes] = null;
    fakes.handlers[index.K32GetProcessMemoryInfo] = null;
    try testing.expectEqual(@as(u64, 0), platform_windows.resource_usage(&imports).user_microseconds);

    fakes.results[index.SetConsoleCtrlHandler] = 1;
    try testing.expect(platform_windows.install_signal_handler(&imports, 2));
    try testing.expect(!platform_windows.install_signal_handler(&imports, 15));
    _ = platform.take_pending_signals(undefined);
    try testing.expectEqual(@as(i32, 1), platform_windows.__console_control_handler(0));
    try testing.expectEqual(@as(i32, 1), platform_windows.__console_control_handler(1));
    try testing.expectEqual(@as(i32, 0), platform_windows.__console_control_handler(5));
    try testing.expectEqual(@as(u64, (1 << 2) | (1 << 21)), platform.take_pending_signals(undefined));
}

//
// Answers ReadFile with "abc", or fails with read_error when it is set.
//
var read_error: u32 = 0;

fn read_file(arguments: *const fakes.Arguments) u64 {
    if (read_error != 0) {
        environment_error = read_error;
        return 0;
    }
    @memcpy(fakes.many(u8, arguments[1])[0..3], "abc");
    fakes.pointer(u32, arguments[3]).* = 3;
    return 1;
}

//
// The console mode the console stand-ins keep, and whether they refuse.
//
var console_mode: u32 = 0x1F7;
var console_refuses = false;
var console_set_refuses = false;

fn get_console_mode(arguments: *const fakes.Arguments) u64 {
    if (console_refuses) {
        return 0;
    }
    fakes.pointer(u32, arguments[1]).* = console_mode;
    return 1;
}

fn set_console_mode(arguments: *const fakes.Arguments) u64 {
    if (console_set_refuses) {
        return 0;
    }
    console_mode = @intCast(arguments[1]);
    return 1;
}

test "a thread makes a waiting read" {
    var imports = windows_table();
    fakes.handlers[index.GetLastError] = get_last_error;
    const host: platform.Platform = .{ .os = .windows, .imports = &imports, .standard_input = 1, .standard_output = 0, .standard_error = 0, .arguments = 0, .environment = 0 };
    var read: platform.WaitingRead = undefined;
    // No thread: the read has ended with the system's error.
    fakes.results[index.CreateThread] = 0;
    environment_error = 8;
    platform.start_waiting_read(&host, 0, &read);
    try testing.expect(read.done and read.failed == 8);
    platform.wait_for_reads(&host, &.{&read}, -1);
    // The wait for a thread ends with its time, and then with the thread.
    fakes.results[index.CreateThread] = 70;
    fakes.results[index.CloseHandle] = 1;
    platform.start_waiting_read(&host, 0, &read);
    try testing.expect(!read.done and read.thread == 70);
    fakes.results[index.WaitForSingleObject] = 0x102;
    platform.wait_for_reads(&host, &.{&read}, 5);
    try testing.expect(!read.done);
    var other: platform.WaitingRead = undefined;
    platform.start_waiting_read(&host, 0, &other);
    platform.wait_for_reads(&host, &.{ &read, &other }, 2);
    try testing.expect(!read.done and !other.done);
    fakes.results[index.WaitForSingleObject] = 0;
    platform.wait_for_reads(&host, &.{&read}, 5);
    try testing.expect(read.done and read.thread == 0);

    // A read called off: asked again until its thread has ended.
    fakes.results[index.CreateThread] = 70;
    platform.start_waiting_read(&host, 0, &read);
    fakes.handlers[index.WaitForSingleObject] = struct {
        fn wait(_: *const fakes.Arguments) u64 {
            return if (fakes.calls[index.CancelSynchronousIo] < 3) 0x102 else 0;
        }
    }.wait;
    fakes.calls[index.CancelSynchronousIo] = 0;
    platform.cancel_waiting_read(&host, &read);
    try testing.expectEqual(3, fakes.calls[index.CancelSynchronousIo]);
    try testing.expectEqual(0, read.thread);
}

test "the console" {
    var imports = windows_table();
    fakes.handlers[index.GetLastError] = get_last_error;
    fakes.handlers[index.ReadFile] = read_file;
    read_error = 6;
    fakes.handlers[index.GetConsoleMode] = get_console_mode;
    fakes.handlers[index.SetConsoleMode] = set_console_mode;
    console_refuses = false;
    console_set_refuses = false;
    try testing.expect(platform_windows.stream_is_tty(&imports, 5));
    try testing.expect(!platform_windows.stream_is_tty(&imports, 0));
    fakes.handlers[index.GetConsoleScreenBufferInfo] = struct {
        fn info(arguments: *const fakes.Arguments) u64 {
            const bytes = fakes.many(u8, arguments[1]);
            std.mem.writeInt(i16, bytes[0..2], 120, .little);
            std.mem.writeInt(i16, bytes[2..4], 40, .little);
            return 1;
        }
    }.info;
    var columns: u32 = 0;
    var rows: u32 = 0;
    try testing.expectEqual(@as(i32, 0), platform_windows.terminal_size(&imports, 5, &columns, &rows));
    try testing.expectEqual(@as(u32, 120), columns);
    try testing.expectEqual(@as(u32, 40), rows);
    try testing.expectEqual(@as(i32, -25), platform_windows.terminal_size(&imports, 0, &columns, &rows));
    fakes.handlers[index.GetConsoleScreenBufferInfo] = null;
    try testing.expectEqual(@as(i32, -25), platform_windows.terminal_size(&imports, 5, &columns, &rows));

    var saved: [8]u8 = undefined;
    var saved_valid = false;
    console_mode = 0x1F7;
    try testing.expectEqual(@as(i32, 0), platform_windows.terminal_set_mode(&imports, 5, 0, &saved, &saved_valid));
    try testing.expectEqual(@as(i32, -25), platform_windows.terminal_set_mode(&imports, 0, 3, &saved, &saved_valid));
    try testing.expectEqual(@as(i32, 0), platform_windows.terminal_set_mode(&imports, 5, 3, &saved, &saved_valid));
    try testing.expectEqual(@as(u32, 0x1F7 & ~@as(u32, 7) | 0x200), console_mode);
    try testing.expect(saved_valid);
    try testing.expectEqual(@as(i32, 0), platform_windows.terminal_set_mode(&imports, 5, 0, &saved, &saved_valid));
    try testing.expectEqual(@as(u32, 0x1F7), console_mode);
    console_set_refuses = true;
    try testing.expectEqual(@as(i32, -25), platform_windows.terminal_set_mode(&imports, 5, 0, &saved, &saved_valid));
    try testing.expectEqual(@as(i32, -25), platform_windows.terminal_set_mode(&imports, 5, 2, &saved, &saved_valid));
    console_refuses = true;
    try testing.expectEqual(@as(i32, -25), platform_windows.terminal_set_mode(&imports, 5, 2, &saved, &saved_valid));
}
