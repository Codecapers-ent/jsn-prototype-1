//
// Tests of how the machine's time zone is found. What node reports for each TZ value was
// measured with node on Linux.
//

const std = @import("std");
const builtin = @import("builtin");
const date = @import("date.zig");
const host_time_zone = @import("host-time-zone.zig");
const intl_time_zone = @import("intl-time-zone.zig");
const platform_module = @import("../platform.zig");
const test_runtime = @import("../test-runtime.zig");
const testing = std.testing;

const HostZone = host_time_zone.HostZone;

const january: f64 = 1767225600000;
const july: f64 = 1782864000000;

//
// Checks what Intl and Temporal call a zone, null for undefined, and its minutes east of UTC in
// January and in July 2026.
//
fn expect_zone(host: HostZone, intl_id: ?[]const u8, temporal_id: []const u8, winter: f64, summer: f64) !void {
    var buffer: [64]u8 = undefined;
    const found = host.intl_id(&buffer);
    if (intl_id) |id| try testing.expectEqualStrings(id, found.?) else try testing.expect(found == null);
    try testing.expectEqualStrings(temporal_id, host.temporal_id(&buffer));
    try testing.expectEqual(winter * 60_000, intl_time_zone.offsets_at(host.zone, january).total());
    try testing.expectEqual(summer * 60_000, intl_time_zone.offsets_at(host.zone, july).total());
}

//
// The zone for a TZ value on a machine with no zone files and no /etc/localtime.
//
fn zone_of_tz(tz: ?[]const u8) HostZone {
    var platform: platform_module.Platform = undefined;
    test_runtime.init_host_platform(&platform);
    return host_time_zone.detect(testing.allocator, &platform, .{ .tz = tz, .localtime = "/no/localtime", .zoneinfo = "/no/zoneinfo/" });
}

test "TZ with the name of a zone" {
    try expect_zone(zone_of_tz("Australia/Brisbane"), "Australia/Brisbane", "Australia/Brisbane", 600, 600);
    try expect_zone(zone_of_tz(":Europe/London"), "Europe/London", "Europe/London", 0, 60);
    try expect_zone(zone_of_tz("posix/America/New_York"), "America/New_York", "America/New_York", -300, -240);
    try expect_zone(zone_of_tz("right/America/New_York"), "America/New_York", "America/New_York", -300, -240);
    try expect_zone(zone_of_tz("EST5EDT"), "EST5EDT", "EST5EDT", -300, -240);
    try expect_zone(zone_of_tz("Asia/Kolkata"), "Asia/Calcutta", "Asia/Calcutta", 330, 330);
    try expect_zone(zone_of_tz("Etc/GMT+3"), "Etc/GMT+3", "Etc/GMT+3", -180, -180);
    try expect_zone(zone_of_tz("Etc/UTC"), "UTC", "UTC", 0, 0);
    try expect_zone(zone_of_tz("UTC"), "UTC", "UTC", 0, 0);
    try expect_zone(zone_of_tz("GMT"), "+00:00", "UTC", 0, 0);
    try expect_zone(zone_of_tz("Etc/Greenwich"), "UTC", "UTC", 0, 0);
    try testing.expectEqual(intl_time_zone.greenwich(), zone_of_tz("GMT").zone.zone_index().?);
    try testing.expect(intl_time_zone.greenwich() != zone_of_tz("Etc/Zulu").zone.zone_index().?);
}

test "TZ values ICU has no zone for" {
    try expect_zone(zone_of_tz(""), "Etc/Unknown", "Etc/Unknown", 0, 0);
    try expect_zone(zone_of_tz("Factory"), "Etc/Unknown", "Etc/Unknown", 0, 0);
    try expect_zone(zone_of_tz("australia/sydney"), null, "UTC", 0, 0);
    try expect_zone(zone_of_tz("Foo/Bar"), null, "UTC", 0, 0);
    try expect_zone(zone_of_tz("PST8"), null, "UTC", -480, -480);
    try expect_zone(zone_of_tz("AEST-10"), null, "UTC", 600, 600);
    // ICU reads the sign of this one the other way round from the C library.
    try expect_zone(zone_of_tz("GMT+3"), "+03:00", "+03:00", -180, -180);
    try expect_zone(zone_of_tz("GMT+24"), null, "UTC", -1440, -1440);
    try expect_zone(zone_of_tz("gmt+0"), "", "", 0, 0);
    // Without its file, the C library takes IST for a name at UTC.
    try expect_zone(zone_of_tz("IST"), "Asia/Calcutta", "Asia/Calcutta", 0, 0);
}

test "a TZ value with rules is read from the C library when no file names the zone" {
    try expect_zone(zone_of_tz(null), "UTC", "UTC", 0, 0);
    // Two abbreviations, an offset and a season that stand for one zone.
    try expect_zone(zone_of_tz("PST8PDT,M3.2.0,M11.1.0"), "America/Los_Angeles", "America/Los_Angeles", -480, -420);
    try expect_zone(zone_of_tz("NZST-12NZDT,M9.5.0,M4.1.0/3"), "Pacific/Auckland", "Pacific/Auckland", 780, 720);
    try expect_zone(zone_of_tz("ABC-5:30DEF"), null, "UTC", 330, 330);
}

