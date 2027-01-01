//
// The time zone as the C library has it, which ICU asks for the machine's standard offset and
// abbreviations. It is a port of glibc's tzset, whose node binaries for Linux use: __tzfile_read
// (time/tzfile.c) for a zone's compiled file and __tzset_parse_tz (time/tzset.c) for a TZ value
// such as "AEST-10AEDT,M10.1.0,M4.1.0/3". See docs/intl.md.
//

const std = @import("std");
const date = @import("date.zig");
const platform_module = @import("../platform.zig");
const Platform = platform_module.Platform;

//
// The season daylight saving time falls in, by whether it holds at the solstices of 2007 that
// ICU's uprv_tzname asks about: none, June or December.
//
pub const DaylightType = enum { none, june, december };

const june_solstice: i64 = 1182478260;
const december_solstice: i64 = 1198332540;

//
// The C library's zone: `timezone` with its sign turned round, `tzname`, and the season of
// daylight saving time.
//
pub const CZone = struct {
    offset_seconds: i32,
    standard_name: []const u8,
    daylight_name: []const u8,
    daylight: DaylightType,
};

//
// The largest zone file read. The tz database's own are under 4 KiB.
//
const largest_file = 256 * 1024;

//
// tzset with TZ as given: the file it names, or its own rules when it names none. With TZ not
// set the file is /etc/localtime, and with neither the zone is UTC. The text is in `arena` or
// `tz`.
//
pub fn read(arena: std.mem.Allocator, platform: *const Platform, tz: ?[]const u8, localtime: []const u8, zoneinfo: []const u8) CZone {
    var name = tz orelse localtime;
    if (name.len > 0 and name[0] == ':') {
        name = name[1..];
    }
    if (tz != null and tz.?.len == 0) {
        name = "Universal";
    }
    const path = if (std.fs.path.isAbsolutePosix(name))
        name
    else
        std.mem.concat(arena, u8, &.{ zoneinfo, name }) catch @panic("out of memory");
    if (name.len > 0) {
        if (read_file(arena, platform, path)) |content| {
            if (parse_file(content)) |zone| {
                return zone;
            }
        }
    }
    if (name.len == 0 or tz == null or std.mem.eql(u8, name, localtime)) {
        return .{ .offset_seconds = 0, .standard_name = "UTC", .daylight_name = "UTC", .daylight = .none };
    }
    return parse_rules(name).zone();
}

//
// The bytes of a regular file, or null when it cannot be read or is larger than a zone's file.
//
pub fn read_file(arena: std.mem.Allocator, platform: *const Platform, path: []const u8) ?[]const u8 {
    var fd: i64 = 0;
    if (platform_module.file_open(platform, path, platform_module.file_open_read, 0, &fd) != 0) {
        return null;
    }
    defer _ = platform_module.file_close(platform, fd);
    var content: std.ArrayList(u8) = .empty;
    while (content.items.len <= largest_file) {
        const space = content.addManyAsSlice(arena, 4096) catch @panic("out of memory");
        var count: u32 = 0;
        if (platform_module.file_read(platform, fd, space, -1, &count) != 0) {
            return null;
        }
        content.items.len -= space.len - count;
        if (count == 0) {
            return content.items;
        }
    }
    return null;
}

//
// One kind of local time a zone's file describes.
//
const LocalType = struct { offset: i32, daylight: bool, name: []const u8 };

