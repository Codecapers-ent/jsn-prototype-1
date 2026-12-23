//
// Built-in area: Temporal.PlainYearMonth (ECMA-262 Temporal, 9). A month of an ISO year, kept as
// a PlainDate's three words: the year, the month and a reference day, which is 1 unless the
// constructor was given another. jsn supports the iso8601 calendar only. The messages and the
// order options are read in are node 26's, from V8 and temporal_rs. docs/temporal.md describes
// it.
//

const std = @import("std");
const date_time_format = @import("intl-date-time-format.zig");
const date_format = @import("intl-date-format.zig");
const define = @import("define.zig");
const duration_record = @import("duration-record.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const intl_time_zone = @import("intl-time-zone.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal = @import("temporal.zig");
const temporal_calendar = @import("../temporal-calendar.zig");
const temporal_duration = @import("temporal-duration.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_math = @import("../temporal-math.zig");
const temporal_parse = @import("../temporal-parse.zig");
const temporal_plain_date = @import("temporal-plain-date.zig");
const temporal_plain_time = @import("temporal-plain-time.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const Date = temporal_iso.Date;
const NativeCall = define.NativeCall;
const Overflow = temporal_calendar.Overflow;
const PartialFields = temporal_plain_date.PartialFields;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Unit = temporal_math.Unit;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;
const milliseconds_per_day: f64 = 86_400_000;

const class_name = "Temporal.PlainYearMonth";
const prototype_name = class_name ++ ".prototype";

//
// The first and last months of the range, as months since year 0.
//
const first_month: i64 = -271821 * 12 + 4;
const last_month: i64 = 275760 * 12 + 9;

pub const getters = .{
    .{ "calendarId", temporal_plain_date.get_calendar_id },
    .{ "era", temporal_plain_date.get_undefined },
    .{ "eraYear", temporal_plain_date.get_undefined },
    .{ "year", temporal_plain_date.get_year },
    .{ "month", temporal_plain_date.get_month },
    .{ "monthCode", temporal_plain_date.get_month_code },
    .{ "daysInYear", temporal_plain_date.get_days_in_year },
    .{ "daysInMonth", temporal_plain_date.get_days_in_month },
    .{ "monthsInYear", temporal_plain_date.get_months_in_year },
    .{ "inLeapYear", temporal_plain_date.get_in_leap_year },
};

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "PlainYearMonth", 2, prototype, 0);
    _ = define.define_method(rt, constructor, "from", from, 1);
    _ = define.define_method(rt, constructor, "compare", compare, 2);
    inline for (getters) |entry| {
        define.define_getter(rt, prototype, define.key_of(rt, entry[0]), __install_getter(entry[0], entry[1]), null);
    }
    _ = define.define_method(rt, prototype, "with", with, 1);
    _ = define.define_method(rt, prototype, "add", add, 1);
    _ = define.define_method(rt, prototype, "subtract", subtract, 1);
    _ = define.define_method(rt, prototype, "until", until, 1);
    _ = define.define_method(rt, prototype, "since", since, 1);
    _ = define.define_method(rt, prototype, "equals", equals, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", to_locale_string, 0);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_method(rt, prototype, "toJSON", to_json, 0);
    _ = define.define_method(rt, prototype, "valueOf", value_of, 0);
    _ = define.define_method(rt, prototype, "toPlainDate", to_plain_date, 1);
    define.define_string_tag(rt, prototype, class_name);
    define.set_intrinsic(rt, .temporal_plain_year_month_prototype, prototype);
    return constructor;
}

// ==== Storage ====

pub fn create(rt: *Runtime, date: Date, new_target: Value) Thrown!Value {
    std.debug.assert(is_within_limits(date.year, date.month));
    const made = try temporal.create_object(rt, .temporal_plain_year_month, new_target, .temporal_plain_year_month_prototype);
    const words = temporal.words_of(made);
    words[0] = @bitCast(@as(i64, date.year));
    words[1] = date.month;
    words[2] = date.day;
    return made;
}

pub fn this_year_month(rt: *Runtime, this: Value, comptime method: []const u8) Thrown!Date {
    return temporal_plain_date.date_of(try temporal.require(rt, this, .temporal_plain_year_month, prototype_name ++ "." ++ method));
}

//
// ISOYearMonthWithinLimits: from -271821-04 to 275760-09.
//
pub fn is_within_limits(year: i64, month: i64) bool {
    std.debug.assert(month >= 1 and month <= 12);
    const months = year * 12 + month;
    return months >= first_month and months <= last_month;
}

pub fn __throw_exceeded(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .range_error, "Exceeded valid range.");
}

//
// The first day of the year-month, which arithmetic starts from and which must lie within a
// PlainDate's limits.
//
pub fn first_day(rt: *Runtime, date: Date) Thrown!Date {
    const fields = temporal_calendar.Fields{ .year = date.year, .month = date.month, .day = 1 };
    return temporal_calendar.date_of_fields(fields) orelse temporal_plain_date.throw_outside_limits(rt);
}

// ==== Fields ====

//
// PrepareCalendarFields for a year-month: month, monthCode and year, read in that order.
//
pub fn read_fields(rt: *Runtime, item: Value) Thrown!PartialFields {
    std.debug.assert(value_module.is_object(item));
    var fields: PartialFields = .{};
    const month = try object.get(rt, item, define.key_of(rt, "month"), item);
    if (month != undefined_value) fields.month = try temporal_plain_date.to_positive_integer(rt, month);
    const code = try object.get(rt, item, define.key_of(rt, "monthCode"), item);
    if (code != undefined_value) fields.month_code = try temporal_plain_date.to_month_code(rt, code);
    const year = try object.get(rt, item, define.key_of(rt, "year"), item);
    if (year != undefined_value) fields.year = try temporal.to_integer_with_truncation(rt, year);
    return fields;
}

//
// CalendarYearMonthFromFields for the ISO calendar: the required fields, the month kept in
// range by `overflow`, then the year-month limits. The reference day is 1.
//
pub fn resolve(rt: *Runtime, fields: PartialFields, overflow: Overflow) Thrown!Date {
    const year = fields.year orelse return temporal.throw_temporal(rt, .type_error, "Required year field is empty.");
    if (fields.month == null and fields.month_code == null) {
        return temporal.throw_temporal(rt, .type_error, "Required month/monthCode field is empty.");
    }
    const month = try temporal_plain_date.resolve_month(rt, fields);
    if (@abs(year) > 300_000) {
        return temporal_plain_date.throw_outside_limits(rt);
    }
    const regulated = try temporal_plain_date.regulate_fields(rt, @intFromFloat(year), month, 1, overflow);
    if (!is_within_limits(regulated.year, regulated.month)) return __throw_exceeded(rt);
    return .{ .year = @intCast(regulated.year), .month = @intCast(regulated.month), .day = 1 };
}

//
// ToTemporalYearMonth(item, options): a PlainYearMonth's own fields, an object's fields or a
// string parsed as a year-month. The overflow option is read after the fields and the string.
//
pub fn to_plain_year_month(rt: *Runtime, item: Value, options: Value, comptime owner: []const u8) Thrown!Date {
    if (value_module.is_object(item)) {
        if (object_layout.is_class(item, .temporal_plain_year_month)) {
            _ = try temporal_plain_date.get_overflow(rt, options, owner);
            return temporal_plain_date.date_of(item);
        }
        const calendar = try object.get(rt, item, define.key_of(rt, "calendar"), item);
        if (calendar != undefined_value) try temporal_plain_date.to_calendar_identifier(rt, calendar);
        const fields = try read_fields(rt, item);
        const overflow = try temporal_plain_date.get_overflow(rt, options, owner);
        return resolve(rt, fields, overflow);
    }
    if (!value_module.is_string(item)) {
        return temporal.throw_temporal(rt, .type_error, "YearMonth argument must be object or string.");
    }
    var bytes = temporal.utf8_of(rt, item);
    defer temporal.free_utf8(rt, &bytes);
    const record = temporal_parse.parse_year_month_string(bytes.items) catch |failure| return temporal.throw_parse_error(rt, failure);
    if (record.calendar) |calendar| try temporal_plain_date.canonicalize_calendar(rt, calendar);
    _ = try temporal_plain_date.get_overflow(rt, options, owner);
    const parsed = record.date.?;
    if (!is_within_limits(parsed.year, parsed.month)) return __throw_exceeded(rt);
    return .{ .year = parsed.year, .month = parsed.month, .day = 1 };
}

// ==== Constructor and statics ====

//
// new Temporal.PlainYearMonth(isoYear, isoMonth, calendar, referenceISODay).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) return temporal.throw_requires_new(rt, "PlainYearMonth");
    const year = try temporal.to_integer_with_truncation(rt, argument(call, 0));
    const month = try temporal.to_integer_with_truncation(rt, argument(call, 1));
    try __construct_calendar(rt, argument(call, 2));
    const given_day = argument(call, 3);
    const day: f64 = if (given_day == undefined_value) 1 else try temporal.to_integer_with_truncation(rt, given_day);
    const in_range = @abs(year) <= std.math.maxInt(i32) and month >= 1 and month <= 12 and day >= 1 and day <= 31;
    if (!in_range or !temporal_parse.is_valid_date(@intFromFloat(year), @intFromFloat(month), @intFromFloat(day))) {
        return temporal.throw_temporal(rt, .range_error, "Invalid ISO date.");
    }
    if (!is_within_limits(@intFromFloat(year), @intFromFloat(month))) return __throw_exceeded(rt);
    const date = Date{ .year = @intFromFloat(year), .month = @intFromFloat(month), .day = @intFromFloat(day) };
    return create(rt, date, call.new_target);
}

