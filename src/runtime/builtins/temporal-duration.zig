//
// Built-in area: Temporal.Duration (ECMA-262 Temporal, 7). A duration's ten fields live in the
// words of a TemporalObject: years to milliseconds one word each, microseconds and nanoseconds
// two each. The records, their parsing, validity and string form are in duration-record.zig,
// which Intl.DurationFormat shares; rounding is in ../temporal-math.zig. relativeTo needs
// Temporal.PlainDate and Temporal.ZonedDateTime, which do not exist yet, so a relativeTo option
// is read and checked and then refused. docs/temporal.md describes the class.
//

const std = @import("std");
const define = @import("define.zig");
const duration_format = @import("intl-duration-format.zig");
const duration_record = @import("duration-record.zig");
const errors = @import("../errors.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const temporal = @import("temporal.zig");
const temporal_math = @import("../temporal-math.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Record = duration_record.Record;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Unit = temporal_math.Unit;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const class_name = "Temporal.Duration";
const prototype_name = class_name ++ ".prototype";

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "Duration", 0, prototype, 0);
    _ = define.define_method(rt, constructor, "from", from, 1);
    _ = define.define_method(rt, constructor, "compare", compare, 2);
    // In node's order.
    inline for (duration_record.field_names_in_order) |name| {
        define.define_getter(rt, prototype, define.key_of(rt, name), field_getter(name), null);
    }
    define.define_getter(rt, prototype, define.key_of(rt, "sign"), get_sign, null);
    define.define_getter(rt, prototype, define.key_of(rt, "blank"), get_blank, null);
    _ = define.define_method(rt, prototype, "with", with, 1);
    _ = define.define_method(rt, prototype, "negated", negated, 0);
    _ = define.define_method(rt, prototype, "abs", abs, 0);
    _ = define.define_method(rt, prototype, "add", add, 1);
    _ = define.define_method(rt, prototype, "subtract", subtract, 1);
    _ = define.define_method(rt, prototype, "round", round, 1);
    _ = define.define_method(rt, prototype, "total", total, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", to_locale_string, 0);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_method(rt, prototype, "toJSON", to_json, 0);
    _ = define.define_method(rt, prototype, "valueOf", value_of, 0);
    define.define_string_tag(rt, prototype, class_name);
    define.set_intrinsic(rt, .temporal_duration_prototype, prototype);
    return constructor;
}

//
// The record a Duration object holds.
//
pub fn record_of(value: Value) Record {
    const words = temporal.words_of(value);
    var record: Record = .{};
    inline for (duration_record.field_names_in_order[0..8], 0..) |name, index| {
        @field(record, name) = @bitCast(words[index]);
    }
    record.microseconds = temporal.load_i128(words, 8);
    record.nanoseconds = temporal.load_i128(words, 10);
    return record;
}

//
// CreateTemporalDuration for a valid record: a new Duration whose prototype comes from
// new.target, or Temporal.Duration.prototype when that is undefined.
//
//
// V8 builds temporal_rs with float64_representable_durations, so a Duration's milliseconds,
// microseconds and nanoseconds are each rounded to the nearest double when it is made.
//
pub fn create(rt: *Runtime, record_argument: *const Record, new_target: Value) Thrown!Value {
    const record = representable(record_argument);
    const made = try temporal.create_object(rt, .temporal_duration, new_target, .temporal_duration_prototype);
    const words = temporal.words_of(made);
    inline for (duration_record.field_names_in_order[0..8], 0..) |name, index| {
        words[index] = @bitCast(@field(record, name));
    }
    temporal.store_i128(words, 8, record.microseconds);
    temporal.store_i128(words, 10, record.nanoseconds);
    return made;
}

//
// A record as a Duration made from it holds it: milliseconds, microseconds and nanoseconds each
// rounded to the nearest double.
//
pub fn representable(record_argument: *const Record) Record {
    var record = record_argument.*;
    record.milliseconds = duration_record.through_double(i64, record.milliseconds);
    record.microseconds = duration_record.through_double(i128, record.microseconds);
    record.nanoseconds = duration_record.through_double(i128, record.nanoseconds);
    return record;
}

fn this_record(rt: *Runtime, this: Value, comptime method: []const u8) Thrown!Record {
    return record_of(try temporal.require(rt, this, .temporal_duration, prototype_name ++ "." ++ method));
}

//
// new Temporal.Duration(years, months, weeks, days, hours, minutes, seconds, milliseconds,
// microseconds, nanoseconds). Each argument is an integral Number or undefined; temporal_rs
// takes the first eight as 64-bit integers and the last two through doubles.
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) return temporal.throw_requires_new(rt, "Duration");
    var record: Record = .{};
    inline for (duration_record.field_names_in_order[0..8], 0..) |name, index| {
        const raw = argument(call, index);
        if (raw != undefined_value) {
            @field(record, name) = try temporal.integer_in_range(rt, i64, try temporal.to_integer_if_integral(rt, raw));
        }
    }
    var microseconds: f64 = 0;
    var nanoseconds: f64 = 0;
    if (argument(call, 8) != undefined_value) microseconds = try temporal.to_integer_if_integral(rt, argument(call, 8));
    if (argument(call, 9) != undefined_value) nanoseconds = try temporal.to_integer_if_integral(rt, argument(call, 9));
    record.microseconds = double_to_i128(microseconds) orelse return temporal.throw_temporal(rt, .range_error, "\u{03BC}s out of range");
    // temporal_rs's message for the nanoseconds argument names milliseconds.
    record.nanoseconds = double_to_i128(nanoseconds) orelse return temporal.throw_temporal(rt, .range_error, "ms out of range");
    _ = try duration_record.require_valid(rt, record);
    return create(rt, &record, call.new_target);
}

