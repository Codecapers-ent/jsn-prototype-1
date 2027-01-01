//
// Date (ECMA-262 2025 clause 21.4): the constructor, Date.now, Date.parse and Date.UTC, and the
// prototype's getters, setters and string forms. A Date object is a wrapper object of class date
// whose primitive is its time value, a number of milliseconds since 1970-01-01T00:00:00Z or NaN.
// Local time comes from the machine's time zone, which host-time-zone.zig finds.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const date_format = @import("intl-date-format.zig");
const date_time_format = @import("intl-date-time-format.zig");
const host_time_zone = @import("host-time-zone.zig");
const time_zone = @import("intl-time-zone.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const global_object = @import("global-object.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const temporal_instant = @import("temporal-instant.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const WrapperObject = object_layout.WrapperObject;
const argument = define.argument;
const attribute = property_table.attribute;

const nan = std.math.nan(f64);
pub const ms_per_second: f64 = 1000;
pub const ms_per_minute: f64 = 60000;
pub const ms_per_hour: f64 = 3600000;
pub const ms_per_day: f64 = 86400000;

//
// The largest magnitude of a time value: 100,000,000 days either side of the epoch.
//
pub const max_time: f64 = 8.64e15;

const weekday_names = [7][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
const month_names = [12][]const u8{
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
};

//
// The fields of a time value, in the order the setters name them: year, month (0-11), date
// (1-31), hours, minutes, seconds, milliseconds.
//
pub const field = struct {
    pub const year: usize = 0;
    pub const month: usize = 1;
    pub const date: usize = 2;
    pub const hours: usize = 3;
    pub const minutes: usize = 4;
    pub const seconds: usize = 5;
    pub const milliseconds: usize = 6;
};

//
// Installs Date and Date.prototype.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype_object = object.allocate_object(rt, object_layout.Object, .ordinary, object_prototype);
    const prototype = object_layout.value_of_object(prototype_object);
    const constructor = define.create_constructor(rt, date_constructor, "Date", 7, prototype, 0);
    define.set_intrinsic(rt, .date_prototype, prototype);
    define.set_intrinsic(rt, .date_constructor, constructor);

    define.method(rt, constructor, "now", date_now, 0, @src());
    define.method(rt, constructor, "parse", date_parse, 1, @src());
    define.method(rt, constructor, "UTC", date_utc, 7, @src());

    define.method(rt, prototype, "getTime", get_time, 0, @src());
    define.method(rt, prototype, "valueOf", get_time, 0, @src());
    define.method(rt, prototype, "getTimezoneOffset", get_timezone_offset, 0, @src());
    define.method(rt, prototype, "getFullYear", getter(.year, true), 0, @src());
    define.method(rt, prototype, "getMonth", getter(.month, true), 0, @src());
    define.method(rt, prototype, "getDate", getter(.date, true), 0, @src());
    define.method(rt, prototype, "getDay", getter(.day, true), 0, @src());
    define.method(rt, prototype, "getHours", getter(.hours, true), 0, @src());
    define.method(rt, prototype, "getMinutes", getter(.minutes, true), 0, @src());
    define.method(rt, prototype, "getSeconds", getter(.seconds, true), 0, @src());
    define.method(rt, prototype, "getMilliseconds", getter(.milliseconds, true), 0, @src());
    define.method(rt, prototype, "getYear", getter(.short_year, true), 0, @src());
    define.method(rt, prototype, "getUTCFullYear", getter(.year, false), 0, @src());
    define.method(rt, prototype, "getUTCMonth", getter(.month, false), 0, @src());
    define.method(rt, prototype, "getUTCDate", getter(.date, false), 0, @src());
    define.method(rt, prototype, "getUTCDay", getter(.day, false), 0, @src());
    define.method(rt, prototype, "getUTCHours", getter(.hours, false), 0, @src());
    define.method(rt, prototype, "getUTCMinutes", getter(.minutes, false), 0, @src());
    define.method(rt, prototype, "getUTCSeconds", getter(.seconds, false), 0, @src());
    define.method(rt, prototype, "getUTCMilliseconds", getter(.milliseconds, false), 0, @src());

    define.method(rt, prototype, "setTime", set_time, 1, @src());
    define.method(rt, prototype, "setMilliseconds", setter(field.milliseconds, 1, true), 1, @src());
    define.method(rt, prototype, "setSeconds", setter(field.seconds, 2, true), 2, @src());
    define.method(rt, prototype, "setMinutes", setter(field.minutes, 3, true), 3, @src());
    define.method(rt, prototype, "setHours", setter(field.hours, 4, true), 4, @src());
    define.method(rt, prototype, "setDate", setter(field.date, 1, true), 1, @src());
    define.method(rt, prototype, "setMonth", setter(field.month, 2, true), 2, @src());
    define.method(rt, prototype, "setFullYear", setter(field.year, 3, true), 3, @src());
    define.method(rt, prototype, "setUTCMilliseconds", setter(field.milliseconds, 1, false), 1, @src());
    define.method(rt, prototype, "setUTCSeconds", setter(field.seconds, 2, false), 2, @src());
    define.method(rt, prototype, "setUTCMinutes", setter(field.minutes, 3, false), 3, @src());
    define.method(rt, prototype, "setUTCHours", setter(field.hours, 4, false), 4, @src());
    define.method(rt, prototype, "setUTCDate", setter(field.date, 1, false), 1, @src());
    define.method(rt, prototype, "setUTCMonth", setter(field.month, 2, false), 2, @src());
    define.method(rt, prototype, "setUTCFullYear", setter(field.year, 3, false), 3, @src());
    define.method(rt, prototype, "setYear", set_year, 1, @src());

    define.method(rt, prototype, "toISOString", to_iso_string, 0, @src());
    define.method(rt, prototype, "toJSON", to_json, 1, @src());
    define.method(rt, prototype, "toString", formatter(.full), 0, @src());
    define.method(rt, prototype, "toDateString", formatter(.date), 0, @src());
    define.method(rt, prototype, "toTimeString", formatter(.time), 0, @src());
    define.method(rt, prototype, "toLocaleString", locale_formatter(.full), 0, @src());
    define.method(rt, prototype, "toLocaleDateString", locale_formatter(.date), 0, @src());
    define.method(rt, prototype, "toLocaleTimeString", locale_formatter(.time), 0, @src());
    define.method(rt, prototype, "toTemporalInstant", to_temporal_instant, 0, @src());
    const utc_string = define.define_method(rt, prototype, "toUTCString", formatter(.utc), 0);
    define.member_value(rt, prototype, "toGMTString", utc_string, attribute.writable | attribute.configurable, @src());
    define.symbol_method(rt, prototype, .to_primitive, to_primitive, 1, attribute.configurable, @src());

    global_object.define_global(rt, "Date", constructor);
}

//
// Time value arithmetic (21.4.1).
//

//
// Day(t): the number of the day a time value falls in.
//
pub fn day_of(time: f64) f64 {
    return @floor(time / ms_per_day);
}

//
// TimeWithinDay(t): milliseconds since the start of the day, 0 to msPerDay - 1.
//
pub fn time_within_day(time: f64) f64 {
    return modulo(time, ms_per_day);
}

//
// The mathematical modulo with the sign of the divisor, as ECMA-262's "modulo".
//
pub fn modulo(dividend: f64, divisor: f64) f64 {
    const result = @mod(dividend, divisor);
    if (result == 0) {
        return 0;
    }
    return result;
}

//
// Returns the day number of a proleptic Gregorian date (month 1-12), counted from 1970-01-01.
//
pub fn days_from_civil(year: i64, month: i64, day: i64) i64 {
    var y = year;
    if (month <= 2) {
        y -= 1;
    }
    const era = @divFloor(y, 400);
    const year_of_era = y - era * 400;
    var shifted_month = month - 3;
    if (month <= 2) {
        shifted_month = month + 9;
    }
    const day_of_year = @divFloor(153 * shifted_month + 2, 5) + day - 1;
    const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100) + day_of_year;
    return era * 146097 + day_of_era - 719468;
}

//
// A calendar date: year, month 0-11 and day of the month 1-31.
//
pub const CivilDate = struct {
    year: i64,
    month: i64,
    day: i64,
};

//
// Returns the calendar date of a day number counted from 1970-01-01.
//
pub fn civil_from_days(days: i64) CivilDate {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const day_of_era = z - era * 146097;
    const year_of_era = @divFloor(day_of_era - @divFloor(day_of_era, 1460) + @divFloor(day_of_era, 36524) - @divFloor(day_of_era, 146096), 365);
    const day_of_year = day_of_era - (365 * year_of_era + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100));
    const shifted_month = @divFloor(5 * day_of_year + 2, 153);
    const day = day_of_year - @divFloor(153 * shifted_month + 2, 5) + 1;
    var month = shifted_month + 2;
    var year = year_of_era + era * 400;
    if (shifted_month >= 10) {
        month = shifted_month - 10;
        year += 1;
    }
    return .{ .year = year, .month = month, .day = day };
}

