//
// Built-in area: Temporal.PlainDateTime (ECMA-262 Temporal, 5). An ISO date and a wall-clock
// time with no time zone, kept as a PlainDate's three words and a PlainTime's nanoseconds since
// midnight in word 3. jsn supports the iso8601 calendar only. The messages and the order
// options are read in are node 26's, from V8 and temporal_rs. docs/temporal.md describes it.
//

const std = @import("std");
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
const temporal_instant = @import("temporal-instant.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_math = @import("../temporal-math.zig");
const temporal_parse = @import("../temporal-parse.zig");
const temporal_plain_date = @import("temporal-plain-date.zig");
const temporal_plain_time = @import("temporal-plain-time.zig");
const value_module = @import("../value.zig");

const Date = temporal_iso.Date;
const DateTime = temporal_iso.DateTime;
const NativeCall = define.NativeCall;
const Overflow = temporal_calendar.Overflow;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Time = temporal_iso.Time;
const Unit = temporal_math.Unit;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const class_name = "Temporal.PlainDateTime";
const prototype_name = class_name ++ ".prototype";
const nanoseconds_per_day = temporal_iso.nanoseconds_per_day;

//
// How many of PlainDate's getters come before the time getters on the prototype.
//
const leading_date_getters = 7;

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "PlainDateTime", 3, prototype, 0);
    _ = define.define_method(rt, constructor, "from", from, 1);
    _ = define.define_method(rt, constructor, "compare", compare, 2);
    inline for (temporal_plain_date.getters, 0..) |entry, index| {
        if (index < leading_date_getters) __install_date_getter(rt, prototype, entry[0], entry[1]);
    }
    inline for (temporal_plain_time.field_names, 0..) |name, index| {
        define.define_getter(rt, prototype, define.key_of(rt, name), __install_time_getter(name, index), null);
    }
    inline for (temporal_plain_date.getters, 0..) |entry, index| {
        if (index >= leading_date_getters) __install_date_getter(rt, prototype, entry[0], entry[1]);
    }
    _ = define.define_method(rt, prototype, "with", with, 1);
    _ = define.define_method(rt, prototype, "withCalendar", with_calendar, 1);
    _ = define.define_method(rt, prototype, "withPlainTime", with_plain_time, 0);
    _ = define.define_method(rt, prototype, "add", add, 1);
    _ = define.define_method(rt, prototype, "subtract", subtract, 1);
    _ = define.define_method(rt, prototype, "until", until, 1);
    _ = define.define_method(rt, prototype, "since", since, 1);
    _ = define.define_method(rt, prototype, "round", round, 1);
    _ = define.define_method(rt, prototype, "equals", equals, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", to_locale_string, 0);
    _ = define.define_method(rt, prototype, "toJSON", to_json, 0);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_method(rt, prototype, "valueOf", value_of, 0);
    _ = define.define_method(rt, prototype, "toPlainDate", to_plain_date, 0);
    _ = define.define_method(rt, prototype, "toPlainTime", to_plain_time, 0);
    _ = define.define_method(rt, prototype, "toZonedDateTime", @import("temporal-zoned-date-time.zig").plain_date_time_to_zoned_date_time, 1);
    define.define_string_tag(rt, prototype, class_name);
    define.set_intrinsic(rt, .temporal_plain_date_time_prototype, prototype);
    return constructor;
}

// ==== Storage ====

pub fn date_time_of(value: Value) DateTime {
    const words = temporal.words_of(value);
    std.debug.assert(words[3] < nanoseconds_per_day);
    return .{ .date = temporal_plain_date.date_of(value), .time = Time.from_nanoseconds(@intCast(words[3])) };
}

//
// CreateTemporalDateTime for a date-time already checked to be within the limits.
//
pub fn create(rt: *Runtime, date_time: DateTime, new_target: Value) Thrown!Value {
    std.debug.assert(is_within_limits(date_time));
    const made = try temporal.create_object(rt, .temporal_plain_date_time, new_target, .temporal_plain_date_time_prototype);
    const words = temporal.words_of(made);
    words[0] = @bitCast(@as(i64, date_time.date.year));
    words[1] = date_time.date.month;
    words[2] = date_time.date.day;
    words[3] = @intCast(date_time.time.nanoseconds());
    return made;
}

pub fn this_date_time(rt: *Runtime, this: Value, comptime method: []const u8) Thrown!DateTime {
    return date_time_of(try temporal.require(rt, this, .temporal_plain_date_time, prototype_name ++ "." ++ method));
}

