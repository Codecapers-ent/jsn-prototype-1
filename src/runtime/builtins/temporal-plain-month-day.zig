//
// Built-in area: Temporal.PlainMonthDay (ECMA-262 Temporal, 10). A day of an ISO month with no
// year, kept as a PlainDate's three words: a reference year, which is 1972 unless the
// constructor was given another, the month and the day. jsn supports the iso8601 calendar only.
// The messages and the order options are read in are node 26's, from V8 and temporal_rs.
// docs/temporal.md describes it.
//

const std = @import("std");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal = @import("temporal.zig");
const temporal_calendar = @import("../temporal-calendar.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_parse = @import("../temporal-parse.zig");
const temporal_plain_date = @import("temporal-plain-date.zig");
const temporal_plain_time = @import("temporal-plain-time.zig");
const temporal_plain_year_month = @import("temporal-plain-year-month.zig");
const value_module = @import("../value.zig");

const Date = temporal_iso.Date;
const NativeCall = define.NativeCall;
const Overflow = temporal_calendar.Overflow;
const PartialFields = temporal_plain_date.PartialFields;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const class_name = "Temporal.PlainMonthDay";
const prototype_name = class_name ++ ".prototype";

//
// The reference year of a month-day made from fields or a string: a leap year, so that 02-29
// is a month-day.
//
pub const reference_year: i32 = 1972;

pub const getters = .{
    .{ "calendarId", temporal_plain_date.get_calendar_id },
    .{ "monthCode", temporal_plain_date.get_month_code },
    .{ "day", temporal_plain_date.get_day },
};

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "PlainMonthDay", 2, prototype, 0);
    _ = define.define_method(rt, constructor, "from", from, 1);
    inline for (getters) |entry| {
        define.define_getter(rt, prototype, define.key_of(rt, entry[0]), __install_getter(entry[0], entry[1]), null);
    }
    _ = define.define_method(rt, prototype, "with", with, 1);
    _ = define.define_method(rt, prototype, "equals", equals, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", to_locale_string, 0);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_method(rt, prototype, "toJSON", to_json, 0);
    _ = define.define_method(rt, prototype, "valueOf", value_of, 0);
    _ = define.define_method(rt, prototype, "toPlainDate", to_plain_date, 1);
    define.define_string_tag(rt, prototype, class_name);
    define.set_intrinsic(rt, .temporal_plain_month_day_prototype, prototype);
    return constructor;
}

// ==== Storage ====

pub fn create(rt: *Runtime, date: Date, new_target: Value) Thrown!Value {
    std.debug.assert(temporal_parse.is_valid_date(date.year, date.month, date.day));
    const made = try temporal.create_object(rt, .temporal_plain_month_day, new_target, .temporal_plain_month_day_prototype);
    const words = temporal.words_of(made);
    words[0] = @bitCast(@as(i64, date.year));
    words[1] = date.month;
    words[2] = date.day;
    return made;
}

pub fn this_month_day(rt: *Runtime, this: Value, comptime method: []const u8) Thrown!Date {
    return temporal_plain_date.date_of(try temporal.require(rt, this, .temporal_plain_month_day, prototype_name ++ "." ++ method));
}

// ==== Fields ====

//
// The year that checks a day against its month: a leap year when the given year is one, read
// as temporal_rs reads it, as a 32-bit integer that saturates, else a common year.
//
pub fn checking_year(year: ?f64) i64 {
    const given = year orelse return reference_year;
    const saturated: i64 = @intFromFloat(std.math.clamp(given, std.math.minInt(i32), std.math.maxInt(i32)));
    return if (temporal_parse.is_leap_year(saturated)) reference_year else reference_year - 1;
}

