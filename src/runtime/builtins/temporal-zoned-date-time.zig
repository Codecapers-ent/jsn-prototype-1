//
// Built-in area: Temporal.ZonedDateTime (ECMA-262 Temporal, 6). An exact time and the time
// zone that shows it as a wall-clock date and time: epoch nanoseconds in words 0 and 1, the
// zone's kind in word 2 (0 a named zone, 1 an offset) and its table entry or minutes in word 3.
// jsn supports the iso8601 calendar only. The time zone arithmetic is in
// temporal-time-zone.zig; the messages and the order options are read in are node 26's, from
// V8 and temporal_rs. docs/temporal.md describes it.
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
const temporal_instant = @import("temporal-instant.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_math = @import("../temporal-math.zig");
const temporal_parse = @import("../temporal-parse.zig");
const temporal_plain_date = @import("temporal-plain-date.zig");
const temporal_plain_date_time = @import("temporal-plain-date-time.zig");
const temporal_plain_time = @import("temporal-plain-time.zig");
const time_zone = @import("temporal-time-zone.zig");
const value_module = @import("../value.zig");

const Date = temporal_iso.Date;
const DateTime = temporal_iso.DateTime;
const Disambiguation = time_zone.Disambiguation;
const NativeCall = define.NativeCall;
const Overflow = temporal_calendar.Overflow;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Time = temporal_iso.Time;
const TimeZone = time_zone.TimeZone;
const Unit = temporal_math.Unit;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const class_name = "Temporal.ZonedDateTime";
const prototype_name = class_name ++ ".prototype";
const nanoseconds_per_day = temporal_iso.nanoseconds_per_day;

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "ZonedDateTime", 2, prototype, 0);
    _ = define.define_method(rt, constructor, "from", from, 1);
    _ = define.define_method(rt, constructor, "compare", compare, 2);
    define.define_getter(rt, prototype, define.key_of(rt, "timeZoneId"), get_time_zone_id, null);
    inline for (temporal_plain_date.getters, 0..) |entry, index| {
        if (index < 7) __install_date_getter(rt, prototype, entry[0], entry[1]);
    }
    inline for (temporal_plain_time.field_names, 0..) |name, index| {
        define.define_getter(rt, prototype, define.key_of(rt, name), __install_time_getter(name, index), null);
    }
    define.define_getter(rt, prototype, define.key_of(rt, "epochMilliseconds"), get_epoch_milliseconds, null);
    define.define_getter(rt, prototype, define.key_of(rt, "epochNanoseconds"), get_epoch_nanoseconds, null);
    inline for (temporal_plain_date.getters, 0..) |entry, index| {
        if (index >= 7 and index < 11) __install_date_getter(rt, prototype, entry[0], entry[1]);
    }
    define.define_getter(rt, prototype, define.key_of(rt, "hoursInDay"), get_hours_in_day, null);
    inline for (temporal_plain_date.getters, 0..) |entry, index| {
        if (index >= 11) __install_date_getter(rt, prototype, entry[0], entry[1]);
    }
    define.define_getter(rt, prototype, define.key_of(rt, "offsetNanoseconds"), get_offset_nanoseconds, null);
    define.define_getter(rt, prototype, define.key_of(rt, "offset"), get_offset, null);
    _ = define.define_method(rt, prototype, "with", with, 1);
    _ = define.define_method(rt, prototype, "withCalendar", with_calendar, 1);
    _ = define.define_method(rt, prototype, "withPlainTime", with_plain_time, 0);
    _ = define.define_method(rt, prototype, "withTimeZone", with_time_zone, 1);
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
    _ = define.define_method(rt, prototype, "startOfDay", start_of_day, 0);
    _ = define.define_method(rt, prototype, "getTimeZoneTransition", get_time_zone_transition, 1);
    _ = define.define_method(rt, prototype, "toInstant", to_instant, 0);
    _ = define.define_method(rt, prototype, "toPlainDate", to_plain_date, 0);
    _ = define.define_method(rt, prototype, "toPlainTime", to_plain_time, 0);
    _ = define.define_method(rt, prototype, "toPlainDateTime", to_plain_date_time, 0);
    define.define_string_tag(rt, prototype, class_name);
    define.set_intrinsic(rt, .temporal_zoned_date_time_prototype, prototype);
    return constructor;
}

// ==== Storage ====

pub const Zoned = struct {
    epoch: i128,
    zone: TimeZone,
};

pub fn zoned_of(value: Value) Zoned {
    const words = temporal.words_of(value);
    std.debug.assert(words[2] <= 1);
    const zone: TimeZone = if (words[2] == 0)
        .{ .named = @intCast(words[3]) }
    else
        .{ .offset = @bitCast(@as(u32, @truncate(words[3]))) };
    return .{ .epoch = temporal.load_i128(words, 0), .zone = zone };
}

//
// The wall-clock date and time a ZonedDateTime shows.
//
pub fn local_date_time(value: Value) DateTime {
    const zoned = zoned_of(value);
    return time_zone.local_of(zoned.zone, zoned.epoch);
}

//
// CreateTemporalZonedDateTime for epoch nanoseconds already checked to be in range.
//
pub fn create(rt: *Runtime, zoned: Zoned, new_target: Value) Thrown!Value {
    std.debug.assert(temporal_iso.is_valid_epoch_nanoseconds(zoned.epoch));
    const made = try temporal.create_object(rt, .temporal_zoned_date_time, new_target, .temporal_zoned_date_time_prototype);
    const words = temporal.words_of(made);
    temporal.store_i128(words, 0, zoned.epoch);
    switch (zoned.zone) {
        .named => |entry| {
            words[2] = 0;
            words[3] = entry;
        },
        .offset => |minutes| {
            words[2] = 1;
            words[3] = @as(u32, @bitCast(minutes));
        },
    }
    return made;
}