//
// ISODateTimeWithinLimits: the date-time read as UTC lies less than a day beyond either end of
// an Instant's range.
//
pub fn is_within_limits(date_time: DateTime) bool {
    const nanoseconds = temporal_iso.epoch_of_date_time(date_time);
    const bound = temporal_iso.max_epoch_nanoseconds + nanoseconds_per_day;
    return nanoseconds > -bound and nanoseconds < bound;
}

pub fn check_limits(rt: *Runtime, date_time: DateTime) Thrown!DateTime {
    if (!is_within_limits(date_time)) {
        return temporal.throw_temporal(rt, .range_error, "IsoDateTime not within a valid range.");
    }
    return date_time;
}

//
// The date `days` after `date`, for a time of day that rounded or carried into the next day.
//
pub fn add_days(date: Date, days: i64) Date {
    std.debug.assert(days >= -1 and days <= 1);
    return temporal_iso.date_of_epoch_days(temporal_calendar.epoch_days_of(date) + days);
}

// ==== Fields ====

pub const Fields = struct {
    date: temporal_plain_date.PartialFields = .{},
    time: temporal_plain_time.PartialTime = @splat(null),

    pub fn is_empty(fields: Fields) bool {
        return fields.date.is_empty() and temporal_plain_time.is_empty(fields.time);
    }
};

//
// The date and time fields in the alphabetical order PrepareCalendarFields reads them.
//
const read_order = [_][]const u8{
    "day", "hour", "microsecond", "millisecond", "minute", "month", "monthCode", "nanosecond", "second", "year",
};

pub fn read_fields(rt: *Runtime, item: Value) Thrown!Fields {
    std.debug.assert(value_module.is_object(item));
    var fields: Fields = .{};
    inline for (read_order) |name| {
        const raw = try object.get(rt, item, define.key_of(rt, name), item);
        if (raw != undefined_value) try __read_fields_one(rt, &fields, name, raw);
    }
    return fields;
}

pub fn __read_fields_one(rt: *Runtime, fields: *Fields, comptime name: []const u8, raw: Value) Thrown!void {
    std.debug.assert(raw != undefined_value);
    if (comptime std.mem.eql(u8, name, "day")) {
        fields.date.day = try temporal_plain_date.to_positive_integer(rt, raw);
    } else if (comptime std.mem.eql(u8, name, "month")) {
        fields.date.month = try temporal_plain_date.to_positive_integer(rt, raw);
    } else if (comptime std.mem.eql(u8, name, "monthCode")) {
        fields.date.month_code = try temporal_plain_date.to_month_code(rt, raw);
    } else if (comptime std.mem.eql(u8, name, "year")) {
        fields.date.year = try temporal.to_integer_with_truncation(rt, raw);
    } else {
        const index = comptime for (temporal_plain_time.field_names, 0..) |field, at| {
            if (std.mem.eql(u8, field, name)) break at;
        } else unreachable;
        fields.time[index] = try temporal.to_integer_with_truncation(rt, raw);
    }
}

//
// InterpretTemporalDateTimeFields: the required date fields (year, day, then month, as node
// checks them), then the time kept in range by
// `overflow`, then the date, then the limits.
//
pub fn resolve(rt: *Runtime, fields: Fields, overflow: Overflow) Thrown!DateTime {
    if (fields.date.year == null) return temporal.throw_temporal(rt, .type_error, "Required year field is empty.");
    if (fields.date.day == null) return temporal.throw_temporal(rt, .type_error, "Required day field is empty.");
    if (fields.date.month == null and fields.date.month_code == null) {
        return temporal.throw_temporal(rt, .type_error, "Required month/monthCode field is empty.");
    }
    var values: [temporal_plain_time.field_names.len]f64 = undefined;
    for (fields.time, 0..) |field, index| values[index] = field orelse 0;
    const time = temporal_plain_time.regulate_time(values, overflow) orelse return temporal_plain_time.__to_plain_time_invalid(rt);
    const date = try temporal_plain_date.resolve_fields(rt, fields.date, overflow);
    return check_limits(rt, .{ .date = date, .time = time });
}