//
// The fields of a finite time value, every one an integer.
//
pub const Fields = struct {
    values: [7]f64,
    weekday: f64,
};

//
// Splits a finite time value into its fields.
//
pub fn fields_of(time: f64) Fields {
    assert(std.math.isFinite(time));
    const day = day_of(time);
    const civil = civil_from_days(@intFromFloat(day));
    const within = time_within_day(time);
    return .{
        .values = .{
            @floatFromInt(civil.year),
            @floatFromInt(civil.month),
            @floatFromInt(civil.day),
            @floor(within / ms_per_hour),
            modulo(@floor(within / ms_per_minute), 60),
            modulo(@floor(within / ms_per_second), 60),
            modulo(within, ms_per_second),
        },
        .weekday = modulo(day + 4, 7),
    };
}

//
// MakeTime(hour, min, sec, ms).
//
pub fn make_time(hour: f64, minute: f64, second: f64, millisecond: f64) f64 {
    if (!std.math.isFinite(hour) or !std.math.isFinite(minute) or !std.math.isFinite(second) or
        !std.math.isFinite(millisecond))
    {
        return nan;
    }
    return @trunc(hour) * ms_per_hour + @trunc(minute) * ms_per_minute + @trunc(second) * ms_per_second +
        @trunc(millisecond);
}

