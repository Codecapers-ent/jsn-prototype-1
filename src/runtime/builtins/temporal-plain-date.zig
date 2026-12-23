//
// Built-in area: Temporal.PlainDate (ECMA-262 Temporal, 3). A calendar date with no time or
// time zone, kept as the ISO year, month and day in words 0, 1 and 2 of the Temporal object.
// jsn supports the iso8601 calendar only. The messages and the order options are read in are
// node 26's, from V8 and temporal_rs. docs/temporal.md describes the class.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const date_format = @import("intl-date-format.zig");
const date_time_format = @import("intl-date-time-format.zig");
const define = @import("define.zig");
const duration_record = @import("duration-record.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const intl_time_zone = @import("intl-time-zone.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const temporal = @import("temporal.zig");
const temporal_calendar = @import("../temporal-calendar.zig");
const temporal_duration = @import("temporal-duration.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_math = @import("../temporal-math.zig");
const temporal_parse = @import("../temporal-parse.zig");
const value_module = @import("../value.zig");

const Date = temporal_iso.Date;
const DateDuration = temporal_calendar.DateDuration;
const NativeCall = define.NativeCall;
const Overflow = temporal_calendar.Overflow;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Unit = temporal_math.Unit;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const class_name = "Temporal.PlainDate";
const prototype_name = class_name ++ ".prototype";
const milliseconds_per_day: f64 = 86_400_000;

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "PlainDate", 3, prototype, 0);
    _ = define.define_method(rt, constructor, "from", from, 1);
    _ = define.define_method(rt, constructor, "compare", compare, 2);
    inline for (getters) |entry| {
        define.define_getter(rt, prototype, define.key_of(rt, entry[0]), __install_getter(entry[0], entry[1]), null);
    }
    _ = define.define_method(rt, prototype, "toPlainYearMonth", @import("temporal-plain-year-month.zig").plain_date_to_plain_year_month, 0);
    _ = define.define_method(rt, prototype, "toPlainMonthDay", @import("temporal-plain-month-day.zig").plain_date_to_plain_month_day, 0);
    _ = define.define_method(rt, prototype, "add", add, 1);
    _ = define.define_method(rt, prototype, "subtract", subtract, 1);
    _ = define.define_method(rt, prototype, "until", until, 1);
    _ = define.define_method(rt, prototype, "since", since, 1);
    _ = define.define_method(rt, prototype, "equals", equals, 1);
    _ = define.define_method(rt, prototype, "toPlainDateTime", @import("temporal-plain-date-time.zig").plain_date_to_plain_date_time, 0);
    _ = define.define_method(rt, prototype, "toZonedDateTime", @import("temporal-zoned-date-time.zig").plain_date_to_zoned_date_time, 1);
    _ = define.define_method(rt, prototype, "with", with, 1);
    _ = define.define_method(rt, prototype, "withCalendar", with_calendar, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", to_locale_string, 0);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_method(rt, prototype, "toJSON", to_json, 0);
    _ = define.define_method(rt, prototype, "valueOf", value_of, 0);
    define.define_string_tag(rt, prototype, class_name);
    define.set_intrinsic(rt, .temporal_plain_date_prototype, prototype);
    return constructor;
}

// ==== Storage ====

pub fn date_of(value: Value) Date {
    const words = temporal.words_of(value);
    const date = Date{ .year = @intCast(@as(i64, @bitCast(words[0]))), .month = @intCast(words[1]), .day = @intCast(words[2]) };
    std.debug.assert(date.month >= 1 and date.month <= 12);
    return date;
}

//
// CreateTemporalDate for a date already checked to be within the limits.
//
pub fn create(rt: *Runtime, date: Date, new_target: Value) Thrown!Value {
    std.debug.assert(temporal_calendar.is_within_limits(.{ .year = date.year, .month = date.month, .day = date.day }));
    const made = try temporal.create_object(rt, .temporal_plain_date, new_target, .temporal_plain_date_prototype);
    const words = temporal.words_of(made);
    words[0] = @bitCast(@as(i64, date.year));
    words[1] = date.month;
    words[2] = date.day;
    return made;
}

pub fn this_date(rt: *Runtime, this: Value, comptime method: []const u8) Thrown!Date {
    return date_of(try temporal.require(rt, this, .temporal_plain_date, prototype_name ++ "." ++ method));
}

pub fn throw_outside_limits(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .range_error, "Date is not within ISO date time limits.");
}