//
// ToTemporalDateTime(item, options): a PlainDateTime's own fields, a PlainDate at midnight, an
// object's fields or a string parsed as a date-time. The overflow option is read after the
// fields and after the string.
//
pub fn to_plain_date_time(rt: *Runtime, item: Value, options: Value, comptime owner: []const u8) Thrown!DateTime {
    if (value_module.is_object(item)) {
        if (object_layout.is_class(item, .temporal_plain_date_time)) {
            _ = try temporal_plain_date.get_overflow(rt, options, owner);
            return date_time_of(item);
        }
        if (object_layout.is_class(item, .temporal_plain_date)) {
            _ = try temporal_plain_date.get_overflow(rt, options, owner);
            return check_limits(rt, .{ .date = temporal_plain_date.date_of(item), .time = .{} });
        }
        if (object_layout.is_class(item, .temporal_zoned_date_time)) {
            _ = try temporal_plain_date.get_overflow(rt, options, owner);
            return @import("temporal-zoned-date-time.zig").local_date_time(item);
        }
        const calendar = try object.get(rt, item, define.key_of(rt, "calendar"), item);
        if (calendar != undefined_value) try temporal_plain_date.to_calendar_identifier(rt, calendar);
        const fields = try read_fields(rt, item);
        const overflow = try temporal_plain_date.get_overflow(rt, options, owner);
        if (fields.is_empty()) return temporal.throw_temporal(rt, .type_error, "PartialDateTime cannot be empty.");
        return resolve(rt, fields, overflow);
    }
    if (!value_module.is_string(item)) {
        return temporal.throw_temporal(rt, .type_error, "DateTime argument must be object or string.");
    }
    var bytes = temporal.utf8_of(rt, item);
    defer temporal.free_utf8(rt, &bytes);
    const record = temporal_parse.parse_date_time(bytes.items) catch |failure| return temporal.throw_parse_error(rt, failure);
    if (record.calendar) |calendar| try temporal_plain_date.canonicalize_calendar(rt, calendar);
    _ = try temporal_plain_date.get_overflow(rt, options, owner);
    const parsed = record.date.?;
    const date = temporal_calendar.date_of_fields(.{ .year = parsed.year, .month = parsed.month, .day = parsed.day }) orelse return temporal_plain_date.throw_outside_limits(rt);
    const time: Time = if (record.time) |found| temporal_plain_time.time_of_parsed(found) else .{};
    return check_limits(rt, .{ .date = date, .time = time });
}

// ==== Constructor and statics ====

//
// new Temporal.PlainDateTime(isoYear, isoMonth, isoDay, hour, minute, second, millisecond,
// microsecond, nanosecond, calendar).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) return temporal.throw_requires_new(rt, "PlainDateTime");
    const year = try temporal.to_integer_with_truncation(rt, argument(call, 0));
    const month = try temporal.to_integer_with_truncation(rt, argument(call, 1));
    const day = try temporal.to_integer_with_truncation(rt, argument(call, 2));
    var values: [temporal_plain_time.field_names.len]f64 = undefined;
    for (&values, 0..) |*field, index| {
        const given = argument(call, 3 + index);
        field.* = if (given == undefined_value) 0 else try temporal.to_integer_with_truncation(rt, given);
    }
    const calendar = argument(call, 9);
    if (calendar != undefined_value) {
        if (!value_module.is_string(calendar)) return temporal.throw_temporal(rt, .type_error, "Calendar must be string.");
        var bytes = temporal.utf8_of(rt, calendar);
        defer temporal.free_utf8(rt, &bytes);
        try temporal_plain_date.canonicalize_calendar(rt, bytes.items);
    }
    const in_range = @abs(year) <= std.math.maxInt(i32) and month >= 1 and month <= 12 and day >= 1 and day <= 31;
    if (!in_range or !temporal_parse.is_valid_date(@intFromFloat(year), @intFromFloat(month), @intFromFloat(day))) {
        return temporal.throw_temporal(rt, .range_error, "Invalid ISO date.");
    }
    const time = temporal_plain_time.regulate_time(values, .reject) orelse return temporal.throw_temporal(rt, .range_error, "Invalid time");
    const fields = temporal_calendar.Fields{ .year = @intFromFloat(year), .month = @intFromFloat(month), .day = @intFromFloat(day) };
    const date = temporal_calendar.date_of_fields(fields) orelse return temporal_plain_date.throw_outside_limits(rt);
    return create(rt, try check_limits(rt, .{ .date = date, .time = time }), call.new_target);
}