//
// MakeDay(year, month, date): the day number, NaN when out of range.
//
pub fn make_day(year: f64, month: f64, date: f64) f64 {
    if (!std.math.isFinite(year) or !std.math.isFinite(month) or !std.math.isFinite(date)) {
        return nan;
    }
    const whole_year = @trunc(year) + @floor(@trunc(month) / 12);
    if (@abs(whole_year) > 400000) {
        return nan;
    }
    const month_in_year = modulo(@trunc(month), 12);
    const days = days_from_civil(@intFromFloat(whole_year), @as(i64, @intFromFloat(month_in_year)) + 1, 1);
    return @as(f64, @floatFromInt(days)) + @trunc(date) - 1;
}

//
// MakeDate(day, time).
//
pub fn make_date(day: f64, time: f64) f64 {
    if (!std.math.isFinite(day) or !std.math.isFinite(time)) {
        return nan;
    }
    const result = day * ms_per_day + time;
    if (!std.math.isFinite(result)) {
        return nan;
    }
    return result;
}

//
// TimeClip(time): NaN outside the range of time values, else the integer (+0 for -0).
//
pub fn time_clip(time: f64) f64 {
    if (!std.math.isFinite(time) or @abs(time) > max_time) {
        return nan;
    }
    return @trunc(time) + 0;
}

//
// Builds a time value from fields, as Date.UTC and the constructor do: a year 0-99 means
// 1900-1999. `count` is how many fields were given; the rest default to 0 (date to 1).
//
pub fn time_from_fields(values: [7]f64, count: usize) f64 {
    var all = [7]f64{ nan, 0, 1, 0, 0, 0, 0 };
    for (0..count) |index| {
        all[index] = values[index];
    }
    var year = all[field.year];
    if (!std.math.isNan(year)) {
        const integer = @trunc(year);
        if (integer >= 0 and integer <= 99) {
            year = 1900 + integer;
        }
    }
    return make_date(
        make_day(year, all[field.month], all[field.date]),
        make_time(all[field.hours], all[field.minutes], all[field.seconds], all[field.milliseconds]),
    );
}

//
// Local time.
//

//
// The offset of local time from UTC at a time value, in milliseconds, in the machine's time zone
// (host-time-zone.zig).
//
pub fn local_offset_milliseconds(rt: *Runtime, time: f64) f64 {
    assert(std.math.isFinite(time));
    return host_time_zone.offset_at(rt, time);
}

//
// LocalTime(t).
//
pub fn local_time(rt: *Runtime, time: f64) f64 {
    return time + local_offset_milliseconds(rt, time);
}

//
// UTC(t): the time value of a local time, NaN when not finite. A local time that a change of the
// clocks skips or repeats takes the offset from before the change, as V8 asks ICU for it
// (UCAL_TZ_LOCAL_FORMER). No two changes are less than a day apart.
//
pub fn utc_time(rt: *Runtime, local: f64) f64 {
    if (!std.math.isFinite(local) or @abs(local) > max_time + ms_per_day) {
        return nan;
    }
    const former = local_offset_milliseconds(rt, local - ms_per_day);
    const latter = local_offset_milliseconds(rt, local - former);
    if (latter == former or local_offset_milliseconds(rt, local - latter) != latter) {
        return local - former;
    }
    return local - latter;
}

//
// Date objects.
//

//
// Returns the current time value from the platform's wall clock.
//
pub fn now(rt: *Runtime) f64 {
    const nanoseconds = platform_module.wall_clock_nanoseconds(&rt.platform);
    return @floatFromInt(nanoseconds / 1_000_000);
}

//
// Makes a Date object with a prototype and a time value.
//
pub fn create_date(rt: *Runtime, prototype: Value, time: f64) Value {
    const made = object.allocate_object(rt, WrapperObject, .date, prototype);
    made.primitive = value_module.from_number(time);
    return object_layout.value_of_object(&made.object);
}

//
// Returns whether a value is a Date object.
//
pub fn is_date(value: Value) bool {
    return value_module.is_object(value) and object_layout.class_of(value) == .date;
}

//
// thisTimeValue: the time value of a Date `this`, a TypeError otherwise.
//
pub fn this_time_value(rt: *Runtime, this: Value) Thrown!f64 {
    if (!is_date(this)) {
        return errors.throw_type_error(rt, "this is not a Date object.");
    }
    return value_module.to_number_unchecked(object_layout.layout_of(WrapperObject, this).primitive);
}

//
// Stores a Date object's time value and returns it as a value.
//
pub fn set_time_value(this: Value, time: f64) Value {
    assert(is_date(this));
    const stored = value_module.from_number(time);
    object_layout.layout_of(WrapperObject, this).primitive = stored;
    return stored;
}

