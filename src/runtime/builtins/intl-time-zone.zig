//
// Time zones for Intl.DateTimeFormat, as node 26 has them through ICU: the IDs it accepts, the
// offset from UTC a zone has at any time, its transitions, and its English names. The data comes
// from the generated intl-time-zone-table.zig (ICU's zoneinfo64.txt, metaZones.txt and English
// zone names). The logic follows ICU's OlsonTimeZone, SimpleTimeZone, TimeZoneFormat and
// TimeZoneGenericNames, so names and offsets match node's for every date. See docs/intl.md.
//

const std = @import("std");
const date = @import("date.zig");
const table = @import("intl-time-zone-table.zig");

const ms_per_second: f64 = 1000;
const ms_per_day: f64 = 86400000;

//
// How far either side of a time ICU looks for daylight saving time when it picks a generic name.
//
const dst_check_range: f64 = 184.0 * ms_per_day;

//
// A time zone: one of the table's zones, or a fixed offset from UTC in minutes ("+05:30"). ICU
// treats an offset of zero as the zone Etc/GMT, names and all. The machine's own zone can also be
// `fixed`: an offset in seconds with no transitions, whose names are the table's zone's when the
// machine's ID names one, and the offset itself otherwise.
//
pub const TimeZone = union(enum) {
    zone: u16,
    offset: i32,
    fixed: Fixed,

    pub const Fixed = struct { zone: ?u16, seconds: i32 };

    //
    // The table's zone this time zone is, if any.
    //
    pub fn zone_index(zone: TimeZone) ?u16 {
        return switch (zone) {
            .zone => |index| index,
            .offset => |minutes| if (minutes == 0) table.gmt_zone else null,
            .fixed => |fixed| fixed.zone,
        };
    }
};

//
// A zone's offsets at a time: its raw (standard) offset and its daylight saving, in milliseconds.
//
pub const Offsets = struct {
    raw: f64,
    dst: f64,

    pub fn total(offsets: Offsets) f64 {
        return offsets.raw + offsets.dst;
    }
};

//
// A transition: when it happens (milliseconds since the epoch) and the offsets before and after.
//
pub const Transition = struct {
    time: f64,
    from: Offsets,
    to: Offsets,
};

//
// Finds the zone an ID names, ignoring ASCII case. `units` holds the ID's UTF-16 or Latin-1 code
// units through `unit_at`.
//
pub fn find(id: []const u8) ?u16 {
    const entry = find_entry(id) orelse return null;
    return table.ids[entry].zone;
}

//
// The position in the table's ID list of the ID that matches `id` ignoring ASCII case. Every
// alias has its own entry, so the entry keeps the ID's own spelling, which Temporal shows.
//
pub fn find_entry(id: []const u8) ?u16 {
    var low: usize = 0;
    var high: usize = table.ids.len;
    while (low < high) {
        const middle = (low + high) / 2;
        const name = table.text_of(table.ids[middle].name);
        switch (compare_folded(name, id)) {
            .lt => low = middle + 1,
            .gt => high = middle,
            .eq => return @intCast(middle),
        }
    }
    return null;
}

//
// An ID entry's spelling and the zone it names.
//
pub fn entry_name(entry: u16) []const u8 {
    return table.text_of(table.ids[entry].name);
}

pub fn entry_zone(entry: u16) TimeZone {
    return .{ .zone = table.ids[entry].zone };
}

fn compare_folded(left: []const u8, right: []const u8) std.math.Order {
    const length = @min(left.len, right.len);
    for (0..length) |index| {
        const a = std.ascii.toLower(left[index]);
        const b = std.ascii.toLower(right[index]);
        if (a != b) {
            return std.math.order(a, b);
        }
    }
    return std.math.order(left.len, right.len);
}