pub fn from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date_time = try to_plain_date_time(rt, argument(call, 0), argument(call, 1), class_name ++ ".from");
    return create(rt, date_time, undefined_value);
}

pub fn compare_date_times(one: DateTime, two: DateTime) i2 {
    const by_date = temporal_calendar.compare(one.date, two.date);
    if (by_date != 0) return by_date;
    return switch (std.math.order(one.time.nanoseconds(), two.time.nanoseconds())) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

pub fn compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const one = try to_plain_date_time(rt, argument(call, 0), undefined_value, class_name ++ ".compare");
    const two = try to_plain_date_time(rt, argument(call, 1), undefined_value, class_name ++ ".compare");
    return value_module.from_number(@floatFromInt(compare_date_times(one, two)));
}

// ==== Getters ====

pub fn __install_date_getter(rt: *Runtime, prototype: Value, comptime name: []const u8, comptime compute: fn (*Runtime, Date) Value) void {
    const body = struct {
        fn body(inner: *Runtime, call: *const NativeCall) Thrown!Value {
            return compute(inner, (try this_date_time(inner, call.this, name)).date);
        }
    }.body;
    define.define_getter(rt, prototype, define.key_of(rt, name), body, null);
}

pub fn __install_time_getter(comptime name: []const u8, comptime index: usize) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const time = (try this_date_time(rt, call.this, name)).time;
            const fields = [_]u16{ time.hour, time.minute, time.second, time.millisecond, time.microsecond, time.nanosecond };
            return value_module.from_number(@floatFromInt(fields[index]));
        }
    }.body;
}

// ==== Arithmetic ====

//
// AddDurationToDateTime: the duration's time part moves the time of day, carrying whole days
// into the date part, which the calendar then adds.
//
pub fn add_duration(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime sign: i64) Thrown!Value {
    const date_time = try this_date_time(rt, call.this, method);
    const given = try duration_record.to_duration(rt, argument(call, 0));
    const overflow = try temporal_plain_date.get_overflow(rt, argument(call, 1), prototype_name ++ "." ++ method);
    const record = temporal_duration.representable(&given);
    const total = @as(i128, date_time.time.nanoseconds()) + sign * duration_record.time_nanoseconds(&record);
    const carry: i64 = @intCast(@divFloor(total, nanoseconds_per_day));
    const duration = temporal_calendar.DateDuration{
        .years = sign * record.years,
        .months = sign * record.months,
        .weeks = sign * record.weeks,
        .days = sign * record.days + carry,
    };
    const date = temporal_calendar.add(date_time.date, duration, overflow) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
    const time = Time.from_nanoseconds(@intCast(@mod(total, nanoseconds_per_day)));
    return create(rt, try check_limits(rt, .{ .date = date, .time = time }), undefined_value);
}

pub fn add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "add", 1);
}

pub fn subtract(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "subtract", -1);
}

//
// DifferenceTemporalPlainDateTime: GetDifferenceSettings with every unit, days by default, the
// date-time difference, then rounding unless it asks for whole nanoseconds.
//
pub fn difference(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime is_since: bool) Thrown!Value {
    const owner = prototype_name ++ "." ++ method;
    const date_time = try this_date_time(rt, call.this, method);
    const other = try to_plain_date_time(rt, argument(call, 0), undefined_value, owner);
    const options = try temporal.get_options_object(rt, argument(call, 1));
    const largest_choice = try temporal.get_unit_option(rt, options, "largestUnit", owner, false);
    const increment = try temporal.get_rounding_increment(rt, options);
    const given_mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    const smallest: Unit = if (smallest_choice) |choice| switch (choice) {
        .auto => return temporal.throw_temporal(rt, .range_error, "'auto' units are not allowed during comparison"),
        .unit => |unit| unit,
    } else .nanosecond;
    const default_largest = temporal_math.larger(smallest, .day);
    const largest: Unit = if (largest_choice) |choice| switch (choice) {
        .auto => default_largest,
        .unit => |unit| unit,
    } else default_largest;
    if (temporal_math.larger(largest, smallest) != largest) {
        return temporal.throw_temporal(rt, .range_error, "smallestUnit was larger than largestunit in DifferenceeSettings");
    }
    if (smallest.maximum_increment()) |maximum| try temporal_duration.validate_increment(rt, increment, maximum, false);
    const mode = if (is_since) temporal_math.negate_mode(given_mode) else given_mode;
    const ends = temporal_calendar.DateTimeEnds{
        .origin = date_time.date,
        .origin_time = date_time.time.nanoseconds(),
        .dest = other.date,
        .dest_time = other.time.nanoseconds(),
    };
    var result = temporal_calendar.difference_date_time(ends, largest);
    if (smallest != .nanosecond or increment != 1) {
        result = temporal_calendar.round_date_time_difference(ends, result, largest, smallest, increment, mode) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
    }
    const date = duration_record.Record{
        .years = result.date.years,
        .months = result.date.months,
        .weeks = result.date.weeks,
        .days = result.date.days,
    };
    var record = duration_record.from_internal(date, result.time, largest) orelse return duration_record.throw_invalid(rt);
    if (is_since) record = duration_record.negated(&record);
    return temporal_duration.create(rt, &record, undefined_value);
}