//
// The calendar argument of the year-month and month-day constructors: a string naming iso8601.
//
pub fn __construct_calendar(rt: *Runtime, calendar: Value) Thrown!void {
    if (calendar == undefined_value) return;
    if (!value_module.is_string(calendar)) return temporal.throw_temporal(rt, .type_error, "Calendar must be string.");
    var bytes = temporal.utf8_of(rt, calendar);
    defer temporal.free_utf8(rt, &bytes);
    try temporal_plain_date.canonicalize_calendar(rt, bytes.items);
}

pub fn from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try to_plain_year_month(rt, argument(call, 0), argument(call, 1), class_name ++ ".from");
    return create(rt, date, undefined_value);
}

pub fn compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const one = try to_plain_year_month(rt, argument(call, 0), undefined_value, class_name ++ ".compare");
    const two = try to_plain_year_month(rt, argument(call, 1), undefined_value, class_name ++ ".compare");
    return value_module.from_number(@floatFromInt(temporal_calendar.compare(one, two)));
}

pub fn __install_getter(comptime name: []const u8, comptime compute: fn (*Runtime, Date) Value) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return compute(rt, try this_year_month(rt, call.this, name));
        }
    }.body;
}

// ==== Methods ====

//
// Temporal.PlainYearMonth.prototype.with(temporalYearMonthLike, options): the year and month
// given over this year-month's; a month or a month code replaces both.
//
pub fn with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_year_month(rt, call.this, "with");
    const item = argument(call, 0);
    if (!value_module.is_object(item) or temporal_plain_time.is_temporal_value(item)) return temporal_plain_date.__with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "calendar"), item) != undefined_value) return temporal_plain_date.__with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "timeZone"), item) != undefined_value) return temporal_plain_date.__with_not_partial(rt);
    const given = try read_fields(rt, item);
    if (given.is_empty()) {
        return temporal.throw_temporal(rt, .type_error, "Must specify at least one calendar field.");
    }
    const overflow = try temporal_plain_date.get_overflow(rt, argument(call, 1), prototype_name ++ ".with");
    var merged = temporal_plain_date.merge_fields(date, given);
    merged.day = null;
    return create(rt, try resolve(rt, merged, overflow), undefined_value);
}