pub fn throw_calendar_error(rt: *Runtime, failure: temporal_calendar.Error) Thrown {
    return switch (failure) {
        error.InvalidDate => temporal.throw_temporal(rt, .range_error, "not a valid ISO date."),
        error.OutOfRange => throw_outside_limits(rt),
        error.EpochDaysOutOfRange => temporal.throw_temporal(rt, .range_error, "epoch days exceed maximum range."),
        error.DayRange => temporal.throw_temporal(rt, .range_error, "Not in a valid ISO day range."),
        error.EpochRange => temporal.throw_temporal(rt, .range_error, "Instant nanoseconds are not within a valid epoch range."),
    };
}

// ==== Calendars ====

//
// The calendars node supports besides iso8601. jsn knows their names but not their arithmetic.
//
const other_calendars = [_][]const u8{
    "buddhist", "chinese",       "coptic",      "dangi",            "ethioaa",  "ethiopic", "gregory",
    "hebrew",   "indian",        "islamic-civil", "islamic-tbla", "islamic-umalqura", "japanese", "persian",
    "roc",
};

pub const CalendarName = enum { iso8601, other, unknown };

pub fn calendar_name_of(text: []const u8) CalendarName {
    if (std.ascii.eqlIgnoreCase(text, "iso8601")) {
        return .iso8601;
    }
    for (other_calendars) |name| {
        if (std.ascii.eqlIgnoreCase(text, name)) return .other;
    }
    return .unknown;
}

pub fn throw_other_calendar(rt: *Runtime) Thrown {
    return errors.throw_range_error(rt, "jsn supports only the iso8601 calendar in Temporal.");
}

//
// CanonicalizeCalendar(id) for a calendar named by the constructor or a string's annotation.
//
pub fn canonicalize_calendar(rt: *Runtime, text: []const u8) Thrown!void {
    switch (calendar_name_of(text)) {
        .iso8601 => {},
        .other => return throw_other_calendar(rt),
        .unknown => {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Temporal error: Unknown calendar type ");
            errors.append_text(rt, &message, text);
            errors.append_text(rt, &message, ".");
            return errors.throw_built(rt, .range_error, &message);
        },
    }
}

//
// ToTemporalCalendarIdentifier(value): a calendared Temporal object, a calendar name, or an ISO
// string whose annotation names the calendar.
//
pub fn to_calendar_identifier(rt: *Runtime, value: Value) Thrown!void {
    const calendared = [_]object_layout.ObjectClass{
        .temporal_plain_date,      .temporal_plain_date_time, .temporal_plain_year_month, .temporal_plain_month_day,
        .temporal_zoned_date_time,
    };
    for (calendared) |class| {
        if (object_layout.is_class(value, class)) return;
    }
    if (!value_module.is_string(value)) {
        return temporal.throw_temporal(rt, .type_error, "Calendar must be string or calendared Temporal object.");
    }
    var bytes = temporal.utf8_of(rt, value);
    defer temporal.free_utf8(rt, &bytes);
    switch (calendar_name_of(bytes.items)) {
        .iso8601 => return,
        .other => return throw_other_calendar(rt),
        .unknown => {},
    }
    for ([_]temporal_parse.Variant{ .date_time, .year_month, .month_day, .time }) |variant| {
        if (temporal_parse.parse_ixdtf(bytes.items, variant)) |record| {
            if (record.calendar) |calendar| return canonicalize_calendar(rt, calendar);
            return;
        } else |_| {}
    }
    return temporal.throw_temporal(rt, .range_error, "Invalid calendar string");
}

// ==== Fields and options ====

//
// GetTemporalOverflowOption(options), after GetOptionsObject with Temporal's message.
//
pub fn get_overflow(rt: *Runtime, options: Value, comptime owner: []const u8) Thrown!Overflow {
    if (options == undefined_value) {
        return .constrain;
    }
    if (!value_module.is_object(options)) {
        return temporal.throw_temporal(rt, .type_error, "Option must be object: overflow.");
    }
    const found = try intl.get_string_option(rt, options, "overflow", &.{ "constrain", "reject" }, owner) orelse return .constrain;
    return @enumFromInt(found);
}

