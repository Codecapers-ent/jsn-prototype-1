//
// Built-in area: Temporal.Instant (ECMA-262 Temporal, 8). An exact time: nanoseconds since the
// epoch, at most 10^8 days either way, kept in words 0 and 1 of the Temporal object. The
// messages and the order options are read in are node 26's, from V8 and temporal_rs.
// docs/temporal.md describes the class.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const date_format = @import("intl-date-format.zig");
const date_time_format = @import("intl-date-time-format.zig");
const define = @import("define.zig");
const duration_record = @import("duration-record.zig");
const errors = @import("../errors.zig");
const intl_time_zone = @import("intl-time-zone.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const primitive = @import("primitive.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const temporal = @import("temporal.zig");
const temporal_duration = @import("temporal-duration.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_math = @import("../temporal-math.zig");
const temporal_parse = @import("../temporal-parse.zig");
const time_zone = @import("temporal-time-zone.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Unit = temporal_math.Unit;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const class_name = "Temporal.Instant";
const prototype_name = class_name ++ ".prototype";

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "Instant", 1, prototype, 0);
    _ = define.define_method(rt, constructor, "from", from, 1);
    _ = define.define_method(rt, constructor, "fromEpochMilliseconds", from_epoch_milliseconds, 1);
    _ = define.define_method(rt, constructor, "fromEpochNanoseconds", from_epoch_nanoseconds, 1);
    _ = define.define_method(rt, constructor, "compare", compare, 2);
    define.define_getter(rt, prototype, define.key_of(rt, "epochMilliseconds"), get_epoch_milliseconds, null);
    define.define_getter(rt, prototype, define.key_of(rt, "epochNanoseconds"), get_epoch_nanoseconds, null);
    _ = define.define_method(rt, prototype, "add", add, 1);
    _ = define.define_method(rt, prototype, "subtract", subtract, 1);
    _ = define.define_method(rt, prototype, "until", until, 1);
    _ = define.define_method(rt, prototype, "since", since, 1);
    _ = define.define_method(rt, prototype, "round", round, 1);
    _ = define.define_method(rt, prototype, "equals", equals, 1);
    _ = define.define_method(rt, prototype, "toLocaleString", to_locale_string, 0);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_method(rt, prototype, "toJSON", to_json, 0);
    _ = define.define_method(rt, prototype, "valueOf", value_of, 0);
    _ = define.define_method(rt, prototype, "toZonedDateTimeISO", @import("temporal-zoned-date-time.zig").instant_to_zoned_date_time, 1);
    define.define_string_tag(rt, prototype, class_name);
    define.set_intrinsic(rt, .temporal_instant_prototype, prototype);
    return constructor;
}

//
// The epoch nanoseconds an Instant holds.
//
pub fn epoch_of(value: Value) i128 {
    return temporal.load_i128(temporal.words_of(value), 0);
}

//
// CreateTemporalInstant for epoch nanoseconds already checked to be in range.
//
pub fn create(rt: *Runtime, nanoseconds: i128, new_target: Value) Thrown!Value {
    std.debug.assert(temporal_iso.is_valid_epoch_nanoseconds(nanoseconds));
    const made = try temporal.create_object(rt, .temporal_instant, new_target, .temporal_instant_prototype);
    temporal.store_i128(temporal.words_of(made), 0, nanoseconds);
    return made;
}

//
// Epoch nanoseconds that must be in range, with temporal_rs's message when they are not.
//
pub fn require_valid(rt: *Runtime, nanoseconds: i128) Thrown!i128 {
    if (!temporal_iso.is_valid_epoch_nanoseconds(nanoseconds)) {
        return temporal.throw_temporal(rt, .range_error, "Instant nanoseconds are not within a valid epoch range.");
    }
    return nanoseconds;
}

fn this_epoch(rt: *Runtime, this: Value, comptime method: []const u8) Thrown!i128 {
    return epoch_of(try temporal.require(rt, this, .temporal_instant, prototype_name ++ "." ++ method));
}

//
// A BigInt's value as epoch nanoseconds. V8 passes temporal_rs a 128-bit sign and magnitude,
// so a magnitude of 2^127 or more is refused before the range check; both say the same thing.
//
pub fn epoch_of_bigint(rt: *Runtime, value: Value) Thrown!i128 {
    const number = bigint.const_of(value);
    const nanoseconds = number.toInt(i128) catch null;
    if (nanoseconds == null or nanoseconds.? == std.math.minInt(i128) or !temporal_iso.is_valid_epoch_nanoseconds(nanoseconds.?)) {
        return temporal.throw_temporal(rt, .range_error, "Nanoseconds out of range.");
    }
    return nanoseconds.?;
}

pub fn bigint_of(rt: *Runtime, nanoseconds: i128) Value {
    var limbs: [2]std.math.big.Limb = undefined;
    const number = std.math.big.int.Mutable.init(&limbs, nanoseconds);
    return bigint.create_from_const(rt, number.toConst());
}

//
// ToBigInt(argument), as BigInt::FromObject does it: an object becomes a primitive first.
//
pub fn to_bigint(rt: *Runtime, argument_value: Value) Thrown!Value {
    const primitive_value = try conversions.to_primitive(rt, argument_value, .number);
    return primitive.to_bigint(rt, primitive_value);
}

//
// new Temporal.Instant(epochNanoseconds).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) return temporal.throw_requires_new(rt, "Instant");
    const nanoseconds = try epoch_of_bigint(rt, try to_bigint(rt, argument(call, 0)));
    return create(rt, nanoseconds, call.new_target);
}