fn double_to_i128(number: f64) ?i128 {
    const bound = std.math.ldexp(@as(f64, 1.0), 127);
    if (number >= bound or number < -bound) return null;
    return @intFromFloat(number);
}

//
// Temporal.Duration.from(item): always a new Duration.
//
pub fn from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try duration_record.to_duration(rt, argument(call, 0));
    return create(rt, &record, undefined_value);
}

//
// Temporal.Duration.compare(one, two, options). Durations with calendar units need a
// relativeTo date to compare; without calendar units days count 24 hours.
//
pub fn compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const one = try duration_record.to_duration(rt, argument(call, 0));
    const two = try duration_record.to_duration(rt, argument(call, 1));
    const has_relative_to = try read_relative_to(rt, argument(call, 2), false);
    if (std.meta.eql(one, two)) return value_module.from_number(0);
    const calendar = duration_record.default_largest_unit(&one).is_calendar() or duration_record.default_largest_unit(&two).is_calendar();
    if (calendar) {
        if (!has_relative_to) return temporal.throw_temporal(rt, .range_error, "");
        return throw_relative_to_unsupported(rt);
    }
    const first = with_24_hour_days(&one);
    const second = with_24_hour_days(&two);
    return value_module.from_number(if (first < second) -1 else if (first > second) 1 else 0);
}

//
// The time part with the days as 24 hours each: ToInternalDurationRecordWith24HourDays.
//
fn with_24_hour_days(record: *const Record) i128 {
    return duration_record.time_nanoseconds(record) + @as(i128, record.days) * temporal_math.nanoseconds_per_day;
}

//
// GetTemporalRelativeToOption: whether `options` has a relativeTo. V8 reads it from an object
// only, and wants an object or a string. With `is_options_bag` the options have already been
// checked to be an object.
//
fn read_relative_to(rt: *Runtime, options: Value, comptime is_options_bag: bool) Thrown!bool {
    if (!is_options_bag) {
        if (options == undefined_value) return false;
        if (!value_module.is_object(options)) return temporal.throw_temporal(rt, .type_error, "Option must be object: relativeTo.");
    }
    const value = try object.get(rt, options, define.key_of(rt, "relativeTo"), options);
    if (value == undefined_value) return false;
    if (!value_module.is_object(value) and !value_module.is_string(value)) {
        return temporal.throw_temporal(rt, .type_error, "relativeTo must be object or string.");
    }
    return throw_relative_to_unsupported(rt);
}

fn throw_relative_to_unsupported(rt: *Runtime) Thrown {
    return errors.throw_range_error(rt, "jsn does not support the relativeTo option of Temporal.Duration yet.");
}

fn field_getter(comptime name: []const u8) define.NativeBody {
    return struct {
        fn get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const record = try this_record(rt, call.this, name);
            return value_module.from_number(@floatFromInt(@field(record, name)));
        }
    }.get;
}

fn get_sign(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try this_record(rt, call.this, "sign");
    return value_module.from_number(@floatFromInt(record.sign()));
}

fn get_blank(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try this_record(rt, call.this, "blank");
    return value_module.from_boolean(record.sign() == 0);
}