//
// A month code read and checked for its form: the month and whether it is a leap month.
//
pub const MonthCode = struct { month: u8, leap: bool };

pub const PartialFields = struct {
    year: ?f64 = null,
    month: ?f64 = null,
    month_code: ?MonthCode = null,
    day: ?f64 = null,

    pub fn is_empty(fields: PartialFields) bool {
        return fields.year == null and fields.month == null and fields.month_code == null and fields.day == null;
    }
};

//
// ParseMonthCode's form: "M", two digits other than 00, and perhaps "L".
//
pub fn parse_month_code(text: []const u8) ?MonthCode {
    if (text.len < 3 or text.len > 4 or text[0] != 'M') {
        return null;
    }
    if (!std.ascii.isDigit(text[1]) or !std.ascii.isDigit(text[2])) {
        return null;
    }
    if (text.len == 4 and text[3] != 'L') {
        return null;
    }
    const month = (text[1] - '0') * 10 + (text[2] - '0');
    if (month == 0) {
        return null;
    }
    std.debug.assert(month <= 99);
    return .{ .month = month, .leap = text.len == 4 };
}

pub fn to_positive_integer(rt: *Runtime, value: Value) Thrown!f64 {
    const number = try temporal.to_integer_with_truncation(rt, value);
    if (number <= 0) {
        return temporal.throw_temporal(rt, .range_error, "Expected positive integer.");
    }
    return number;
}

//
// PrepareCalendarFields for the ISO calendar: day, month, monthCode and year, read in that
// order, each left null when undefined.
//
pub fn read_fields(rt: *Runtime, item: Value) Thrown!PartialFields {
    std.debug.assert(value_module.is_object(item));
    var fields: PartialFields = .{};
    const day = try object.get(rt, item, define.key_of(rt, "day"), item);
    if (day != undefined_value) fields.day = try to_positive_integer(rt, day);
    const month = try object.get(rt, item, define.key_of(rt, "month"), item);
    if (month != undefined_value) fields.month = try to_positive_integer(rt, month);
    const code = try object.get(rt, item, define.key_of(rt, "monthCode"), item);
    if (code != undefined_value) fields.month_code = try to_month_code(rt, code);
    const year = try object.get(rt, item, define.key_of(rt, "year"), item);
    if (year != undefined_value) fields.year = try temporal.to_integer_with_truncation(rt, year);
    return fields;
}

//
// A monthCode field's value: a string, after ToPrimitive, of a month code's form.
//
pub fn to_month_code(rt: *Runtime, code: Value) Thrown!MonthCode {
    std.debug.assert(code != undefined_value);
    const primitive_value = try conversions.to_primitive(rt, code, .string);
    if (!value_module.is_string(primitive_value)) {
        return temporal.throw_temporal(rt, .type_error, "Month code out of range.");
    }
    var bytes = temporal.utf8_of(rt, primitive_value);
    defer temporal.free_utf8(rt, &bytes);
    return parse_month_code(bytes.items) orelse temporal.throw_temporal(rt, .range_error, "Month code out of range.");
}

//
// CalendarDateFromFields for the ISO calendar: the month from the month code, then the date
// kept in range by `overflow`, then the limits.
//
pub fn resolve_fields(rt: *Runtime, fields: PartialFields, overflow: Overflow) Thrown!Date {
    const year = fields.year orelse return __resolve_fields_missing(rt);
    const day = fields.day orelse return __resolve_fields_missing(rt);
    if (fields.month == null and fields.month_code == null) {
        return __resolve_fields_missing(rt);
    }
    const month = try resolve_month(rt, fields);
    std.debug.assert(month >= 1 and day >= 1);
    if (@abs(year) > 300_000) {
        return throw_outside_limits(rt);
    }
    const regulated = try regulate_fields(rt, @intFromFloat(year), month, day, overflow);
    return temporal_calendar.date_of_fields(regulated) orelse throw_outside_limits(rt);
}