//
// ToTemporalInstant(item): an Instant's own nanoseconds, or a string, perhaps from an object
// made primitive, parsed as an instant.
//
pub fn to_instant(rt: *Runtime, item: Value) Thrown!i128 {
    if (object_layout.is_class(item, .temporal_instant)) return epoch_of(item);
    if (object_layout.is_class(item, .temporal_zoned_date_time)) return @import("temporal-zoned-date-time.zig").zoned_of(item).epoch;
    const primitive_value = try conversions.to_primitive(rt, item, .string);
    if (!value_module.is_string(primitive_value)) {
        return temporal.throw_temporal(rt, .type_error, "Instant argument must be Instant or string.");
    }
    var bytes = temporal.utf8_of(rt, primitive_value);
    defer temporal.free_utf8(rt, &bytes);
    return parse_instant(rt, bytes.items);
}

//
// The epoch nanoseconds an instant string names: its wall-clock fields, with a leap second
// read as 59, less its offset.
//
fn parse_instant(rt: *Runtime, text: []const u8) Thrown!i128 {
    const record = temporal_parse.parse_instant(text) catch |failure| return temporal.throw_parse_error(rt, failure);
    const offset: i128 = switch (record.offset) {
        .z => 0,
        .offset => |found| blk: {
            const fraction: i128 = if (found.fraction) |part| part.nanoseconds() orelse return temporal.throw_parse_error(rt, error.FractionalTimeMoreThanNineDigits) else 0;
            const seconds = (@as(i128, found.minute.hour) * 60 + found.minute.minute) * 60 + (found.second orelse 0);
            const magnitude = seconds * 1_000_000_000 + fraction;
            break :blk if (found.minute.negative) -magnitude else magnitude;
        },
    };
    const fraction: u32 = if (record.time.fraction) |part|
        part.nanoseconds() orelse return temporal.throw_parse_error(rt, error.FractionalTimeMoreThanNineDigits)
    else
        0;
    const date_time = temporal_iso.DateTime{
        .date = .{ .year = record.date.year, .month = record.date.month, .day = record.date.day },
        .time = .{
            .hour = record.time.hour,
            .minute = record.time.minute,
            .second = @min(record.time.second, 59),
            .millisecond = @intCast(fraction / 1_000_000),
            .microsecond = @intCast(fraction / 1000 % 1000),
            .nanosecond = @intCast(fraction % 1000),
        },
    };
    return require_valid(rt, temporal_iso.epoch_of_date_time(date_time) - offset);
}

pub fn from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create(rt, try to_instant(rt, argument(call, 0)), undefined_value);
}

//
// Temporal.Instant.fromEpochMilliseconds(epochMilliseconds): an integral Number that fits in
// 64 bits, then the range check.
//
pub fn from_epoch_milliseconds(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number = try conversions.to_number(rt, argument(call, 0));
    const bound = std.math.ldexp(@as(f64, 1.0), 63);
    if (!std.math.isFinite(number) or @trunc(number) != number or number >= bound or number < -bound) {
        return temporal.throw_temporal(rt, .range_error, "Expected finite integer.");
    }
    const milliseconds: i64 = @intFromFloat(number);
    return create(rt, try require_valid(rt, @as(i128, milliseconds) * 1_000_000), undefined_value);
}

pub fn from_epoch_nanoseconds(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const nanoseconds = try epoch_of_bigint(rt, try to_bigint(rt, argument(call, 0)));
    return create(rt, nanoseconds, undefined_value);
}