pub fn this_zoned(rt: *Runtime, this: Value, comptime method: []const u8) Thrown!Zoned {
    return zoned_of(try temporal.require(rt, this, .temporal_zoned_date_time, prototype_name ++ "." ++ method));
}

fn throw_zone_error(rt: *Runtime, failure: time_zone.Error) Thrown {
    return time_zone.throw_error(rt, failure);
}

// ==== Options ====

pub const OffsetOption = enum { prefer, use, ignore, reject };

const offset_option_names = [_][]const u8{ "prefer", "use", "ignore", "reject" };

pub const Options = struct {
    disambiguation: Disambiguation = .compatible,
    offset: OffsetOption,
    overflow: Overflow = .constrain,
};

//
// GetTemporalDisambiguationOption, GetTemporalOffsetOption and GetTemporalOverflowOption, in
// that order, with `fallback` the offset option's default.
//
pub fn read_options(rt: *Runtime, options: Value, fallback: OffsetOption, comptime owner: []const u8) Thrown!Options {
    var result = Options{ .offset = fallback };
    if (options == undefined_value) {
        return result;
    }
    if (!value_module.is_object(options)) {
        return temporal.throw_temporal(rt, .type_error, "Option must be object: disambiguation.");
    }
    if (try intl.get_string_option(rt, options, "disambiguation", &time_zone.disambiguation_names, owner)) |index| {
        result.disambiguation = @enumFromInt(index);
    }
    if (try intl.get_string_option(rt, options, "offset", &offset_option_names, owner)) |index| {
        result.offset = @enumFromInt(index);
    }
    if (try intl.get_string_option(rt, options, "overflow", &.{ "constrain", "reject" }, owner)) |index| {
        result.overflow = @enumFromInt(index);
    }
    return result;
}

//
// GetTemporalDisambiguationOption alone, as PlainDateTime's toZonedDateTime reads it.
//
pub fn read_disambiguation(rt: *Runtime, options: Value, comptime owner: []const u8) Thrown!Disambiguation {
    if (options == undefined_value) {
        return .compatible;
    }
    if (!value_module.is_object(options)) {
        return temporal.throw_temporal(rt, .type_error, "Option must be object: disambiguation.");
    }
    const found = try intl.get_string_option(rt, options, "disambiguation", &time_zone.disambiguation_names, owner) orelse return .compatible;
    return @enumFromInt(found);
}

// ==== Interpreting a date-time ====

//
// OffsetMismatch is an offset that no candidate instant has, which `reject` refuses.
//
pub const InterpretError = time_zone.Error || error{OffsetMismatch};

pub fn throw_interpret_error(rt: *Runtime, failure: InterpretError) Thrown {
    return switch (failure) {
        error.OffsetMismatch => temporal.throw_temporal(rt, .range_error, "Offsets could not be determined without disambiguation"),
        error.DayRange, error.EpochRange, error.Ambiguous => |zone_failure| throw_zone_error(rt, zone_failure),
    };
}

//
// What InterpretISODateTimeOffset is given: the wall-clock date and time (no time is the start
// of the day), an offset written with it, whether it was written as Z, and how to match it.
//
pub const Wall = struct {
    date: Date,
    time: ?Time,
    offset: ?i64 = null,
    is_exact: bool = false,
    match_minutes: bool = false,
};

//
// InterpretISODateTimeOffset: the instant a wall-clock time names in a zone. Without an offset
// the zone picks it; `use` trusts the offset; `prefer` and `reject` take the candidate whose
// offset is the one written (to the minute when `match_minutes`), else disambiguate or refuse.
//
pub fn interpret(zone: TimeZone, wall: Wall, disambiguation: Disambiguation, option: OffsetOption) InterpretError!i128 {
    const time = wall.time orelse {
        std.debug.assert(wall.offset == null);
        return time_zone.start_of_day(zone, wall.date);
    };
    const local = temporal_iso.epoch_of_date_time(.{ .date = wall.date, .time = time });
    if ((wall.offset == null and !wall.is_exact) or (wall.offset != null and option == .ignore)) {
        return time_zone.epoch_for(zone, local, disambiguation);
    }
    if (wall.offset == null or option == .use) {
        const epoch = local - (wall.offset orelse 0);
        if (@abs(@divFloor(epoch, nanoseconds_per_day)) > 100_000_000) return error.DayRange;
        if (!temporal_iso.is_valid_epoch_nanoseconds(epoch)) return error.EpochRange;
        return epoch;
    }
    const offset = wall.offset.?;
    if (@abs(temporal_calendar.epoch_days_of(wall.date)) > 100_000_000) return error.DayRange;
    const candidates = try time_zone.possible_epochs(zone, local);
    for (candidates.slice()) |candidate| {
        const candidate_offset = local - candidate;
        if (candidate_offset == offset) return candidate;
        if (wall.match_minutes and temporal_math.round_to_increment(candidate_offset, 60_000_000_000, .half_expand) == offset) {
            return candidate;
        }
    }
    if (option == .reject) return error.OffsetMismatch;
    return time_zone.disambiguate(zone, local, candidates, disambiguation);
}

// ==== Conversions ====

//
// The fields a ZonedDateTime property bag gives: a PlainDateTime's, the offset and the zone.
//
pub const Fields = struct {
    date_time: temporal_plain_date_time.Fields = .{},
    offset: ?i64 = null,
    zone: ?TimeZone = null,
};

//
// The fields in the alphabetical order PrepareCalendarFields reads them; timeZone is read
// only by ToTemporalZonedDateTime.
//
const read_order = [_][]const u8{
    "day",        "hour",   "microsecond", "millisecond", "minute", "month",
    "monthCode",  "nanosecond", "offset",  "second",      "timeZone", "year",
};