//
// Reads an offset time zone: a sign then two hour digits, optionally followed by two minute
// digits with or without a colon (00-23 hours, 00-59 minutes). Returns minutes east of UTC.
//
pub fn parse_offset(text: []const u8) ?i32 {
    if (text.len < 3 or (text[0] != '+' and text[0] != '-')) {
        return null;
    }
    const sign: i32 = if (text[0] == '-') -1 else 1;
    const hours = two_digits(text[1..3]) orelse return null;
    var minutes: i32 = 0;
    switch (text.len) {
        3 => {},
        5 => minutes = two_digits(text[3..5]) orelse return null,
        6 => {
            if (text[3] != ':') return null;
            minutes = two_digits(text[4..6]) orelse return null;
        },
        else => return null,
    }
    if (hours > 23 or minutes > 59) {
        return null;
    }
    return sign * (hours * 60 + minutes);
}

fn two_digits(text: []const u8) ?i32 {
    if (!std.ascii.isDigit(text[0]) or !std.ascii.isDigit(text[1])) {
        return null;
    }
    return @as(i32, text[0] - '0') * 10 + (text[1] - '0');
}

//
// Writes a time zone's ID as resolvedOptions().timeZone gives it: the zone's canonical ID, or the
// offset as "+HH:MM".
//
pub fn write_id(writer: *std.Io.Writer, zone: TimeZone) std.Io.Writer.Error!void {
    switch (zone) {
        .fixed => |fixed| try writer.writeAll(id_of(fixed.zone.?)),
        .zone => |index| try writer.writeAll(id_of(index)),
        .offset => |minutes| {
            const magnitude: u32 = @abs(minutes);
            try writer.print("{c}{d:0>2}:{d:0>2}", .{ @as(u8, if (minutes < 0) '-' else '+'), magnitude / 60, magnitude % 60 });
        },
    }
}

pub fn id_of(index: u16) []const u8 {
    return table.text_of(table.zones[index].id);
}

//
// The zones Intl.supportedValuesOf("timeZone") lists, in order.
//
pub fn supported_count() usize {
    return table.supported.len;
}

pub fn supported_at(position: usize) []const u8 {
    return id_of(table.supported[position]);
}

//
// The table's zone Etc/GMT, whose names are Greenwich's.
//
pub fn greenwich() u16 {
    return table.gmt_zone;
}

//
// The zone UTC is.
//
pub fn utc() TimeZone {
    return .{ .zone = find("UTC").? };
}

//
// Offsets.
//

//
// The offsets of a time zone at a time value (OlsonTimeZone::getOffset with local false).
//
pub fn offsets_at(zone: TimeZone, time: f64) Offsets {
    return switch (zone) {
        .offset => |minutes| .{ .raw = @as(f64, @floatFromInt(minutes)) * 60000, .dst = 0 },
        .fixed => |fixed| .{ .raw = @as(f64, @floatFromInt(fixed.seconds)) * ms_per_second, .dst = 0 },
        .zone => |index| zone_offsets(table.zones[index].data, time, false),
    };
}

//
// The offsets of a time zone at a local time (wall-clock milliseconds), taking for a time in a
// gap or an overlap the offsets after the transition, as ICU's getOffset with local true does.
//
pub fn offsets_at_local(zone: TimeZone, local_time: f64) Offsets {
    return switch (zone) {
        .offset => |minutes| .{ .raw = @as(f64, @floatFromInt(minutes)) * 60000, .dst = 0 },
        .fixed => |fixed| .{ .raw = @as(f64, @floatFromInt(fixed.seconds)) * ms_per_second, .dst = 0 },
        .zone => |index| zone_offsets(table.zones[index].data, local_time, true),
    };
}

//
// The offsets of a zone at a time value, or at a local time when `local` (ICU's choice for a
// local time in a gap or an overlap: the offsets after the transition).
//
fn zone_offsets(data_index: u16, time: f64, local: bool) Offsets {
    const data = table.zone_data[data_index];
    if (data.final_rule != 255 and time >= final_start(data)) {
        return final_offsets(data, time, local);
    }
    return historic_offsets(data, time, local);
}

fn final_start(data: table.ZoneData) f64 {
    return @as(f64, @floatFromInt(date.days_from_civil(data.final_year, 1, 1))) * ms_per_day;
}

fn transition_count(data: table.ZoneData) usize {
    return @as(usize, data.pre_count) + data.count32 + data.post_count;
}