pub fn compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const one = try to_instant(rt, argument(call, 0));
    const two = try to_instant(rt, argument(call, 1));
    const order: f64 = switch (std.math.order(one, two)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
    return value_module.from_number(order);
}

fn get_epoch_milliseconds(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const nanoseconds = try this_epoch(rt, call.this, "epochMilliseconds");
    return value_module.from_number(@floatFromInt(@divFloor(nanoseconds, 1_000_000)));
}

fn get_epoch_nanoseconds(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const nanoseconds = try this_epoch(rt, call.this, "epochNanoseconds");
    return bigint_of(rt, nanoseconds);
}

//
// AddDurationToInstant: only a duration of hours and smaller units can move an exact time.
//
fn add_duration(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime sign: i128) Thrown!Value {
    const nanoseconds = try this_epoch(rt, call.this, method);
    const given = try duration_record.to_duration(rt, argument(call, 0));
    const record = temporal_duration.representable(&given);
    if (duration_record.default_largest_unit(&record).is_date()) {
        return temporal.throw_temporal(rt, .range_error, "Largest unit cannot be a date unit");
    }
    const moved = nanoseconds + sign * duration_record.time_nanoseconds(&record);
    return create(rt, try require_valid(rt, moved), undefined_value);
}

pub fn add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "add", 1);
}

pub fn subtract(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "subtract", -1);
}

//
// DifferenceTemporalInstant: V8 reads the options, then temporal_rs checks them as
// GetDifferenceSettings does with the time units only.
//
fn difference(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime is_since: bool) Thrown!Value {
    const owner = prototype_name ++ "." ++ method;
    const nanoseconds = try this_epoch(rt, call.this, method);
    const other = try to_instant(rt, argument(call, 0));
    const options = try temporal.get_options_object(rt, argument(call, 1));
    const largest_choice = try temporal.get_unit_option(rt, options, "largestUnit", owner, false);
    const increment = try temporal.get_rounding_increment(rt, options);
    const given_mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);

    if (largest_choice) |choice| switch (choice) {
        .auto => {},
        .unit => |unit| if (unit.is_date()) return throw_not_time_unit(rt),
    };
    const mode = if (is_since) temporal_math.negate_mode(given_mode) else given_mode;
    const smallest: Unit = if (smallest_choice) |choice| switch (choice) {
        .auto => return throw_not_time_unit(rt),
        .unit => |unit| if (unit.is_date()) return throw_not_time_unit(rt) else unit,
    } else .nanosecond;
    const default_largest = temporal_math.larger(smallest, .second);
    const largest: Unit = if (largest_choice) |choice| switch (choice) {
        .auto => default_largest,
        .unit => |unit| unit,
    } else default_largest;
    if (temporal_math.larger(largest, smallest) != largest) {
        return temporal.throw_temporal(rt, .range_error, "smallestUnit was larger than largestunit in DifferenceeSettings");
    }
    try temporal_duration.validate_increment(rt, increment, smallest.maximum_increment().?, false);

    const rounded = temporal_math.round_to_increment(other - nanoseconds, smallest.nanoseconds().? * increment, mode);
    if (@abs(rounded) > temporal_math.max_time_duration) {
        return temporal.throw_temporal(rt, .range_error, "TimeDuration exceeds maxTimeDuration.");
    }
    var result = duration_record.from_internal(.{}, rounded, largest) orelse return duration_record.throw_invalid(rt);
    if (is_since) result = duration_record.negated(&result);
    return temporal_duration.create(rt, &result, undefined_value);
}

fn throw_not_time_unit(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .range_error, "Unit was not part of the time unit group.");
}

pub fn until(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "until", false);
}

pub fn since(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "since", true);
}

//
// Temporal.Instant.prototype.round(roundTo): the increment must divide a day.
//
pub fn round(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".round";
    const nanoseconds = try this_epoch(rt, call.this, "round");
    const given = argument(call, 0);
    if (given == undefined_value) return temporal.throw_temporal(rt, .type_error, "Must specify a roundTo parameter.");
    var options = given;
    if (value_module.is_string(given)) {
        options = object.create_object(rt, value_module.null_value);
        try object.create_data_property_or_throw(rt, options, define.key_of(rt, "smallestUnit"), given);
    } else {
        options = try temporal.get_options_object(rt, given);
    }
    const increment = try temporal.get_rounding_increment(rt, options);
    const mode = try temporal.get_rounding_mode(rt, options, .half_expand, owner);
    const choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, true);
    const smallest = (try temporal.validate_unit(rt, choice, .time, false)).?;
    const unit_nanoseconds = smallest.nanoseconds().?;
    const per_day: u64 = @intCast(@divExact(temporal_math.nanoseconds_per_day, unit_nanoseconds));
    try temporal_duration.validate_increment(rt, increment, per_day, true);
    const rounded = temporal_math.round_to_increment_as_if_positive(nanoseconds, unit_nanoseconds * increment, mode);
    return create(rt, try require_valid(rt, rounded), undefined_value);
}