//
// Date(...): called, the current time as a string; constructed, a Date object (21.4.2.1).
//
pub fn date_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == value_module.undefined_value) {
        return format_time(rt, now(rt), .full);
    }
    var time: f64 = undefined;
    if (call.arguments.len == 0) {
        time = now(rt);
    } else if (call.arguments.len == 1) {
        const value = call.arguments[0];
        if (is_date(value)) {
            time = value_module.to_number_unchecked(object_layout.layout_of(WrapperObject, value).primitive);
        } else {
            const primitive = try conversions.to_primitive(rt, value, .default);
            if (value_module.is_string(primitive)) {
                time = parse_string(rt, primitive);
            } else {
                time = try conversions.to_number(rt, primitive);
            }
        }
        time = time_clip(time);
    } else {
        var values: [7]f64 = undefined;
        const count = @min(call.arguments.len, 7);
        for (0..count) |index| {
            values[index] = try conversions.to_number(rt, call.arguments[index]);
        }
        time = time_clip(utc_time(rt, time_from_fields(values, count)));
    }
    const prototype = try function.prototype_from_constructor(rt, call.new_target, .date_prototype);
    return create_date(rt, prototype, time);
}

//
// Date.now().
//
pub fn date_now(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return value_module.from_number(now(rt));
}

//
// Date.parse(string).
//
pub fn date_parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try conversions.to_string(rt, argument(call, 0));
    return value_module.from_number(parse_string(rt, text));
}

//
// Date.UTC(year, month, date, hours, minutes, seconds, ms).
//
pub fn date_utc(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var values: [7]f64 = undefined;
    values[0] = try conversions.to_number(rt, argument(call, 0));
    const count = @max(@min(call.arguments.len, 7), 1);
    for (1..count) |index| {
        values[index] = try conversions.to_number(rt, call.arguments[index]);
    }
    return value_module.from_number(time_clip(time_from_fields(values, count)));
}

//
// Date.prototype.getTime() and valueOf().
//
pub fn get_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_number(try this_time_value(rt, call.this));
}

//
// Date.prototype.getTimezoneOffset(): minutes UTC is ahead of local time.
//
pub fn get_timezone_offset(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const time = try this_time_value(rt, call.this);
    if (std.math.isNan(time)) {
        return value_module.from_number(nan);
    }
    // Whole minutes, as V8 gives them for an offset with seconds, and never -0.
    return value_module.from_number(@trunc((time - local_time(rt, time)) / ms_per_minute) + 0);
}

//
// The field a getter reads.
//
pub const GetterField = enum {
    year,
    month,
    date,
    day,
    hours,
    minutes,
    seconds,
    milliseconds,
    short_year,
};

//
// Returns the native body of a getter of one field, in local time or UTC.
//
pub fn getter(comptime which: GetterField, comptime local: bool) define.NativeBody {
    const Body = struct {
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            var time = try this_time_value(rt, call.this);
            if (std.math.isNan(time)) {
                return value_module.from_number(nan);
            }
            if (local) {
                time = local_time(rt, time);
            }
            const fields = fields_of(time);
            const result = switch (which) {
                .year => fields.values[field.year],
                .month => fields.values[field.month],
                .date => fields.values[field.date],
                .day => fields.weekday,
                .hours => fields.values[field.hours],
                .minutes => fields.values[field.minutes],
                .seconds => fields.values[field.seconds],
                .milliseconds => fields.values[field.milliseconds],
                .short_year => fields.values[field.year] - 1900,
            };
            return value_module.from_number(result);
        }
    };
    return Body.body;
}

//
// Date.prototype.setTime(time).
//
pub fn set_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_time_value(rt, call.this);
    const time = try conversions.to_number(rt, argument(call, 0));
    return set_time_value(call.this, time_clip(time));
}

//
// Returns the native body of a setter that replaces up to `most` fields starting at `first`, in
// local time or UTC (21.4.4.20-28).
//
pub fn setter(comptime first: usize, comptime most: usize, comptime local: bool) define.NativeBody {
    const Body = struct {
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            var time = try this_time_value(rt, call.this);
            var given: [most]f64 = undefined;
            const count = @max(@min(call.arguments.len, most), 1);
            for (0..count) |index| {
                given[index] = try conversions.to_number(rt, argument(call, index));
            }
            if (std.math.isNan(time)) {
                if (first != field.year) {
                    return value_module.from_number(nan);
                }
                time = 0;
            } else if (local) {
                time = local_time(rt, time);
            }
            var values = fields_of(time).values;
            for (0..count) |index| {
                values[first + index] = given[index];
            }
            var result = make_date(
                make_day(values[field.year], values[field.month], values[field.date]),
                make_time(values[field.hours], values[field.minutes], values[field.seconds], values[field.milliseconds]),
            );
            if (local) {
                result = utc_time(rt, result);
            }
            return set_time_value(call.this, time_clip(result));
        }
    };
    return Body.body;
}

