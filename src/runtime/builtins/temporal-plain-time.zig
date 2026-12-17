//
// Built-in area: Temporal.PlainTime (ECMA-262 Temporal, 4). A wall-clock time of day with no
// date or time zone, kept as its nanoseconds since midnight in word 0 of the Temporal object.
// The messages and the order options are read in are node 26's, from V8 and temporal_rs.
// docs/temporal.md describes the class.
//

const std = @import("std");
const date_format = @import("intl-date-format.zig");
const date_time_format = @import("intl-date-time-format.zig");
const define = @import("define.zig");
const duration_record = @import("duration-record.zig");
const errors = @import("../errors.zig");
const intl_time_zone = @import("intl-time-zone.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const temporal = @import("temporal.zig");
const temporal_duration = @import("temporal-duration.zig");
const temporal_instant = @import("temporal-instant.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_math = @import("../temporal-math.zig");
const temporal_parse = @import("../temporal-parse.zig");
const temporal_plain_date = @import("temporal-plain-date.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Overflow = @import("../temporal-calendar.zig").Overflow;
const RoundingMode = temporal_math.RoundingMode;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Time = temporal_iso.Time;
const Unit = temporal_math.Unit;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const class_name = "Temporal.PlainTime";
const prototype_name = class_name ++ ".prototype";

//
// V8 names Temporal.PlainDateTime.prototype.round in the option errors of PlainTime's round.
//
const round_owner = "Temporal.PlainDateTime.prototype.round";

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "PlainTime", 0, prototype, 0);
    _ = define.define_method(rt, constructor, "from", from, 1);
    _ = define.define_method(rt, constructor, "compare", compare, 2);
    inline for (field_names, 0..) |name, index| {
        define.define_getter(rt, prototype, define.key_of(rt, name), __install_getter(name, index), null);
    }
    _ = define.define_method(rt, prototype, "add", add, 1);
    _ = define.define_method(rt, prototype, "subtract", subtract, 1);
    _ = define.define_method(rt, prototype, "with", with, 1);
    _ = define.define_method(rt, prototype, "until", until, 1);
    _ = define.define_method(rt, prototype, "since", since, 1);
    _ = define.define_method(rt, prototype, "round", round, 1);
    _ = define.define_method(rt, prototype, "equals", equals, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", to_locale_string, 0);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_method(rt, prototype, "toJSON", to_json, 0);
    _ = define.define_method(rt, prototype, "valueOf", value_of, 0);
    define.define_string_tag(rt, prototype, class_name);
    define.set_intrinsic(rt, .temporal_plain_time_prototype, prototype);
    return constructor;
}

// ==== Storage ====

pub fn time_of(value: Value) Time {
    const nanoseconds = temporal.words_of(value)[0];
    std.debug.assert(nanoseconds < temporal_iso.nanoseconds_per_day);
    return Time.from_nanoseconds(@intCast(nanoseconds));
}

pub fn create(rt: *Runtime, time: Time, new_target: Value) Thrown!Value {
    const nanoseconds = time.nanoseconds();
    std.debug.assert(nanoseconds >= 0 and nanoseconds < temporal_iso.nanoseconds_per_day);
    const made = try temporal.create_object(rt, .temporal_plain_time, new_target, .temporal_plain_time_prototype);
    temporal.words_of(made)[0] = @intCast(nanoseconds);
    return made;
}

pub fn this_time(rt: *Runtime, this: Value, comptime method: []const u8) Thrown!Time {
    return time_of(try temporal.require(rt, this, .temporal_plain_time, prototype_name ++ "." ++ method));
}

// ==== Time arithmetic ====

//
// The time `nanoseconds` after `time`, wrapped around midnight either way.
//
pub fn add_nanoseconds(time: Time, nanoseconds: i128) Time {
    const total = @mod(@as(i128, time.nanoseconds()) + nanoseconds, temporal_iso.nanoseconds_per_day);
    std.debug.assert(total >= 0 and total < temporal_iso.nanoseconds_per_day);
    return Time.from_nanoseconds(@intCast(total));
}

//
// RoundTime's count: the nanoseconds since midnight rounded to `increment` units, which may
// reach a whole day, so a date-time can carry it into the next day.
//
pub fn round_nanoseconds(time: Time, unit: Unit, increment: u32, mode: RoundingMode) i128 {
    const step = unit.nanoseconds().? * increment;
    std.debug.assert(step > 0 and step <= temporal_iso.nanoseconds_per_day);
    const rounded = temporal_math.round_to_increment(time.nanoseconds(), step, mode);
    std.debug.assert(rounded >= 0 and rounded <= temporal_iso.nanoseconds_per_day);
    return rounded;
}

// ==== Fields ====

//
// The time fields from largest to smallest, the order of a Time's members.
//
pub const field_names = [_][]const u8{ "hour", "minute", "second", "millisecond", "microsecond", "nanosecond" };
pub const field_maximums = [field_names.len]f64{ 23, 59, 59, 999, 999, 999 };

//
// The fields' indexes in the order ToTemporalTimeRecord reads them, alphabetical.
//
const read_order = [_]usize{ 0, 4, 3, 1, 5, 2 };

pub const PartialTime = [field_names.len]?f64;

pub fn is_empty(fields: PartialTime) bool {
    for (fields) |field| {
        if (field != null) return false;
    }
    return true;
}

//
// ToTemporalTimeRecord(item, partial): each field read in alphabetical order and truncated,
// left null when undefined.
//
pub fn read_time_fields(rt: *Runtime, item: Value) Thrown!PartialTime {
    std.debug.assert(value_module.is_object(item));
    var fields: PartialTime = @splat(null);
    for (read_order) |index| {
        const raw = try object.get(rt, item, define.key_of(rt, field_names[index]), item);
        if (raw != undefined_value) fields[index] = try temporal.to_integer_with_truncation(rt, raw);
    }
    return fields;
}

//
// RegulateTime: each field clamped into its range, or null when one is outside it and
// `overflow` rejects.
//
pub fn regulate_time(fields: [field_names.len]f64, overflow: Overflow) ?Time {
    var values: [field_names.len]u16 = undefined;
    for (fields, field_maximums, 0..) |field, maximum, index| {
        if (overflow == .reject and (field < 0 or field > maximum)) return null;
        values[index] = @intFromFloat(std.math.clamp(field, 0, maximum));
    }
    std.debug.assert(values[0] <= 23 and values[5] <= 999);
    return .{
        .hour = @intCast(values[0]),
        .minute = @intCast(values[1]),
        .second = @intCast(values[2]),
        .millisecond = values[3],
        .microsecond = values[4],
        .nanosecond = values[5],
    };
}

//
// A parsed time: a leap second counts as the 59th.
//
pub fn time_of_parsed(parsed: temporal_parse.Time) Time {
    const fraction: u32 = if (parsed.fraction) |found| found.nanoseconds() orelse 0 else 0;
    std.debug.assert(fraction < 1_000_000_000 and parsed.hour < 24);
    return .{
        .hour = parsed.hour,
        .minute = parsed.minute,
        .second = @min(parsed.second, 59),
        .millisecond = @intCast(fraction / 1_000_000),
        .microsecond = @intCast(fraction / 1000 % 1000),
        .nanosecond = @intCast(fraction % 1000),
    };
}

//
// Whether `item` is a Temporal object that IsPartialTemporalObject refuses.
//
pub fn is_temporal_value(item: Value) bool {
    const classes = [_]object_layout.ObjectClass{
        .temporal_plain_date, .temporal_plain_time, .temporal_plain_date_time, .temporal_plain_year_month, .temporal_plain_month_day, .temporal_zoned_date_time,
    };
    for (classes) |class| {
        if (object_layout.is_class(item, class)) return true;
    }
    return false;
}

//
// ToTemporalTime(item, options): a PlainTime's own time, an object's time fields, or a string
// parsed as a time. The overflow option is read after the fields and after the string.
//
pub fn to_plain_time(rt: *Runtime, item: Value, options: Value, comptime owner: []const u8) Thrown!Time {
    if (value_module.is_object(item)) {
        if (object_layout.is_class(item, .temporal_plain_time)) {
            _ = try temporal_plain_date.get_overflow(rt, options, owner);
            return time_of(item);
        }
        if (object_layout.is_class(item, .temporal_plain_date_time)) {
            _ = try temporal_plain_date.get_overflow(rt, options, owner);
            return @import("temporal-plain-date-time.zig").date_time_of(item).time;
        }
        if (object_layout.is_class(item, .temporal_zoned_date_time)) {
            _ = try temporal_plain_date.get_overflow(rt, options, owner);
            return @import("temporal-zoned-date-time.zig").local_date_time(item).time;
        }
        const fields = try read_time_fields(rt, item);
        if (is_empty(fields)) return __to_plain_time_no_fields(rt);
        const overflow = try temporal_plain_date.get_overflow(rt, options, owner);
        var values: [field_names.len]f64 = undefined;
        for (fields, 0..) |field, index| values[index] = field orelse 0;
        return regulate_time(values, overflow) orelse __to_plain_time_invalid(rt);
    }
    if (!value_module.is_string(item)) {
        return temporal.throw_temporal(rt, .type_error, "Time-like argument must be object or string");
    }
    var bytes = temporal.utf8_of(rt, item);
    defer temporal.free_utf8(rt, &bytes);
    const parsed = temporal_parse.parse_time_string(bytes.items) catch |failure| return temporal.throw_parse_error(rt, failure);
    _ = try temporal_plain_date.get_overflow(rt, options, owner);
    return time_of_parsed(parsed);
}

pub fn __to_plain_time_no_fields(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .type_error, "Must specify at least one time field.");
}

pub fn __to_plain_time_invalid(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .range_error, "Invalid time provided");
}