test "a link or a copy of a zone's file names the zone" {
    if (builtin.os.tag == .windows) return;
    var platform: platform_module.Platform = undefined;
    test_runtime.init_host_platform(&platform);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    const io = testing.io;
    try temporary.dir.createDirPath(io, "zoneinfo/Europe");
    try temporary.dir.createDirPath(io, "zoneinfo/posix");
    try temporary.dir.writeFile(io, .{ .sub_path = "zoneinfo/Europe/Paris", .data = "the bytes of Paris" });
    try temporary.dir.writeFile(io, .{ .sub_path = "zoneinfo/posixrules", .data = "the bytes of Oslo" });
    try temporary.dir.writeFile(io, .{ .sub_path = "zoneinfo/Europe/Oslo", .data = "the bytes of Oslo" });
    try temporary.dir.symLink(io, "zoneinfo/Europe/Paris", "link", .{});
    try temporary.dir.writeFile(io, .{ .sub_path = "copy", .data = "the bytes of Oslo" });
    try temporary.dir.writeFile(io, .{ .sub_path = "unlike", .data = "no zone's bytes" });
    const root = try temporary.dir.realPathFileAlloc(io, ".", arena);
    const zoneinfo = try std.fs.path.join(arena, &.{ root, "zoneinfo/" });
    for ([_]struct { []const u8, ?[]const u8, []const u8 }{
        .{ "link", null, "Europe/Paris" },
        .{ "copy", null, "Europe/Oslo" },
        .{ "link", "EET-2EEST,M3.5.0/3,M10.5.0/4", "Europe/Paris" },
        .{ "unlike", null, "UTC" },
    }) |case| {
        const name, const tz, const id = case;
        const localtime = try std.fs.path.join(arena, &.{ root, name });
        const host = host_time_zone.detect(testing.allocator, &platform, .{ .tz = tz, .localtime = localtime, .zoneinfo = zoneinfo });
        var buffer: [64]u8 = undefined;
        try testing.expectEqualStrings(id, host.temporal_id(&buffer));
    }
}

test "is_valid_olson_id and parse_custom_id" {
    for ([_][]const u8{ "", "Iceland", "GMT+11", "EST", "CST6CDT" }) |id| {
        try testing.expect(host_time_zone.is_valid_olson_id(id));
    }
    for ([_][]const u8{ "AST4ADT", "CST-7CDT", "CST6CDT5,J129,J131/19:30", "GMT+111", "A,B" }) |id| {
        try testing.expect(!host_time_zone.is_valid_olson_id(id));
    }
    for ([_]struct { []const u8, i32 }{
        .{ "GMT+3", 10_800 },     .{ "gmt-10", -36_000 },   .{ "GMT+0530", 19_800 },     .{ "GMT+530", 19_800 },
        .{ "GMT+5:30", 19_800 },  .{ "GMT-05:30:15", -19_815 }, .{ "GMT+053015", 19_815 },
    }) |case| {
        try testing.expectEqual(case[1], host_time_zone.parse_custom_id(case[0]).?);
    }
    for ([_][]const u8{ "GMT", "GMT+", "GMT3", "UTC+3", "GMT+24", "GMT+5:3", "GMT+5:60", "GMT+005:30", "GMT+1234567", "GMT+5:30:1", "GMT+5x" }) |id| {
        try testing.expect(host_time_zone.parse_custom_id(id) == null);
    }
}

test "a Windows zone name gives the region's zone, or the world's" {
    try testing.expectEqualStrings("Australia/Brisbane", host_time_zone.windows_zone_id("E. Australia Standard Time", "AU".*).?);
    try testing.expectEqualStrings("Europe/Warsaw", host_time_zone.windows_zone_id("Central European Standard Time", null).?);
    try testing.expectEqualStrings("Europe/Zagreb", host_time_zone.windows_zone_id("Central European Standard Time", "HR".*).?);
    try testing.expectEqualStrings("Europe/Warsaw", host_time_zone.windows_zone_id("Central European Standard Time", "AU".*).?);
    try testing.expect(host_time_zone.windows_zone_id("Nowhere Standard Time", null) == null);
    for (@import("windows-time-zone-table.zig").zones) |zone| {
        try testing.expect(intl_time_zone.find(zone.id) != null);
    }
    for (@import("windows-time-zone-table.zig").regions) |region| {
        try testing.expect(intl_time_zone.find(region.id) != null);
    }
    // On Windows node takes the value of TZ for the zone itself.
    try expect_zone(host_time_zone.of_id("Europe/London"), "Europe/London", "Europe/London", 0, 60);
    try expect_zone(host_time_zone.of_id("GMT+3"), "+03:00", "+03:00", 180, 180);
    try expect_zone(host_time_zone.of_id("nonsense"), "Etc/Unknown", "Etc/Unknown", 0, 0);
}

test "local times that a change of the clocks skips or repeats take the offset from before it" {
    var fixture: test_runtime.TestRuntime = undefined;
    fixture.init();
    defer fixture.deinit();
    const rt = fixture.rt;
    for ([_]struct { []const u8, [5]f64, f64 }{
        // 02:30 on the day the clocks go forward is 03:30.
        .{ "America/New_York", .{ 2026, 2, 8, 2, 30 }, -5 },
        // 01:30 comes twice on the day they go back: the first, in daylight saving time.
        .{ "America/New_York", .{ 2026, 10, 1, 1, 30 }, -4 },
        .{ "Australia/Sydney", .{ 2026, 9, 4, 2, 30 }, 10 },
        .{ "Australia/Sydney", .{ 2026, 3, 5, 2, 30 }, 11 },
        .{ "Europe/London", .{ 2026, 6, 1, 12, 0 }, 1 },
        .{ "Europe/London", .{ 2026, 0, 1, 12, 0 }, 0 },
    }) |case| {
        const id, const parts, const hours = case;
        rt.host_time_zone = host_time_zone.of_id(id);
        const local = date.make_date(date.make_day(parts[0], parts[1], parts[2]), date.make_time(parts[3], parts[4], 0, 0));
        try testing.expectEqual(local - hours * 3_600_000, date.utc_time(rt, local));
    }
}