//
// Date.prototype.setYear(year) (B.2.3.2).
//
pub fn set_year(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var time = try this_time_value(rt, call.this);
    const year = try conversions.to_number(rt, argument(call, 0));
    if (std.math.isNan(time)) {
        time = 0;
    } else {
        time = local_time(rt, time);
    }
    if (std.math.isNan(year)) {
        return set_time_value(call.this, nan);
    }
    var full_year = @trunc(year);
    if (full_year >= 0 and full_year <= 99) {
        full_year += 1900;
    }
    const values = fields_of(time).values;
    const day = make_day(full_year, values[field.month], values[field.date]);
    const result = utc_time(rt, make_date(day, time_within_day(time)));
    return set_time_value(call.this, time_clip(result));
}

//
// Formatting.
//

//
// The string forms of a date.
//
pub const Format = enum {
    full,
    date,
    time,
    utc,
    iso,
};

//
// Appends a year as ECMA-262's DateString and UTC string write it: "-" for negative years, then
// at least four digits.
//
fn write_year(writer: *std.Io.Writer, year: f64) void {
    const integer: i64 = @intFromFloat(year);
    if (integer < 0) {
        writer.print("-{d:0>4}", .{@abs(integer)}) catch unreachable;
    } else {
        writer.print("{d:0>4}", .{@as(u64, @intCast(integer))}) catch unreachable;
    }
}

//
// Returns the text of a time value in one of the string forms; "Invalid Date" when NaN (the ISO
// form's caller checks first).
//
// The form is known when jsn is built, so a program that only inspects dates, as console.log can,
// does not hold the time zones the local forms read.
//
pub fn format_time(rt: *Runtime, time: f64, comptime form: Format) Value {
    if (std.math.isNan(time)) {
        return string.string_from_latin1(rt, "Invalid Date");
    }
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var shown = time;
    var offset: f64 = 0;
    if (form == .full or form == .date or form == .time) {
        offset = local_offset_milliseconds(rt, time);
        shown = time + offset;
    }
    const fields = fields_of(shown);
    const values = fields.values;
    const weekday = weekday_names[@intFromFloat(fields.weekday)];
    const month = month_names[@intFromFloat(values[field.month])];
    const hours: u64 = @intFromFloat(values[field.hours]);
    const minutes: u64 = @intFromFloat(values[field.minutes]);
    const seconds: u64 = @intFromFloat(values[field.seconds]);
    const milliseconds: u64 = @intFromFloat(values[field.milliseconds]);
    const day: u64 = @intFromFloat(values[field.date]);
    switch (form) {
        .utc => {
            writer.print("{s}, {d:0>2} {s} ", .{ weekday, day, month }) catch unreachable;
            write_year(&writer, values[field.year]);
            writer.print(" {d:0>2}:{d:0>2}:{d:0>2} GMT", .{ hours, minutes, seconds }) catch unreachable;
        },
        .iso => {
            const year: i64 = @intFromFloat(values[field.year]);
            if (year >= 0 and year <= 9999) {
                writer.print("{d:0>4}", .{@as(u64, @intCast(year))}) catch unreachable;
            } else if (year < 0) {
                writer.print("-{d:0>6}", .{@abs(year)}) catch unreachable;
            } else {
                writer.print("+{d:0>6}", .{@as(u64, @intCast(year))}) catch unreachable;
            }
            writer.print("-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
                @as(u64, @intFromFloat(values[field.month])) + 1, day, hours, minutes, seconds, milliseconds,
            }) catch unreachable;
        },
        .full, .date, .time => {
            if (form != .time) {
                writer.print("{s} {s} {d:0>2} ", .{ weekday, month, day }) catch unreachable;
                write_year(&writer, values[field.year]);
            }
            if (form == .full) {
                writer.writeByte(' ') catch unreachable;
            }
            if (form != .date) {
                writer.print("{d:0>2}:{d:0>2}:{d:0>2} ", .{ hours, minutes, seconds }) catch unreachable;
                write_zone(rt, &writer, offset, time);
            }
        },
    }
    return string.string_from_wtf8(rt, writer.buffered());
}

//
// Appends "GMT+hhmm" and the long name of the machine's zone in brackets, as V8 writes them.
//
fn write_zone(rt: *Runtime, writer: *std.Io.Writer, offset: f64, time: f64) void {
    const minutes: i64 = @intFromFloat(offset / ms_per_minute);
    var sign: u8 = '+';
    if (offset < 0) {
        sign = '-';
    }
    const magnitude = @abs(minutes);
    writer.print("GMT{c}{d:0>2}{d:0>2} (", .{ sign, magnitude / 60, magnitude % 60 }) catch unreachable;
    const zone = host_time_zone.of(rt).zone;
    const daylight = time_zone.offsets_at(zone, equivalent_time(time)).dst != 0;
    time_zone.write_display_name(writer, zone, daylight, now(rt)) catch unreachable;
    writer.writeByte(')') catch unreachable;
}

