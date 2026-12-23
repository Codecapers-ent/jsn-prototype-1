//
// Built-in area: Intl.DurationFormat (ECMA-402 13). Writes a duration such as
// { hours: 1, minutes: 30 } the way English does, as node 26 does: "1 hr, 30 min" in the short
// style, "1 hour, 30 minutes" in the long one, "1h 30m" in the narrow one and "1:30:00" in the
// digital one. Each unit can take its own style, and hours, minutes and seconds can be written
// as numbers joined by ":". The steps follow V8's js-duration-format.cc, so they keep its
// readings of the specification, such as a ":" after a unit written with its name when the next
// unit is numeric. Numbers are written by NumberFormat's patterns and the units joined as
// ListFormat's English unit lists join them. jsn has English data only (intl.zig).
//

const std = @import("std");
const array = @import("../array.zig");
const decimal = @import("intl-decimal.zig");
const define = @import("define.zig");
const duration_record = @import("duration-record.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const number_format = @import("intl-number-format.zig");
const object = @import("../object.zig");
const pattern = @import("intl-number-pattern.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Record = duration_record.Record;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const owner = "Intl.DurationFormat";

//
// The fields of a DurationFormat: each unit's style and display follow the first four.
//
pub const field = struct {
    pub const locale = 0;
    pub const numbering_system = 1;
    pub const style = 2;
    // The fractionalDigits option, or -1 when it was not given.
    pub const fractional_digits = 3;
    pub const first_unit_style = 4;
    pub const first_unit_display = 14;
    pub const count = 24;
};

pub const Style = enum(u8) { long, short, narrow, digital };
const style_names = [_][]const u8{ "long", "short", "narrow", "digital" };

//
// A unit's style. "fractional" is a numeric unit below seconds, written as the fraction of the
// unit above it.
//
pub const UnitStyle = enum(u8) { long, short, narrow, numeric, two_digit, fractional };
const unit_style_names = [_][]const u8{ "long", "short", "narrow", "numeric", "2-digit" };

pub const Display = enum(u8) { auto, always };
const display_names = [_][]const u8{ "auto", "always" };

pub const Unit = enum(u8) { years, months, weeks, days, hours, minutes, seconds, milliseconds, microseconds, nanoseconds };
const unit_count = 10;

// The option names, the singular names of formatToParts and NumberFormat's unit names.
const unit_names = duration_record.field_names_in_order;
const display_option_names = [unit_count][]const u8{
    "yearsDisplay",        "monthsDisplay",       "weeksDisplay",        "daysDisplay",        "hoursDisplay",
    "minutesDisplay",      "secondsDisplay",      "millisecondsDisplay", "microsecondsDisplay", "nanosecondsDisplay",
};
const singular_names = [unit_count][]const u8{
    "year", "month", "week", "day", "hour", "minute", "second", "millisecond", "microsecond", "nanosecond",
};

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "DurationFormat", 0, prototype, 0);
    _ = define.define_method(rt, constructor, "supportedLocalesOf", supported_locales_of, 1);
    _ = define.define_method(rt, prototype, "resolvedOptions", resolved_options, 0);
    _ = define.define_method(rt, prototype, "format", format, 1);
    _ = define.define_method(rt, prototype, "formatToParts", format_to_parts, 1);
    define.define_string_tag(rt, prototype, owner);
    define.set_intrinsic(rt, .intl_duration_format_prototype, prototype);
    return constructor;
}

//
// What GetDurationUnitOptions resolves for a unit.
//
const UnitOptions = struct { style: UnitStyle, display: Display };