//
// The month that a month and a month code name together, which must agree; the month code's
// month when only it is given. The caller has checked that one of them is there.
//
pub fn resolve_month(rt: *Runtime, fields: PartialFields) Thrown!f64 {
    std.debug.assert(fields.month != null or fields.month_code != null);
    const month = fields.month orelse 0;
    const code = fields.month_code orelse return month;
    if (code.leap or code.month > 12) {
        return temporal.throw_temporal(rt, .range_error, "MonthCode was not valid for the current calendar.");
    }
    if (fields.month != null and month != @as(f64, @floatFromInt(code.month))) {
        return temporal.throw_temporal(rt, .range_error, "Month does not match monthCode.");
    }
    return @floatFromInt(code.month);
}

//
// RegulateISODate: a month past 12 or a day past the month's end moved into range with
// "constrain", or node's error with "reject".
//
pub fn regulate_fields(rt: *Runtime, year: i64, month: f64, day: f64, overflow: Overflow) Thrown!temporal_calendar.Fields {
    std.debug.assert(month >= 1 and day >= 1);
    const unregulated = temporal_calendar.Fields{
        .year = year,
        .month = @intFromFloat(@min(month, 1e9)),
        .day = @intFromFloat(@min(day, 1e9)),
    };
    return temporal_calendar.regulate(unregulated, overflow) orelse {
        if (unregulated.month > 12) return temporal.throw_temporal(rt, .range_error, "Month out of range.");
        return temporal.throw_temporal(rt, .range_error, "day value is not in a valid range.");
    };
}

pub fn __resolve_fields_missing(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .type_error, "Invalid PlainDate fields provided.");
}

//
// ToTemporalDate(item, options): a PlainDate's own date, an object's date fields, or a string
// parsed as a date. The overflow option is read after the fields and after the string.
//
pub fn to_plain_date(rt: *Runtime, item: Value, options: Value, comptime owner: []const u8) Thrown!Date {
    if (value_module.is_object(item)) {
        if (object_layout.is_class(item, .temporal_plain_date)) {
            _ = try get_overflow(rt, options, owner);
            return date_of(item);
        }
        if (object_layout.is_class(item, .temporal_plain_date_time)) {
            _ = try get_overflow(rt, options, owner);
            return date_of(item);
        }
        if (object_layout.is_class(item, .temporal_zoned_date_time)) {
            _ = try get_overflow(rt, options, owner);
            return @import("temporal-zoned-date-time.zig").local_date_time(item).date;
        }
        const calendar = try object.get(rt, item, define.key_of(rt, "calendar"), item);
        if (calendar != undefined_value) try to_calendar_identifier(rt, calendar);
        const fields = try read_fields(rt, item);
        const overflow = try get_overflow(rt, options, owner);
        return resolve_fields(rt, fields, overflow);
    }
    if (!value_module.is_string(item)) {
        return temporal.throw_temporal(rt, .type_error, "Date argument must be object or string.");
    }
    var bytes = temporal.utf8_of(rt, item);
    defer temporal.free_utf8(rt, &bytes);
    const record = temporal_parse.parse_date_time(bytes.items) catch |failure| return temporal.throw_parse_error(rt, failure);
    if (record.calendar) |calendar| try canonicalize_calendar(rt, calendar);
    _ = try get_overflow(rt, options, owner);
    const parsed = record.date.?;
    return temporal_calendar.date_of_fields(.{ .year = parsed.year, .month = parsed.month, .day = parsed.day }) orelse throw_outside_limits(rt);
}

// ==== Constructor and statics ====