//
// CalendarMonthDayFromFields for the ISO calendar: the required fields, then the day kept in its
// month by `overflow`, checked against the given year or the reference year. The result keeps
// the reference year.
//
pub fn resolve(rt: *Runtime, fields: PartialFields, overflow: Overflow) Thrown!Date {
    const day = fields.day orelse return temporal.throw_temporal(rt, .type_error, "Required day field is empty.");
    if (fields.month == null and fields.month_code == null) {
        return temporal.throw_temporal(rt, .type_error, "Required month/monthCode field is empty.");
    }
    const month = try temporal_plain_date.resolve_month(rt, fields);
    const regulated = try temporal_plain_date.regulate_fields(rt, checking_year(fields.year), month, day, overflow);
    return .{ .year = reference_year, .month = @intCast(regulated.month), .day = @intCast(regulated.day) };
}

//
// ToTemporalMonthDay(item, options): a PlainMonthDay's own fields, an object's fields or a
// string parsed as a month-day. The overflow option is read after the fields and the string.
//
pub fn to_plain_month_day(rt: *Runtime, item: Value, options: Value, comptime owner: []const u8) Thrown!Date {
    if (value_module.is_object(item)) {
        if (object_layout.is_class(item, .temporal_plain_month_day)) {
            _ = try temporal_plain_date.get_overflow(rt, options, owner);
            return temporal_plain_date.date_of(item);
        }
        const calendar = try object.get(rt, item, define.key_of(rt, "calendar"), item);
        if (calendar != undefined_value) try temporal_plain_date.to_calendar_identifier(rt, calendar);
        const fields = try temporal_plain_date.read_fields(rt, item);
        const overflow = try temporal_plain_date.get_overflow(rt, options, owner);
        return resolve(rt, fields, overflow);
    }
    if (!value_module.is_string(item)) {
        return temporal.throw_temporal(rt, .type_error, "MonthDay argument must be object or string.");
    }
    var bytes = temporal.utf8_of(rt, item);
    defer temporal.free_utf8(rt, &bytes);
    const record = temporal_parse.parse_month_day_string(bytes.items) catch |failure| return temporal.throw_parse_error(rt, failure);
    if (record.calendar) |calendar| try temporal_plain_date.canonicalize_calendar(rt, calendar);
    _ = try temporal_plain_date.get_overflow(rt, options, owner);
    const parsed = record.date.?;
    return .{ .year = reference_year, .month = parsed.month, .day = parsed.day };
}

// ==== Constructor and statics ====

//
// new Temporal.PlainMonthDay(isoMonth, isoDay, calendar, referenceISOYear).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    //
    // V8 names PlainYearMonth in this error, for PlainMonthDay too.
    //
    if (call.new_target == undefined_value) return temporal.throw_requires_new(rt, "PlainYearMonth");
    const month = try temporal.to_integer_with_truncation(rt, argument(call, 0));
    const day = try temporal.to_integer_with_truncation(rt, argument(call, 1));
    try temporal_plain_year_month.__construct_calendar(rt, argument(call, 2));
    const given_year = argument(call, 3);
    const year: f64 = if (given_year == undefined_value) reference_year else try temporal.to_integer_with_truncation(rt, given_year);
    const in_range = @abs(year) <= std.math.maxInt(i32) and month >= 1 and month <= 12 and day >= 1 and day <= 31;
    if (!in_range or !temporal_parse.is_valid_date(@intFromFloat(year), @intFromFloat(month), @intFromFloat(day))) {
        return temporal.throw_temporal(rt, .range_error, "Invalid ISO date.");
    }
    const fields = temporal_calendar.Fields{ .year = @intFromFloat(year), .month = @intFromFloat(month), .day = @intFromFloat(day) };
    const date = temporal_calendar.date_of_fields(fields) orelse return temporal_plain_date.throw_outside_limits(rt);
    return create(rt, date, call.new_target);
}

pub fn from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try to_plain_month_day(rt, argument(call, 0), argument(call, 1), class_name ++ ".from");
    return create(rt, date, undefined_value);
}

pub fn __install_getter(comptime name: []const u8, comptime compute: fn (*Runtime, Date) Value) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return compute(rt, try this_month_day(rt, call.this, name));
        }
    }.body;
}

// ==== Methods ====