//
// The time V8 asks about daylight saving time for when a date is before 1970 or after January
// 2038: the same day and time in a year from 2008 to 2035 that starts on the same weekday and is
// a leap year too or not (DateCache::EquivalentTime).
//
pub fn equivalent_time(time: f64) f64 {
    if (time >= 0 and time <= std.math.maxInt(i32) * 1000.0) {
        return time;
    }
    const fields = fields_of(time);
    const year: i64 = @intFromFloat(fields.values[field.year]);
    const first_weekday = @mod(days_from_civil(year, 1, 1) + 4, 7);
    const leap = @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
    const recent_year = @as(i64, if (leap) 1956 else 1967) + @mod(first_weekday * 12, 28);
    const equivalent_year = 2008 + @mod(recent_year + 3 * 28 - 2008, 28);
    const month: i64 = @intFromFloat(fields.values[field.month]);
    const days = days_from_civil(equivalent_year, month + 1, @intFromFloat(fields.values[field.date]));
    return make_date(@floatFromInt(days), @mod(time, ms_per_day));
}

//
// Returns the native body of toString, toDateString, toTimeString or toUTCString.
//
pub fn formatter(comptime form: Format) define.NativeBody {
    const Body = struct {
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const time = try this_time_value(rt, call.this);
            return format_time(rt, time, form);
        }
    };
    return Body.body;
}

//
// The body of toLocaleString, toLocaleDateString or toLocaleTimeString: an Intl.DateTimeFormat
// made from the arguments (ToDateTimeOptions' required fields and defaults by form) formats the
// time. Without a timeZone option the time shows in the machine's time zone.
//
pub fn locale_formatter(comptime form: Format) define.NativeBody {
    const Body = struct {
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const time = try this_time_value(rt, call.this);
            if (std.math.isNan(time)) {
                return string.string_from_latin1(rt, "Invalid Date");
            }
            const required: date_time_format.Required = switch (form) {
                .date => .date,
                .time => .time,
                else => .any,
            };
            const defaults: date_time_format.Defaults = switch (form) {
                .date => .date,
                .time => .time,
                else => .all,
            };
            const made = try date_time_format.create(rt, value_module.undefined_value, argument(call, 0), argument(call, 1), required, defaults);
            var output: date_format.Output = undefined;
            date_time_format.format_time(rt, made, time, &output);
            return string.string_from_wtf8(rt, output.slice());
        }
    };
    return Body.body;
}

//
// Date.prototype.toISOString(): a RangeError for an invalid date.
//
pub fn to_iso_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const time = try this_time_value(rt, call.this);
    if (std.math.isNan(time)) {
        return errors.throw_range_error(rt, "Invalid time value");
    }
    return format_time(rt, time, .iso);
}

//
// Date.prototype.toTemporalInstant(): the Temporal.Instant at this time. V8 makes the time a
// BigInt of nanoseconds first, so an invalid date fails as that conversion does.
//
fn to_temporal_instant(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!is_date(call.this)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Method Date.prototype.toTemporalInstant called on incompatible receiver ");
        errors.append_value(rt, &message, call.this);
        return errors.throw_built(rt, .type_error, &message);
    }
    const time = try this_time_value(rt, call.this);
    if (std.math.isNan(time)) {
        return errors.throw_range_error(rt, "The number NaN cannot be converted to a BigInt because it is not an integer");
    }
    const milliseconds: i64 = @intFromFloat(time);
    return temporal_instant.create(rt, @as(i128, milliseconds) * 1_000_000, value_module.undefined_value);
}

//
// Date.prototype.toJSON(key): null for a non-finite time, else this.toISOString().
//
pub fn to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try conversions.to_object(rt, call.this);
    const primitive = try conversions.to_primitive(rt, target, .number);
    if (value_module.is_number(primitive) and !std.math.isFinite(value_module.to_number_unchecked(primitive))) {
        return value_module.null_value;
    }
    return function.invoke(rt, target, define.key_of(rt, "toISOString"), &.{});
}

//
// Date.prototype[Symbol.toPrimitive](hint): OrdinaryToPrimitive with "string" for "default".
//
pub fn to_primitive(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_object(call.this)) {
        return errors.throw_type_error(rt, "Date.prototype [ @@toPrimitive ] called on non-object");
    }
    const hint = argument(call, 0);
    var order = [2]runtime_state.Name{ .toString, .valueOf };
    if (value_module.is_string(hint) and string.equals_latin1(rt, hint, "number")) {
        order = .{ .valueOf, .toString };
    } else if (!value_module.is_string(hint) or
        !(string.equals_latin1(rt, hint, "string") or string.equals_latin1(rt, hint, "default")))
    {
        return errors.throw_type_error(rt, "Invalid hint");
    }
    for (order) |name| {
        const method = try object.get_named(rt, call.this, name);
        if (object.is_callable(method)) {
            const result = try function.call(rt, method, call.this, &.{});
            if (!value_module.is_object(result)) {
                return result;
            }
        }
    }
    return errors.throw_type_error(rt, "Cannot convert object to primitive value");
}

//
// Parsing.
//

//
// Parses a string as Date.parse does: the ISO format, then the toString and toUTCString forms.
//
pub fn parse_string(rt: *Runtime, text: Value) f64 {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var buffer: [128]u8 = undefined;
    if (length > buffer.len) {
        return nan;
    }
    for (0..length) |index| {
        const unit = string.unit_at(units, index);
        if (unit > 0x7f) {
            return nan;
        }
        buffer[index] = @intCast(unit);
    }
    const bytes = buffer[0..length];
    if (parse_iso(bytes)) |parsed| {
        return finish_parse(rt, parsed);
    }
    if (parse_legacy(bytes)) |parsed| {
        return finish_parse(rt, parsed);
    }
    return nan;
}