pub fn read_fields(rt: *Runtime, item: Value, comptime with_zone: bool) Thrown!Fields {
    std.debug.assert(value_module.is_object(item));
    var fields: Fields = .{};
    inline for (read_order) |name| {
        const skip = comptime !with_zone and std.mem.eql(u8, name, "timeZone");
        if (!skip) {
            const raw = try object.get(rt, item, define.key_of(rt, name), item);
            if (raw != undefined_value) try __read_fields_one(rt, &fields, name, raw);
        }
    }
    return fields;
}

pub fn __read_fields_one(rt: *Runtime, fields: *Fields, comptime name: []const u8, raw: Value) Thrown!void {
    std.debug.assert(raw != undefined_value);
    if (comptime std.mem.eql(u8, name, "offset")) {
        fields.offset = try to_offset(rt, raw);
    } else if (comptime std.mem.eql(u8, name, "timeZone")) {
        fields.zone = try time_zone.to_identifier(rt, raw);
    } else {
        try temporal_plain_date_time.__read_fields_one(rt, &fields.date_time, name, raw);
    }
}

//
// ToOffsetString then ParseDateTimeUTCOffset: a string, after ToPrimitive, that is a UTC
// offset, in nanoseconds.
//
pub fn to_offset(rt: *Runtime, raw: Value) Thrown!i64 {
    const primitive_value = try conversions.to_primitive(rt, raw, .string);
    if (!value_module.is_string(primitive_value)) {
        return temporal.throw_temporal(rt, .type_error, "Offset must be string.");
    }
    var bytes = temporal.utf8_of(rt, primitive_value);
    defer temporal.free_utf8(rt, &bytes);
    const offset = temporal_parse.parse_utc_offset(bytes.items) catch |failure| return temporal.throw_parse_error(rt, failure);
    return offset.nanoseconds();
}

//
// InterpretTemporalDateTimeFields without the date-time limits, which the instant's range
// takes the place of: the required date fields, the time kept in range, then the date.
//
pub fn resolve(rt: *Runtime, fields: temporal_plain_date_time.Fields, overflow: Overflow) Thrown!DateTime {
    if (fields.date.year == null) return temporal.throw_temporal(rt, .type_error, "Required year field is empty.");
    if (fields.date.day == null) return temporal.throw_temporal(rt, .type_error, "Required day field is empty.");
    if (fields.date.month == null and fields.date.month_code == null) {
        return temporal.throw_temporal(rt, .type_error, "Required month/monthCode field is empty.");
    }
    var values: [temporal_plain_time.field_names.len]f64 = undefined;
    for (fields.time, 0..) |field, index| values[index] = field orelse 0;
    const time = temporal_plain_time.regulate_time(values, overflow) orelse return temporal_plain_time.__to_plain_time_invalid(rt);
    const date = try temporal_plain_date.resolve_fields(rt, fields.date, overflow);
    return .{ .date = date, .time = time };
}

//
// ToTemporalZonedDateTime(item, options): a ZonedDateTime's own value, an object's fields with
// its time zone, or a string with a time zone annotation. The options are read after the
// fields and after the string.
//
pub fn to_zoned_date_time(rt: *Runtime, item: Value, options: Value, comptime owner: []const u8) Thrown!Zoned {
    if (value_module.is_object(item)) {
        if (object_layout.is_class(item, .temporal_zoned_date_time)) {
            _ = try read_options(rt, options, .reject, owner);
            return zoned_of(item);
        }
        const calendar = try object.get(rt, item, define.key_of(rt, "calendar"), item);
        if (calendar != undefined_value) try temporal_plain_date.to_calendar_identifier(rt, calendar);
        const fields = try read_fields(rt, item, true);
        const zone = fields.zone orelse return temporal.throw_temporal(rt, .type_error, "Must specify time zone.");
        const chosen = try read_options(rt, options, .reject, owner);
        const date_time = try resolve(rt, fields.date_time, chosen.overflow);
        const wall = Wall{ .date = date_time.date, .time = date_time.time, .offset = fields.offset };
        const epoch = interpret(zone, wall, chosen.disambiguation, chosen.offset) catch |failure| return throw_interpret_error(rt, failure);
        return .{ .epoch = epoch, .zone = zone };
    }
    if (!value_module.is_string(item)) {
        return temporal.throw_temporal(rt, .type_error, "ZonedDateTime argument must be object or string.");
    }
    var bytes = temporal.utf8_of(rt, item);
    defer temporal.free_utf8(rt, &bytes);
    const record = temporal_parse.parse_zoned_date_time(bytes.items) catch |failure| return temporal.throw_parse_error(rt, failure);
    const zone = time_zone.from_parsed(record.zone.?.zone) orelse return temporal.throw_temporal(rt, .range_error, "Unknown time zone identifier");
    if (record.calendar) |calendar| try temporal_plain_date.canonicalize_calendar(rt, calendar);
    const chosen = try read_options(rt, options, .reject, owner);
    const parsed = record.date.?;
    const date = temporal_calendar.date_of_fields(.{ .year = parsed.year, .month = parsed.month, .day = parsed.day }) orelse return temporal_plain_date.throw_outside_limits(rt);
    var wall = Wall{ .date = date, .time = null };
    if (record.time) |found| wall.time = temporal_plain_time.time_of_parsed(found);
    if (record.offset) |written| switch (written) {
        .z => wall.is_exact = true,
        .offset => |offset| {
            if (offset.fraction) |fraction| {
                if (fraction.nanoseconds() == null) return temporal.throw_parse_error(rt, error.FractionalTimeMoreThanNineDigits);
            }
            wall.offset = offset.nanoseconds();
            wall.match_minutes = offset.second == null;
        },
    };
    if (wall.time == null) {
        wall.offset = null;
        wall.is_exact = false;
    }
    const epoch = interpret(zone, wall, chosen.disambiguation, chosen.offset) catch |failure| return throw_interpret_error(rt, failure);
    return .{ .epoch = epoch, .zone = zone };
}

// ==== Constructor and statics ====

