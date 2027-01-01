//
// Tests of the C library's view of the time zone.
//

const std = @import("std");
const host_c_time_zone = @import("host-c-time-zone.zig");
const platform_module = @import("../platform.zig");
const test_runtime = @import("../test-runtime.zig");
const testing = std.testing;

fn expect_rules(text: []const u8, offset: i32, standard: []const u8, daylight: []const u8, season: host_c_time_zone.DaylightType) !void {
    const zone = host_c_time_zone.parse_rules(text).zone();
    try testing.expectEqual(offset, zone.offset_seconds);
    try testing.expectEqualStrings(standard, zone.standard_name);
    try testing.expectEqualStrings(daylight, zone.daylight_name);
    try testing.expectEqual(season, zone.daylight);
}

test "TZ values with rules of their own" {
    try expect_rules("AEST-10AEDT,M10.1.0,M4.1.0/3", 36_000, "AEST", "AEDT", .december);
    try expect_rules("EET-2EEST,M3.5.0/3,M10.5.0/4", 7200, "EET", "EEST", .june);
    try expect_rules("EST5EDT", -18_000, "EST", "EDT", .june);
    try expect_rules("IST-5:30", 19_800, "IST", "IST", .none);
    try expect_rules("<+0330>-3:30:15", 12_615, "+0330", "+0330", .none);
    try expect_rules("ABC", 0, "ABC", "", .none);
    try expect_rules("AB3", 0, "", "", .none);
    try expect_rules("NZST-12NZDT,J274,J90/3", 43_200, "NZST", "NZDT", .december);
    try expect_rules("NZST-12NZDT,274,90/-1", 43_200, "NZST", "NZDT", .december);
    // The only days of a year with daylight saving time are after the solstice.
    try expect_rules("ABC1DEF,173,354", -3600, "ABC", "DEF", .none);
    try expect_rules("ABC1DEF,170,354", -3600, "ABC", "DEF", .june);
}

//
// Puts a big-endian number at the end of a file under construction.
//
fn put(file: *std.ArrayList(u8), comptime Number: type, number: Number) !void {
    var bytes: [@sizeOf(Number)]u8 = undefined;
    std.mem.writeInt(Number, &bytes, number, .big);
    try file.appendSlice(testing.allocator, &bytes);
}

//
// A zone's file with two transitions, to daylight saving time and back, in one form.
//
fn put_form(file: *std.ArrayList(u8), comptime Time: type, version: u8) !void {
    try file.appendSlice(testing.allocator, "TZif");
    try file.append(testing.allocator, version);
    try file.appendNTimes(testing.allocator, 0, 15);
    for ([_]u32{ 0, 0, 0, 2, 3, 12 }) |count| try put(file, u32, count);
    for ([_]Time{ 1_000_000_000, 1_200_000_000 }) |time| try put(file, Time, time);
    try file.appendSlice(testing.allocator, &.{ 1, 2 });
    for ([_]struct { i32, u8, u8 }{ .{ 100, 0, 0 }, .{ 7200, 1, 4 }, .{ 3600, 0, 8 } }) |entry| {
        try put(file, i32, entry[0]);
        try file.appendSlice(testing.allocator, &.{ entry[1], entry[2] });
    }
    try file.appendSlice(testing.allocator, "LMT\x00DAY\x00STD\x00");
}

test "a zone's file gives its last standard offset and names" {
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(testing.allocator);
    try put_form(&file, i32, 0);
    const old = host_c_time_zone.parse_file(file.items).?;
    try testing.expectEqual(@as(i32, 3600), old.offset_seconds);
    try testing.expectEqualStrings("STD", old.standard_name);
    try testing.expectEqualStrings("DAY", old.daylight_name);
    try testing.expectEqual(host_c_time_zone.DaylightType.december, old.daylight);

    file.clearRetainingCapacity();
    try put_form(&file, i32, '2');
    try put_form(&file, i64, '2');
    try file.appendSlice(testing.allocator, "\nSTD-1DAY,M3.5.0,M10.5.0/3\n");
    try testing.expectEqual(@as(i32, 3600), host_c_time_zone.parse_file(file.items).?.offset_seconds);

    try testing.expect(host_c_time_zone.parse_file(file.items[0..60]) == null);
    try testing.expect(host_c_time_zone.parse_file("not a zone's file") == null);
}

test "the C library's zone with no file and no TZ is UTC" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var platform: platform_module.Platform = undefined;
    test_runtime.init_host_platform(&platform);
    const zone = host_c_time_zone.read(arena.allocator(), &platform, null, "/no/localtime", "/no/zoneinfo/");
    try testing.expectEqualStrings("UTC", zone.standard_name);
    const named = host_c_time_zone.read(arena.allocator(), &platform, "CST-8", "/no/localtime", "/no/zoneinfo/");
    try testing.expectEqual(@as(i32, 28_800), named.offset_seconds);
}