fn transition_seconds(data: table.ZoneData, index: usize) i64 {
    if (index < data.pre_count) {
        return table.wide_seconds[data.wide_start + index];
    }
    const in32 = index - data.pre_count;
    if (in32 < data.count32) {
        return table.seconds32[data.start32 + in32];
    }
    return table.wide_seconds[data.wide_start + data.pre_count + (in32 - data.count32)];
}

//
// The offsets in force after transition `index`, or before the first transition for -1.
//
fn type_offsets_after(data: table.ZoneData, index: isize) [2]i32 {
    const type_index: usize = if (index < 0) 0 else table.type_map[data.map_start + @as(usize, @intCast(index))];
    return table.type_offsets[data.type_start + type_index];
}

fn offsets_of_type(pair: [2]i32) Offsets {
    return .{
        .raw = @as(f64, @floatFromInt(pair[0])) * ms_per_second,
        .dst = @as(f64, @floatFromInt(pair[1])) * ms_per_second,
    };
}

fn historic_offsets(data: table.ZoneData, time: f64, local: bool) Offsets {
    const count = transition_count(data);
    if (count == 0) {
        return offsets_of_type(type_offsets_after(data, -1));
    }
    const seconds = @floor(time / ms_per_second);
    if (!local and seconds < @as(f64, @floatFromInt(transition_seconds(data, 0)))) {
        return offsets_of_type(type_offsets_after(data, -1));
    }
    var index: isize = @as(isize, @intCast(count)) - 1;
    while (index >= 0) : (index -= 1) {
        var transition: f64 = @floatFromInt(transition_seconds(data, @intCast(index)));
        if (local and seconds >= transition - 86400) {
            const after = type_offsets_after(data, index);
            transition += @floatFromInt(after[0] + after[1]);
        }
        if (seconds >= transition) {
            break;
        }
    }
    return offsets_of_type(type_offsets_after(data, index));
}

//
// SimpleTimeZone.
//

const Mode = enum { day_of_month, day_of_week_in_month, day_of_week_after, day_of_week_before };

//
// One side of a rule, decoded: the month, the mode, the day and day of week (1 Sunday to 7
// Saturday) the mode reads, the time in milliseconds and its mode (0 wall, 1 standard, 2 UTC).
//
const RuleSide = struct {
    month: i32,
    mode: Mode,
    day: i32,
    day_of_week: i32,
    time: f64,
    time_mode: u8,
};

fn decode_side(month: i8, day: i8, day_of_week: i8, time: i32, time_mode: u8) RuleSide {
    var side: RuleSide = .{
        .month = month,
        .mode = .day_of_month,
        .day = day,
        .day_of_week = day_of_week,
        .time = @as(f64, @floatFromInt(time)) * ms_per_second,
        .time_mode = time_mode,
    };
    if (day_of_week == 0) {
        side.mode = .day_of_month;
    } else if (day_of_week > 0) {
        side.mode = .day_of_week_in_month;
    } else {
        side.day_of_week = -day_of_week;
        if (day > 0) {
            side.mode = .day_of_week_after;
        } else {
            side.day = -day;
            side.mode = .day_of_week_before;
        }
    }
    return side;
}

const Simple = struct {
    raw: f64,
    savings: f64,
    start: RuleSide,
    end: RuleSide,
};

fn simple_of(data: table.ZoneData) Simple {
    const rule = table.rules[data.final_rule];
    return .{
        .raw = @as(f64, @floatFromInt(data.final_raw)) * ms_per_second,
        .savings = @as(f64, @floatFromInt(rule.savings)) * ms_per_second,
        .start = decode_side(rule.start_month, rule.start_day, rule.start_day_of_week, rule.start_time, rule.start_time_mode),
        .end = decode_side(rule.end_month, rule.end_day, rule.end_day_of_week, rule.end_time, rule.end_time_mode),
    };
}