//
// new Temporal.ZonedDateTime(epochNanoseconds, timeZone, calendar).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) return temporal.throw_requires_new(rt, "ZonedDateTime");
    const epoch = try temporal_instant.epoch_of_bigint(rt, try temporal_instant.to_bigint(rt, argument(call, 0)));
    const zone = try time_zone.from_identifier(rt, argument(call, 1));
    const calendar = argument(call, 2);
    if (calendar != undefined_value) {
        if (!value_module.is_string(calendar)) return temporal.throw_temporal(rt, .type_error, "Calendar must be string.");
        var bytes = temporal.utf8_of(rt, calendar);
        defer temporal.free_utf8(rt, &bytes);
        try temporal_plain_date.canonicalize_calendar(rt, bytes.items);
    }
    return create(rt, .{ .epoch = epoch, .zone = zone }, call.new_target);
}

pub fn from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try to_zoned_date_time(rt, argument(call, 0), argument(call, 1), class_name ++ ".from");
    return create(rt, zoned, undefined_value);
}

pub fn compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const one = try to_zoned_date_time(rt, argument(call, 0), undefined_value, class_name ++ ".compare");
    const two = try to_zoned_date_time(rt, argument(call, 1), undefined_value, class_name ++ ".compare");
    const order: f64 = switch (std.math.order(one.epoch, two.epoch)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
    return value_module.from_number(order);
}

// ==== Getters ====

pub fn __install_date_getter(rt: *Runtime, prototype: Value, comptime name: []const u8, comptime compute: fn (*Runtime, Date) Value) void {
    const body = struct {
        fn body(inner: *Runtime, call: *const NativeCall) Thrown!Value {
            const zoned = try this_zoned(inner, call.this, name);
            return compute(inner, time_zone.local_of(zoned.zone, zoned.epoch).date);
        }
    }.body;
    define.define_getter(rt, prototype, define.key_of(rt, name), body, null);
}

pub fn __install_time_getter(comptime name: []const u8, comptime index: usize) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const zoned = try this_zoned(rt, call.this, name);
            const time = time_zone.local_of(zoned.zone, zoned.epoch).time;
            const fields = [_]u16{ time.hour, time.minute, time.second, time.millisecond, time.microsecond, time.nanosecond };
            return value_module.from_number(@floatFromInt(fields[index]));
        }
    }.body;
}

pub fn get_time_zone_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return time_zone.id_value(rt, (try this_zoned(rt, call.this, "timeZoneId")).zone);
}

pub fn get_epoch_milliseconds(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "epochMilliseconds");
    return value_module.from_number(@floatFromInt(@divFloor(zoned.epoch, 1_000_000)));
}

pub fn get_epoch_nanoseconds(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return temporal_instant.bigint_of(rt, (try this_zoned(rt, call.this, "epochNanoseconds")).epoch);
}

//
// The day's length in hours: from its start to the next day's start, which a time zone's
// transitions can move.
//
pub fn get_hours_in_day(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "hoursInDay");
    const length = day_length(zoned) catch |failure| return throw_zone_error(rt, failure);
    return value_module.from_number(temporal_math.divide_to_number(length.end - length.start, 3_600_000_000_000));
}

pub const DayBounds = struct { start: i128, end: i128 };

//
// The starts of the day a ZonedDateTime falls on and of the day after.
//
pub fn day_length(zoned: Zoned) time_zone.Error!DayBounds {
    const today = time_zone.local_of(zoned.zone, zoned.epoch).date;
    const tomorrow = temporal_iso.date_of_epoch_days(temporal_calendar.epoch_days_of(today) + 1);
    const start = try time_zone.start_of_day(zoned.zone, today);
    const end = try time_zone.start_of_day(zoned.zone, tomorrow);
    std.debug.assert(end > start);
    return .{ .start = start, .end = end };
}

pub fn get_offset_nanoseconds(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "offsetNanoseconds");
    return value_module.from_number(@floatFromInt(time_zone.offset_nanoseconds(zoned.zone, zoned.epoch)));
}

pub fn get_offset(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "offset");
    var buffer: [32]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    write_exact_offset(&writer, time_zone.offset_nanoseconds(zoned.zone, zoned.epoch)) catch unreachable;
    return temporal.string_of(rt, writer.buffered());
}

//
// FormatUTCOffsetNanoseconds: the offset as ±HH:MM, with its seconds and their fraction when
// it has them.
//
pub fn write_exact_offset(writer: *std.Io.Writer, offset: i128) std.Io.Writer.Error!void {
    const magnitude: u128 = @abs(offset);
    std.debug.assert(magnitude < nanoseconds_per_day);
    const seconds = magnitude / 1_000_000_000;
    const fraction: u32 = @intCast(magnitude % 1_000_000_000);
    try writer.print("{c}{d:0>2}:{d:0>2}", .{ @as(u8, if (offset < 0) '-' else '+'), seconds / 3600, seconds / 60 % 60 });
    if (seconds % 60 != 0 or fraction != 0) {
        try writer.print(":{d:0>2}", .{seconds % 60});
        try temporal_math.write_fraction(writer, fraction, null);
    }
}

// ==== Changing fields ====

fn throw_with_not_partial(rt: *Runtime) Thrown {
    return temporal.throw_temporal(rt, .type_error, "Argument to with() must contain some date/time fields.");
}