// ==== Constructor and statics ====

//
// new Temporal.PlainTime(hour, minute, second, millisecond, microsecond, nanosecond).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) return temporal.throw_requires_new(rt, "PlainTime");
    var values: [field_names.len]f64 = undefined;
    for (&values, 0..) |*field, index| {
        const given = argument(call, index);
        field.* = if (given == undefined_value) 0 else try temporal.to_integer_with_truncation(rt, given);
    }
    const time = regulate_time(values, .reject) orelse return temporal.throw_temporal(rt, .range_error, "Invalid time");
    return create(rt, time, call.new_target);
}

pub fn from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const time = try to_plain_time(rt, argument(call, 0), argument(call, 1), class_name ++ ".from");
    return create(rt, time, undefined_value);
}

pub fn compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const one = try to_plain_time(rt, argument(call, 0), undefined_value, class_name ++ ".compare");
    const two = try to_plain_time(rt, argument(call, 1), undefined_value, class_name ++ ".compare");
    const order: f64 = switch (std.math.order(one.nanoseconds(), two.nanoseconds())) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
    return value_module.from_number(order);
}

// ==== Getters ====

//
// A native getter for the field at `index` of a Time.
//
pub fn __install_getter(comptime name: []const u8, comptime index: usize) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const time = try this_time(rt, call.this, name);
            const fields = [_]u16{ time.hour, time.minute, time.second, time.millisecond, time.microsecond, time.nanosecond };
            return value_module.from_number(@floatFromInt(fields[index]));
        }
    }.body;
}