//
// A parsed date: its local or UTC time value before the zone, and the zone offset in
// milliseconds when the text named one.
//
pub const Parsed = struct {
    time: f64,
    offset: ?f64,
};

//
// Applies a parsed date's zone: its own offset, or local time when it named none.
//
pub fn finish_parse(rt: *Runtime, parsed: Parsed) f64 {
    if (parsed.offset) |offset| {
        return time_clip(parsed.time - offset);
    }
    return time_clip(utc_time(rt, parsed.time));
}

//
// Reads exactly `count` decimal digits at `position`, advancing it.
//
fn read_digits(bytes: []const u8, position: *usize, count: usize) ?f64 {
    if (position.* + count > bytes.len) {
        return null;
    }
    var result: f64 = 0;
    for (bytes[position.* .. position.* + count]) |byte| {
        if (byte < '0' or byte > '9') {
            return null;
        }
        result = result * 10 + @as(f64, @floatFromInt(byte - '0'));
    }
    position.* += count;
    return result;
}

//
// Parses the Date Time String Format (21.4.1.32), with V8's acceptance of any number of
// fraction digits. Date-only forms are UTC; date-time forms without a zone are local.
//
pub fn parse_iso(bytes: []const u8) ?Parsed {
    var position: usize = 0;
    var year: f64 = undefined;
    if (bytes.len > 0 and (bytes[0] == '+' or bytes[0] == '-')) {
        position = 1;
        year = read_digits(bytes, &position, 6) orelse return null;
        if (bytes[0] == '-') {
            if (year == 0) {
                return null;
            }
            year = -year;
        }
    } else {
        year = read_digits(bytes, &position, 4) orelse return null;
    }
    var month: f64 = 1;
    var day: f64 = 1;
    if (position < bytes.len and bytes[position] == '-') {
        position += 1;
        month = read_digits(bytes, &position, 2) orelse return null;
        if (position < bytes.len and bytes[position] == '-') {
            position += 1;
            day = read_digits(bytes, &position, 2) orelse return null;
        }
    }
    if (month < 1 or month > 12 or day < 1 or day > 31) {
        return null;
    }
    var hours: f64 = 0;
    var minutes: f64 = 0;
    var seconds: f64 = 0;
    var milliseconds: f64 = 0;
    var offset: ?f64 = 0;
    if (position < bytes.len and (bytes[position] == 'T' or bytes[position] == 't')) {
        position += 1;
        hours = read_digits(bytes, &position, 2) orelse return null;
        if (position >= bytes.len or bytes[position] != ':') {
            return null;
        }
        position += 1;
        minutes = read_digits(bytes, &position, 2) orelse return null;
        if (position < bytes.len and bytes[position] == ':') {
            position += 1;
            seconds = read_digits(bytes, &position, 2) orelse return null;
            if (position < bytes.len and (bytes[position] == '.' or bytes[position] == ',')) {
                position += 1;
                var scale: f64 = 100;
                const start = position;
                while (position < bytes.len and bytes[position] >= '0' and bytes[position] <= '9') {
                    milliseconds += @as(f64, @floatFromInt(bytes[position] - '0')) * scale;
                    scale /= 10;
                    position += 1;
                }
                if (position == start) {
                    return null;
                }
                milliseconds = @floor(milliseconds);
            }
        }
        if (hours > 24 or minutes > 59 or seconds > 59) {
            return null;
        }
        if (hours == 24 and (minutes != 0 or seconds != 0 or milliseconds != 0)) {
            return null;
        }
        offset = null;
        if (position < bytes.len and (bytes[position] == 'Z' or bytes[position] == 'z')) {
            position += 1;
            offset = 0;
        } else if (position < bytes.len and (bytes[position] == '+' or bytes[position] == '-')) {
            const sign: f64 = if (bytes[position] == '-') -1 else 1;
            position += 1;
            const offset_hours = read_digits(bytes, &position, 2) orelse return null;
            if (position >= bytes.len or bytes[position] != ':') {
                return null;
            }
            position += 1;
            const offset_minutes = read_digits(bytes, &position, 2) orelse return null;
            if (offset_hours > 23 or offset_minutes > 59) {
                return null;
            }
            offset = sign * (offset_hours * ms_per_hour + offset_minutes * ms_per_minute);
        }
    }
    if (position != bytes.len) {
        return null;
    }
    const time = make_date(make_day(year, month - 1, day), make_time(hours, minutes, seconds, milliseconds));
    return .{ .time = time, .offset = offset };
}

//
// Returns the month (0-11) a word names by its first three letters, or null.
//
fn month_of_word(word: []const u8) ?f64 {
    if (word.len < 3) {
        return null;
    }
    for (month_names, 0..) |name, index| {
        if (std.ascii.eqlIgnoreCase(word[0..3], name)) {
            return @floatFromInt(index);
        }
    }
    return null;
}