//
// AddDurationToYearMonth: only years and months may be added, to the year-month's first day,
// which must lie within a PlainDate's limits, as must the result.
//
pub fn add_duration(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime sign: i64) Thrown!Value {
    const date = try this_year_month(rt, call.this, method);
    const given = try duration_record.to_duration(rt, argument(call, 0));
    const overflow = try temporal_plain_date.get_overflow(rt, argument(call, 1), prototype_name ++ "." ++ method);
    const record = temporal_duration.representable(&given);
    if (record.weeks != 0 or record.days != 0 or duration_record.time_nanoseconds(&record) != 0) {
        return temporal.throw_temporal(rt, .range_error, "Can only add years or months to PlainYearMonth.");
    }
    const start = try first_day(rt, date);
    const duration = temporal_calendar.DateDuration{ .years = sign * record.years, .months = sign * record.months };
    const moved = temporal_calendar.add(start, duration, overflow) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
    return create(rt, moved, undefined_value);
}

pub fn add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "add", 1);
}

pub fn subtract(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "subtract", -1);
}

//
// DifferenceTemporalPlainYearMonth: years and months only, between the first days of the two
// year-months, with years as the default largest unit and months as the default smallest.
//
pub fn difference(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime is_since: bool) Thrown!Value {
    const owner = prototype_name ++ "." ++ method;
    const date = try this_year_month(rt, call.this, method);
    const other = try to_plain_year_month(rt, argument(call, 0), undefined_value, owner);
    const options = try temporal.get_options_object(rt, argument(call, 1));
    const largest_choice = try temporal.get_unit_option(rt, options, "largestUnit", owner, false);
    const increment = try temporal.get_rounding_increment(rt, options);
    const given_mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    const largest_unit: ?Unit = if (largest_choice) |choice| switch (choice) {
        .auto => null,
        .unit => |unit| try __year_month_unit(rt, unit),
    } else null;
    const smallest: Unit = if (smallest_choice) |choice| switch (choice) {
        .auto => return temporal_plain_date.__difference_not_date_unit(rt),
        .unit => |unit| try __year_month_unit(rt, unit),
    } else .month;
    const largest = largest_unit orelse .year;
    if (temporal_math.larger(largest, smallest) != largest) {
        return temporal.throw_temporal(rt, .range_error, "smallestUnit was larger than largestunit in DifferenceeSettings");
    }
    if (temporal_calendar.compare(date, other) == 0) {
        return temporal_duration.create(rt, &duration_record.Record{}, undefined_value);
    }
    const start = try first_day(rt, date);
    const end = try first_day(rt, other);
    const mode = if (is_since) temporal_math.negate_mode(given_mode) else given_mode;
    var duration = temporal_calendar.difference(start, end, largest);
    if (smallest != .month or increment != 1) {
        duration = temporal_calendar.round_difference(start, end, duration, largest, smallest, increment, mode) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
    }
    const factor: i64 = if (is_since) -1 else 1;
    const record = duration_record.Record{ .years = factor * duration.years, .months = factor * duration.months };
    return temporal_duration.create(rt, &record, undefined_value);
}