// ==== Arithmetic ====

//
// AddDurationToTime: the duration's time part, wrapped around midnight; its date part is
// ignored.
//
pub fn add_duration(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime sign: i128) Thrown!Value {
    const time = try this_time(rt, call.this, method);
    const given = try duration_record.to_duration(rt, argument(call, 0));
    const record = temporal_duration.representable(&given);
    return create(rt, add_nanoseconds(time, sign * duration_record.time_nanoseconds(&record)), undefined_value);
}

pub fn add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "add", 1);
}

pub fn subtract(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "subtract", -1);
}

//
// Temporal.PlainTime.prototype.with(temporalTimeLike, options): the fields given over this
// time's.
//
pub fn with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const time = try this_time(rt, call.this, "with");
    const item = argument(call, 0);
    if (!value_module.is_object(item) or is_temporal_value(item)) return temporal_plain_date.__with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "calendar"), item) != undefined_value) return temporal_plain_date.__with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "timeZone"), item) != undefined_value) return temporal_plain_date.__with_not_partial(rt);
    const given = try read_time_fields(rt, item);
    if (is_empty(given)) return __to_plain_time_no_fields(rt);
    const overflow = try temporal_plain_date.get_overflow(rt, argument(call, 1), prototype_name ++ ".with");
    const current = [_]u16{ time.hour, time.minute, time.second, time.millisecond, time.microsecond, time.nanosecond };
    var values: [field_names.len]f64 = undefined;
    for (given, current, 0..) |field, existing, index| values[index] = field orelse @floatFromInt(existing);
    const result = regulate_time(values, overflow) orelse return __to_plain_time_invalid(rt);
    return create(rt, result, undefined_value);
}