//
// Temporal.ZonedDateTime.prototype.with(temporalZonedDateTimeLike, options): the fields given
// over this one's wall-clock fields and offset, the offset preferred when it still fits.
//
pub fn with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".with";
    const zoned = try this_zoned(rt, call.this, "with");
    const item = argument(call, 0);
    if (!value_module.is_object(item) or temporal_plain_time.is_temporal_value(item)) return throw_with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "calendar"), item) != undefined_value) return throw_with_not_partial(rt);
    if (try object.get(rt, item, define.key_of(rt, "timeZone"), item) != undefined_value) return throw_with_not_partial(rt);
    const given = try read_fields(rt, item, false);
    if (given.date_time.is_empty() and given.offset == null) {
        return temporal.throw_temporal(rt, .type_error, "Must specify at least one calendar field.");
    }
    const chosen = try read_options(rt, argument(call, 1), .prefer, owner);
    const local = time_zone.local_of(zoned.zone, zoned.epoch);
    var merged = temporal_plain_date_time.Fields{ .date = temporal_plain_date.merge_fields(local.date, given.date_time.date) };
    const time = local.time;
    const current = [_]u16{ time.hour, time.minute, time.second, time.millisecond, time.microsecond, time.nanosecond };
    for (given.date_time.time, current, 0..) |field, existing, index| merged.time[index] = field orelse @floatFromInt(existing);
    const date_time = try resolve(rt, merged, chosen.overflow);
    const offset: i64 = given.offset orelse @intCast(time_zone.offset_nanoseconds(zoned.zone, zoned.epoch));
    const wall = Wall{ .date = date_time.date, .time = date_time.time, .offset = offset };
    const epoch = interpret(zoned.zone, wall, chosen.disambiguation, chosen.offset) catch |failure| return throw_interpret_error(rt, failure);
    return create(rt, .{ .epoch = epoch, .zone = zoned.zone }, undefined_value);
}

pub fn with_calendar(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "withCalendar");
    try temporal_plain_date.to_calendar_identifier(rt, argument(call, 0));
    return create(rt, zoned, undefined_value);
}

//
// Temporal.ZonedDateTime.prototype.withPlainTime(plainTimeLike): this date at the time given,
// or at the start of the day.
//
pub fn with_plain_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "withPlainTime");
    const given = argument(call, 0);
    const date = time_zone.local_of(zoned.zone, zoned.epoch).date;
    if (given == undefined_value) {
        const start = time_zone.start_of_day(zoned.zone, date) catch |failure| return throw_zone_error(rt, failure);
        return create(rt, .{ .epoch = start, .zone = zoned.zone }, undefined_value);
    }
    const time = try temporal_plain_time.to_plain_time(rt, given, undefined_value, prototype_name ++ ".withPlainTime");
    const local = temporal_iso.epoch_of_date_time(.{ .date = date, .time = time });
    const epoch = time_zone.epoch_for(zoned.zone, local, .compatible) catch |failure| return throw_zone_error(rt, failure);
    return create(rt, .{ .epoch = epoch, .zone = zoned.zone }, undefined_value);
}

pub fn with_time_zone(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "withTimeZone");
    const zone = try time_zone.to_identifier(rt, argument(call, 0));
    return create(rt, .{ .epoch = zoned.epoch, .zone = zone }, undefined_value);
}

// ==== Arithmetic ====

//
// AddZonedDateTime: a duration of time only moves the instant; one with a date part adds it to
// the wall-clock date at the same time of day, then adds the time to the instant that names.
//
pub fn add_duration(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime sign: i64) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, method);
    const given = try duration_record.to_duration(rt, argument(call, 0));
    const overflow = try temporal_plain_date.get_overflow(rt, argument(call, 1), prototype_name ++ "." ++ method);
    const record = temporal_duration.representable(&given);
    const time = sign * duration_record.time_nanoseconds(&record);
    const date_part = temporal_calendar.DateDuration{
        .years = sign * record.years,
        .months = sign * record.months,
        .weeks = sign * record.weeks,
        .days = sign * record.days,
    };
    const epoch = try add_to_zoned(rt, zoned, date_part, time, overflow);
    return create(rt, .{ .epoch = epoch, .zone = zoned.zone }, undefined_value);
}

//
// AddZonedDateTime's arithmetic: the instant `zoned` moved by a date part on its wall clock
// and then by `time` nanoseconds.
//
pub fn add_to_zoned(rt: *Runtime, zoned: Zoned, date_part: temporal_calendar.DateDuration, time: i128, overflow: Overflow) Thrown!i128 {
    std.debug.assert(temporal_iso.is_valid_epoch_nanoseconds(zoned.epoch));
    var start = zoned.epoch;
    if (date_part.sign() != 0) {
        const local = time_zone.local_of(zoned.zone, zoned.epoch);
        const date = temporal_calendar.add(local.date, date_part, overflow) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
        const intermediate = DateTime{ .date = date, .time = local.time };
        if (!temporal_plain_date_time.is_within_limits(intermediate)) {
            return temporal.throw_temporal(rt, .range_error, "Intermediate ISO datetime was not within a valid range.");
        }
        const wall = temporal_iso.epoch_of_date_time(intermediate);
        start = time_zone.epoch_for(zoned.zone, wall, .compatible) catch |failure| return throw_zone_error(rt, failure);
    }
    return temporal_instant.require_valid(rt, start + time);
}

pub fn add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "add", 1);
}

pub fn subtract(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return add_duration(rt, call, "subtract", -1);
}

//
// The calendar's view of a time zone: a wall-clock date and time of day as an instant, which
// the calendar's rounding uses to measure days and months that the zone makes longer or shorter.
//
pub fn __zone_convert(context: *const anyopaque, date: Date, time: i64) temporal_calendar.Error!i128 {
    const zone: *const TimeZone = @ptrCast(@alignCast(context));
    std.debug.assert(time >= 0 and time < nanoseconds_per_day);
    const local = @as(i128, temporal_calendar.epoch_days_of(date)) * nanoseconds_per_day + time;
    return time_zone.epoch_for(zone.*, local, .compatible) catch |failure| switch (failure) {
        error.DayRange => error.DayRange,
        error.EpochRange => error.EpochRange,
        error.Ambiguous => unreachable,
    };
}