pub fn equals(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const nanoseconds = try this_epoch(rt, call.this, "equals");
    const other = try to_instant(rt, argument(call, 0));
    return value_module.from_boolean(nanoseconds == other);
}

//
// Temporal.Instant.prototype.toString(options): rounded as the options ask, then written in
// UTC with a Z or, given a time zone, as that zone's wall-clock time with its offset.
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".toString";
    const nanoseconds = try this_epoch(rt, call.this, "toString");
    const options = try temporal.get_options_object(rt, argument(call, 0));
    const digits = try temporal.get_fractional_second_digits(rt, options);
    const mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    const zone_value = try object.get(rt, options, define.key_of(rt, "timeZone"), options);
    const smallest = try temporal.validate_unit(rt, smallest_choice, .time, false);
    if (smallest == .hour) return errors.throw_range_error(rt, "smallestUnit value is out of range.");
    const zone: ?time_zone.TimeZone = if (zone_value == undefined_value) null else try time_zone.to_identifier(rt, zone_value);

    const precision = temporal.seconds_string_precision(smallest, digits);
    const step = precision.unit.nanoseconds().? * precision.increment;
    const rounded = try require_valid(rt, temporal_math.round_to_increment_as_if_positive(nanoseconds, step, mode));
    return string_value(rt, rounded, zone, iso_precision(precision));
}

pub fn iso_precision(precision: temporal.Precision) temporal_iso.Precision {
    if (precision.unit == .minute) return .minute;
    const digits = precision.digits orelse return .auto;
    return .{ .digits = digits };
}

fn string_value(rt: *Runtime, nanoseconds: i128, zone: ?time_zone.TimeZone, precision: temporal_iso.Precision) Value {
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const offset: i128 = if (zone) |found| time_zone.offset_nanoseconds(found, nanoseconds) else 0;
    const local = temporal_iso.date_time_of_epoch(nanoseconds + offset);
    temporal_iso.write_date(&writer, local.date) catch unreachable;
    writer.writeByte('T') catch unreachable;
    temporal_iso.write_time(&writer, local.time, precision) catch unreachable;
    if (zone == null) {
        writer.writeByte('Z') catch unreachable;
    } else {
        temporal_iso.write_offset(&writer, offset) catch unreachable;
    }
    return string.string_from_latin1(rt, writer.buffered());
}

pub fn to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const nanoseconds = try this_epoch(rt, call.this, "toJSON");
    return string_value(rt, nanoseconds, null, .auto);
}

//
// Temporal.Instant.prototype.toLocaleString(locales, options): formatted by a new
// Intl.DateTimeFormat with a date and a time by default. Without a timeZone option the time
// shows in local time, as Date's toLocaleString shows it.
//
pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const nanoseconds = try this_epoch(rt, call.this, "toLocaleString");
    const made = try date_time_format.create(rt, undefined_value, argument(call, 0), argument(call, 1), .any, .all);
    const milliseconds: i64 = @intCast(@divFloor(nanoseconds, 1_000_000));
    const minutes = platform_module.local_offset_minutes(&rt.platform, milliseconds);
    const local: intl_time_zone.TimeZone = if (minutes == 0) intl_time_zone.utc() else .{ .offset = minutes };
    var output: date_format.Output = undefined;
    date_time_format.format_time_or_in(rt, made, @floatFromInt(milliseconds), local, &output);
    return string.string_from_wtf8(rt, output.slice());
}

pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "Do not use Temporal.Instant.prototype.valueOf; use Temporal.Instant.prototype.compare for comparison.");
}

//
// The Instant for the current time.
//
pub fn now(rt: *Runtime) Thrown!Value {
    const nanoseconds = platform_module.wall_clock_nanoseconds(&rt.platform);
    return create(rt, @intCast(nanoseconds), undefined_value);
}

test {
    _ = @import("temporal-instant.test.zig");
}