pub fn __year_month_unit(rt: *Runtime, unit: Unit) Thrown!Unit {
    if (!unit.is_date()) return temporal_plain_date.__difference_not_date_unit(rt);
    if (unit == .week or unit == .day) {
        return temporal.throw_temporal(rt, .range_error, "Weeks and days are not allowed in this operation.");
    }
    return unit;
}

pub fn until(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "until", false);
}

pub fn since(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "since", true);
}

pub fn equals(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_year_month(rt, call.this, "equals");
    const other = try to_plain_year_month(rt, argument(call, 0), undefined_value, prototype_name ++ ".equals");
    return value_module.from_boolean(temporal_calendar.compare(date, other) == 0);
}

//
// Temporal.PlainYearMonth.prototype.toPlainDate(item): this year-month on the day that the
// object gives, kept within the month.
//
pub fn to_plain_date(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_year_month(rt, call.this, "toPlainDate");
    const item = argument(call, 0);
    if (!value_module.is_object(item)) return temporal.throw_temporal(rt, .type_error, "year argument must be an object.");
    const given = try object.get(rt, item, define.key_of(rt, "day"), item);
    if (given == undefined_value) return temporal.throw_temporal(rt, .type_error, "CalendarFields must contain a day field");
    const day = try temporal_plain_date.to_positive_integer(rt, given);
    const regulated = try temporal_plain_date.regulate_fields(rt, date.year, @floatFromInt(date.month), day, .constrain);
    const made = temporal_calendar.date_of_fields(regulated) orelse return temporal_plain_date.throw_outside_limits(rt);
    return temporal_plain_date.create(rt, made, undefined_value);
}