//
// DifferenceZonedDateTime: the calendar difference between the two wall-clock dates, with the
// day before the end moved back a day or two until the time left has the difference's sign,
// and that time measured exactly.
//
pub fn difference_zoned(one: Zoned, two: Zoned, largest: Unit) time_zone.Error!temporal_calendar.DateTimeDuration {
    if (one.epoch == two.epoch) {
        return .{};
    }
    const start = time_zone.local_of(one.zone, one.epoch);
    const end = time_zone.local_of(one.zone, two.epoch);
    if (temporal_calendar.compare(start.date, end.date) == 0) {
        return .{ .time = two.epoch - one.epoch };
    }
    const sign: i64 = if (two.epoch > one.epoch) 1 else -1;
    const max_correction: i64 = if (sign == 1) 2 else 1;
    const time_sign = std.math.sign(end.time.nanoseconds() - start.time.nanoseconds());
    var correction: i64 = if (time_sign == -sign) 1 else 0;
    var intermediate = end.date;
    var time: i128 = 0;
    while (correction <= max_correction) : (correction += 1) {
        intermediate = temporal_iso.date_of_epoch_days(temporal_calendar.epoch_days_of(end.date) - correction * sign);
        const wall = temporal_iso.epoch_of_date_time(.{ .date = intermediate, .time = start.time });
        const instant = try time_zone.epoch_for(one.zone, wall, .compatible);
        time = two.epoch - instant;
        if (sign != -std.math.sign(time)) break;
    }
    const date = temporal_calendar.difference(start.date, intermediate, temporal_math.larger(largest, .day));
    return .{ .date = date, .time = time };
}

//
// DifferenceTemporalZonedDateTime: a difference in time units is the instants'; one in date
// units needs the same time zone and is rounded with that zone's days.
//
pub fn difference(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, comptime is_since: bool) Thrown!Value {
    const owner = prototype_name ++ "." ++ method;
    const zoned = try this_zoned(rt, call.this, method);
    const other = try to_zoned_date_time(rt, argument(call, 0), undefined_value, owner);
    const options = try temporal.get_options_object(rt, argument(call, 1));
    const largest_choice = try temporal.get_unit_option(rt, options, "largestUnit", owner, false);
    const increment = try temporal.get_rounding_increment(rt, options);
    const given_mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    const smallest: Unit = if (smallest_choice) |choice| switch (choice) {
        .auto => return temporal.throw_temporal(rt, .range_error, "'auto' units are not allowed during comparison"),
        .unit => |unit| unit,
    } else .nanosecond;
    const default_largest = temporal_math.larger(smallest, .hour);
    const largest: Unit = if (largest_choice) |choice| switch (choice) {
        .auto => default_largest,
        .unit => |unit| unit,
    } else default_largest;
    if (temporal_math.larger(largest, smallest) != largest) {
        return temporal.throw_temporal(rt, .range_error, "smallestUnit was larger than largestunit in DifferenceeSettings");
    }
    if (smallest.maximum_increment()) |maximum| try temporal_duration.validate_increment(rt, increment, maximum, false);
    const mode = if (is_since) temporal_math.negate_mode(given_mode) else given_mode;
    var record: duration_record.Record = .{};
    if (!largest.is_date()) {
        const rounded = temporal_math.round_to_increment(other.epoch - zoned.epoch, smallest.nanoseconds().? * increment, mode);
        if (@abs(rounded) > temporal_math.max_time_duration) {
            return temporal.throw_temporal(rt, .range_error, "TimeDuration exceeds maxTimeDuration.");
        }
        record = duration_record.from_internal(.{}, rounded, largest) orelse return duration_record.throw_invalid(rt);
    } else {
        if (!time_zone.equals(zoned.zone, other.zone)) {
            return temporal.throw_temporal(rt, .range_error, "Timezones must be the same if unit is a day unit.");
        }
        if (zoned.epoch != other.epoch) {
            const result = try round_difference(rt, zoned, other, largest, smallest, increment, mode);
            const date = duration_record.Record{
                .years = result.date.years,
                .months = result.date.months,
                .weeks = result.date.weeks,
                .days = result.date.days,
            };
            record = duration_record.from_internal(date, result.time, .hour) orelse return duration_record.throw_invalid(rt);
        }
    }
    if (is_since) record = duration_record.negated(&record);
    return temporal_duration.create(rt, &record, undefined_value);
}

//
// DifferenceZonedDateTimeWithRounding: the difference, then RoundRelativeDuration with the
// time zone placing the dates it tries.
//
pub fn round_difference(rt: *Runtime, zoned: Zoned, other: Zoned, largest: Unit, smallest: Unit, increment: u32, mode: temporal_math.RoundingMode) Thrown!temporal_calendar.DateTimeDuration {
    const result = difference_zoned(zoned, other, largest) catch |failure| return throw_zone_error(rt, failure);
    if (smallest == .nanosecond and increment == 1) {
        return result;
    }
    const start = time_zone.local_of(zoned.zone, zoned.epoch);
    const end = time_zone.local_of(zoned.zone, other.epoch);
    const ends = temporal_calendar.DateTimeEnds{
        .origin = start.date,
        .origin_time = start.time.nanoseconds(),
        .dest = end.date,
        .dest_time = end.time.nanoseconds(),
        .zone = .{ .context = &zoned.zone, .convert = __zone_convert, .origin_epoch = zoned.epoch, .dest_epoch = other.epoch },
    };
    return temporal_calendar.round_date_time_difference(ends, result, largest, smallest, increment, mode) catch |failure| return temporal_plain_date.throw_calendar_error(rt, failure);
}

pub fn until(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "until", false);
}

pub fn since(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return difference(rt, call, "since", true);
}