//
// DifferenceTemporalPlainTime: GetDifferenceSettings with the time units, hours by default,
// then the difference rounded and balanced up to the largest unit.
//
pub fn difference(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime is_since: bool) Thrown!Value {
    const owner = prototype_name ++ "." ++ method;
    const time = try this_time(rt, call.this, method);
    const other = try to_plain_time(rt, argument(call, 0), undefined_value, owner);
    const options = try temporal.get_options_object(rt, argument(call, 1));
    const largest_choice = try temporal.get_unit_option(rt, options, "largestUnit", owner, false);
    const increment = try temporal.get_rounding_increment(rt, options);
    const given_mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    if (largest_choice) |choice| switch (choice) {
        .auto => {},
        .unit => |unit| if (unit.is_date()) return __difference_not_time_unit(rt),
    };
    const smallest: Unit = if (smallest_choice) |choice| switch (choice) {
        .auto => return __difference_not_time_unit(rt),
        .unit => |unit| if (unit.is_date()) return __difference_not_time_unit(rt) else unit,
    } else .nanosecond;
    const default_largest = temporal_math.larger(smallest, .hour);
    const largest: Unit = if (largest_choice) |choice| switch (choice) {
        .auto => default_largest,
        .unit => |unit| unit,
    } else default_largest;
    if (temporal_math.larger(largest, smallest) != largest) {
        return temporal.throw_temporal(rt, .range_error, "smallestUnit was larger than largestunit in DifferenceeSettings");
    }
    try temporal_duration.validate_increment(rt, increment, smallest.maximum_increment().?, false);
    const mode = if (is_since) temporal_math.negate_mode(given_mode) else given_mode;
    const span = @as(i128, other.nanoseconds()) - time.nanoseconds();
    const rounded = temporal_math.round_to_increment(span, smallest.nanoseconds().? * increment, mode);
    var result = duration_record.from_internal(.{}, rounded, largest).?;
    if (is_since) result = duration_record.negated(&result);
    return temporal_duration.create(rt, &result, undefined_value);
}

pub fn __difference_not_time_unit(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .range_error, "Unit was not part of the time unit group.");
}

pub fn until(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "until", false);
}

pub fn since(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "since", true);
}