//
// Temporal.Duration.prototype.with(temporalDurationLike): the fields given over this one's.
//
pub fn with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try this_record(rt, call.this, "with");
    const partial = try duration_record.partial_from_fields(rt, argument(call, 0));
    const result = try duration_record.complete_partial(rt, &partial, &record);
    return create(rt, &result, undefined_value);
}

pub fn negated(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try this_record(rt, call.this, "negated");
    return create(rt, &duration_record.negated(&record), undefined_value);
}

pub fn abs(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try this_record(rt, call.this, "abs");
    return create(rt, &duration_record.absolute(&record), undefined_value);
}

pub fn add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try this_record(rt, call.this, "add");
    const other = try duration_record.to_duration(rt, argument(call, 0));
    return add_durations(rt, &record, &other);
}

pub fn subtract(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try this_record(rt, call.this, "subtract");
    const other = try duration_record.to_duration(rt, argument(call, 0));
    return add_durations(rt, &record, &duration_record.negated(&other));
}

//
// AddDurations: both as 24-hour days and time, balanced up to the larger of their largest
// units, which may not be a calendar unit.
//
fn add_durations(rt: *Runtime, one: *const Record, two: *const Record) Thrown!Value {
    const largest = temporal_math.larger(duration_record.default_largest_unit(one), duration_record.default_largest_unit(two));
    if (largest.is_calendar()) {
        return temporal.throw_temporal(rt, .range_error, "Largest unit cannot be a calendar unit when adding two durations.");
    }
    const sum = with_24_hour_days(one) + with_24_hour_days(two);
    if (@abs(sum) > temporal_math.max_time_duration) {
        return temporal.throw_temporal(rt, .range_error, "TimeDuration exceeds maxTimeDuration.");
    }
    const result = duration_record.from_internal(.{}, sum, largest) orelse return duration_record.throw_invalid(rt);
    return create(rt, &result, undefined_value);
}

//
// Reads a roundTo or totalOf argument: a string becomes an object with `key` set to it.
//
fn options_or_unit(rt: *Runtime, given: Value, comptime key: []const u8) Value {
    const options = object.create_object(rt, value_module.null_value);
    object.create_data_property_or_throw(rt, options, define.key_of(rt, key), given) catch unreachable;
    return options;
}