//
// Temporal.ZonedDateTime.prototype.round(roundTo): to a time unit on the wall clock, keeping
// the offset when it still fits, or to the nearer start of a day.
//
pub fn round(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".round";
    const zoned = try this_zoned(rt, call.this, "round");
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
    if (smallest == .nanosecond and increment == 1) {
        return create(rt, zoned, undefined_value);
    }
    if (smallest == .day) {
        const bounds = day_length(zoned) catch |failure| return throw_zone_error(rt, failure);
        if (zoned.epoch < bounds.start) {
            return temporal.throw_temporal(rt, .range_error, "ZonedDateTime is outside the expected day bounds");
        }
        const progress = @min(zoned.epoch, bounds.end - 1) - bounds.start;
        const rounded = temporal_math.round_to_increment(progress, bounds.end - bounds.start, mode);
        const epoch = try temporal_instant.require_valid(rt, bounds.start + rounded);
        return create(rt, .{ .epoch = epoch, .zone = zoned.zone }, undefined_value);
    }
    const local = time_zone.local_of(zoned.zone, zoned.epoch);
    const rounded = temporal_plain_time.round_nanoseconds(local.time, smallest, increment, mode);
    const carry: i64 = @intCast(@divFloor(rounded, nanoseconds_per_day));
    const wall = Wall{
        .date = temporal_plain_date_time.add_days(local.date, carry),
        .time = Time.from_nanoseconds(@intCast(@mod(rounded, nanoseconds_per_day))),
        .offset = @intCast(time_zone.offset_nanoseconds(zoned.zone, zoned.epoch)),
    };
    const epoch = interpret(zoned.zone, wall, .compatible, .prefer) catch |failure| return throw_interpret_error(rt, failure);
    return create(rt, .{ .epoch = epoch, .zone = zoned.zone }, undefined_value);
}

pub fn equals(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "equals");
    const other = try to_zoned_date_time(rt, argument(call, 0), undefined_value, prototype_name ++ ".equals");
    return value_module.from_boolean(zoned.epoch == other.epoch and time_zone.equals(zoned.zone, other.zone));
}

// ==== Days and transitions ====

pub fn start_of_day(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "startOfDay");
    const date = time_zone.local_of(zoned.zone, zoned.epoch).date;
    const start = time_zone.start_of_day(zoned.zone, date) catch |failure| return throw_zone_error(rt, failure);
    return create(rt, .{ .epoch = start, .zone = zoned.zone }, undefined_value);
}

//
// Temporal.ZonedDateTime.prototype.getTimeZoneTransition(directionParam): the next or the
// previous instant at which the zone's offset changes, or null.
//
pub fn get_time_zone_transition(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".getTimeZoneTransition";
    const zoned = try this_zoned(rt, call.this, "getTimeZoneTransition");
    const given = argument(call, 0);
    if (given == undefined_value) return temporal.throw_temporal(rt, .type_error, "Must specify a direction parameter.");
    var options = given;
    if (value_module.is_string(given)) {
        options = object.create_object(rt, value_module.null_value);
        try object.create_data_property_or_throw(rt, options, define.key_of(rt, "direction"), given);
    } else if (!value_module.is_object(given)) {
        return temporal.throw_temporal(rt, .type_error, "directionParam must be object or string.");
    }
    const found = try intl.get_string_option(rt, options, "direction", &.{ "next", "previous" }, owner) orelse {
        return errors.throw_range_error(rt, "Value undefined out of range for " ++ owner ++ " options property direction");
    };
    const direction: time_zone.Direction = @enumFromInt(found);
    const epoch = time_zone.transition(zoned.zone, zoned.epoch, direction) orelse return value_module.null_value;
    return create(rt, .{ .epoch = epoch, .zone = zoned.zone }, undefined_value);
}

// ==== Conversions to other types ====

pub fn to_instant(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "toInstant");
    return temporal_instant.create(rt, zoned.epoch, undefined_value);
}

pub fn to_plain_date(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "toPlainDate");
    return temporal_plain_date.create(rt, time_zone.local_of(zoned.zone, zoned.epoch).date, undefined_value);
}

pub fn to_plain_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "toPlainTime");
    return temporal_plain_time.create(rt, time_zone.local_of(zoned.zone, zoned.epoch).time, undefined_value);
}

pub fn to_plain_date_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "toPlainDateTime");
    return temporal_plain_date_time.create(rt, time_zone.local_of(zoned.zone, zoned.epoch), undefined_value);
}

//
// Temporal.PlainDate.prototype.toZonedDateTime(item): the date in a time zone, given as the
// item or as its timeZone property, at the item's plainTime or at the start of the day.
//
pub fn plain_date_to_zoned_date_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const date = try temporal_plain_date.this_date(rt, call.this, "toZonedDateTime");
    const item = argument(call, 0);
    var zone_like = item;
    var time_like = undefined_value;
    if (value_module.is_object(item)) {
        const given = try object.get(rt, item, define.key_of(rt, "timeZone"), item);
        if (given != undefined_value) {
            zone_like = given;
            time_like = try object.get(rt, item, define.key_of(rt, "plainTime"), item);
        }
    }
    const zone = try time_zone.to_identifier(rt, zone_like);
    if (time_like == undefined_value) {
        const start = time_zone.start_of_day(zone, date) catch |failure| return throw_zone_error(rt, failure);
        return create(rt, .{ .epoch = start, .zone = zone }, undefined_value);
    }
    const time = try temporal_plain_time.to_plain_time(rt, time_like, undefined_value, "Temporal.PlainDate.prototype.toZonedDateTime");
    const date_time = try temporal_plain_date_time.check_limits(rt, .{ .date = date, .time = time });
    const epoch = time_zone.epoch_for(zone, temporal_iso.epoch_of_date_time(date_time), .compatible) catch |failure| return throw_zone_error(rt, failure);
    return create(rt, .{ .epoch = epoch, .zone = zone }, undefined_value);
}

//
// Temporal.PlainDateTime.prototype.toZonedDateTime(temporalTimeZoneLike, options).
//
pub fn plain_date_time_to_zoned_date_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = "Temporal.PlainDateTime.prototype.toZonedDateTime";
    const date_time = try temporal_plain_date_time.this_date_time(rt, call.this, "toZonedDateTime");
    const zone = try time_zone.to_identifier(rt, argument(call, 0));
    const disambiguation = try read_disambiguation(rt, argument(call, 1), owner);
    const epoch = time_zone.epoch_for(zone, temporal_iso.epoch_of_date_time(date_time), disambiguation) catch |failure| return throw_zone_error(rt, failure);
    return create(rt, .{ .epoch = epoch, .zone = zone }, undefined_value);
}