//
// Temporal.PlainMonthDay.prototype.with(temporalMonthDayLike, options): the fields given over
// this month-day's; a year only checks the day.
//
pub fn with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_month_day(rt, call.this, "with");
    const item = argument(call, 0);
    if (!value_module.is_object(item) or temporal_plain_time.is_temporal_value(item)) return temporal_plain_date.__with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "calendar"), item) != undefined_value) return temporal_plain_date.__with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "timeZone"), item) != undefined_value) return temporal_plain_date.__with_not_partial(rt);
    const given = try temporal_plain_date.read_fields(rt, item);
    if (given.is_empty()) {
        return temporal.throw_temporal(rt, .type_error, "Must specify at least one calendar field.");
    }
    const overflow = try temporal_plain_date.get_overflow(rt, argument(call, 1), prototype_name ++ ".with");
    var merged = temporal_plain_date.merge_fields(date, given);
    merged.year = given.year;
    return create(rt, try resolve(rt, merged, overflow), undefined_value);
}

pub fn equals(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_month_day(rt, call.this, "equals");
    const other = try to_plain_month_day(rt, argument(call, 0), undefined_value, prototype_name ++ ".equals");
    return value_module.from_boolean(temporal_calendar.compare(date, other) == 0);
}

//
// Temporal.PlainMonthDay.prototype.toPlainDate(item): this month-day in the year that the object
// gives, with 02-29 moved to 02-28 in a common year.
//
pub fn to_plain_date(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_month_day(rt, call.this, "toPlainDate");
    const item = argument(call, 0);
    if (!value_module.is_object(item)) return temporal.throw_temporal(rt, .type_error, "year argument must be an object.");
    const given = try object.get(rt, item, define.key_of(rt, "year"), item);
    if (given == undefined_value) {
        return temporal.throw_temporal(rt, .type_error, "PartialDate must contain a year or era/era_year fields");
    }
    const year = try temporal.to_integer_with_truncation(rt, given);
    if (@abs(year) > 300_000) return temporal_plain_date.throw_outside_limits(rt);
    const regulated = try temporal_plain_date.regulate_fields(rt, @intFromFloat(year), @floatFromInt(date.month), @floatFromInt(date.day), .constrain);
    const made = temporal_calendar.date_of_fields(regulated) orelse return temporal_plain_date.throw_outside_limits(rt);
    return temporal_plain_date.create(rt, made, undefined_value);
}

// ==== Strings ====

//
// TemporalMonthDayToString: the month and day, or with calendarName "always" or "critical" the
// whole reference date and its annotation.
//
pub fn string_value(rt: *Runtime, date: Date, show: usize) Value {
    if (show == 1 or show == 3) return temporal_plain_date.string_value(rt, date, show);
    var buffer: [8]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    writer.print("{d:0>2}-{d:0>2}", .{ date.month, date.day }) catch unreachable;
    return temporal.string_of(rt, writer.buffered());
}

pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_month_day(rt, call.this, "toString");
    const options = try temporal.get_options_object(rt, argument(call, 0));
    const show = try intl.get_string_option(rt, options, "calendarName", &temporal_plain_date.calendar_name_options, prototype_name ++ ".toString") orelse 0;
    return string_value(rt, date, show);
}

pub fn to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return string_value(rt, try this_month_day(rt, call.this, "toJSON"), 0);
}

pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_month_day(rt, call.this, "toLocaleString");
    return temporal_plain_year_month.locale_string_of_calendar_date(rt, call, date, temporal_plain_year_month.month_day_kind);
}

pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "Do not use Temporal.PlainMonthDay.prototype.valueOf; use Temporal.PlainMonthDay.prototype.compare for comparison.");
}

//
// Temporal.PlainDate.prototype.toPlainMonthDay(): the date's month and day in the reference
// year.
//
pub fn plain_date_to_plain_month_day(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try temporal_plain_date.this_date(rt, call.this, "toPlainMonthDay");
    return create(rt, .{ .year = reference_year, .month = date.month, .day = date.day }, undefined_value);
}

test {
    _ = @import("temporal-plain-month-day.test.zig");
}