//
// GetDurationUnitOptions(unit, options, baseStyle, stylesList, digitalBase, prevStyle), as V8
// reads it, with V8's RangeError for a combination the specification forbids.
//
fn get_unit_options(
    rt: *Runtime,
    options: Value,
    comptime unit: Unit,
    base_style: Style,
    previous: ?UnitStyle,
) Thrown!UnitOptions {
    const index = @intFromEnum(unit);
    const allowed: []const []const u8 = switch (unit) {
        .years, .months, .weeks, .days => unit_style_names[0..3],
        .hours, .minutes, .seconds => unit_style_names[0..5],
        .milliseconds, .microseconds, .nanoseconds => unit_style_names[0..4],
    };
    const read = try intl.get_string_option(rt, options, unit_names[index], allowed, owner);
    var style: UnitStyle = if (read) |found| @enumFromInt(found) else .long;
    var display_default: Display = .always;
    const is_clock = unit == .hours or unit == .minutes or unit == .seconds;
    if (read == null) {
        if (base_style == .digital) {
            if (!is_clock) display_default = .auto;
            style = if (index < @intFromEnum(Unit.hours)) .short else .numeric;
        } else if (previous != null and is_numeric(previous.?)) {
            if (unit != .minutes and unit != .seconds) display_default = .auto;
            style = .numeric;
        } else {
            display_default = .auto;
            style = @enumFromInt(@intFromEnum(base_style));
        }
    }
    const sub_second = unit == .milliseconds or unit == .microseconds or unit == .nanoseconds;
    if (style == .numeric and sub_second) {
        style = .fractional;
        display_default = .auto;
    }
    const display_read = try intl.get_string_option(rt, options, display_option_names[index], &display_names, owner);
    const display: Display = if (display_read) |found| @enumFromInt(found) else display_default;
    if (display == .always and style == .fractional) return throw_invalid_options(rt, options);
    if (previous) |previous_style| {
        if (previous_style == .fractional and style != .fractional) return throw_invalid_options(rt, options);
        if (previous_style == .numeric or previous_style == .two_digit) {
            if (!is_numeric(style)) return throw_invalid_options(rt, options);
            if (unit == .minutes or unit == .seconds) style = .two_digit;
        }
    }
    return .{ .style = style, .display = display };
}

fn is_numeric(style: UnitStyle) bool {
    return style == .numeric or style == .two_digit or style == .fractional;
}

fn throw_invalid_options(rt: *Runtime, options: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Invalid object : ");
    errors.append_plain_value(rt, &message, options);
    return errors.throw_built(rt, .range_error, &message);
}

//
// new Intl.DurationFormat(locales, options).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return intl.throw_requires_new(rt, "DurationFormat");
    }
    return create(rt, call.new_target, argument(call, 0), argument(call, 1));
}

//
// A DurationFormat for `locales` and `options`, its prototype from new_target or, when that is
// undefined, Intl.DurationFormat.prototype. Temporal.Duration.prototype.toLocaleString makes one.
//
pub fn create(rt: *Runtime, new_target: Value, locales: Value, options_argument: Value) Thrown!Value {
    const made = try intl.create_service_object(rt, .intl_duration_format, new_target, .intl_duration_format_prototype, field.count);
    const gpa = runtime_state.system_allocator(rt);
    var requested = try intl.canonicalize_locale_list(rt, locales);
    defer requested.deinit(gpa);
    const options = try intl.get_options_object(rt, options_argument);
    try intl.read_locale_matcher(rt, options, owner);
    const numbering_option = try number_format.read_numbering_system(rt, options);
    const resolved = intl.resolve_locale(&requested, &.{.{ .key = "nu", .supported = &intl.supported_numbering_systems, .option = numbering_option }});
    const style: Style = if (try intl.get_string_option(rt, options, "style", &style_names, owner)) |found| @enumFromInt(found) else .short;
    const fields = intl.fields_of(made);
    fields[field.locale] = string.string_from_latin1(rt, resolved.locale());
    fields[field.numbering_system] = string.string_from_latin1(rt, resolved.values[0]);
    fields[field.style] = value_module.from_number(@floatFromInt(@intFromEnum(style)));
    var previous: ?UnitStyle = null;
    inline for (0..unit_count) |index| {
        const resolved_unit = try get_unit_options(rt, options, @enumFromInt(index), style, previous);
        fields[field.first_unit_style + index] = value_module.from_number(@floatFromInt(@intFromEnum(resolved_unit.style)));
        fields[field.first_unit_display + index] = value_module.from_number(@floatFromInt(@intFromEnum(resolved_unit.display)));
        previous = resolved_unit.style;
    }
    const digits_value = try object.get(rt, options, define.key_of(rt, "fractionalDigits"), options);
    const digits = try number_format.default_number_option(rt, digits_value, 0, 9, null, "fractionalDigits");
    fields[field.fractional_digits] = value_module.from_number(if (digits) |count| @floatFromInt(count) else -1);
    return made;
}