// ==== Strings ====

//
// TemporalYearMonthToString: the year and month, or with calendarName "always" or "critical"
// the whole reference date and its annotation.
//
pub fn string_value(rt: *Runtime, date: Date, show: usize) Value {
    if (show == 1 or show == 3) return temporal_plain_date.string_value(rt, date, show);
    var buffer: [24]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    temporal_iso.write_year(&writer, date.year) catch unreachable;
    writer.print("-{d:0>2}", .{date.month}) catch unreachable;
    return temporal.string_of(rt, writer.buffered());
}

pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_year_month(rt, call.this, "toString");
    const options = try temporal.get_options_object(rt, argument(call, 0));
    const show = try intl.get_string_option(rt, options, "calendarName", &temporal_plain_date.calendar_name_options, prototype_name ++ ".toString") orelse 0;
    return string_value(rt, date, show);
}

pub fn to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return string_value(rt, try this_year_month(rt, call.this, "toJSON"), 0);
}

//
// What a year-month or a month-day writes, and the letters of the fields it leaves out: a
// year-month has no day or weekday, a month-day no year, era or weekday.
//
pub const CalendarDateKind = struct {
    type_name: []const u8,
    kept: []const u8,
    strip: []const u8,
};

pub const year_month_kind: CalendarDateKind = .{
    .type_name = "Temporal.PlainYearMonth",
    .kept = "yYuUrMLl",
    .strip = "dDFgEeczZOvVxX",
};

pub const month_day_kind: CalendarDateKind = .{
    .type_name = "Temporal.PlainMonthDay",
    .kept = "MLldD",
    .strip = "yYuUrGEeczZOvVxX",
};

//
// toLocaleString for a year-month or a month-day, as node does it: a new Intl.DateTimeFormat
// with the date fields by default, refusing a timeStyle, then a RangeError unless its calendar
// is the object's, iso8601, then a TypeError for a time field or when no field the type has is
// left once the fields it lacks are taken out, as for a weekday alone or a day alone. The date
// is written at midnight UTC in UTC with the fields the type lacks left out, so its pattern
// "y-MM-dd" writes a year-month as "2024-03" and a month-day as "03-05".
//
pub fn locale_string_of_calendar_date(rt: *Runtime, call: *const NativeCall, date: Date, kind: CalendarDateKind) Thrown!Value {
    std.debug.assert(kind.kept.len > 0 and kind.strip.len > 0);
    const made = try date_time_format.create(rt, undefined_value, argument(call, 0), argument(call, 1), .date, .date);
    if (date_time_format.has_time_style(made)) {
        return errors.throw_type_error(rt, "Invalid option : timeStyle");
    }
    if (date_time_format.system_of(rt, made) != .iso8601) {
        return errors.throw_range_error(rt, "Mismatched calendars.");
    }
    if (date_time_format.has_time_fields(rt, made) or !date_time_format.__has_pattern_letter(rt, made, kind.kept)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid argument for Temporal [object ");
        errors.append_text(rt, &message, kind.type_name);
        errors.append_text(rt, &message, "]");
        return errors.throw_built(rt, .type_error, &message);
    }
    const days: f64 = @floatFromInt(temporal_calendar.epoch_days_of(date));
    var output: date_format.Output = undefined;
    date_time_format.format_time_in(rt, made, days * milliseconds_per_day, intl_time_zone.utc(), kind.strip, &output);
    return string.string_from_wtf8(rt, output.slice());
}

pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_year_month(rt, call.this, "toLocaleString");
    return locale_string_of_calendar_date(rt, call, date, year_month_kind);
}

pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "Do not use Temporal.PlainYearMonth.prototype.valueOf; use Temporal.PlainYearMonth.prototype.compare for comparison.");
}

//
// Temporal.PlainDate.prototype.toPlainYearMonth(): the date's year and month.
//
pub fn plain_date_to_plain_year_month(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try temporal_plain_date.this_date(rt, call.this, "toPlainYearMonth");
    return create(rt, .{ .year = date.year, .month = date.month, .day = 1 }, undefined_value);
}

test {
    _ = @import("temporal-plain-year-month.test.zig");
}