//
// Returns whether a word names a weekday by its first three letters.
//
fn is_weekday_word(word: []const u8) bool {
    if (word.len < 3) {
        return false;
    }
    for (weekday_names) |name| {
        if (std.ascii.eqlIgnoreCase(word[0..3], name)) {
            return true;
        }
    }
    return false;
}

//
// Reads a run of decimal digits at `position`, advancing it; returns the value and the count.
//
fn read_number(bytes: []const u8, position: *usize) struct { value: f64, count: usize } {
    const start = position.*;
    var result: f64 = 0;
    while (position.* < bytes.len and bytes[position.*] >= '0' and bytes[position.*] <= '9') {
        result = result * 10 + @as(f64, @floatFromInt(bytes[position.*] - '0'));
        position.* += 1;
    }
    return .{ .value = result, .count = position.* - start };
}

//
// Parses the forms toString and toUTCString write ("Sun Dec 13 2026 14:30:15 GMT+0000 (...)",
// "Sun, 13 Dec 2026 14:30:15 GMT") and close variants: an optional weekday, a month name, a day,
// a year that may be signed, an optional time and an optional zone.
//
pub fn parse_legacy(bytes: []const u8) ?Parsed {
    var position: usize = 0;
    var month: ?f64 = null;
    var day: ?f64 = null;
    var year: ?f64 = null;
    var time: f64 = 0;
    var has_time = false;
    var offset: ?f64 = null;
    var after_zone_word = false;
    while (position < bytes.len) {
        const byte = bytes[position];
        if (byte == ' ' or byte == ',' or byte == '\t') {
            position += 1;
        } else if (byte == '(') {
            while (position < bytes.len and bytes[position] != ')') {
                position += 1;
            }
            position += 1;
        } else if (std.ascii.isAlphabetic(byte)) {
            const start = position;
            while (position < bytes.len and std.ascii.isAlphabetic(bytes[position])) {
                position += 1;
            }
            const word = bytes[start..position];
            if (std.ascii.eqlIgnoreCase(word, "GMT") or std.ascii.eqlIgnoreCase(word, "UTC") or
                std.ascii.eqlIgnoreCase(word, "UT") or std.ascii.eqlIgnoreCase(word, "Z"))
            {
                offset = 0;
                after_zone_word = true;
            } else if (month_of_word(word)) |found| {
                if (month != null) {
                    return null;
                }
                month = found;
            } else if (!is_weekday_word(word)) {
                return null;
            }
        } else if ((byte == '+' or byte == '-') and (has_time or after_zone_word)) {
            const sign: f64 = if (byte == '-') -1 else 1;
            position += 1;
            const first = read_number(bytes, &position);
            var zone_minutes: f64 = undefined;
            if (position < bytes.len and bytes[position] == ':') {
                position += 1;
                const second = read_number(bytes, &position);
                if (first.count == 0 or second.count != 2) {
                    return null;
                }
                zone_minutes = first.value * 60 + second.value;
            } else if (first.count == 4) {
                zone_minutes = @floor(first.value / 100) * 60 + @mod(first.value, 100);
            } else if (first.count > 0 and first.count <= 2) {
                zone_minutes = first.value * 60;
            } else {
                return null;
            }
            offset = sign * zone_minutes * ms_per_minute;
        } else if (byte == '-' or byte == '+' or std.ascii.isDigit(byte)) {
            var sign: f64 = 1;
            if (byte == '-' or byte == '+') {
                if (byte == '-') {
                    sign = -1;
                }
                position += 1;
            }
            const number = read_number(bytes, &position);
            if (number.count == 0) {
                return null;
            }
            if (position < bytes.len and bytes[position] == ':') {
                if (has_time or sign < 0) {
                    return null;
                }
                position += 1;
                const minutes = read_number(bytes, &position);
                if (minutes.count == 0) {
                    return null;
                }
                var seconds: f64 = 0;
                if (position < bytes.len and bytes[position] == ':') {
                    position += 1;
                    const read = read_number(bytes, &position);
                    if (read.count == 0) {
                        return null;
                    }
                    seconds = read.value;
                }
                if (number.value > 24 or minutes.value > 59 or seconds > 59) {
                    return null;
                }
                time = make_time(number.value, minutes.value, seconds, 0);
                has_time = true;
            } else if (day == null and sign > 0 and number.count <= 2) {
                day = number.value;
            } else if (year == null) {
                year = sign * number.value;
            } else {
                return null;
            }
        } else {
            return null;
        }
    }
    const found_month = month orelse return null;
    const found_day = day orelse return null;
    var found_year = year orelse return null;
    if (found_day < 1 or found_day > 31) {
        return null;
    }
    if (found_year >= 0 and found_year <= 49) {
        found_year += 2000;
    } else if (found_year >= 50 and found_year <= 99) {
        found_year += 1900;
    }
    return .{
        .time = make_date(make_day(found_year, found_month, found_day), time),
        .offset = offset,
    };
}

test {
    _ = @import("date.test.zig");
}