//
// Intl.DurationFormat.supportedLocalesOf(locales, options).
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return intl.supported_locales_of(rt, call, owner ++ ".supportedLocalesOf");
}

//
// A DurationFormat's settings, read from its fields.
//
const Settings = struct {
    style: Style,
    styles: [unit_count]UnitStyle,
    displays: [unit_count]Display,
    fractional_digits: ?u8,

    fn of(format_object: Value) Settings {
        const fields = intl.fields_of(format_object);
        var settings: Settings = .{
            .style = @enumFromInt(index_at(fields, field.style)),
            .styles = undefined,
            .displays = undefined,
            .fractional_digits = null,
        };
        for (0..unit_count) |index| {
            settings.styles[index] = @enumFromInt(index_at(fields, field.first_unit_style + index));
            settings.displays[index] = @enumFromInt(index_at(fields, field.first_unit_display + index));
        }
        const digits = value_module.to_number_unchecked(fields[field.fractional_digits]);
        if (digits >= 0) settings.fractional_digits = @intFromFloat(digits);
        return settings;
    }

    fn unit_style(settings: *const Settings, unit: Unit) UnitStyle {
        return settings.styles[@intFromEnum(unit)];
    }

    fn display(settings: *const Settings, unit: Unit) Display {
        return settings.displays[@intFromEnum(unit)];
    }
};

fn index_at(fields: []const Value, index: usize) usize {
    return @intFromFloat(value_module.to_number_unchecked(fields[index]));
}

//
// Intl.DurationFormat.prototype.resolvedOptions().
//
pub fn resolved_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const format_object = try intl.require_service(rt, call.this, .intl_duration_format, owner ++ ".prototype.resolvedOptions");
    const fields = intl.fields_of(format_object);
    const settings = Settings.of(format_object);
    const result = object.create_plain_object(rt);
    try put(rt, result, "locale", fields[field.locale]);
    try put(rt, result, "numberingSystem", fields[field.numbering_system]);
    try put(rt, result, "style", string.string_from_latin1(rt, style_names[@intFromEnum(settings.style)]));
    for (0..unit_count) |index| {
        // A fractional unit reads as numeric.
        const style = @min(@intFromEnum(settings.styles[index]), @intFromEnum(UnitStyle.numeric));
        const shown = if (settings.styles[index] == .two_digit) "2-digit" else unit_style_names[style];
        try put(rt, result, unit_names[index], string.string_from_latin1(rt, shown));
        try put(rt, result, display_option_names[index], string.string_from_latin1(rt, display_names[@intFromEnum(settings.displays[index])]));
    }
    if (settings.fractional_digits) |digits| {
        try put(rt, result, "fractionalDigits", value_module.from_number(@floatFromInt(digits)));
    }
    return result;
}

fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try object.create_data_property_or_throw(rt, target, define.key_of(rt, name), value);
}

//
// A piece of one element of the list: a number with its unit, or the separator between numbers
// joined by ":".
//
const Piece = union(enum) {
    number: struct { unit: Unit, parts: pattern.Parts },
    separator,
};

const Element = std.ArrayList(Piece);