//
// The parts of a zone's file (RFC 9636) in its 64-bit form, or its only form in version 1.
//
const ZoneFile = struct {
    time_size: usize,
    times: []const u8,
    type_indexes: []const u8,
    types: []const u8,
    names: []const u8,
    footer: []const u8,

    fn local_type(file: ZoneFile, index: usize) ?LocalType {
        if ((index + 1) * 6 > file.types.len) {
            return null;
        }
        const bytes = file.types[index * 6 ..][0..6];
        if (bytes[5] >= file.names.len) {
            return null;
        }
        const text = file.names[bytes[5]..];
        return .{
            .offset = std.mem.readInt(i32, bytes[0..4], .big),
            .daylight = bytes[4] != 0,
            .name = text[0 .. std.mem.indexOfScalar(u8, text, 0) orelse return null],
        };
    }

    fn time_at(file: ZoneFile, index: usize) i64 {
        const bytes = file.times[index * file.time_size ..];
        return if (file.time_size == 8) std.mem.readInt(i64, bytes[0..8], .big) else std.mem.readInt(i32, bytes[0..4], .big);
    }

    //
    // Whether daylight saving time holds at a time: by the last transition before it, or by the
    // footer's rules after the last of all.
    //
    fn is_daylight(file: ZoneFile, time: i64) bool {
        const count = file.type_indexes.len;
        if (count == 0 or time < file.time_at(0)) {
            return false;
        }
        if (time >= file.time_at(count - 1) and file.footer.len > 0) {
            return parse_rules(file.footer).is_daylight(time);
        }
        var index = count - 1;
        while (time < file.time_at(index)) index -= 1;
        const found = file.local_type(file.type_indexes[index]) orelse return false;
        return found.daylight;
    }
};

const header_size = 44;

fn split_file(content: []const u8) ?ZoneFile {
    var rest = content;
    var time_size: usize = 4;
    while (true) {
        if (rest.len < header_size or !std.mem.eql(u8, rest[0..4], "TZif")) {
            return null;
        }
        const version = rest[4];
        var counts: [6]usize = undefined;
        for (&counts, 0..) |*count, index| {
            count.* = std.mem.readInt(u32, rest[20 + index * 4 ..][0..4], .big);
        }
        const utc_count, const standard_count, const leap_count, const time_count, const type_count, const name_count = counts;
        const sizes = [_]usize{
            std.math.mul(usize, time_count, time_size) catch return null,
            time_count,
            std.math.mul(usize, type_count, 6) catch return null,
            name_count,
            std.math.mul(usize, leap_count, time_size + 4) catch return null,
            standard_count,
            utc_count,
        };
        var parts: [sizes.len][]const u8 = undefined;
        rest = rest[header_size..];
        for (sizes, &parts) |size, *part| {
            if (size > rest.len) {
                return null;
            }
            part.* = rest[0..size];
            rest = rest[size..];
        }
        // Version 2 and later hold the data again with 64-bit times.
        if (version != 0 and time_size == 4) {
            time_size = 8;
            continue;
        }
        return .{
            .time_size = time_size,
            .times = parts[0],
            .type_indexes = parts[1],
            .types = parts[2],
            .names = parts[3],
            .footer = if (time_size == 8) std.mem.trim(u8, rest, "\n") else "",
        };
    }
}

//
// __tzfile_read's rules for `timezone` and `tzname`: the offset of the last transition to
// standard time, or of the first type when there are no transitions, and the last name of each
// kind of time.
//
pub fn parse_file(content: []const u8) ?CZone {
    const file = split_file(content) orelse return null;
    const first = file.local_type(0) orelse return null;
    var zone: CZone = .{
        .offset_seconds = if (file.type_indexes.len == 0) first.offset else 0,
        .standard_name = "",
        .daylight_name = "",
        .daylight = .none,
    };
    for (0..file.types.len / 6) |index| {
        const found = file.local_type(index) orelse return null;
        if (found.daylight) zone.daylight_name = found.name else zone.standard_name = found.name;
    }
    if (zone.standard_name.len == 0) zone.standard_name = zone.daylight_name;
    if (zone.daylight_name.len == 0) zone.daylight_name = zone.standard_name;
    for (file.type_indexes) |index| {
        const found = file.local_type(index) orelse return null;
        if (!found.daylight) {
            zone.offset_seconds = found.offset;
        }
    }
    zone.daylight = daylight_type(file.is_daylight(june_solstice), file.is_daylight(december_solstice));
    return zone;
}

fn daylight_type(june: bool, december: bool) DaylightType {
    return if (december) .december else if (june) .june else .none;
}