pub fn instant_to_zoned_date_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instant = try temporal.require(rt, call.this, .temporal_instant, "Temporal.Instant.prototype.toZonedDateTimeISO");
    const zone = try time_zone.to_identifier(rt, argument(call, 0));
    return create(rt, .{ .epoch = temporal_instant.epoch_of(instant), .zone = zone }, undefined_value);
}

//
// Temporal.Now.zonedDateTimeISO(temporalTimeZoneLike): now, in the zone given or the system's.
//
pub fn now(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const given = argument(call, 0);
    const zone = if (given == undefined_value) time_zone.system(rt) else try time_zone.to_identifier(rt, given);
    const instant = try temporal_instant.now(rt);
    return create(rt, .{ .epoch = temporal_instant.epoch_of(instant), .zone = zone }, undefined_value);
}

// ==== Strings ====

const offset_display_names = [_][]const u8{ "auto", "never" };
const zone_display_names = [_][]const u8{ "auto", "never", "critical" };

//
// Temporal.ZonedDateTime.prototype.toString(options): the instant rounded as the options ask,
// the wall-clock time at the offset it then has, and the offset, zone and calendar asked for.
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const owner = prototype_name ++ ".toString";
    const zoned = try this_zoned(rt, call.this, "toString");
    const options = try temporal.get_options_object(rt, argument(call, 0));
    const show_calendar = try intl.get_string_option(rt, options, "calendarName", &temporal_plain_date.calendar_name_options, owner) orelse 0;
    const digits = try temporal.get_fractional_second_digits(rt, options);
    const show_offset = try intl.get_string_option(rt, options, "offset", &offset_display_names, owner) orelse 0;
    const mode = try temporal.get_rounding_mode(rt, options, .trunc, owner);
    const smallest_choice = try temporal.get_unit_option(rt, options, "smallestUnit", owner, false);
    const show_zone = try intl.get_string_option(rt, options, "timeZoneName", &zone_display_names, owner) orelse 0;
    const smallest = try temporal.validate_unit(rt, smallest_choice, .time, false);
    if (smallest == .hour) return temporal.throw_temporal(rt, .range_error, "smallestUnit cannot be Hour.");
    const precision = temporal.seconds_string_precision(smallest, digits);
    const step = precision.unit.nanoseconds().? * precision.increment;
    const rounded = try temporal_instant.require_valid(rt, temporal_math.round_to_increment_as_if_positive(zoned.epoch, step, mode));
    const display = Display{ .precision = temporal_instant.iso_precision(precision), .offset = show_offset, .zone = show_zone, .calendar = show_calendar };
    return string_value(rt, .{ .epoch = rounded, .zone = zoned.zone }, display);
}

pub const Display = struct {
    precision: temporal_iso.Precision = .auto,
    offset: usize = 0,
    zone: usize = 0,
    calendar: usize = 0,
};

pub fn string_value(rt: *Runtime, zoned: Zoned, display: Display) Value {
    std.debug.assert(display.calendar < temporal_plain_date.calendar_name_options.len);
    var buffer: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const offset = time_zone.offset_nanoseconds(zoned.zone, zoned.epoch);
    const local = temporal_iso.date_time_of_epoch(zoned.epoch + offset);
    temporal_iso.write_date(&writer, local.date) catch unreachable;
    writer.writeByte('T') catch unreachable;
    temporal_iso.write_time(&writer, local.time, display.precision) catch unreachable;
    if (display.offset == 0) temporal_iso.write_offset(&writer, offset) catch unreachable;
    if (display.zone != 1) {
        writer.writeAll(if (display.zone == 2) "[!" else "[") catch unreachable;
        time_zone.write_id(&writer, zoned.zone) catch unreachable;
        writer.writeByte(']') catch unreachable;
    }
    if (display.calendar == 1) writer.writeAll("[u-ca=iso8601]") catch unreachable;
    if (display.calendar == 3) writer.writeAll("[!u-ca=iso8601]") catch unreachable;
    return temporal.string_of(rt, writer.buffered());
}

pub fn to_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return string_value(rt, try this_zoned(rt, call.this, "toJSON"), .{});
}

//
// The time zone of the Intl data that a Temporal time zone names.
//
pub fn intl_zone_of(zone: TimeZone) intl_time_zone.TimeZone {
    return switch (zone) {
        .named => |entry| intl_time_zone.entry_zone(entry),
        .offset => |minutes| .{ .offset = minutes },
    };
}

//
// Temporal.ZonedDateTime.prototype.toLocaleString(locales, options): a new
// Intl.DateTimeFormat in this time zone, which refuses a timeZone option and shows a short
// time zone name with its default date and time.
//
pub fn to_locale_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const zoned = try this_zoned(rt, call.this, "toLocaleString");
    const zoned_format = date_time_format.Zoned{ .zone = intl_zone_of(zoned.zone), .id = time_zone.id_value(rt, zoned.zone) };
    const made = try date_time_format.create_in(rt, undefined_value, argument(call, 0), argument(call, 1), .any, .all, zoned_format);
    const milliseconds: i64 = @intCast(@divFloor(zoned.epoch, 1_000_000));
    var output: date_format.Output = undefined;
    date_time_format.format_time(rt, made, @floatFromInt(milliseconds), &output);
    return string.string_from_wtf8(rt, output.slice());
}

pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "Do not use Temporal.ZonedDateTime.prototype.valueOf; use Temporal.ZonedDateTime.prototype.compare for comparison.");
}

test {
    _ = @import("temporal-zoned-date-time.test.zig");
}