//
// Temporal.Duration.prototype.round(roundTo).
//
pub fn round(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".round";
    const record = try this_record(rt, call.this, "round");
    const given = argument(call, 0);
    if (given == undefined_value) return temporal.throw_temporal(rt, .type_error, "Must specify a roundTo parameter.");
    var options = given;
    if (value_module.is_string(given)) {
        options = options_or_unit(rt, given, "smallestUnit");
    } else if (!value_module.is_object(given)) {
        return temporal.throw_temporal(rt, .type_error, "roundTo must be an object.");
    }
    const largest_choice = try temporal.get_unit_option(rt, options, "largestUnit", owner, false);
    _ = try read_relative_to(rt, options, true);
    const increment = try temporal.get_rounding_increment(rt, options);
    const mode = try temporal.get_rounding_mode(rt, options, .half_expand, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    const smallest_given = try temporal.validate_unit(rt, smallest_choice, .datetime, false);

    const smallest = smallest_given orelse Unit.nanosecond;
    const existing_largest = duration_record.default_largest_unit(&record);
    const default_largest = temporal_math.larger(existing_largest, smallest);
    const largest: Unit = if (largest_choice) |choice| switch (choice) {
        .auto => default_largest,
        .unit => |unit| unit,
    } else default_largest;
    if (largest_choice == null and smallest_given == null) {
        return temporal.throw_temporal(rt, .range_error, "smallestUnit and largestUnit cannot both be None.");
    }
    if (temporal_math.larger(largest, smallest) != largest) {
        return temporal.throw_temporal(rt, .range_error, "smallestUnit is larger than largestUnit.");
    }
    if (smallest.maximum_increment()) |maximum| try validate_increment(rt, increment, maximum, false);
    if (increment > 1 and largest != smallest and smallest.is_date()) {
        return temporal.throw_temporal(rt, .range_error, "roundingIncrement > 1 and largest_unit is not smallest_unit and smallest_unit is date");
    }
    if (existing_largest.is_calendar() or largest.is_calendar()) {
        return temporal.throw_temporal(rt, .range_error, "largestUnit when rounding Duration was not the largest provided unit");
    }
    const time = with_24_hour_days(&record);
    const unit_nanoseconds = smallest.nanoseconds().?;
    const rounded = temporal_math.round_to_increment(time, unit_nanoseconds * increment, mode);
    var result: ?Record = null;
    if (smallest == .day) {
        const days = std.math.cast(i64, @divTrunc(rounded, temporal_math.nanoseconds_per_day)) orelse return duration_record.throw_invalid(rt);
        result = duration_record.from_internal(.{ .days = days }, 0, largest);
    } else {
        if (@abs(rounded) > temporal_math.max_time_duration) {
            return temporal.throw_temporal(rt, .range_error, "TimeDuration exceeds maxTimeDuration.");
        }
        result = duration_record.from_internal(.{}, rounded, largest);
    }
    const valid = result orelse return duration_record.throw_invalid(rt);
    return create(rt, &valid, undefined_value);
}

//
// ValidateTemporalRoundingIncrement with temporal_rs's messages.
//
pub fn validate_increment(rt: *Runtime, increment: u32, dividend: u64, inclusive: bool) Thrown!void {
    if (temporal_math.validate_increment(increment, dividend, inclusive)) |problem| switch (problem) {
        .exceeds_maximum => return temporal.throw_temporal(rt, .range_error, "roundingIncrement exceeds maximum"),
        .not_divisor => return temporal.throw_temporal(rt, .range_error, "dividend is not divisible by roundingIncrement"),
    };
}

//
// Temporal.Duration.prototype.total(totalOf).
//
pub fn total(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".total";
    const record = try this_record(rt, call.this, "total");
    const given = argument(call, 0);
    if (given == undefined_value) return temporal.throw_temporal(rt, .type_error, "Must specify a totalOf parameter");
    var options = given;
    if (value_module.is_string(given)) {
        options = options_or_unit(rt, given, "unit");
    } else if (!value_module.is_object(given)) {
        return temporal.throw_temporal(rt, .type_error, "totalOf must be an object.");
    }
    _ = try read_relative_to(rt, options, true);
    const unit_choice = try temporal.get_unit_option(rt, options, "unit", owner, true);
    const unit = (try temporal.validate_unit(rt, unit_choice, .datetime, false)).?;
    if (duration_record.default_largest_unit(&record).is_calendar() or unit.is_calendar()) {
        return temporal.throw_temporal(rt, .range_error, "");
    }
    return value_module.from_number(temporal_math.divide_to_number(with_24_hour_days(&record), unit.nanoseconds().?));
}

//
// Temporal.Duration.prototype.toString(options).
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".toString";
    const record = try this_record(rt, call.this, "toString");
    const options = try temporal.get_options_object(rt, argument(call, 0));
    const digits = try temporal.get_fractional_second_digits(rt, options);
    const mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    const smallest = try temporal.validate_unit(rt, smallest_choice, .time, false);
    if (smallest == .hour or smallest == .minute) {
        return temporal.throw_temporal(rt, .range_error, "string rounding options cannot have hour or minute smallest unit.");
    }
    const precision = temporal.seconds_string_precision(smallest, digits);
    if (precision.unit == .nanosecond and precision.increment == 1) return string_value(rt, &record, precision.digits);
    const largest = duration_record.default_largest_unit(&record);
    const time = duration_record.time_nanoseconds(&record);
    const rounded = temporal_math.round_to_increment(time, precision.unit.nanoseconds().? * precision.increment, mode);
    if (@abs(rounded) > temporal_math.max_time_duration) {
        return temporal.throw_temporal(rt, .range_error, "TimeDuration exceeds maxTimeDuration.");
    }
    const date: Record = .{ .years = record.years, .months = record.months, .weeks = record.weeks, .days = record.days };
    const result = duration_record.from_internal(date, rounded, temporal_math.larger(largest, .second)) orelse return duration_record.throw_invalid(rt);
    return string_value(rt, &result, precision.digits);
}

fn string_value(rt: *Runtime, record: *const Record, digits: ?u4) Value {
    var buffer: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    duration_record.write_string(&writer, record, digits) catch unreachable;
    return string.string_from_latin1(rt, writer.buffered());
}

pub fn to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try this_record(rt, call.this, "toJSON");
    return string_value(rt, &record, null);
}

//
// Temporal.Duration.prototype.toLocaleString(locales, options): formatted by a new
// Intl.DurationFormat.
//
pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try this_record(rt, call.this, "toLocaleString");
    const formatter = try duration_format.create(rt, undefined_value, argument(call, 0), argument(call, 1));
    return duration_format.format_record(rt, formatter, &record);
}

pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "Do not use Temporal.Duration.prototype.valueOf; use Temporal.Duration.prototype.compare for comparison.");
}

test {
    _ = @import("temporal-duration.test.zig");
}