//
// new Temporal.PlainDate(isoYear, isoMonth, isoDay, calendar).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) return temporal.throw_requires_new(rt, "PlainDate");
    const year = try temporal.to_integer_with_truncation(rt, argument(call, 0));
    const month = try temporal.to_integer_with_truncation(rt, argument(call, 1));
    const day = try temporal.to_integer_with_truncation(rt, argument(call, 2));
    const calendar = argument(call, 3);
    if (calendar != undefined_value) {
        if (!value_module.is_string(calendar)) return temporal.throw_temporal(rt, .type_error, "Calendar must be string.");
        var bytes = temporal.utf8_of(rt, calendar);
        defer temporal.free_utf8(rt, &bytes);
        try canonicalize_calendar(rt, bytes.items);
    }
    const in_range = @abs(year) <= std.math.maxInt(i32) and month >= 1 and month <= 12 and day >= 1 and day <= 31;
    if (!in_range or !temporal_parse.is_valid_date(@intFromFloat(year), @intFromFloat(month), @intFromFloat(day))) {
        return temporal.throw_temporal(rt, .range_error, "Invalid ISO date.");
    }
    const fields = temporal_calendar.Fields{ .year = @intFromFloat(year), .month = @intFromFloat(month), .day = @intFromFloat(day) };
    const date = temporal_calendar.date_of_fields(fields) orelse return throw_outside_limits(rt);
    return create(rt, date, call.new_target);
}

pub fn from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try to_plain_date(rt, argument(call, 0), argument(call, 1), class_name ++ ".from");
    return create(rt, date, undefined_value);
}

pub fn compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const one = try to_plain_date(rt, argument(call, 0), undefined_value, class_name ++ ".compare");
    const two = try to_plain_date(rt, argument(call, 1), undefined_value, class_name ++ ".compare");
    return value_module.from_number(@floatFromInt(temporal_calendar.compare(one, two)));
}

// ==== Getters ====

pub const getters = .{
    .{ "calendarId", get_calendar_id },
    .{ "era", get_undefined },
    .{ "eraYear", get_undefined },
    .{ "year", get_year },
    .{ "month", get_month },
    .{ "monthCode", get_month_code },
    .{ "day", get_day },
    .{ "dayOfWeek", get_day_of_week },
    .{ "dayOfYear", get_day_of_year },
    .{ "weekOfYear", get_week_of_year },
    .{ "yearOfWeek", get_year_of_week },
    .{ "daysInWeek", get_days_in_week },
    .{ "daysInMonth", get_days_in_month },
    .{ "daysInYear", get_days_in_year },
    .{ "monthsInYear", get_months_in_year },
    .{ "inLeapYear", get_in_leap_year },
};

//
// A native getter that checks its receiver and passes the date to `compute`.
//
pub fn __install_getter(comptime name: []const u8, comptime compute: fn (*Runtime, Date) Value) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return compute(rt, try this_date(rt, call.this, name));
        }
    }.body;
}

fn number_value(number: anytype) Value {
    return value_module.from_number(@floatFromInt(number));
}

pub fn get_calendar_id(rt: *Runtime, date: Date) Value {
    _ = date;
    return temporal.string_of(rt, "iso8601");
}

pub fn get_undefined(rt: *Runtime, date: Date) Value {
    _ = rt;
    _ = date;
    return undefined_value;
}

pub fn get_year(rt: *Runtime, date: Date) Value {
    _ = rt;
    return number_value(date.year);
}

pub fn get_month(rt: *Runtime, date: Date) Value {
    _ = rt;
    return number_value(date.month);
}

pub fn get_month_code(rt: *Runtime, date: Date) Value {
    var buffer: [3]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "M{d:0>2}", .{date.month}) catch unreachable;
    return temporal.string_of(rt, text);
}

pub fn get_day(rt: *Runtime, date: Date) Value {
    _ = rt;
    return number_value(date.day);
}

pub fn get_day_of_week(rt: *Runtime, date: Date) Value {
    _ = rt;
    return number_value(temporal_calendar.day_of_week(date));
}

pub fn get_day_of_year(rt: *Runtime, date: Date) Value {
    _ = rt;
    return number_value(temporal_calendar.day_of_year(date));
}

pub fn get_week_of_year(rt: *Runtime, date: Date) Value {
    _ = rt;
    return number_value(temporal_calendar.week_of_year(date).week);
}

pub fn get_year_of_week(rt: *Runtime, date: Date) Value {
    _ = rt;
    return number_value(temporal_calendar.week_of_year(date).year);
}

pub fn get_days_in_week(rt: *Runtime, date: Date) Value {
    _ = rt;
    _ = date;
    return value_module.from_number(7);
}

pub fn get_days_in_month(rt: *Runtime, date: Date) Value {
    _ = rt;
    return number_value(temporal_parse.days_in_month(date.year, date.month));
}