fn month_length(year: i64, month: i32) i32 {
    const lengths = [12]i32{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    if (month == 1 and is_leap(year)) {
        return 29;
    }
    return lengths[@intCast(month)];
}

fn is_leap(year: i64) bool {
    return @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
}

// Day number (since 1970-01-01) of a date, month 0-11.
fn day_number(year: i64, month: i32, day: i32) i64 {
    return date.days_from_civil(year, month + 1, day);
}

// Day of the week of a day number, 1 Sunday to 7 Saturday.
fn weekday_of(day: i64) i32 {
    return @intCast(@mod(day + 4, 7) + 1);
}

fn final_offsets(data: table.ZoneData, time: f64, local: bool) Offsets {
    const simple = simple_of(data);
    var shifted = time;
    if (!local) {
        shifted += simple.raw;
    }
    var pass: u8 = 0;
    while (true) : (pass += 1) {
        const dst = simple_dst(simple, shifted);
        if (pass != 0 or !local or dst == 0) {
            return .{ .raw = simple.raw, .dst = dst };
        }
        shifted -= dst;
    }
}

//
// SimpleTimeZone::getOffset for a local standard time: the daylight saving in force.
//
fn simple_dst(simple: Simple, standard_time: f64) f64 {
    const day_float = @floor(standard_time / ms_per_day);
    const millis = standard_time - day_float * ms_per_day;
    const day: i64 = @intFromFloat(day_float);
    const civil = date.civil_from_days(day);
    const year = civil.year;
    const month: i32 = @intCast(civil.month);
    const dom: i32 = @intCast(civil.day);
    const dow = weekday_of(day);
    // The zone's start year is 0, so years before 1 AD have no daylight saving.
    if (year < 0) {
        return 0;
    }
    const length = month_length(year, month);
    const previous_length = if (month == 0) 31 else month_length(year, month - 1);
    const southern = simple.start.month > simple.end.month;
    const start_delta: f64 = if (simple.start.time_mode == 2) -simple.raw else 0;
    const start_compare = compare_to_rule(month, length, previous_length, dom, dow, millis, start_delta, simple.start);
    var end_compare: i32 = 0;
    if (southern != (start_compare >= 0)) {
        const end_delta: f64 = switch (simple.end.time_mode) {
            0 => simple.savings,
            2 => -simple.raw,
            else => 0,
        };
        end_compare = compare_to_rule(month, length, previous_length, dom, dow, millis, end_delta, simple.end);
    }
    if ((!southern and start_compare >= 0 and end_compare < 0) or (southern and (start_compare >= 0 or end_compare < 0))) {
        return simple.savings;
    }
    return 0;
}

fn compare_to_rule(month_in: i32, length: i32, previous_length: i32, dom_in: i32, dow_in: i32, millis_in: f64, delta: f64, side: RuleSide) i32 {
    var month = month_in;
    var dom = dom_in;
    var dow = dow_in;
    var millis = millis_in + delta;
    while (millis >= ms_per_day) {
        millis -= ms_per_day;
        dom += 1;
        dow = 1 + @mod(dow, 7);
        if (dom > length) {
            dom = 1;
            month += 1;
        }
    }
    while (millis < 0) {
        millis += ms_per_day;
        dom -= 1;
        dow = 1 + @mod(dow + 5, 7);
        if (dom < 1) {
            dom = previous_length;
            month -= 1;
        }
    }
    if (month < side.month) return -1;
    if (month > side.month) return 1;
    var rule_day = side.day;
    if (rule_day > length) {
        rule_day = length;
    }
    const rule_dom: i32 = switch (side.mode) {
        .day_of_month => rule_day,
        .day_of_week_in_month => if (rule_day > 0)
            1 + (rule_day - 1) * 7 + @mod(7 + side.day_of_week - (dow - dom + 1), 7)
        else
            length + (rule_day + 1) * 7 - @mod(7 + (dow + length - dom) - side.day_of_week, 7),
        .day_of_week_after => rule_day + @mod(49 + side.day_of_week - rule_day - dow + dom, 7),
        .day_of_week_before => rule_day - @mod(49 - side.day_of_week + rule_day + dow - dom, 7),
    };
    if (dom < rule_dom) return -1;
    if (dom > rule_dom) return 1;
    if (millis < side.time) return -1;
    if (millis > side.time) return 1;
    return 0;
}

//
// The time (milliseconds since the epoch) one side of a rule starts in a year, given the offsets
// before it (AnnualTimeZoneRule::getStartInYear).
//
fn side_start(side: RuleSide, year: i64, previous_raw: f64, previous_dst: f64) f64 {
    var rule_day: i64 = undefined;
    if (side.mode == .day_of_month) {
        rule_day = day_number(year, side.month, side.day);
    } else {
        var after = true;
        if (side.mode == .day_of_week_in_month) {
            if (side.day > 0) {
                rule_day = day_number(year, side.month, 1) + 7 * @as(i64, side.day - 1);
            } else {
                after = false;
                rule_day = day_number(year, side.month, month_length(year, side.month)) + 7 * @as(i64, side.day + 1);
            }
        } else {
            var dom = side.day;
            if (side.mode == .day_of_week_before) {
                after = false;
                if (side.month == 1 and dom == 29 and !is_leap(year)) {
                    dom -= 1;
                }
            }
            rule_day = day_number(year, side.month, dom);
        }
        var delta = side.day_of_week - weekday_of(rule_day);
        if (after) {
            if (delta < 0) delta += 7;
        } else {
            if (delta > 0) delta -= 7;
        }
        rule_day += delta;
    }
    var result = @as(f64, @floatFromInt(rule_day)) * ms_per_day + side.time;
    if (side.time_mode != 2) {
        result -= previous_raw;
    }
    if (side.time_mode == 0) {
        result -= previous_dst;
    }
    return result;
}

fn year_of(time: f64) i64 {
    return date.civil_from_days(@intFromFloat(@floor(time / ms_per_day))).year;
}

//
// An annual rule from a start year on: when its side starts, and the offsets it brings.
//
const Annual = struct {
    side: RuleSide,
    start_year: i64,
    // The offsets before it starts, used to place its local start time.
    previous: Offsets,
    to: Offsets,

    fn start_in(annual: Annual, year: i64) f64 {
        return side_start(annual.side, year, annual.previous.raw, annual.previous.dst);
    }

    fn next_start(annual: Annual, base: f64, inclusive: bool) f64 {
        const year = year_of(base);
        if (year < annual.start_year) {
            return annual.start_in(annual.start_year);
        }
        const start = annual.start_in(year);
        if (start < base or (!inclusive and start == base)) {
            return annual.start_in(year + 1);
        }
        return start;
    }

    fn previous_start(annual: Annual, base: f64, inclusive: bool) ?f64 {
        const year = year_of(base);
        if (year < annual.start_year) {
            return null;
        }
        const start = annual.start_in(year);
        if (start > base or (!inclusive and start == base)) {
            if (year - 1 < annual.start_year) {
                return null;
            }
            return annual.start_in(year - 1);
        }
        return start;
    }
};

const FinalRules = struct {
    daylight: Annual,
    standard: Annual,
    first: Transition,
};

fn final_rules(data: table.ZoneData) FinalRules {
    const simple = simple_of(data);
    const standard_offsets: Offsets = .{ .raw = simple.raw, .dst = 0 };
    const daylight_offsets: Offsets = .{ .raw = simple.raw, .dst = simple.savings };
    const daylight: Annual = .{ .side = simple.start, .start_year = data.final_year, .previous = standard_offsets, .to = daylight_offsets };
    const standard: Annual = .{ .side = simple.end, .start_year = data.final_year, .previous = daylight_offsets, .to = standard_offsets };
    const first_daylight = daylight.start_in(data.final_year);
    const first_standard = standard.start_in(data.final_year);
    const first: Transition = if (first_standard < first_daylight)
        .{ .time = first_standard, .from = daylight_offsets, .to = standard_offsets }
    else
        .{ .time = first_daylight, .from = standard_offsets, .to = daylight_offsets };
    return .{ .daylight = daylight, .standard = standard, .first = first };
}

fn uses_daylight(data: table.ZoneData) bool {
    const rule = table.rules[data.final_rule];
    return rule.start_day != 0 and rule.end_day != 0;
}

fn final_next(data: table.ZoneData, base: f64, inclusive: bool) ?Transition {
    const rules = final_rules(data);
    if (base < rules.first.time or (inclusive and base == rules.first.time)) {
        return rules.first;
    }
    const standard = rules.standard.next_start(base, inclusive);
    const daylight = rules.daylight.next_start(base, inclusive);
    if (standard < daylight) {
        return .{ .time = standard, .from = rules.daylight.to, .to = rules.standard.to };
    }
    if (daylight < standard) {
        return .{ .time = daylight, .from = rules.standard.to, .to = rules.daylight.to };
    }
    return null;
}

fn final_previous(data: table.ZoneData, base: f64, inclusive: bool) ?Transition {
    const rules = final_rules(data);
    if (base < rules.first.time or (!inclusive and base == rules.first.time)) {
        return null;
    }
    const standard = rules.standard.previous_start(base, inclusive);
    const daylight = rules.daylight.previous_start(base, inclusive);
    if (standard) |s| {
        if (daylight == null or s > daylight.?) {
            return .{ .time = s, .from = rules.daylight.to, .to = rules.standard.to };
        }
    }
    if (daylight) |d| {
        if (standard == null or d > standard.?) {
            return .{ .time = d, .from = rules.standard.to, .to = rules.daylight.to };
        }
    }
    return null;
}

//
// The first transition of the final rule (OlsonTimeZone's firstFinalTZTransition).
//
fn first_final_transition(data: table.ZoneData) Transition {
    const count = transition_count(data);
    const before = offsets_of_type(type_offsets_after(data, @as(isize, @intCast(count)) - 1));
    if (uses_daylight(data)) {
        const next = final_next(data, final_start(data), false).?;
        return .{ .time = next.time, .from = before, .to = next.to };
    }
    const simple = simple_of(data);
    return .{ .time = final_start(data), .from = before, .to = .{ .raw = simple.raw, .dst = 0 } };
}

// The first transition whose type is not the initial one (OlsonTimeZone's firstTZTransitionIdx).
fn first_historic_index(data: table.ZoneData) usize {
    const count = transition_count(data);
    var index: usize = 0;
    while (index < count and table.type_map[data.map_start + index] == 0) : (index += 1) {}
    return index;
}

fn historic_transition(data: table.ZoneData, index: usize) Transition {
    return .{
        .time = @as(f64, @floatFromInt(transition_seconds(data, index))) * ms_per_second,
        .from = offsets_of_type(type_offsets_after(data, @as(isize, @intCast(index)) - 1)),
        .to = offsets_of_type(type_offsets_after(data, @intCast(index))),
    };
}

fn same_offsets(left: Offsets, right: Offsets) bool {
    return left.raw == right.raw and left.dst == right.dst;
}

//
// The next transition after a time, or at it when `inclusive` (BasicTimeZone::getNextTransition).
//
pub fn next_transition(zone: TimeZone, base: f64, inclusive: bool) ?Transition {
    const index = zone.zone_index() orelse return null;
    const data = table.zone_data[table.zones[index].data];
    if (data.final_rule != 255) {
        const first = first_final_transition(data);
        if (inclusive and base == first.time) {
            return first;
        }
        if (base >= first.time) {
            if (uses_daylight(data)) {
                return final_next(data, base, inclusive);
            }
            return null;
        }
    }
    const count = transition_count(data);
    const first_index = first_historic_index(data);
    if (first_index >= count) {
        return null;
    }
    var position: usize = count;
    while (position > first_index) {
        const time = @as(f64, @floatFromInt(transition_seconds(data, position - 1))) * ms_per_second;
        if (base > time or (!inclusive and base == time)) {
            break;
        }
        position -= 1;
    }
    if (position == count) {
        if (data.final_rule != 255) {
            return first_final_transition(data);
        }
        return null;
    }
    const transition = historic_transition(data, position);
    if (position > first_index and same_offsets(transition.from, transition.to)) {
        return next_transition(zone, transition.time, false);
    }
    return transition;
}

//
// The last transition before a time, or at it when `inclusive`.
//
pub fn previous_transition(zone: TimeZone, base: f64, inclusive: bool) ?Transition {
    const index = zone.zone_index() orelse return null;
    const data = table.zone_data[table.zones[index].data];
    if (data.final_rule != 255) {
        const first = first_final_transition(data);
        if (inclusive and base == first.time) {
            return first;
        }
        if (base > first.time) {
            if (uses_daylight(data)) {
                return final_previous(data, base, inclusive);
            }
            return first;
        }
    }
    const count = transition_count(data);
    const first_index = first_historic_index(data);
    if (first_index >= count) {
        return null;
    }
    var position: isize = @as(isize, @intCast(count)) - 1;
    while (position >= @as(isize, @intCast(first_index))) : (position -= 1) {
        const time = @as(f64, @floatFromInt(transition_seconds(data, @intCast(position)))) * ms_per_second;
        if (base > time or (inclusive and base == time)) {
            break;
        }
    }
    if (position < @as(isize, @intCast(first_index))) {
        return null;
    }
    const transition = historic_transition(data, @intCast(position));
    if (position > @as(isize, @intCast(first_index)) and same_offsets(transition.from, transition.to)) {
        return previous_transition(zone, transition.time, false);
    }
    return transition;
}

//
// Names.
//

pub const NameStyle = enum { short, long, short_offset, long_offset, short_generic, long_generic };

// The order of a zone's or metazone's names in the table.
const NameKind = enum(u3) { long_standard, long_daylight, long_generic, short_standard, short_daylight, short_generic };

fn zone_name(index: u16, kind: NameKind) []const u8 {
    return table.text_of(table.zones[index].names[@intFromEnum(kind)]);
}

fn metazone_name(metazone: u8, kind: NameKind) []const u8 {
    return table.text_of(table.metazones[metazone].names[@intFromEnum(kind)]);
}

//
// The metazone a zone is in at a time, if any.
//
fn metazone_at(index: u16, time: f64) ?u8 {
    const zone = table.zones[index];
    for (table.spans[zone.spans_start..][0..zone.spans_count]) |span| {
        if (@as(f64, @floatFromInt(span.from)) <= time and @as(f64, @floatFromInt(span.to)) > time) {
            return span.metazone;
        }
    }
    return null;
}

//
// A zone's name of one kind at a time: its own, else its metazone's (TimeZoneNames::getDisplayName).
//
fn display_name(index: u16, kind: NameKind, time: f64) []const u8 {
    const own = zone_name(index, kind);
    if (own.len > 0) {
        return own;
    }
    const metazone = metazone_at(index, time) orelse return "";
    return metazone_name(metazone, kind);
}

//
// A metazone's golden zone in a region, or the world's.
//
fn reference_zone(metazone: u8, region: [2]u8) u16 {
    for (table.metazone_regions) |entry| {
        if (entry.metazone == metazone and std.mem.eql(u8, &entry.region, &region)) {
            return entry.zone;
        }
    }
    return table.metazones[metazone].world;
}

//
// Writes a time zone's name in a style at a time, in English (SimpleDateFormat's z, zzzz, O,
// OOOO, v and vvvv).
//
pub fn write_name(writer: *std.Io.Writer, zone: TimeZone, style: NameStyle, time: f64) std.Io.Writer.Error!void {
    const offsets = offsets_at(zone, time);
    const offset = offsets.total();
    if (zone.zone_index()) |index| {
        {
            switch (style) {
                .short, .long => {
                    const daylight = offsets.dst != 0;
                    const kind: NameKind = if (style == .short)
                        (if (daylight) .short_daylight else .short_standard)
                    else
                        (if (daylight) .long_daylight else .long_standard);
                    const name = display_name(index, kind, time);
                    if (name.len > 0) {
                        return writer.writeAll(name);
                    }
                },
                .short_generic, .long_generic => {
                    if (try write_generic(writer, index, style == .long_generic, time, offsets)) {
                        return;
                    }
                    const location = table.text_of(table.zones[index].location);
                    if (location.len > 0) {
                        return writer.writeAll(location);
                    }
                },
                .short_offset, .long_offset => {},
            }
        }
    }
    const short = style == .short or style == .short_offset or style == .short_generic;
    try write_localized_gmt(writer, offset, short);
}

//
// Writes a time zone's long name of standard or daylight saving time as it is named now, or its
// localized GMT offset when it has none, for Date.prototype.toString (TimeZone::getDisplayName
// with LONG, which V8 calls).
//
pub fn write_display_name(writer: *std.Io.Writer, zone: TimeZone, daylight: bool, now: f64) std.Io.Writer.Error!void {
    if (zone.zone_index()) |index| {
        const name = display_name(index, if (daylight) .long_daylight else .long_standard, now);
        if (name.len > 0) {
            return writer.writeAll(name);
        }
    }
    const offsets = offsets_at(zone, now);
    var offset = offsets.raw;
    if (daylight) {
        // The saving of the zone's present rule, which half a year away holds when it does not now.
        offset += @max(offsets.dst, offsets_at(zone, now + dst_check_range).dst);
    }
    try write_localized_gmt(writer, offset, false);
}

//
// TimeZoneGenericNames' non-location name. Returns false when the zone has none.
//
fn write_generic(writer: *std.Io.Writer, index: u16, long: bool, time: f64, offsets: Offsets) std.Io.Writer.Error!bool {
    const generic_kind: NameKind = if (long) .long_generic else .short_generic;
    const own = zone_name(index, generic_kind);
    if (own.len > 0) {
        try writer.writeAll(own);
        return true;
    }
    const metazone = metazone_at(index, time) orelse return false;
    const zone: TimeZone = .{ .zone = index };
    if (offsets.dst == 0) {
        var use_standard = true;
        if (previous_transition(zone, time, true)) |before| {
            if (time - before.time < dst_check_range and before.from.dst != 0) {
                use_standard = false;
            }
        }
        if (use_standard) {
            if (next_transition(zone, time, false)) |after| {
                if (after.time - time < dst_check_range and after.to.dst != 0) {
                    use_standard = false;
                }
            }
        }
        if (use_standard) {
            const standard = display_name(index, if (long) .long_standard else .short_standard, time);
            if (standard.len > 0 and !std.ascii.eqlIgnoreCase(standard, metazone_name(metazone, generic_kind))) {
                try writer.writeAll(standard);
                return true;
            }
        }
    }
    const name = metazone_name(metazone, generic_kind);
    if (name.len == 0) {
        return false;
    }
    const golden = reference_zone(metazone, "US".*);
    if (golden != index) {
        const golden_offsets = zone_offsets(table.zones[golden].data, time + offsets.raw + offsets.dst, true);
        if (golden_offsets.raw != offsets.raw or golden_offsets.dst != offsets.dst) {
            try write_partial_location(writer, index, metazone, name);
            return true;
        }
    }
    try writer.writeAll(name);
    return true;
}

//
// "{metazone name} ({location})": the country when the zone is the metazone's golden zone there,
// else the exemplar city, else the ID.
//
fn write_partial_location(writer: *std.Io.Writer, index: u16, metazone: u8, name: []const u8) std.Io.Writer.Error!void {
    const zone = table.zones[index];
    var location: []const u8 = undefined;
    if (zone.region[0] != ' ') {
        if (reference_zone(metazone, zone.region) == index) {
            location = table.text_of(zone.country);
        } else {
            location = table.text_of(zone.exemplar);
        }
    } else {
        location = table.text_of(zone.exemplar);
        if (location.len == 0) {
            location = id_of(index);
        }
    }
    try writer.print("{s} ({s})", .{ name, location });
}

//
// The localized GMT format: "GMT+5:30" (short) or "GMT+05:30" (long), with seconds when the
// offset has them; "GMT+0" and "GMT+00:00" for zero. An offset of a day or more, which only a TZ
// such as "GMT+24" gives, is one ICU writes nothing for.
//
pub fn write_localized_gmt(writer: *std.Io.Writer, offset: f64, short: bool) std.Io.Writer.Error!void {
    const total_seconds: i64 = @intFromFloat(@trunc(offset / ms_per_second));
    const magnitude: u64 = @abs(total_seconds);
    if (magnitude >= std.time.s_per_day) {
        return;
    }
    const hours = magnitude / 3600;
    const minutes = (magnitude / 60) % 60;
    const seconds = magnitude % 60;
    try writer.print("GMT{c}", .{@as(u8, if (total_seconds < 0) '-' else '+')});
    if (short) {
        try writer.print("{d}", .{hours});
        if (minutes != 0 or seconds != 0) {
            try writer.print(":{d:0>2}", .{minutes});
        }
    } else {
        try writer.print("{d:0>2}:{d:0>2}", .{ hours, minutes });
    }
    if (seconds != 0) {
        try writer.print(":{d:0>2}", .{seconds});
    }
}

test {
    _ = @import("intl-time-zone.test.zig");
}
