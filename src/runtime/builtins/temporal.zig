//
// Built-in area: Temporal (ECMA-262 Temporal). The Temporal namespace object, the layout its
// objects share and the option readers its methods share. node 26 runs Temporal in V8 with the
// temporal_rs library, so the messages here are V8's and that library's: temporal_rs's start
// with "Temporal error: ". Each class lives in its own temporal-*.zig file; the arithmetic is in
// ../temporal-math.zig. docs/temporal.md describes them.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const global_object = @import("global-object.zig");
const intl = @import("intl.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const temporal_duration = @import("temporal-duration.zig");
const temporal_math = @import("../temporal-math.zig");
const temporal_parse = @import("../temporal-parse.zig");
const value_module = @import("../value.zig");

const ObjectClass = object_layout.ObjectClass;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Unit = temporal_math.Unit;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// A Temporal object: the object header and twelve 64-bit words, whose meaning each class
// defines. They hold integers only, which the collector scans conservatively.
//
pub const word_count = 12;

pub const TemporalObject = extern struct {
    object: object_layout.Object,
    words: [word_count]u64,
};

pub fn install(rt: *Runtime) void {
    const temporal = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    define_class(rt, temporal, "Now", @import("temporal-now.zig").install(rt), @src());
    define_class(rt, temporal, "Duration", temporal_duration.install(rt), @src());
    define_class(rt, temporal, "Instant", @import("temporal-instant.zig").install(rt), @src());
    define_class(rt, temporal, "PlainDate", @import("temporal-plain-date.zig").install(rt), @src());
    define_class(rt, temporal, "PlainTime", @import("temporal-plain-time.zig").install(rt), @src());
    define_class(rt, temporal, "PlainDateTime", @import("temporal-plain-date-time.zig").install(rt), @src());
    define_class(rt, temporal, "PlainYearMonth", @import("temporal-plain-year-month.zig").install(rt), @src());
    define_class(rt, temporal, "PlainMonthDay", @import("temporal-plain-month-day.zig").install(rt), @src());
    define_class(rt, temporal, "ZonedDateTime", @import("temporal-zoned-date-time.zig").install(rt), @src());
    define.define_string_tag(rt, temporal, "Temporal");
    global_object.define_global(rt, "Temporal", temporal);
}

//
// Defines the class `constructor` on Temporal under `name`, when the executable holds it: only
// when the program or kept runtime code names it (define.member_value). Its install runs either way,
// since other built-ins reach the class through its intrinsics.
//
inline fn define_class(rt: *Runtime, temporal: Value, comptime name: []const u8, constructor: Value, comptime place: std.builtin.SourceLocation) void {
    const attributes = property_table.attribute.writable | property_table.attribute.configurable;
    define.member_value(rt, temporal, name, constructor, attributes, place);
}

//
// Makes a Temporal object of `class` with its words zero, its prototype taken from new.target
// or, when that is undefined, the intrinsic default.
//
pub fn create_object(
    rt: *Runtime,
    class: ObjectClass,
    new_target: Value,
    comptime default_prototype: runtime_state.Intrinsic,
) Thrown!Value {
    var prototype = runtime_state.intrinsic(rt, default_prototype);
    if (new_target != undefined_value) {
        prototype = try @import("../function.zig").prototype_from_constructor(rt, new_target, default_prototype);
    }
    const made = object.allocate_object(rt, TemporalObject, class, prototype);
    made.words = [_]u64{0} ** word_count;
    return object_layout.value_of_object(&made.object);
}

pub fn words_of(value: Value) *[word_count]u64 {
    return &object_layout.layout_of(TemporalObject, value).words;
}

//
// A 128-bit integer kept in two words, low word first.
//
pub fn store_i128(words: *[word_count]u64, index: usize, number: i128) void {
    const bits: u128 = @bitCast(number);
    words[index] = @truncate(bits);
    words[index + 1] = @truncate(bits >> 64);
}

pub fn load_i128(words: *const [word_count]u64, index: usize) i128 {
    const bits = @as(u128, words[index]) | (@as(u128, words[index + 1]) << 64);
    return @bitCast(bits);
}

//
// Returns `value` when it is an object of `class`, else V8's TypeError for a method called on
// another receiver.
//
pub fn require(rt: *Runtime, value: Value, class: ObjectClass, comptime method: []const u8) Thrown!Value {
    return intl.require_service(rt, value, class, method);
}

//
// The TypeError of a Temporal constructor called without new.
//
pub fn throw_requires_new(rt: *Runtime, comptime name: []const u8) Thrown {
    return errors.throw_type_error(rt, "Method invoked on an object that is not Temporal." ++ name ++ ".");
}

//
// A temporal_rs error: its message after "Temporal error: ".
//
pub fn throw_temporal(rt: *Runtime, kind: errors.ErrorKind, comptime message: []const u8) Thrown {
    return errors.throw_error(rt, kind, "Temporal error: " ++ message);
}

//
// The RangeError for a string the ISO grammar rejects.
//
pub fn throw_parse_error(rt: *Runtime, failure: temporal_parse.Error) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Temporal error: ");
    errors.append_text(rt, &message, temporal_parse.message(failure));
    return errors.throw_built(rt, .range_error, &message);
}