//
// When a rule's day comes: a day of the year counted without 29 February from 1 ("J60"), one
// counted with it from 0 ("59"), or a weekday of a month ("M3.2.0").
//
const RuleDay = union(enum) {
    julian: i64,
    ordinal: i64,
    weekday: struct { month: i64, week: i64, day: i64 },
};

const Rule = struct { name: []const u8 = "", offset: i32 = 0, day: RuleDay = .{ .ordinal = 0 }, second: i32 = 0 };

//
// A TZ value's standard time and daylight saving time, each with when it starts.
//
const Rules = struct {
    standard: Rule = .{},
    daylight: Rule = .{},

    pub fn zone(rules: Rules) CZone {
        return .{
            .offset_seconds = rules.standard.offset,
            .standard_name = rules.standard.name,
            .daylight_name = rules.daylight.name,
            .daylight = daylight_type(rules.is_daylight(june_solstice), rules.is_daylight(december_solstice)),
        };
    }

    //
    // __tz_compute: daylight saving time runs from the first rule's change, in standard time, to
    // the second's, in daylight saving time, and over the new year south of the equator.
    //
    fn is_daylight(rules: Rules, time: i64) bool {
        if (rules.standard.offset == rules.daylight.offset) {
            return false;
        }
        const days = @divFloor(time, std.time.s_per_day);
        const year: i64 = @intFromFloat(date.fields_of(@as(f64, @floatFromInt(days)) * std.time.ms_per_day).values[date.field.year]);
        const start = change_time(rules.standard, year) - rules.standard.offset;
        const end = change_time(rules.daylight, year) - rules.daylight.offset;
        if (start > end) {
            return !(time >= end and time < start);
        }
        return time >= start and time < end;
    }
};

//
// The local time, in seconds since 1970, a rule's change comes in a year.
//
fn change_time(rule: Rule, year: i64) i64 {
    const leap = @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
    const january = date.days_from_civil(year, 1, 1);
    const day = switch (rule.day) {
        .julian => |number| january + number - 1 + @intFromBool(leap and number >= 60),
        .ordinal => |number| january + number,
        .weekday => |weekday| blk: {
            const first = date.days_from_civil(year, @intCast(weekday.month), 1);
            // 1 January 1970 was a Thursday.
            var found = first + @mod(weekday.day - (first + 4), 7);
            const next_month = if (weekday.month == 12) date.days_from_civil(year + 1, 1, 1) else date.days_from_civil(year, @intCast(weekday.month + 1), 1);
            for (1..@intCast(weekday.week)) |_| {
                if (found + 7 >= next_month) break;
                found += 7;
            }
            break :blk found;
        },
    };
    return day * std.time.s_per_day + rule.second;
}

//
// __tzset_parse_tz. What cannot be read leaves the rest as it stands, so "ABC" is standard time
// at UTC under that name.
//
pub fn parse_rules(text: []const u8) Rules {
    var rules: Rules = .{};
    var rest = text;
    rules.standard.name = take_name(&rest) orelse return rules;
    rules.standard.offset = take_offset(&rest, null) orelse return rules;
    if (rest.len == 0) {
        rules.daylight = rules.standard;
        return rules;
    }
    if (take_name(&rest)) |name| {
        rules.daylight.name = name;
        rules.daylight.offset = take_offset(&rest, rules.standard.offset + 3600).?;
        // glibc's default is the rule of the United States since 2007.
        rules.standard.day = .{ .weekday = .{ .month = 3, .week = 2, .day = 0 } };
        rules.daylight.day = .{ .weekday = .{ .month = 11, .week = 1, .day = 0 } };
        rules.standard.second = 7200;
        rules.daylight.second = 7200;
        if (take_rule(&rest, &rules.standard)) {
            _ = take_rule(&rest, &rules.daylight);
        }
    }
    return rules;
}