pub fn get_days_in_year(rt: *Runtime, date: Date) Value {
    _ = rt;
    return number_value(temporal_calendar.days_in_year(date.year));
}

pub fn get_months_in_year(rt: *Runtime, date: Date) Value {
    _ = rt;
    _ = date;
    return value_module.from_number(12);
}

pub fn get_in_leap_year(rt: *Runtime, date: Date) Value {
    _ = rt;
    return value_module.from_boolean(temporal_parse.is_leap_year(date.year));
}

// ==== Arithmetic ====

//
// AddDurationToDate: the duration's time part counts in whole days, truncated.
//
pub fn add_duration(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime sign: i64) Thrown!Value {
    const date = try this_date(rt, call.this, method);
    const given = try duration_record.to_duration(rt, argument(call, 0));
    const overflow = try get_overflow(rt, argument(call, 1), prototype_name ++ "." ++ method);
    const record = temporal_duration.representable(&given);
    const time_days: i64 = @intCast(@divTrunc(duration_record.time_nanoseconds(&record), temporal_iso.nanoseconds_per_day));
    const duration = DateDuration{
        .years = sign * record.years,
        .months = sign * record.months,
        .weeks = sign * record.weeks,
        .days = sign * (record.days + time_days),
    };
    const moved = temporal_calendar.add(date, duration, overflow) catch |failure| return throw_calendar_error(rt, failure);
    return create(rt, moved, undefined_value);
}

pub fn add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "add", 1);
}

pub fn subtract(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "subtract", -1);
}

//
// DifferenceTemporalPlainDate: GetDifferenceSettings with the date units, the calendar
// difference, then rounding unless it asks for whole days.
//
pub fn difference(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime is_since: bool) Thrown!Value {
    const owner = prototype_name ++ "." ++ method;
    const date = try this_date(rt, call.this, method);
    const other = try to_plain_date(rt, argument(call, 0), undefined_value, owner);
    const options = try temporal.get_options_object(rt, argument(call, 1));
    const largest_choice = try temporal.get_unit_option(rt, options, "largestUnit", owner, false);
    const increment = try temporal.get_rounding_increment(rt, options);
    const given_mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    if (largest_choice) |choice| switch (choice) {
        .auto => {},
        .unit => |unit| if (!unit.is_date()) return __difference_not_date_unit(rt),
    };
    const smallest: Unit = if (smallest_choice) |choice| switch (choice) {
        .auto => return __difference_not_date_unit(rt),
        .unit => |unit| if (!unit.is_date()) return __difference_not_date_unit(rt) else unit,
    } else .day;
    const default_largest = temporal_math.larger(smallest, .day);
    const largest: Unit = if (largest_choice) |choice| switch (choice) {
        .auto => default_largest,
        .unit => |unit| unit,
    } else default_largest;
    if (temporal_math.larger(largest, smallest) != largest) {
        return temporal.throw_temporal(rt, .range_error, "smallestUnit was larger than largestunit in DifferenceeSettings");
    }
    const mode = if (is_since) temporal_math.negate_mode(given_mode) else given_mode;
    var duration = temporal_calendar.difference(date, other, largest);
    if (smallest != .day or increment != 1) {
        duration = temporal_calendar.round_difference(date, other, duration, largest, smallest, increment, mode) catch |failure| return throw_calendar_error(rt, failure);
    }
    const factor: i64 = if (is_since) -1 else 1;
    const record = duration_record.Record{
        .years = factor * duration.years,
        .months = factor * duration.months,
        .weeks = factor * duration.weeks,
        .days = factor * duration.days,
    };
    return temporal_duration.create(rt, &record, undefined_value);
}

pub fn __difference_not_date_unit(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .range_error, "Unit was not part of the date unit group.");
}

pub fn until(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "until", false);
}

pub fn since(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "since", true);
}

pub fn equals(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_date(rt, call.this, "equals");
    const other = try to_plain_date(rt, argument(call, 0), undefined_value, prototype_name ++ ".equals");
    return value_module.from_boolean(temporal_calendar.compare(date, other) == 0);
}