//
// The state of DurationRecordToListOfFormattedNumber: the list's elements, and whether the next
// number written still shows the duration's sign.
//
const Builder = struct {
    arena: Allocator,
    elements: std.ArrayList(Element) = .empty,
    show_sign: bool = true,
    negative: bool,

    //
    // Adds a formatted number as a new element, or after a ":" at the end of the last one.
    //
    fn add(builder: *Builder, unit: Unit, parts: pattern.Parts, add_to_last: bool) Allocator.Error!void {
        if (add_to_last and builder.elements.items.len > 0) {
            const last = &builder.elements.items[builder.elements.items.len - 1];
            try last.append(builder.arena, .separator);
            try last.append(builder.arena, .{ .number = .{ .unit = unit, .parts = parts } });
            return;
        }
        var element: Element = .empty;
        try element.append(builder.arena, .{ .number = .{ .unit = unit, .parts = parts } });
        try builder.elements.append(builder.arena, element);
    }

    //
    // Output: writes a whole value with `settings`. The first number written shows the sign,
    // as -0 for a zero in a negative duration; the others never do.
    //
    fn output(builder: *Builder, unit: Unit, value: f64, base: pattern.Settings, add_to_last: bool) Allocator.Error!void {
        var settings = base;
        var number = value;
        if (builder.show_sign) {
            builder.show_sign = false;
            if (number == 0 and builder.negative) number = -0.0;
        } else {
            settings.sign_display = .never;
        }
        const exact = try decimal.from_number(builder.arena, number);
        const formatted = try pattern.format(builder.arena, &settings, &exact);
        try builder.add(unit, try pattern.parts_of(builder.arena, &formatted), add_to_last);
    }

    fn output_named(builder: *Builder, unit: Unit, value: f64, display: Display, style: UnitStyle, add_to_last: bool) Allocator.Error!void {
        if (value == 0 and display == .auto) return;
        try builder.output(unit, value, unit_settings(unit, style), add_to_last);
    }

    // OutputLongShortNarrowOrNumeric.
    fn output_named_or_numeric(builder: *Builder, unit: Unit, value: f64, display: Display, style: UnitStyle, add_to_last: bool) Allocator.Error!void {
        if (value == 0 and display == .auto) return;
        if (style == .numeric) {
            try builder.output(unit, value, .{ .grouping = .off }, add_to_last);
            return;
        }
        try builder.output_named(unit, value, display, style, add_to_last);
    }

    // OutputLongShortNarrowNumericOr2Digit.
    fn output_clock(builder: *Builder, unit: Unit, value: f64, display: Display, style: UnitStyle, maybe_add_to_last: bool, required: bool) Allocator.Error!void {
        if (value == 0 and display == .auto and !required) return;
        if (style == .two_digit) {
            var settings: pattern.Settings = .{ .grouping = .off };
            settings.digits.minimum_integer = 2;
            try builder.output(unit, value, settings, maybe_add_to_last);
            return;
        }
        try builder.output_named_or_numeric(unit, value, display, style, maybe_add_to_last and style == .numeric);
    }

    //
    // OutputFractional: `integer` units and `fraction` of 10^-power of one, truncated to the
    // fractional digits asked for (nine at most when none were).
    //
    fn output_fractional(builder: *Builder, unit: Unit, integer: i128, power: u5, fraction: i128, display: Display, style: UnitStyle, digits: ?u8) Allocator.Error!void {
        if (integer == 0 and fraction == 0 and display == .auto) return;
        const sign_never = !builder.show_sign;
        builder.show_sign = false;
        var settings: pattern.Settings = .{ .grouping = .off };
        var add_to_last = true;
        switch (style) {
            .two_digit => settings.digits.minimum_integer = 2,
            .numeric => {},
            else => {
                settings = unit_settings(unit, style);
                add_to_last = false;
            },
        }
        if (sign_never) settings.sign_display = .never;
        settings.digits.minimum_fraction = digits orelse 0;
        settings.digits.maximum_fraction = digits orelse 9;
        settings.digits.mode = .trunc;
        const total = integer * std.math.pow(i128, 10, power) + fraction;
        const text = try std.fmt.allocPrint(builder.arena, "{d}", .{@abs(total)});
        const exact = try decimal.from_digits(builder.arena, total < 0, text, @as(i64, @intCast(text.len)) - power);
        const formatted = try pattern.format(builder.arena, &settings, &exact);
        try builder.add(unit, try pattern.parts_of(builder.arena, &formatted), add_to_last);
    }
};