//
// A string's contents as UTF-8, which is how V8 hands Temporal strings to temporal_rs. The
// caller frees the list.
//
pub fn utf8_of(rt: *Runtime, text: Value) std.ArrayList(u8) {
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    string.append_utf8(rt, &bytes, gpa, text, true) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    return bytes;
}

pub fn free_utf8(rt: *Runtime, bytes: *std.ArrayList(u8)) void {
    bytes.deinit(runtime_state.system_allocator(rt));
}

//
// ToIntegerIfIntegral(argument) as V8 checks it: a finite integral Number.
//
pub fn to_integer_if_integral(rt: *Runtime, argument: Value) Thrown!f64 {
    const number = try conversions.to_number(rt, argument);
    if (!std.math.isFinite(number) or @trunc(number) != number) {
        return throw_temporal(rt, .range_error, "Expected finite integer.");
    }
    return number;
}

//
// ToIntegerWithTruncation(argument): a finite Number with its fraction dropped.
//
pub fn to_integer_with_truncation(rt: *Runtime, argument: Value) Thrown!f64 {
    const number = try conversions.to_number(rt, argument);
    if (!std.math.isFinite(number)) return throw_temporal(rt, .range_error, "Expected finite integer.");
    return @trunc(number);
}

//
// An integral double as an integer type, or V8's RangeError when it does not fit.
//
pub fn integer_in_range(rt: *Runtime, comptime T: type, number: f64) Thrown!T {
    const signed = @typeInfo(T).int.signedness == .signed;
    const bits: i32 = @bitSizeOf(T) - @as(i32, if (signed) 1 else 0);
    const bound = std.math.ldexp(@as(f64, 1.0), bits);
    const low: f64 = if (signed) -bound else 0;
    if (number >= bound or number < low) return throw_temporal(rt, .range_error, "Integer out of range.");
    return @intFromFloat(number);
}

pub const get_options_object = intl.get_options_object;

//
// A unit option's value: a unit, or "auto".
//
pub const UnitChoice = union(enum) {
    auto,
    unit: Unit,
};

const unit_option_names = [_][]const u8{
    "year",  "month",  "week",   "day",     "hour",    "minute",       "second",       "millisecond", "microsecond", "nanosecond", "auto",
    "years", "months", "weeks",  "days",    "hours",   "minutes",      "seconds",      "milliseconds", "microseconds", "nanoseconds",
};

//
// GetTemporalUnitValuedOption(options, key, default): the unit or auto, or null when unset.
// A required option that is undefined is the same RangeError as a value not in the list.
//
pub fn get_unit_option(
    rt: *Runtime,
    options: Value,
    comptime key: []const u8,
    comptime owner: []const u8,
    required: bool,
) Thrown!?UnitChoice {
    const found = try intl.get_string_option(rt, options, key, &unit_option_names, owner) orelse {
        if (required) return errors.throw_range_error(rt, "Value undefined out of range for " ++ owner ++ " options property " ++ key);
        return null;
    };
    if (found == 10) return .auto;
    const index = if (found > 10) found - 11 else found;
    return .{ .unit = @enumFromInt(index) };
}

pub const UnitGroup = enum { date, time, datetime };