//
// Temporal.PlainDate.prototype.with(temporalDateLike, options): the fields given over this
// date's, where a month or a month code replaces both of this date's.
//
pub fn with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_date(rt, call.this, "with");
    const item = argument(call, 0);
    if (!value_module.is_object(item) or @import("temporal-plain-time.zig").is_temporal_value(item)) {
        return __with_not_partial(rt);
    }
    if (try object.get(rt, item, define.key_of(rt, "calendar"), item) != undefined_value) return __with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "timeZone"), item) != undefined_value) return __with_not_partial(rt);
    const given = try read_fields(rt, item);
    if (given.is_empty()) {
        return temporal.throw_temporal(rt, .type_error, "Must specify at least one calendar field.");
    }
    const overflow = try get_overflow(rt, argument(call, 1), prototype_name ++ ".with");
    return create(rt, try resolve_fields(rt, merge_fields(date, given), overflow), undefined_value);
}

//
// CalendarMergeFields for the ISO calendar: the fields given over the date's, where a month or
// a month code replaces both of the date's.
//
pub fn merge_fields(date: Date, given: PartialFields) PartialFields {
    var merged = PartialFields{
        .year = @floatFromInt(date.year),
        .month = @floatFromInt(date.month),
        .day = @floatFromInt(date.day),
    };
    if (given.month != null or given.month_code != null) {
        merged.month = given.month;
        merged.month_code = given.month_code;
    }
    if (given.year) |year| merged.year = year;
    if (given.day) |day| merged.day = day;
    std.debug.assert(merged.year != null and merged.day != null);
    return merged;
}

pub fn __with_not_partial(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .type_error, "Argument to with() must contain some date/time fields.");
}

pub fn with_calendar(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_date(rt, call.this, "withCalendar");
    try to_calendar_identifier(rt, argument(call, 0));
    return create(rt, date, undefined_value);
}

// ==== Strings ====

pub const calendar_name_options = [_][]const u8{ "auto", "always", "never", "critical" };

//
// TemporalDateToString: the date, then the calendar annotation that calendarName asks for. The
// iso8601 calendar shows only when it is always or critical.
//
pub fn string_value(rt: *Runtime, date: Date, show: usize) Value {
    std.debug.assert(show < calendar_name_options.len);
    var buffer: [40]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    temporal_iso.write_date(&writer, date) catch unreachable;
    if (show == 1) writer.writeAll("[u-ca=iso8601]") catch unreachable;
    if (show == 3) writer.writeAll("[!u-ca=iso8601]") catch unreachable;
    return temporal.string_of(rt, writer.buffered());
}

pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".toString";
    const date = try this_date(rt, call.this, "toString");
    const options = try temporal.get_options_object(rt, argument(call, 0));
    const show = try intl.get_string_option(rt, options, "calendarName", &calendar_name_options, owner) orelse 0;
    return string_value(rt, date, show);
}

pub fn to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return string_value(rt, try this_date(rt, call.this, "toJSON"), 0);
}

//
// Temporal.PlainDate.prototype.toLocaleString(locales, options): a new Intl.DateTimeFormat
// with the date fields by default, writing the date at midnight UTC in UTC whatever time zone
// the options name, so the wall-clock date shows unchanged. A format with a time of day is a
// TypeError, as in node.
//
pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try this_date(rt, call.this, "toLocaleString");
    const made = try date_time_format.create(rt, undefined_value, argument(call, 0), argument(call, 1), .date, .date);
    if (date_time_format.has_time_style(made)) {
        return errors.throw_type_error(rt, "Invalid option : timeStyle");
    }
    if (date_time_format.has_time_fields(rt, made)) {
        return errors.throw_type_error(rt, "Invalid argument for Temporal [object Temporal.PlainDate]");
    }
    const days: f64 = @floatFromInt(temporal_calendar.epoch_days_of(date));
    var output: date_format.Output = undefined;
    date_time_format.format_time_in(rt, made, days * milliseconds_per_day, intl_time_zone.utc(), "zZOvVxX", &output);
    return string.string_from_wtf8(rt, output.slice());
}

pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "Do not use Temporal.PlainDate.prototype.valueOf; use Temporal.PlainDate.prototype.compare for comparison.");
}

test {
    _ = @import("temporal-plain-date.test.zig");
}