//
// NumberFormat's settings for a unit written with its name in `style`.
//
fn unit_settings(unit: Unit, style: UnitStyle) pattern.Settings {
    return .{
        .style = .unit,
        .unit = pattern.unit_index(singular_names[@intFromEnum(unit)]).?,
        .unit_display = switch (style) {
            .long => .long,
            .narrow => .narrow,
            else => .short,
        },
    };
}

fn as_number(value: anytype) f64 {
    return @floatFromInt(value);
}

//
// DurationRecordToListOfFormattedNumber, as V8 writes it.
//
fn list_of_numbers(builder: *Builder, settings: *const Settings, record: *const Record) Allocator.Error!void {
    try builder.output_named(.years, as_number(record.years), settings.display(.years), settings.unit_style(.years), false);
    try builder.output_named(.months, as_number(record.months), settings.display(.months), settings.unit_style(.months), false);
    try builder.output_named(.weeks, as_number(record.weeks), settings.display(.weeks), settings.unit_style(.weeks), false);
    try builder.output_named(.days, as_number(record.days), settings.display(.days), settings.unit_style(.days), false);
    const hours_style = settings.unit_style(.hours);
    try builder.output_clock(.hours, as_number(record.hours), settings.display(.hours), hours_style, false, false);
    const hours_numeric = hours_style == .numeric or hours_style == .two_digit;
    // A numeric hour keeps the minutes when the seconds or anything smaller are written.
    const required = hours_numeric and (settings.display(.hours) == .always or record.hours != 0) and
        (settings.display(.seconds) == .always or record.seconds != 0 or record.milliseconds != 0 or
            record.microseconds != 0 or record.nanoseconds != 0);
    try builder.output_clock(.minutes, as_number(record.minutes), settings.display(.minutes), settings.unit_style(.minutes), hours_numeric, required);
    const digits = settings.fractional_digits;
    if (settings.unit_style(.milliseconds) == .fractional) {
        const nanoseconds = record.nanoseconds + record.microseconds * 1_000 + @as(i128, record.milliseconds) * 1_000_000;
        const seconds = @as(i128, record.seconds) + @divTrunc(nanoseconds, 1_000_000_000);
        try builder.output_fractional(.seconds, seconds, 9, @rem(nanoseconds, 1_000_000_000), settings.display(.seconds), settings.unit_style(.seconds), digits);
        return;
    }
    try builder.output_clock(.seconds, as_number(record.seconds), settings.display(.seconds), settings.unit_style(.seconds), true, false);
    if (settings.unit_style(.microseconds) == .fractional) {
        const nanoseconds = record.nanoseconds + record.microseconds * 1_000;
        const milliseconds = @as(i128, record.milliseconds) + @divTrunc(nanoseconds, 1_000_000);
        try builder.output_fractional(.milliseconds, milliseconds, 6, @rem(nanoseconds, 1_000_000), settings.display(.milliseconds), settings.unit_style(.milliseconds), digits);
        return;
    }
    try builder.output_named_or_numeric(.milliseconds, as_number(record.milliseconds), settings.display(.milliseconds), settings.unit_style(.milliseconds), false);
    if (settings.unit_style(.nanoseconds) == .fractional) {
        const microseconds = record.microseconds + @divTrunc(record.nanoseconds, 1_000);
        try builder.output_fractional(.microseconds, microseconds, 3, @rem(record.nanoseconds, 1_000), settings.display(.microseconds), settings.unit_style(.microseconds), digits);
        return;
    }
    try builder.output_named_or_numeric(.microseconds, as_number(record.microseconds), settings.display(.microseconds), settings.unit_style(.microseconds), false);
    try builder.output_named_or_numeric(.nanoseconds, as_number(record.nanoseconds), settings.display(.nanoseconds), settings.unit_style(.nanoseconds), false);
}