pub fn until(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "until", false);
}

pub fn since(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "since", true);
}

//
// Temporal.PlainDateTime.prototype.round(roundTo): to a time unit or to whole days, carrying a
// rounded-up day into the date.
//
pub fn round(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".round";
    const date_time = try this_date_time(rt, call.this, "round");
    const options = try temporal_plain_time.round_options(rt, argument(call, 0));
    const increment = try temporal.get_rounding_increment(rt, options);
    const mode = try temporal.get_rounding_mode(rt, options, .half_expand, owner);
    const choice = (try temporal.get_unit_option(rt, options, "smallestUnit", owner, true)).?;
    const smallest: Unit = if (choice == .unit and choice.unit == .day) .day else (try temporal.validate_unit(rt, choice, .time, false)).?;
    if (smallest == .day) {
        try temporal_duration.validate_increment(rt, increment, 1, true);
    } else {
        try temporal_duration.validate_increment(rt, increment, smallest.maximum_increment().?, false);
    }
    const rounded = temporal_plain_time.round_nanoseconds(date_time.time, smallest, increment, mode);
    const carry: i64 = @intCast(@divFloor(rounded, nanoseconds_per_day));
    const time = Time.from_nanoseconds(@intCast(@mod(rounded, nanoseconds_per_day)));
    const result = DateTime{ .date = add_days(date_time.date, carry), .time = time };
    return create(rt, try check_limits(rt, result), undefined_value);
}

pub fn equals(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date_time = try this_date_time(rt, call.this, "equals");
    const other = try to_plain_date_time(rt, argument(call, 0), undefined_value, prototype_name ++ ".equals");
    return value_module.from_boolean(compare_date_times(date_time, other) == 0);
}

//
// Temporal.PlainDateTime.prototype.with(temporalDateTimeLike, options): the date and time
// fields given over this date-time's.
//
pub fn with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date_time = try this_date_time(rt, call.this, "with");
    const item = argument(call, 0);
    if (!value_module.is_object(item) or temporal_plain_time.is_temporal_value(item)) return temporal_plain_date.__with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "calendar"), item) != undefined_value) return temporal_plain_date.__with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "timeZone"), item) != undefined_value) return temporal_plain_date.__with_not_partial(rt);
    const given = try read_fields(rt, item);
    if (given.is_empty()) {
        return temporal.throw_temporal(rt, .type_error, "Must specify at least one calendar field.");
    }
    const overflow = try temporal_plain_date.get_overflow(rt, argument(call, 1), prototype_name ++ ".with");
    var merged = Fields{ .date = temporal_plain_date.merge_fields(date_time.date, given.date) };
    const time = date_time.time;
    const current = [_]u16{ time.hour, time.minute, time.second, time.millisecond, time.microsecond, time.nanosecond };
    for (given.time, current, 0..) |field, existing, index| merged.time[index] = field orelse @floatFromInt(existing);
    return create(rt, try resolve(rt, merged, overflow), undefined_value);
}

pub fn with_calendar(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date_time = try this_date_time(rt, call.this, "withCalendar");
    try temporal_plain_date.to_calendar_identifier(rt, argument(call, 0));
    return create(rt, date_time, undefined_value);
}

//
// Temporal.PlainDateTime.prototype.withPlainTime(plainTimeLike): this date at the time given,
// or at midnight.
//
pub fn with_plain_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date_time = try this_date_time(rt, call.this, "withPlainTime");
    const given = argument(call, 0);
    const time: Time = if (given == undefined_value) .{} else try temporal_plain_time.to_plain_time(rt, given, undefined_value, prototype_name ++ ".withPlainTime");
    return create(rt, try check_limits(rt, .{ .date = date_time.date, .time = time }), undefined_value);
}

