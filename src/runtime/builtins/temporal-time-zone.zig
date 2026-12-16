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
// ToTemporalTimeZoneIdentifier(temporalTimeZoneLike) for a value that is not a
// ZonedDateTime: a string naming a zone.
//
pub fn to_identifier(rt: *Runtime, value: Value) Thrown!TimeZone {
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

test {
    _ = @import("temporal-time-zone.test.zig");
}