//
// ValidateTemporalUnitValue(value, unitGroup, extraValues) with V8's messages, which name a
// date unit for either kind of mismatch. Returns the unit, or null when unset; auto passes only
// when `allow_auto` is set and then comes back as null too.
//
pub fn validate_unit(rt: *Runtime, choice: ?UnitChoice, group: UnitGroup, allow_auto: bool) Thrown!?Unit {
    const value = choice orelse return null;
    switch (value) {
        .auto => {
            if (allow_auto) return null;
            return throw_temporal(rt, .range_error, "Auto unit not allowed here");
        },
        .unit => |unit| {
            const fits = if (unit.is_date()) group != .time else group != .date;
            if (!fits) return throw_temporal(rt, .range_error, "Found date unit, expect time unit");
            return unit;
        },
    }
}

//
// GetRoundingIncrementOption(options): an integer from 1 to 10^9, 1 when undefined.
//
pub fn get_rounding_increment(rt: *Runtime, options: Value) Thrown!u32 {
    const raw = try object.get(rt, options, define.key_of(rt, "roundingIncrement"), options);
    if (raw == undefined_value) return 1;
    const increment = try to_integer_with_truncation(rt, raw);
    if (increment < 1 or increment > 1e9) return throw_temporal(rt, .range_error, "Integer out of range.");
    return @intFromFloat(increment);
}

//
// GetRoundingModeOption(options, fallback).
//
pub fn get_rounding_mode(
    rt: *Runtime,
    options: Value,
    fallback: temporal_math.RoundingMode,
    comptime owner: []const u8,
) Thrown!temporal_math.RoundingMode {
    const found = try intl.get_string_option(rt, options, "roundingMode", &temporal_math.rounding_mode_names, owner) orelse return fallback;
    return @enumFromInt(found);
}

//
// GetTemporalFractionalSecondDigitsOption(options): a digit count from 0 to 9, or null for
// auto. A Number is floored; anything else must be the string "auto".
//
pub fn get_fractional_second_digits(rt: *Runtime, options: Value) Thrown!?u4 {
    const raw = try object.get(rt, options, define.key_of(rt, "fractionalSecondDigits"), options);
    if (raw == undefined_value) return null;
    if (!value_module.is_number(raw)) {
        const text = try conversions.to_string(rt, raw);
        if (!string.equals_latin1(rt, text, "auto")) return throw_digits_out_of_range(rt);
        return null;
    }
    const number = value_module.to_number_unchecked(raw);
    if (!std.math.isFinite(number)) return throw_digits_out_of_range(rt);
    const digits = @floor(number);
    if (digits < 0 or digits > 9) return throw_digits_out_of_range(rt);
    return @intFromFloat(digits);
}

fn throw_digits_out_of_range(rt: *Runtime) Thrown {
    return errors.throw_range_error(rt, "fractionalSecondDigits value is out of range.");
}

//
// The rounding a toString call asks for: the unit and increment to round to and the digits to
// write (null for auto), as ToSecondsStringPrecisionRecord gives them.
//
pub const Precision = struct {
    unit: Unit,
    increment: u32,
    digits: ?u4,
};

pub fn seconds_string_precision(smallest: ?Unit, digits: ?u4) Precision {
    if (smallest) |unit| return switch (unit) {
        .minute => .{ .unit = .minute, .increment = 1, .digits = null },
        .second => .{ .unit = .second, .increment = 1, .digits = 0 },
        .millisecond => .{ .unit = .millisecond, .increment = 1, .digits = 3 },
        .microsecond => .{ .unit = .microsecond, .increment = 1, .digits = 6 },
        else => .{ .unit = .nanosecond, .increment = 1, .digits = 9 },
    };
    const count = digits orelse return .{ .unit = .nanosecond, .increment = 1, .digits = null };
    if (count == 0) return .{ .unit = .second, .increment = 1, .digits = 0 };
    if (count <= 3) return .{ .unit = .millisecond, .increment = std.math.pow(u32, 10, 3 - @as(u32, count)), .digits = count };
    if (count <= 6) return .{ .unit = .microsecond, .increment = std.math.pow(u32, 10, 6 - @as(u32, count)), .digits = count };
    return .{ .unit = .nanosecond, .increment = std.math.pow(u32, 10, 9 - @as(u32, count)), .digits = count };
}

//
// Writes `text` to a new string value.
//
pub fn string_of(rt: *Runtime, text: []const u8) Value {
    return string.string_from_latin1(rt, text);
}

test {
    _ = @import("temporal.test.zig");
}