pub fn to_plain_date(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date_time = try this_date_time(rt, call.this, "toPlainDate");
    return temporal_plain_date.create(rt, date_time.date, undefined_value);
}

pub fn to_plain_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date_time = try this_date_time(rt, call.this, "toPlainTime");
    return temporal_plain_time.create(rt, date_time.time, undefined_value);
}

//
// Temporal.PlainDate.prototype.toPlainDateTime(temporalTime): the date at the time given, or at
// midnight.
//
pub fn plain_date_to_plain_date_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try temporal_plain_date.this_date(rt, call.this, "toPlainDateTime");
    const given = argument(call, 0);
    const time: Time = if (given == undefined_value) .{} else try temporal_plain_time.to_plain_time(rt, given, undefined_value, "Temporal.PlainDate.prototype.toPlainDateTime");
    return create(rt, try check_limits(rt, .{ .date = date, .time = time }), undefined_value);
}

// ==== Strings ====

const calendar_name_options = [_][]const u8{ "auto", "always", "never", "critical" };

//
// Temporal.PlainDateTime.prototype.toString(options): the time rounded as the options ask,
// carrying into the date, then the date, the time and the calendar annotation asked for.
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    //
    // node names the method Temporal.DateTime.prototype.toString in its option errors.
    //
    const owner = "Temporal.DateTime.prototype.toString";
    const date_time = try this_date_time(rt, call.this, "toString");
    const options = try temporal.get_options_object(rt, argument(call, 0));
    const show = try intl.get_string_option(rt, options, "calendarName", &calendar_name_options, owner) orelse 0;
    const digits = try temporal.get_fractional_second_digits(rt, options);
    const mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    const smallest = try temporal.validate_unit(rt, smallest_choice, .time, false);
    if (smallest == .hour) return temporal.throw_temporal(rt, .range_error, "smallestUnit must be a valid time unit.");
    const precision = temporal.seconds_string_precision(smallest, digits);
    const rounded = temporal_plain_time.round_nanoseconds(date_time.time, precision.unit, precision.increment, mode);
    const carry: i64 = @intCast(@divFloor(rounded, nanoseconds_per_day));
    const time = Time.from_nanoseconds(@intCast(@mod(rounded, nanoseconds_per_day)));
    const result = try check_limits(rt, .{ .date = add_days(date_time.date, carry), .time = time });
    return string_value(rt, result, temporal_instant.iso_precision(precision), show);
}

pub fn string_value(rt: *Runtime, date_time: DateTime, precision: temporal_iso.Precision, show: usize) Value {
    std.debug.assert(show < calendar_name_options.len);
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    temporal_iso.write_date(&writer, date_time.date) catch unreachable;
    writer.writeByte('T') catch unreachable;
    temporal_iso.write_time(&writer, date_time.time, precision) catch unreachable;
    if (show == 1) writer.writeAll("[u-ca=iso8601]") catch unreachable;
    if (show == 3) writer.writeAll("[!u-ca=iso8601]") catch unreachable;
    return temporal.string_of(rt, writer.buffered());
}

pub fn to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return string_value(rt, try this_date_time(rt, call.this, "toJSON"), .auto, 0);
}

//
// Temporal.PlainDateTime.prototype.toLocaleString(locales, options): a new
// Intl.DateTimeFormat with a date and a time by default, writing the date-time as UTC in UTC
// whatever time zone the options name, and leaving out a time zone name.
//
pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date_time = try this_date_time(rt, call.this, "toLocaleString");
    const made = try date_time_format.create(rt, undefined_value, argument(call, 0), argument(call, 1), .any, .all);
    const days: i64 = temporal_calendar.epoch_days_of(date_time.date);
    const milliseconds = days * 86_400_000 + @divTrunc(date_time.time.nanoseconds(), 1_000_000);
    var output: date_format.Output = undefined;
    date_time_format.format_time_in(rt, made, @floatFromInt(milliseconds), intl_time_zone.utc(), "zZOvVxX", &output);
    return string.string_from_wtf8(rt, output.slice());
}

pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "Do not use Temporal.PlainDateTime.prototype.valueOf; use Temporal.PlainDateTime.prototype.compare for comparison.");
}

test {
    _ = @import("temporal-plain-date-time.test.zig");
}
