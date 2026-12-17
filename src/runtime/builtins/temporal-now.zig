//
// Built-in area: Temporal.Now (ECMA-262 Temporal, 2). The current exact time and the host's
// time zone. docs/temporal.md describes it.
//

const std = @import("std");
const define = @import("define.zig");
const platform_module = @import("../platform.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_calendar = @import("../temporal-calendar.zig");
const temporal_instant = @import("temporal-instant.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_plain_date = @import("temporal-plain-date.zig");
const temporal_plain_time = @import("temporal-plain-time.zig");
const time_zone = @import("temporal-time-zone.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

pub fn install(rt: *Runtime) Value {
    const now = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    _ = define.define_method(rt, now, "instant", instant, 0);
    _ = define.define_method(rt, now, "timeZoneId", time_zone_id, 0);
    _ = define.define_method(rt, now, "plainDateTimeISO", plain_date_time_iso, 0);
    _ = define.define_method(rt, now, "zonedDateTimeISO", @import("temporal-zoned-date-time.zig").now, 0);
    _ = define.define_method(rt, now, "plainDateISO", plain_date_iso, 0);
    _ = define.define_method(rt, now, "plainTimeISO", plain_time_iso, 0);
    define.define_string_tag(rt, now, "Temporal.Now");
    return now;
}

//
// Temporal.Now.instant(): the current time as an Instant.
//
fn instant(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return temporal_instant.now(rt);
}

//
// Temporal.Now.timeZoneId(): the host's time zone identifier.
//
fn time_zone_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return time_zone.id_value(rt, time_zone.system(rt));
}

//
// The wall-clock date and time now in the time zone given as the first argument, or in the
// host's when none is given.
//
pub fn local_now(rt: *Runtime, call: *const NativeCall) Thrown!temporal_iso.DateTime {
    const given = define.argument(call, 0);
    const zone = if (given == value_module.undefined_value) time_zone.system(rt) else try time_zone.to_identifier(rt, given);
    const nanoseconds: i128 = platform_module.wall_clock_nanoseconds(&rt.platform);
    const local = temporal_iso.date_time_of_epoch(nanoseconds + time_zone.offset_nanoseconds(zone, nanoseconds));
    std.debug.assert(temporal_calendar.is_within_limits(.{ .year = local.date.year, .month = local.date.month, .day = local.date.day }));
    return local;
}

//
// Temporal.Now.plainDateISO(temporalTimeZoneLike): today's date in the time zone.
//
pub fn plain_date_iso(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const local = try local_now(rt, call);
    return temporal_plain_date.create(rt, local.date, value_module.undefined_value);
}

//
// Temporal.Now.plainTimeISO(temporalTimeZoneLike): the time of day now in the time zone.
//
pub fn plain_time_iso(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const local = try local_now(rt, call);
    return temporal_plain_time.create(rt, local.time, value_module.undefined_value);
}

//
// Temporal.Now.plainDateTimeISO(temporalTimeZoneLike): the date and time of day now in the
// time zone.
//
pub fn plain_date_time_iso(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const local = try local_now(rt, call);
    return @import("temporal-plain-date-time.zig").create(rt, local, value_module.undefined_value);
}

test {
    _ = @import("temporal-now.test.zig");
}
