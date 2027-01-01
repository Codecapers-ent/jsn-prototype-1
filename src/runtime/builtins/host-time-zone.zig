//
// The machine's time zone, which Date, Intl.DateTimeFormat and Temporal use when a program names
// none. It is a port of how node finds it: ICU's TimeZone::detectHostTimeZone (timezone.cpp),
// uprv_tzname with what it calls (putil.cpp) and the zone lookup of uprv_detectWindowsTimeZone
// (wintz.cpp), and V8's names for the zone (JSDateTimeFormat::TimeZoneId and
// Intl::DefaultTimeZone). ICU also asks the C library for the zone's standard offset and
// abbreviations, which come from host-c-time-zone.zig here. See docs/intl.md.
//

const std = @import("std");
const host_c_time_zone = @import("host-c-time-zone.zig");
const intl_time_zone = @import("intl-time-zone.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const windows_table = @import("windows-time-zone-table.zig");
const Platform = platform_module.Platform;
const Runtime = runtime_state.Runtime;
const TimeZone = intl_time_zone.TimeZone;

pub const localtime_path = "/etc/localtime";
pub const zoneinfo_path = "/usr/share/zoneinfo/";

//
// What the path of a zone's file has before the zone's ID.
//
const zoneinfo_tail = "/zoneinfo/";

//
// The ID of ICU's zone for a machine that has none it can name.
//
const unknown_id = "Etc/Unknown";

//
// The longest TZ value the detection reads.
//
const longest_name = 1024;

//
// The machine's zone, and what its ID is: a zone of the table under its canonical ID, ICU's
// unknown zone, the zone GMT, which V8 reports as an offset, another ID of Etc/GMT, which V8
// reports as UTC though the zone's names are Greenwich's, a custom ID such as "GMT+3" with its
// offset in seconds, or an ID ICU has no zone for.
//
pub const HostZone = struct {
    zone: TimeZone,
    name: Name,

    pub const Name = union(enum) { canonical, unknown, gmt, greenwich, custom: i32, none };

    //
    // The time zone Intl.DateTimeFormat's resolvedOptions() reports, or null for undefined.
    //
    pub fn intl_id(host: HostZone, buffer: []u8) ?[]const u8 {
        var writer: std.Io.Writer = .fixed(buffer);
        switch (host.name) {
            .canonical => intl_time_zone.write_id(&writer, host.zone) catch unreachable,
            .unknown => return unknown_id,
            .gmt => return "+00:00",
            .greenwich => return "UTC",
            .custom => |seconds| {
                // ICU's custom ID is "GMT" alone for no offset, and V8 leaves the "GMT" out.
                if (seconds != 0) {
                    const magnitude = @abs(seconds);
                    const sign: u8 = if (seconds < 0) '-' else '+';
                    writer.print("{c}{d:0>2}:{d:0>2}", .{ sign, magnitude / 3600, magnitude / 60 % 60 }) catch unreachable;
                }
            },
            .none => return null,
        }
        return writer.buffered();
    }

    //
    // The time zone Temporal.Now.timeZoneId() reports.
    //
    pub fn temporal_id(host: HostZone, buffer: []u8) []const u8 {
        if (host.name == .gmt) {
            return "UTC";
        }
        return host.intl_id(buffer) orelse "UTC";
    }
};

//
// Where the detection looks. The unit tests give their own files.
//
pub const Sources = struct {
    // The TZ environment variable, or null when it is not set.
    tz: ?[]const u8,
    localtime: []const u8 = localtime_path,
    zoneinfo: []const u8 = zoneinfo_path,
};

//
// The machine's time zone, found once and kept until the program changes TZ.
//
pub fn of(rt: *Runtime) HostZone {
    if (rt.host_time_zone) |host| {
        return host;
    }
    var buffer: [longest_name]u8 = undefined;
    const tz = platform_module.environment_variable(&rt.platform, "TZ", &buffer);
    const gpa = runtime_state.system_allocator(rt);
    const host = if (rt.platform.os == .windows)
        detect_windows(&rt.platform, tz)
    else
        detect(gpa, &rt.platform, .{ .tz = tz });
    rt.host_time_zone = host;
    return host;
}

//
// The machine's offset from UTC in milliseconds at a time value.
//
pub fn offset_at(rt: *Runtime, time: f64) f64 {
    return intl_time_zone.offsets_at(of(rt).zone, time).total();
}

//
// Node finds the zone again when a program sets or deletes TZ. On Windows, where nothing else
// reads TZ, node makes a value that is set the zone itself and leaves the zone as it is when TZ
// is deleted. Called before the environment changes.
//
pub fn environment_changes(rt: *Runtime, name: []const u8, value: ?[]const u8) void {
    if (!std.mem.eql(u8, name, "TZ")) {
        return;
    }
    if (rt.platform.os != .windows) {
        rt.host_time_zone = null;
    } else if (value) |id| {
        rt.host_time_zone = of_id(id);
    } else {
        _ = of(rt);
    }
}

//
// TimeZone::detectHostTimeZone on Linux and macOS.
//
pub fn detect(gpa: std.mem.Allocator, platform: *const Platform, sources: Sources) HostZone {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c_zone = host_c_time_zone.read(arena, platform, sources.tz, sources.localtime, sources.zoneinfo);
    return from_host_id(host_id(arena, platform, sources, &c_zone), c_zone.offset_seconds, now_of(platform));
}

//
// TimeZone::detectHostTimeZone on Windows, after node's own TZ, which it reads when it starts.
//
fn detect_windows(platform: *const Platform, tz: ?[]const u8) HostZone {
    if (tz) |id| {
        if (id.len > 0) {
            return of_id(id);
        }
    }
    var buffer: [512]u8 = undefined;
    const machine = platform_module.machine_time_zone(platform, &buffer);
    const id = switch (machine.name) {
        .id => |id| id,
        .windows => |name| windows_zone_id(name, platform_module.user_region(platform)) orelse "",
        .unknown => "",
    };
    return from_host_id(id, machine.offset_seconds, now_of(platform));
}

//
// The zone ICU's table has for a Windows zone name in a region: the region's own, else the
// world's.
//
pub fn windows_zone_id(name: []const u8, region: ?[2]u8) ?[]const u8 {
    for (windows_table.zones) |zone| {
        if (!std.mem.eql(u8, zone.name, name)) {
            continue;
        }
        if (region) |code| {
            for (windows_table.regions[zone.first_region..][0..zone.region_count]) |entry| {
                if (std.mem.eql(u8, &entry.region, &code)) {
                    return entry.id;
                }
            }
        }
        return zone.id;
    }
    return null;
}

fn now_of(platform: *const Platform) f64 {
    return @floatFromInt(platform_module.wall_clock_nanoseconds(platform) / std.time.ns_per_ms);
}

//
// The rest of detectHostTimeZone: the zone of the host's ID, or a zone with the C library's
// offset and no transitions when ICU has none, or has one of three or four letters with another
// offset, which is an ambiguous abbreviation.
//
fn from_host_id(id: []const u8, offset_seconds: i32, now: f64) HostZone {
    if (id.len == 0) {
        return unknown_zone;
    }
    if (system_zone(id)) |host| {
        const raw: i32 = @intFromFloat(intl_time_zone.offsets_at(host.zone, now).raw / 1000);
        if (raw == offset_seconds or id.len < 3 or id.len > 4) {
            return host;
        }
        return .{ .zone = .{ .fixed = .{ .zone = host.zone.zone_index(), .seconds = offset_seconds } }, .name = host.name };
    }
    const name: HostZone.Name = if (parse_custom_id(id)) |seconds| .{ .custom = seconds } else .none;
    return .{ .zone = .{ .fixed = .{ .zone = null, .seconds = offset_seconds } }, .name = name };
}

const unknown_zone: HostZone = .{ .zone = .{ .fixed = .{ .zone = null, .seconds = 0 } }, .name = .unknown };

//
// The IDs of ICU's zone Etc/GMT, which the zone table has under UTC, as ECMA-402 has it.
//
const greenwich_ids = [_][]const u8{
    "GMT",       "GMT+0",     "GMT-0",    "GMT0",          "Greenwich", "Etc/GMT",
    "Etc/GMT+0", "Etc/GMT-0", "Etc/GMT0", "Etc/Greenwich",
};

//
// TimeZone::createSystemTimeZone: the zone with exactly this ID.
//
fn system_zone(id: []const u8) ?HostZone {
    if (std.mem.eql(u8, id, unknown_id) or std.mem.eql(u8, id, "Factory")) {
        return unknown_zone;
    }
    const entry = intl_time_zone.find_entry(id) orelse return null;
    if (!std.mem.eql(u8, intl_time_zone.entry_name(entry), id)) {
        return null;
    }
    for (greenwich_ids) |greenwich| {
        if (std.mem.eql(u8, id, greenwich)) {
            return .{
                .zone = .{ .fixed = .{ .zone = intl_time_zone.greenwich(), .seconds = 0 } },
                .name = if (std.mem.eql(u8, id, "GMT")) .gmt else .greenwich,
            };
        }
    }
    return .{ .zone = intl_time_zone.entry_zone(entry), .name = .canonical };
}

//
// TimeZone::createTimeZone, which node gives a TZ value on Windows: the zone with this ID, a
// custom zone such as "GMT+3", which is three hours east of UTC, or the unknown zone.
//
pub fn of_id(id: []const u8) HostZone {
    if (system_zone(id)) |host| {
        return host;
    }
    if (parse_custom_id(id)) |seconds| {
        return .{ .zone = .{ .fixed = .{ .zone = null, .seconds = seconds } }, .name = .{ .custom = seconds } };
    }
    return unknown_zone;
}

//
// TimeZone::parseCustomID: "GMT" in any case, a sign, and hours, with minutes and seconds after
// colons or run together as in "GMT+0530". Returns the offset in seconds.
//
pub fn parse_custom_id(id: []const u8) ?i32 {
    if (id.len < 5 or !std.ascii.eqlIgnoreCase(id[0..3], "GMT") or (id[3] != '+' and id[3] != '-')) {
        return null;
    }
    var rest = id[4..];
    var hours = take_number(&rest) orelse return null;
    var minutes: u32 = 0;
    var seconds: u32 = 0;
    const digits = id.len - 4 - rest.len;
    if (rest.len > 0) {
        // One or two digits of hours and two each of minutes and seconds.
        if (digits > 2 or rest[0] != ':') return null;
        minutes = take_pair(&rest) orelse return null;
        if (rest.len > 0) {
            seconds = take_pair(&rest) orelse return null;
            if (rest.len > 0) return null;
        }
    } else switch (digits) {
        1, 2 => {},
        3, 4 => {
            minutes = hours % 100;
            hours /= 100;
        },
        5, 6 => {
            seconds = hours % 100;
            minutes = hours / 100 % 100;
            hours /= 10000;
        },
        else => return null,
    }
    if (hours > 23 or minutes > 59 or seconds > 59) {
        return null;
    }
    const total: i32 = @intCast(hours * 3600 + minutes * 60 + seconds);
    return if (id[3] == '-') -total else total;
}

fn take_number(rest: *[]const u8) ?u32 {
    var length: usize = 0;
    while (length < rest.len and std.ascii.isDigit(rest.*[length])) length += 1;
    const number = std.fmt.parseInt(u32, rest.*[0..length], 10) catch return null;
    rest.* = rest.*[length..];
    return number;
}

fn take_pair(rest: *[]const u8) ?u32 {
    if (rest.len < 3 or rest.*[0] != ':') {
        return null;
    }
    const number = std.fmt.parseInt(u32, rest.*[1..3], 10) catch return null;
    rest.* = rest.*[3..];
    return number;
}

//
// uprv_tzname: the ID of the machine's zone, or an abbreviation when nothing names it. It is TZ
// when that can be an ID, else what the link /etc/localtime leads to, else the file under
// /usr/share/zoneinfo with the same bytes, else what the C library's abbreviations stand for.
//
fn host_id(arena: std.mem.Allocator, platform: *const Platform, sources: Sources, c_zone: *const host_c_time_zone.CZone) []const u8 {
    if (sources.tz) |tz| {
        if (is_valid_olson_id(tz)) {
            // The colon makes the C library take the rest as a path.
            return skip_zone_id_prefix(if (tz.len > 0 and tz[0] == ':') tz[1..] else tz);
        }
    }
    var buffer: [4096]u8 = undefined;
    var length: u32 = 0;
    if (platform_module.file_realpath(platform, sources.localtime, &buffer, &length) == 0 and
        !std.mem.eql(u8, buffer[0..length], sources.localtime))
    {
        var tail = after_zoneinfo(buffer[0..length]);
        // The real path can have another folder name on macOS, or lead to posixrules, where the
        // link itself has the zone's ID.
        if (tail == null or std.mem.eql(u8, tail.?, "posixrules")) {
            if (platform_module.file_readlink(platform, sources.localtime, &buffer, &length) == 0) {
                tail = after_zoneinfo(buffer[0..length]);
            }
        }
        if (tail) |path| {
            const id = skip_zone_id_prefix(path);
            if (is_valid_olson_id(id)) {
                return arena.dupe(u8, id) catch @panic("out of memory");
            }
        }
    } else if (host_c_time_zone.read_file(arena, platform, sources.localtime)) |content| {
        if (search_zone_file(arena, platform, sources.zoneinfo, content)) |path| {
            const id = skip_zone_id_prefix(path[sources.zoneinfo.len..]);
            if (is_valid_olson_id(id)) {
                return id;
            }
        }
    }
    return remap_short_time_zone(c_zone) orelse c_zone.standard_name;
}

fn after_zoneinfo(path: []const u8) ?[]const u8 {
    const start = std.mem.indexOf(u8, path, zoneinfo_tail) orelse return null;
    return path[start + zoneinfo_tail.len ..];
}

//
// isValidOlsonID: whether a TZ value can be a zone's ID, such as "Iceland" or "GMT+11", and not
// the C library's own form, such as "AST4ADT".
//
pub fn is_valid_olson_id(id: []const u8) bool {
    var index: usize = 0;
    while (index < id.len and !std.ascii.isDigit(id[index]) and id[index] != ',') index += 1;
    const last = @min(index + 2, id.len);
    while (index < last and std.ascii.isDigit(id[index])) index += 1;
    if (index == id.len) {
        return true;
    }
    for ([_][]const u8{ "PST8PDT", "MST7MDT", "CST6CDT", "EST5EDT" }) |name| {
        if (std.mem.eql(u8, id, name)) {
            return true;
        }
    }
    return false;
}

fn skip_zone_id_prefix(id: []const u8) []const u8 {
    if (std.mem.startsWith(u8, id, "posix/") or std.mem.startsWith(u8, id, "right/")) {
        return id["posix/".len..];
    }
    return id;
}

//
// searchForTZFile: the path of the first file under a folder, which ends with a slash, that has
// these bytes.
//
fn search_zone_file(arena: std.mem.Allocator, platform: *const Platform, folder: []const u8, content: []const u8) ?[]const u8 {
    var fd: i64 = 0;
    const flags = platform_module.file_open_read | platform_module.file_open_directory;
    if (platform_module.file_open(platform, folder, flags, 0, &fd) != 0) {
        return null;
    }
    defer _ = platform_module.file_close(platform, fd);
    while (true) {
        var name: [256]u8 = undefined;
        var entry: platform_module.DirectoryEntry = undefined;
        var done = false;
        if (platform_module.file_read_directory(platform, fd, &name, &entry, &done) != 0 or done) {
            return null;
        }
        const entry_name = name[0..entry.name_length];
        // posixrules is another zone's file, and localtime can be a link back to /etc/localtime.
        if (std.mem.eql(u8, entry_name, "posixrules") or std.mem.eql(u8, entry_name, "localtime")) {
            continue;
        }
        const path = std.mem.concat(arena, u8, &.{ folder, entry_name }) catch @panic("out of memory");
        const inside = std.mem.concat(arena, u8, &.{ path, "/" }) catch @panic("out of memory");
        if (search_zone_file(arena, platform, inside, content)) |found| {
            return found;
        }
        const other = host_c_time_zone.read_file(arena, platform, path) orelse continue;
        if (std.mem.eql(u8, other, content)) {
            return path;
        }
    }
}

//
// OFFSET_ZONE_MAPPINGS: the zones that a standard offset, in seconds west of UTC, the two
// abbreviations and the season of daylight saving time stand for.
//
const OffsetZoneMapping = struct { i32, host_c_time_zone.DaylightType, []const u8, []const u8, []const u8 };
const offset_zone_mappings = [_]OffsetZoneMapping{
    .{ -45900, .december, "CHAST", "CHADT", "Pacific/Chatham" },
    .{ -43200, .june, "PETT", "PETST", "Asia/Kamchatka" },
    .{ -43200, .december, "NZST", "NZDT", "Pacific/Auckland" },
    .{ -43200, .june, "ANAT", "ANAST", "Asia/Anadyr" },
    .{ -39600, .june, "MAGT", "MAGST", "Asia/Magadan" },
    .{ -37800, .december, "LHST", "LHST", "Australia/Lord_Howe" },
    .{ -36000, .december, "EST", "EST", "Australia/Sydney" },
    .{ -36000, .june, "SAKT", "SAKST", "Asia/Sakhalin" },
    .{ -36000, .june, "VLAT", "VLAST", "Asia/Vladivostok" },
    .{ -34200, .december, "CST", "CST", "Australia/South" },
    .{ -32400, .june, "YAKT", "YAKST", "Asia/Yakutsk" },
    .{ -32400, .june, "CHOT", "CHOST", "Asia/Choibalsan" },
    .{ -31500, .december, "CWST", "CWST", "Australia/Eucla" },
    .{ -28800, .june, "IRKT", "IRKST", "Asia/Irkutsk" },
    .{ -28800, .june, "ULAT", "ULAST", "Asia/Ulaanbaatar" },
    .{ -28800, .december, "WST", "WST", "Australia/West" },
    .{ -25200, .june, "HOVT", "HOVST", "Asia/Hovd" },
    .{ -25200, .june, "KRAT", "KRAST", "Asia/Krasnoyarsk" },
    .{ -21600, .june, "NOVT", "NOVST", "Asia/Novosibirsk" },
    .{ -21600, .june, "OMST", "OMSST", "Asia/Omsk" },
    .{ -18000, .june, "YEKT", "YEKST", "Asia/Yekaterinburg" },
    .{ -14400, .june, "SAMT", "SAMST", "Europe/Samara" },
    .{ -14400, .june, "AMT", "AMST", "Asia/Yerevan" },
    .{ -14400, .june, "AZT", "AZST", "Asia/Baku" },
    .{ -10800, .june, "AST", "ADT", "Asia/Baghdad" },
    .{ -10800, .june, "MSK", "MSD", "Europe/Moscow" },
    .{ -10800, .june, "VOLT", "VOLST", "Europe/Volgograd" },
    .{ -7200, .none, "EET", "CEST", "Africa/Tripoli" },
    .{ -7200, .june, "EET", "EEST", "Europe/Athens" },
    .{ -7200, .june, "IST", "IDT", "Asia/Jerusalem" },
    .{ -3600, .none, "CET", "WEST", "Africa/Algiers" },
    .{ -3600, .december, "WAT", "WAST", "Africa/Windhoek" },
    .{ 0, .june, "GMT", "IST", "Europe/Dublin" },
    .{ 0, .june, "GMT", "BST", "Europe/London" },
    .{ 0, .none, "WET", "WEST", "Africa/Casablanca" },
    .{ 0, .none, "WET", "WET", "Africa/El_Aaiun" },
    .{ 3600, .june, "AZOT", "AZOST", "Atlantic/Azores" },
    .{ 3600, .june, "EGT", "EGST", "America/Scoresbysund" },
    .{ 10800, .june, "PMST", "PMDT", "America/Miquelon" },
    .{ 10800, .december, "UYT", "UYST", "America/Montevideo" },
    .{ 10800, .june, "WGT", "WGST", "America/Godthab" },
    .{ 10800, .december, "BRT", "BRST", "Brazil/East" },
    .{ 12600, .june, "NST", "NDT", "America/St_Johns" },
    .{ 14400, .june, "AST", "ADT", "Canada/Atlantic" },
    .{ 14400, .december, "AMT", "AMST", "America/Cuiaba" },
    .{ 14400, .december, "CLT", "CLST", "Chile/Continental" },
    .{ 14400, .december, "FKT", "FKST", "Atlantic/Stanley" },
    .{ 14400, .december, "PYT", "PYST", "America/Asuncion" },
    .{ 18000, .june, "CST", "CDT", "America/Havana" },
    .{ 18000, .june, "EST", "EDT", "US/Eastern" },
    .{ 21600, .december, "EAST", "EASST", "Chile/EasterIsland" },
    .{ 21600, .none, "CST", "MDT", "Canada/Saskatchewan" },
    .{ 21600, .none, "CST", "CDT", "America/Guatemala" },
    .{ 21600, .june, "CST", "CDT", "US/Central" },
    .{ 25200, .june, "MST", "MDT", "US/Mountain" },
    .{ 28800, .none, "PST", "PST", "Pacific/Pitcairn" },
    .{ 28800, .june, "PST", "PDT", "US/Pacific" },
    .{ 32400, .june, "AKST", "AKDT", "US/Alaska" },
    .{ 36000, .june, "HAST", "HADT", "US/Aleutian" },
};

//
// remapShortTimeZone.
//
fn remap_short_time_zone(c_zone: *const host_c_time_zone.CZone) ?[]const u8 {
    for (offset_zone_mappings) |mapping| {
        const offset, const daylight, const standard_name, const daylight_name, const id = mapping;
        if (-c_zone.offset_seconds == offset and c_zone.daylight == daylight and
            std.mem.eql(u8, standard_name, c_zone.standard_name) and
            std.mem.eql(u8, daylight_name, c_zone.daylight_name))
        {
            return id;
        }
    }
    return null;
}

test {
    _ = @import("host-time-zone.test.zig");
}