//
// PartitionDurationFormatPattern: the list's elements, which English's unit lists join with
// ", ", or with a space in the narrow style.
//
const Partitioned = struct { elements: []const Element, separator: []const u8 };

fn partition(rt: *Runtime, arena: Allocator, format_object: Value, duration: Value) Thrown!Partitioned {
    const record = try duration_record.to_duration(rt, duration);
    return partition_record(rt, arena, format_object, &record);
}

fn partition_record(rt: *Runtime, arena: Allocator, format_object: Value, record_pointer: *const Record) Partitioned {
    const record = record_pointer.*;
    const settings = Settings.of(format_object);
    var builder: Builder = .{ .arena = arena, .negative = record.sign() == -1 };
    list_of_numbers(&builder, &settings, &record) catch out_of_memory(rt);
    return .{ .elements = builder.elements.items, .separator = if (settings.style == .narrow) " " else ", " };
}

fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Intl.DurationFormat.prototype.format(duration).
//
pub fn format(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const format_object = try intl.require_service(rt, call.this, .intl_duration_format, owner ++ ".prototype.format");
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const result = try partition(rt, arena, format_object, argument(call, 0));
    return joined(rt, arena, result);
}

//
// The format of a duration record: what format() gives for a Temporal.Duration.
//
pub fn format_record(rt: *Runtime, format_object: Value, record: *const Record) Thrown!Value {
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    return joined(rt, arena, partition_record(rt, arena, format_object, record));
}

fn joined(rt: *Runtime, arena: Allocator, result: Partitioned) Thrown!Value {
    var text: std.ArrayList(u8) = .empty;
    for (result.elements, 0..) |element, index| {
        if (index > 0) text.appendSlice(arena, result.separator) catch out_of_memory(rt);
        for (element.items) |piece| switch (piece) {
            .separator => text.append(arena, ':') catch out_of_memory(rt),
            .number => |number| for (number.parts.items) |part| text.appendSlice(arena, part.text) catch out_of_memory(rt),
        };
    }
    return string.string_from_wtf8(rt, text.items);
}

//
// Intl.DurationFormat.prototype.formatToParts(duration): each number's parts with the singular
// name of the unit it counts, and the literals between them.
//
pub fn format_to_parts(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const format_object = try intl.require_service(rt, call.this, .intl_duration_format, owner ++ ".prototype.formatToParts");
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const result = try partition(rt, arena, format_object, argument(call, 0));
    const parts = array.create_array(rt, 0);
    for (result.elements, 0..) |element, index| {
        if (index > 0) array.append(rt, parts, try literal_part(rt, result.separator));
        for (element.items) |piece| switch (piece) {
            .separator => array.append(rt, parts, try literal_part(rt, ":")),
            .number => |number| {
                const unit_name = string.string_from_latin1(rt, singular_names[@intFromEnum(number.unit)]);
                for (number.parts.items) |part| {
                    const made = try number_format.make_part(rt, part, false);
                    try put(rt, made, "unit", unit_name);
                    array.append(rt, parts, made);
                }
            },
        };
    }
    return parts;
}

fn literal_part(rt: *Runtime, text: []const u8) Thrown!Value {
    const made = object.create_plain_object(rt);
    try put(rt, made, "type", string.string_from_latin1(rt, "literal"));
    try put(rt, made, "value", string.string_from_latin1(rt, text));
    return made;
}

test {
    _ = @import("intl-duration-format.test.zig");
}