//
// parse_tzname: three letters or more, or letters, digits and signs between "<" and ">".
//
fn take_name(rest: *[]const u8) ?[]const u8 {
    const text = rest.*;
    var length: usize = 0;
    while (length < text.len and std.ascii.isAlphabetic(text[length])) length += 1;
    if (length >= 3) {
        rest.* = text[length..];
        return text[0..length];
    }
    if (text.len == 0 or text[0] != '<') {
        return null;
    }
    length = 0;
    while (1 + length < text.len and (std.ascii.isAlphanumeric(text[1 + length]) or text[1 + length] == '+' or text[1 + length] == '-')) length += 1;
    if (1 + length >= text.len or text[1 + length] != '>' or length < 3) {
        return null;
    }
    rest.* = text[length + 2 ..];
    return text[1..][0..length];
}

//
// parse_offset: hours, minutes and seconds west of UTC, given here as seconds east. `missing` is
// the offset when there is none; standard time has to have one.
//
fn take_offset(rest: *[]const u8, missing: ?i32) ?i32 {
    const text = rest.*;
    if (text.len == 0 or (text[0] != '+' and text[0] != '-' and !std.ascii.isDigit(text[0]))) {
        return missing;
    }
    const east = text[0] == '-';
    if (east or text[0] == '+') {
        rest.* = text[1..];
    }
    const seconds = take_clock(rest, 24) orelse return missing orelse 0;
    return if (east) seconds else -seconds;
}

//
// Hours, with minutes and seconds after colons, in seconds.
//
fn take_clock(rest: *[]const u8, most_hours: i64) ?i32 {
    const hours = take_number(rest) orelse return null;
    var total: i64 = @min(hours, most_hours) * 3600;
    for ([_]i64{ 60, 1 }) |unit| {
        if (rest.len < 2 or rest.*[0] != ':' or !std.ascii.isDigit(rest.*[1])) {
            break;
        }
        rest.* = rest.*[1..];
        total += @min(take_number(rest).?, 59) * unit;
    }
    return @intCast(total);
}

fn take_number(rest: *[]const u8) ?i64 {
    var length: usize = 0;
    while (length < rest.len and std.ascii.isDigit(rest.*[length])) length += 1;
    if (length == 0) {
        return null;
    }
    const number = std.fmt.parseInt(i64, rest.*[0..length], 10) catch std.math.maxInt(i32);
    rest.* = rest.*[length..];
    return @min(number, std.math.maxInt(i32));
}

//
// parse_rule: a comma, a day, and a slash with a time when it is not 02:00:00. False when there
// is no rule or it has a mistake, which leaves the default in place.
//
fn take_rule(rest: *[]const u8, rule: *Rule) bool {
    if (rest.len < 2 or rest.*[0] != ',') {
        return false;
    }
    var text = rest.*[1..];
    var day: RuleDay = undefined;
    if (text[0] == 'J' or std.ascii.isDigit(text[0])) {
        const julian = text[0] == 'J';
        if (julian) text = text[1..];
        const number = take_number(&text) orelse return false;
        if (number > 365 or (julian and number == 0)) return false;
        day = if (julian) .{ .julian = number } else .{ .ordinal = number };
    } else if (text[0] == 'M') {
        text = text[1..];
        var numbers: [3]i64 = undefined;
        for (&numbers, 0..) |*number, index| {
            if (index > 0) {
                if (text.len == 0 or text[0] != '.') return false;
                text = text[1..];
            }
            number.* = take_number(&text) orelse return false;
        }
        const month, const week, const weekday = numbers;
        if (month < 1 or month > 12 or week < 1 or week > 5 or weekday > 6) return false;
        day = .{ .weekday = .{ .month = month, .week = week, .day = weekday } };
    } else {
        return false;
    }
    var second: i32 = 7200;
    if (text.len > 0 and text[0] == '/') {
        text = text[1..];
        const negative = text.len > 0 and text[0] == '-';
        if (negative) text = text[1..];
        second = take_clock(&text, 167) orelse return false;
        if (negative) second = -second;
    }
    rule.day = day;
    rule.second = second;
    rest.* = text;
    return true;
}

test {
    _ = @import("host-c-time-zone.test.zig");
}