//
// Temporal.PlainTime.prototype.round(roundTo): a unit name or an options bag whose smallestUnit
// is a time unit; the increment must divide the next larger unit.
//
pub fn round(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const time = try this_time(rt, call.this, "round");
    const options = try round_options(rt, argument(call, 0));
    const increment = try temporal.get_rounding_increment(rt, options);
    const mode = try temporal.get_rounding_mode(rt, options, .half_expand, round_owner);
    const choice = try temporal.get_unit_option(rt, options, "smallestUnit", round_owner, true);
    const smallest = (try temporal.validate_unit(rt, choice, .time, false)).?;
    try temporal_duration.validate_increment(rt, increment, smallest.maximum_increment().?, false);
    const rounded = round_nanoseconds(time, smallest, increment, mode);
    return create(rt, add_nanoseconds(.{}, rounded), undefined_value);
}

//
// A roundTo argument: a string becomes an options object with smallestUnit set to it.
//
pub fn round_options(rt: *Runtime, given: Value) Thrown!Value {
    if (given == undefined_value) return temporal.throw_temporal(rt, .type_error, "Must specify a roundTo parameter.");
    if (value_module.is_string(given)) {
        const options = object.create_object(rt, value_module.null_value);
        try object.create_data_property_or_throw(rt, options, define.key_of(rt, "smallestUnit"), given);
        return options;
    }
    if (!value_module.is_object(given)) return temporal.throw_temporal(rt, .type_error, "roundTo must be an object.");
    return given;
}

pub fn equals(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const time = try this_time(rt, call.this, "equals");
    const other = try to_plain_time(rt, argument(call, 0), undefined_value, prototype_name ++ ".equals");
    return value_module.from_boolean(time.nanoseconds() == other.nanoseconds());
}

// ==== Strings ====

//
// Temporal.PlainTime.prototype.toString(options): the time rounded as the options ask and
// written with the digits they ask for.
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".toString";
    const time = try this_time(rt, call.this, "toString");
    const options = try temporal.get_options_object(rt, argument(call, 0));
    const digits = try temporal.get_fractional_second_digits(rt, options);
    const mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    const smallest = try temporal.validate_unit(rt, smallest_choice, .time, false);
    if (smallest == .hour) return temporal.throw_temporal(rt, .range_error, "smallestUnit must be a valid time unit.");
    const precision = temporal.seconds_string_precision(smallest, digits);
    const rounded = add_nanoseconds(.{}, round_nanoseconds(time, precision.unit, precision.increment, mode));
    return string_value(rt, rounded, temporal_instant.iso_precision(precision));
}

pub fn string_value(rt: *Runtime, time: Time, precision: temporal_iso.Precision) Value {
    var buffer: [24]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    temporal_iso.write_time(&writer, time, precision) catch unreachable;
    std.debug.assert(writer.buffered().len >= 5);
    return temporal.string_of(rt, writer.buffered());
}

pub fn to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return string_value(rt, try this_time(rt, call.this, "toJSON"), .auto);
}

//
// Temporal.PlainTime.prototype.toLocaleString(locales, options): a new Intl.DateTimeFormat
// with the time fields by default, writing the time on 1970-01-01 in UTC whatever time zone the
// options name, so the wall-clock time shows unchanged. A format with a date is a TypeError.
//
pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const time = try this_time(rt, call.this, "toLocaleString");
    const made = try date_time_format.create(rt, undefined_value, argument(call, 0), argument(call, 1), .time, .time);
    if (date_time_format.has_date_fields(rt, made)) {
        return errors.throw_type_error(rt, "Invalid argument for Temporal [object Temporal.PlainTime]");
    }
    const milliseconds: f64 = @floatFromInt(@divTrunc(time.nanoseconds(), 1_000_000));
    var output: date_format.Output = undefined;
    date_time_format.format_time_in(rt, made, milliseconds, intl_time_zone.utc(), "GzZOvVxX", &output);
    return string.string_from_wtf8(rt, output.slice());
}

pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "Do not use Temporal.PlainTime.prototype.valueOf; use Temporal.PlainTime.prototype.compare for comparison.");
}

test {
    _ = @import("temporal-plain-time.test.zig");
}
