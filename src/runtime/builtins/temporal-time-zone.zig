//
// The time zones Temporal works with: a named zone from the time-zone table, kept by its ID
// entry so it shows the spelling it was given in, or a fixed offset in minutes. Their offsets
// come from intl-time-zone.zig, the same data Intl.DateTimeFormat uses. docs/temporal.md
// describes how Temporal reads and writes them.
//

const std = @import("std");
const intl_time_zone = @import("intl-time-zone.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const temporal = @import("temporal.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_parse = @import("../temporal-parse.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

pub const TimeZone = union(enum) {
    // An entry of the table's ID list.
    named: u16,
    // Minutes east of UTC.
    offset: i32,
};

//
// The zone a parsed time zone names, or null for a name not in the table.
//
pub fn from_parsed(zone: temporal_parse.Zone) ?TimeZone {
    return switch (zone) {
        .name => |name| .{ .named = intl_time_zone.find_entry(name) orelse return null },
        .offset => |offset| .{ .offset = offset.minutes() },
    };
}

pub fn utc() TimeZone {
    return .{ .named = intl_time_zone.find_entry("UTC").? };
}

//
// TimeZone::try_from_str: a bare identifier, else the zone a date-time string carries.
//
pub fn from_text(text: []const u8) ?TimeZone {
    if (temporal_parse.parse_time_zone_identifier(text)) |zone| {
        if (from_parsed(zone)) |found| return found;
    } else |_| {}
    const found = temporal_parse.parse_time_zone_from_string(text) orelse return null;
    return switch (found) {
        .utc => utc(),
        .zone => |zone| from_parsed(zone),
    };
}

//
// ToTemporalTimeZoneIdentifier(temporalTimeZoneLike): a ZonedDateTime's zone, or a string
// naming a zone.
//
pub fn to_identifier(rt: *Runtime, value: Value) Thrown!TimeZone {
    if (@import("../object-layout.zig").is_class(value, .temporal_zoned_date_time)) {
        return @import("temporal-zoned-date-time.zig").zoned_of(value).zone;
    }
    if (!value_module.is_string(value)) {
        return temporal.throw_temporal(rt, .type_error, "Time zone must be string or ZonedDateTime object.");
    }
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    string.append_utf8(rt, &bytes, gpa, value, true) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    return from_text(bytes.items) orelse temporal.throw_temporal(rt, .range_error, "Not a valid time zone string");
}

//
// The zone's offset from UTC at an instant, in nanoseconds.
//
pub fn offset_nanoseconds(zone: TimeZone, epoch_nanoseconds: i128) i128 {
    return switch (zone) {
        .offset => |minutes| @as(i128, minutes) * 60_000_000_000,
        .named => |entry| blk: {
            const milliseconds: f64 = @floatFromInt(@divFloor(epoch_nanoseconds, 1_000_000));
            const offsets = intl_time_zone.offsets_at(intl_time_zone.entry_zone(entry), milliseconds);
            break :blk @as(i128, @intFromFloat(offsets.total())) * 1_000_000;
        },
    };
}

//
// The zone's ID: the name as the table spells it, or the offset as "+HH:MM".
//
pub fn write_id(writer: *std.Io.Writer, zone: TimeZone) std.Io.Writer.Error!void {
    switch (zone) {
        .named => |entry| try writer.writeAll(intl_time_zone.entry_name(entry)),
        .offset => |minutes| try write_offset_minutes(writer, minutes),
    }
}

pub fn write_offset_minutes(writer: *std.Io.Writer, minutes: i32) std.Io.Writer.Error!void {
    const magnitude: u32 = @abs(minutes);
    try writer.print("{c}{d:0>2}:{d:0>2}", .{ @as(u8, if (minutes < 0) '-' else '+'), magnitude / 60, magnitude % 60 });
}

//
// SystemTimeZoneIdentifier(). jsn reads only the host's offset from UTC, not its zone's name,
// so the system zone is UTC when that offset is zero now and the offset otherwise, the same
// rule Date's local time follows.
//
pub fn system(rt: *Runtime) TimeZone {
    const nanoseconds = platform_module.wall_clock_nanoseconds(&rt.platform);
    const minutes = platform_module.local_offset_minutes(&rt.platform, @intCast(nanoseconds / 1_000_000));
    if (minutes == 0) return utc();
    return .{ .offset = minutes };
}

pub fn id_value(rt: *Runtime, zone: TimeZone) Value {
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    write_id(&writer, zone) catch unreachable;
    return string.string_from_latin1(rt, writer.buffered());
}

//
// TimeZone::try_from_identifier_str, which the ZonedDateTime constructor uses: the whole
// string must be a zone name or a minute offset.
//
pub fn from_identifier(rt: *Runtime, value: Value) Thrown!TimeZone {
    if (!value_module.is_string(value)) {
        return temporal.throw_temporal(rt, .type_error, "Time zone must be string");
    }
    var bytes = temporal.utf8_of(rt, value);
    defer temporal.free_utf8(rt, &bytes);
    const zone = temporal_parse.parse_time_zone_identifier(bytes.items) catch {
        return temporal.throw_temporal(rt, .range_error, "Invalid TimeZone Identifier");
    };
    return from_parsed(zone) orelse temporal.throw_temporal(rt, .range_error, "Unknown time zone identifier");
}

//
// TimeZoneEquals: two named zones are equal when they name the same zone, an alias and its
// primary name included; two offsets when their minutes are; a name never equals an offset.
//
pub fn equals(one: TimeZone, two: TimeZone) bool {
    return switch (one) {
        .named => |entry| switch (two) {
            .named => |other| std.meta.eql(intl_time_zone.entry_zone(entry), intl_time_zone.entry_zone(other)),
            .offset => false,
        },
        .offset => |minutes| switch (two) {
            .named => false,
            .offset => |other| minutes == other,
        },
    };
}

// ==== Local times ====

const nanoseconds_per_day = temporal_iso.nanoseconds_per_day;

//
// The ways to pick one instant for a wall-clock time that a zone shows twice or skips.
//
pub const Disambiguation = enum { compatible, earlier, later, reject };

pub const disambiguation_names = [_][]const u8{ "compatible", "earlier", "later", "reject" };

//
// DayRange is a local time more than 10^8 days from the epoch; EpochRange an instant outside
// an Instant's range; Ambiguous a time that `reject` refuses to pick for.
//
pub const Error = error{ DayRange, EpochRange, Ambiguous };

pub fn throw_error(rt: *Runtime, failure: Error) Thrown {
    return switch (failure) {
        error.DayRange => temporal.throw_temporal(rt, .range_error, "Not in a valid ISO day range."),
        error.EpochRange => temporal.throw_temporal(rt, .range_error, "Instant nanoseconds are not within a valid epoch range."),
        error.Ambiguous => temporal.throw_temporal(rt, .range_error, "Rejecting ambiguous time zones."),
    };
}

//
// GetPossibleEpochNanoseconds: the instants, earliest first, at which the zone's wall clock
// shows `local` (a date-time written as nanoseconds as if it were UTC). None is a time in a
// gap, which keeps the zone's offsets a day before and a day after; two a time in an overlap.
//
pub const Candidates = struct {
    count: u2 = 0,
    epochs: [2]i128 = .{ 0, 0 },
    offset_before: i128 = 0,
    offset_after: i128 = 0,

    pub fn slice(candidates: *const Candidates) []const i128 {
        return candidates.epochs[0..candidates.count];
    }
};

pub fn possible_epochs(zone: TimeZone, local: i128) Error!Candidates {
    var result: Candidates = .{};
    switch (zone) {
        .offset => |minutes| {
            const epoch = local - @as(i128, minutes) * 60_000_000_000;
            if (@abs(@divFloor(epoch, nanoseconds_per_day)) > 100_000_000) return error.DayRange;
            result.count = 1;
            result.epochs[0] = epoch;
        },
        .named => {
            result.offset_before = offset_nanoseconds(zone, local - nanoseconds_per_day);
            result.offset_after = offset_nanoseconds(zone, local + nanoseconds_per_day);
            for ([_]i128{ local - result.offset_before, local - result.offset_after }) |epoch| {
                if (offset_nanoseconds(zone, epoch) != local - epoch) continue;
                if (result.count == 1 and result.epochs[0] == epoch) continue;
                result.epochs[result.count] = epoch;
                result.count += 1;
            }
            if (result.count == 2 and result.epochs[0] > result.epochs[1]) {
                std.mem.swap(i128, &result.epochs[0], &result.epochs[1]);
            }
        },
    }
    for (result.slice()) |epoch| {
        if (!temporal_iso.is_valid_epoch_nanoseconds(epoch)) return error.EpochRange;
    }
    std.debug.assert(result.count <= 2);
    return result;
}

//
// DisambiguatePossibleEpochNanoseconds: one candidate is the answer; of two, `later` takes the
// second and the rest the first; in a gap the time moves by the gap's length, back for
// `earlier` and forward otherwise.
//
pub fn disambiguate(zone: TimeZone, local: i128, candidates: Candidates, mode: Disambiguation) Error!i128 {
    switch (candidates.count) {
        1 => return candidates.epochs[0],
        2 => return switch (mode) {
            .compatible, .earlier => candidates.epochs[0],
            .later => candidates.epochs[1],
            .reject => error.Ambiguous,
        },
        else => {},
    }
    if (mode == .reject) return error.Ambiguous;
    const gap = candidates.offset_after - candidates.offset_before;
    std.debug.assert(gap > 0);
    if (mode == .earlier) {
        const earlier = try possible_epochs(zone, local - gap);
        if (earlier.count == 0) return error.EpochRange;
        return earlier.epochs[0];
    }
    const later = try possible_epochs(zone, local + gap);
    if (later.count == 0) return error.EpochRange;
    return later.epochs[later.count - 1];
}

//
// GetEpochNanosecondsFor(timeZone, isoDateTime, disambiguation).
//
pub fn epoch_for(zone: TimeZone, local: i128, mode: Disambiguation) Error!i128 {
    return disambiguate(zone, local, try possible_epochs(zone, local), mode);
}

//
// GetStartOfDay: the first instant of the day, or, when midnight falls in a gap, the
// transition that starts the gap.
//
pub fn start_of_day(zone: TimeZone, date: temporal_iso.Date) Error!i128 {
    const local = @as(i128, temporal_iso.epoch_days(date.year, date.month, date.day)) * nanoseconds_per_day;
    const candidates = try possible_epochs(zone, local);
    if (candidates.count > 0) return candidates.epochs[0];
    const found = transition(zone, local - candidates.offset_after, .next) orelse return error.EpochRange;
    std.debug.assert(found <= local - candidates.offset_before);
    return found;
}

//
// The local date-time the zone's wall clock shows at an instant.
//
pub fn local_of(zone: TimeZone, epoch: i128) temporal_iso.DateTime {
    return temporal_iso.date_time_of_epoch(epoch + offset_nanoseconds(zone, epoch));
}

// ==== Transitions ====

pub const Direction = enum { next, previous };

//
// GetNamedTimeZoneNextTransition and its previous counterpart: the first instant after (or
// last before) `epoch` at which the zone's offset changes, or null for an offset zone, a zone
// with no such change, or one outside an Instant's range. A change of the daylight saving
// part that leaves the total offset the same is not a transition here.
//
pub fn transition(zone: TimeZone, epoch: i128, direction: Direction) ?i128 {
    const entry = switch (zone) {
        .named => |found| found,
        .offset => return null,
    };
    const intl_zone = intl_time_zone.entry_zone(entry);
    var base: f64 = @floatFromInt(switch (direction) {
        .next => @divFloor(epoch, 1_000_000),
        .previous => -@divFloor(-epoch, 1_000_000),
    });
    var steps: usize = 0;
    while (steps < 10_000) : (steps += 1) {
        const found = switch (direction) {
            .next => intl_time_zone.next_transition(intl_zone, base, false),
            .previous => intl_time_zone.previous_transition(intl_zone, base, false),
        } orelse return null;
        if (found.from.total() != found.to.total()) {
            const nanoseconds = @as(i128, @intFromFloat(found.time)) * 1_000_000;
            if (!temporal_iso.is_valid_epoch_nanoseconds(nanoseconds)) return null;
            return nanoseconds;
        }
        base = found.time;
    }
    return null;
}

test {
    _ = @import("temporal-time-zone.test.zig");
}
