//
// Built-in area: Intl.DateTimeFormat (ECMA-402 11), as node 26 has it through V8 and ICU. The
// constructor reads its options in V8's order and turns them into an ICU pattern: a skeleton of
// the components asked for, matched by the pattern generator (intl-date-pattern.zig), or the
// locale's pattern for a dateStyle and timeStyle. format and formatToParts write a date with the
// pattern in the format's time zone (intl-date-format.zig, intl-time-zone.zig), and formatRange
// and formatRangeToParts write two with ICU's interval patterns (intl-date-interval.zig). jsn has
// English data only (intl.zig), so every locale gets English's patterns and names. See
// docs/intl.md.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const date = @import("date.zig");
const date_format = @import("intl-date-format.zig");
const date_interval = @import("intl-date-interval.zig");
const date_pattern = @import("intl-date-pattern.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const host_time_zone = @import("host-time-zone.zig");
const intl = @import("intl.zig");
const locale_tag = @import("intl-locale-tag.zig");
const number_format = @import("intl-number-format.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const time_zone = @import("intl-time-zone.zig");
const value_module = @import("../value.zig");
const collator = @import("intl-collator.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const Text = date_pattern.Text;
const HourCycle = date_pattern.HourCycle;
const CalendarSystem = date_pattern.CalendarSystem;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const owner = "Intl.DateTimeFormat";

//
// The fields of a DateTimeFormat.
//
pub const field = struct {
    pub const locale = 0;
    pub const calendar = 1;
    pub const numbering_system = 2;
    pub const time_zone = 3;
    pub const pattern = 4;
    pub const date_style = 5;
    pub const time_style = 6;
    // The hour letter the format's ranges use: from its hour cycle, else the locale's.
    pub const interval_hour = 7;
    pub const bound_format = 8;
    // When the options gave no timeZone and the machine's own zone is a fixed offset ICU has no
    // zone for, that offset in seconds east of UTC, and the table's zone that names it or null.
    pub const fixed_offset = 9;
    pub const fixed_name = 10;
    // The pattern letters of the components the options named, and the hour letter of the locale,
    // for the patterns Temporal's types are written with.
    pub const named_fields = 11;
    pub const generator_hour = 12;
    pub const count = 13;
};

const style_names = [_][]const u8{ "full", "long", "medium", "short" };
const hour_cycle_names = [_][]const u8{ "h11", "h12", "h23", "h24" };

//
// The component options, in the order the constructor reads them, with their values and the
// skeleton letters each value asks for.
//
const Kind = enum { date, time, other };

const Component = struct {
    name: []const u8,
    kind: Kind,
    values: []const []const u8,
    skeletons: []const []const u8,
    // Every letter that writes the component in a pattern.
    letters: []const u8,
};

const components = [_]Component{
    .{ .name = "weekday", .kind = .date, .values = &.{ "narrow", "short", "long" }, .skeletons = &.{ "EEEEE", "EEE", "EEEE" }, .letters = "Ec" },
    .{ .name = "era", .kind = .other, .values = &.{ "narrow", "short", "long" }, .skeletons = &.{ "GGGGG", "GGG", "GGGG" }, .letters = "G" },
    .{ .name = "year", .kind = .date, .values = &.{ "2-digit", "numeric" }, .skeletons = &.{ "yy", "y" }, .letters = "y" },
    .{ .name = "month", .kind = .date, .values = &.{ "2-digit", "numeric", "narrow", "short", "long" }, .skeletons = &.{ "MM", "M", "MMMMM", "MMM", "MMMM" }, .letters = "ML" },
    .{ .name = "day", .kind = .date, .values = &.{ "2-digit", "numeric" }, .skeletons = &.{ "dd", "d" }, .letters = "d" },
    .{ .name = "dayPeriod", .kind = .time, .values = &.{ "narrow", "short", "long" }, .skeletons = &.{ "BBBBB", "B", "BBBB" }, .letters = "Bb" },
    // The hour's letter comes from the hour cycle.
    .{ .name = "hour", .kind = .time, .values = &.{ "2-digit", "numeric" }, .skeletons = &.{ "hh", "h" }, .letters = "HhKk" },
    .{ .name = "minute", .kind = .time, .values = &.{ "2-digit", "numeric" }, .skeletons = &.{ "mm", "m" }, .letters = "m" },
    .{ .name = "second", .kind = .time, .values = &.{ "2-digit", "numeric" }, .skeletons = &.{ "ss", "s" }, .letters = "s" },
};

const time_zone_names = [_][]const u8{ "short", "long", "shortOffset", "longOffset", "shortGeneric", "longGeneric" };
const time_zone_skeletons = [_][]const u8{ "z", "zzzz", "O", "OOOO", "v", "vvvv" };

//
// What resolvedOptions reads back from a pattern for each component, as V8 does: the first
// pattern text it finds, in this order, gives the value.
//
const PatternItem = struct { name: []const u8, pairs: []const [2][]const u8 };

const pattern_items = [_]PatternItem{
    .{ .name = "weekday", .pairs = &.{ .{ "EEEEE", "narrow" }, .{ "EEEE", "long" }, .{ "EEE", "short" }, .{ "ccccc", "narrow" }, .{ "cccc", "long" }, .{ "ccc", "short" } } },
    .{ .name = "era", .pairs = &.{ .{ "GGGGG", "narrow" }, .{ "GGGG", "long" }, .{ "GGG", "short" } } },
    .{ .name = "year", .pairs = &.{ .{ "yy", "2-digit" }, .{ "y", "numeric" } } },
    .{ .name = "month", .pairs = &.{ .{ "MMMMM", "narrow" }, .{ "MMMM", "long" }, .{ "MMM", "short" }, .{ "MM", "2-digit" }, .{ "M", "numeric" }, .{ "LLLLL", "narrow" }, .{ "LLLL", "long" }, .{ "LLL", "short" }, .{ "LL", "2-digit" }, .{ "L", "numeric" } } },
    .{ .name = "day", .pairs = &.{ .{ "dd", "2-digit" }, .{ "d", "numeric" } } },
    .{ .name = "dayPeriod", .pairs = &.{ .{ "BBBBB", "narrow" }, .{ "bbbbb", "narrow" }, .{ "BBBB", "long" }, .{ "bbbb", "long" }, .{ "B", "short" }, .{ "b", "short" } } },
    .{ .name = "hour", .pairs = &.{ .{ "HH", "2-digit" }, .{ "H", "numeric" }, .{ "hh", "2-digit" }, .{ "h", "numeric" }, .{ "kk", "2-digit" }, .{ "k", "numeric" }, .{ "KK", "2-digit" }, .{ "K", "numeric" } } },
    .{ .name = "minute", .pairs = &.{ .{ "mm", "2-digit" }, .{ "m", "numeric" } } },
    .{ .name = "second", .pairs = &.{ .{ "ss", "2-digit" }, .{ "s", "numeric" } } },
};

const time_zone_items = [_][2][]const u8{ .{ "zzzz", "long" }, .{ "z", "short" }, .{ "OOOO", "longOffset" }, .{ "O", "shortOffset" }, .{ "vvvv", "longGeneric" }, .{ "v", "shortGeneric" } };

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "DateTimeFormat", 0, prototype, 0);
    define.method(rt, constructor, "supportedLocalesOf", supported_locales_of, 1, @src());
    define.method(rt, prototype, "resolvedOptions", resolved_options, 0, @src());
    define.method(rt, prototype, "formatToParts", format_to_parts, 1, @src());
    define.accessor(rt, prototype, "format", format_getter, null, @src());
    define.method(rt, prototype, "formatRange", format_range, 2, @src());
    define.method(rt, prototype, "formatRangeToParts", format_range_to_parts, 2, @src());
    define.define_string_tag(rt, prototype, owner);
    define.set_intrinsic(rt, .intl_date_time_format_prototype, prototype);
    define.set_intrinsic(rt, .intl_date_time_format_constructor, constructor);
    return constructor;
}

fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Intl.DateTimeFormat(locales, options), with or without new.
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try create(rt, call.new_target, argument(call, 0), argument(call, 1), .any, .date);
    if (call.new_target == undefined_value and value_module.is_object(call.this)) {
        // ChainDateTimeFormat: an old-style call on an object made from the prototype keeps the
        // DateTimeFormat under the fallback symbol, where UnwrapDateTimeFormat finds it.
        const constructor = runtime_state.intrinsic(rt, .intl_date_time_format_constructor);
        if (try operators.ordinary_has_instance(rt, constructor, call.this)) {
            const descriptor = object.data_descriptor(made, 0);
            try object.define_property_or_throw(rt, call.this, number_format.fallback_symbol(rt), &descriptor);
            return call.this;
        }
    }
    return made;
}

//
// UnwrapDateTimeFormat(dtf), which resolvedOptions and the format getter use.
//
fn unwrap(rt: *Runtime, receiver: Value) Thrown!Value {
    if (object_layout.is_class(receiver, .intl_date_time_format)) return receiver;
    var fallback = receiver;
    if (value_module.is_object(receiver)) {
        const constructor = runtime_state.intrinsic(rt, .intl_date_time_format_constructor);
        if (try operators.ordinary_has_instance(rt, constructor, receiver)) {
            fallback = try object.get(rt, receiver, number_format.fallback_symbol(rt), receiver);
        }
    }
    return intl.require_service(rt, fallback, .intl_date_time_format, "UnwrapDateTimeFormat");
}

//
// Which components ToDateTimeOptions requires and fills in: toLocaleDateString wants a date,
// toLocaleTimeString a time, and the constructor and toLocaleString either.
//
pub const Required = enum { date, time, any };
pub const Defaults = enum { date, time, all };

fn index_of(text: []const u8, names: []const []const u8) ?usize {
    for (names, 0..) |name, index| {
        if (std.mem.eql(u8, name, text)) return index;
    }
    return null;
}

//
// The time zone an ID names: an offset such as "+05:30", or a zone of the table, any case.
//
fn zone_named(id: []const u8) ?time_zone.TimeZone {
    if (time_zone.parse_offset(id)) |minutes| return .{ .offset = minutes };
    if (time_zone.find(id)) |index| return .{ .zone = index };
    return null;
}

fn zone_of(rt: *Runtime, made: Value) time_zone.TimeZone {
    const fields = intl.fields_of(made);
    if (fields[field.fixed_offset] != undefined_value) {
        const named = fields[field.fixed_name] != undefined_value;
        return .{ .fixed = .{
            .zone = if (named) @intCast(index_at(fields, field.fixed_name)) else null,
            .seconds = @intFromFloat(value_module.to_number_unchecked(fields[field.fixed_offset])),
        } };
    }
    var buffer: [64]u8 = undefined;
    const id = latin1_of(rt, intl.fields_of(made)[field.time_zone], &buffer);
    return zone_named(id) orelse time_zone.utc();
}

fn latin1_of(rt: *Runtime, text: Value, buffer: []u8) []const u8 {
    const units = string.units_of(rt, text);
    const length = @min(string.units_length(units), buffer.len);
    for (0..length) |index| {
        const unit = string.unit_at(units, index);
        buffer[index] = if (unit > 0xff) '?' else @intCast(unit);
    }
    return buffer[0..length];
}

//
// Removes a keyword from a locale tag's Unicode extension, dropping the extension when it ends
// up empty.
//
fn remove_keyword(buffer: []u8, tag: []const u8, key: []const u8) []const u8 {
    var pattern_buffer: [8]u8 = undefined;
    const marker = std.fmt.bufPrint(&pattern_buffer, "-{s}-", .{key}) catch return tag;
    const start = std.mem.indexOf(u8, tag, marker) orelse return tag;
    // The keyword's value runs to the next subtag of two letters (the next key) or the end.
    var end = start + marker.len;
    while (end < tag.len) {
        const next = std.mem.indexOfScalarPos(u8, tag, end, '-') orelse tag.len;
        if (next - end == 2) break;
        end = next;
        if (end < tag.len) end += 1;
    }
    if (end < tag.len) end -= 1;
    var writer: std.Io.Writer = .fixed(buffer);
    writer.writeAll(tag[0..start]) catch return tag;
    writer.writeAll(tag[end..]) catch return tag;
    const result = writer.buffered();
    if (std.mem.endsWith(u8, result, "-u")) return result[0 .. result.len - 2];
    return result;
}

//
// CreateDateTimeFormat(newTarget, locales, options, required, defaults).
//
pub fn create(rt: *Runtime, new_target: Value, locales: Value, options_argument: Value, required: Required, defaults: Defaults) Thrown!Value {
    return create_in(rt, new_target, locales, options_argument, required, defaults, null);
}

//
// The time zone a Temporal.ZonedDateTime formats itself in, and its ID for the TypeError that
// a timeZone option meets.
//
pub const Zoned = struct { zone: time_zone.TimeZone, id: Value };

//
// CreateDateTimeFormat with a ZonedDateTime's time zone: the format takes that zone, refuses a
// timeZone option, and adds a short time zone name to the defaults.
//
pub fn create_in(rt: *Runtime, new_target: Value, locales: Value, options_argument: Value, required: Required, defaults: Defaults, zoned: ?Zoned) Thrown!Value {
    const made = try intl.create_service_object(rt, .intl_date_time_format, new_target, .intl_date_time_format_prototype, field.count);
    const gpa = runtime_state.system_allocator(rt);
    var requested = try intl.canonicalize_locale_list(rt, locales);
    defer requested.deinit(gpa);
    if (options_argument == value_module.null_value) {
        return errors.throw_type_error(rt, owner ++ " called on null or undefined");
    }
    const options = try intl.coerce_options(rt, options_argument);
    try intl.read_locale_matcher(rt, options, owner);

    const calendar = try intl.get_text_option(rt, options, "calendar");
    if (calendar != undefined_value and !collator.is_type_sequence(rt, calendar)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid calendar : ");
        errors.append_string(rt, &message, calendar);
        return errors.throw_built(rt, .range_error, &message);
    }
    const numbering_option = try number_format.read_numbering_system(rt, options);
    const hour12 = try intl.get_boolean_option(rt, options, "hour12");
    var hour_cycle_option: ?HourCycle = null;
    if (try intl.get_string_option(rt, options, "hourCycle", &hour_cycle_names, owner)) |index| {
        hour_cycle_option = @enumFromInt(index);
    }
    if (hour12 != null) hour_cycle_option = null;
    var calendar_option: ?[]const u8 = null;
    for (intl.supported_calendars) |name| {
        if (calendar != undefined_value and string.equals_latin1(rt, calendar, name)) calendar_option = name;
    }

    // ResolveLocale with the keys ca, hc and nu. The hc keyword stays out of the locale when the
    // options chose another hour cycle.
    const resolved = intl.resolve_locale(&requested, &.{
        .{ .key = "ca", .supported = &intl.supported_calendars, .option = calendar_option },
        .{ .key = "hc", .supported = &.{ "", "h11", "h12", "h23", "h24" } },
        .{ .key = "nu", .supported = &intl.supported_numbering_systems, .option = numbering_option },
    });
    const extension_cycle: ?HourCycle = if (index_of(resolved.values[1], &hour_cycle_names)) |index| @enumFromInt(index) else null;
    // The locale's own hour cycle comes from its hc keyword; English's is h12. hour12 picks the
    // locale's cycle when it has the asked-for clock, else h12 or h23.
    const default_cycle: HourCycle = extension_cycle orelse .h12;
    var hour_cycle: HourCycle = hour_cycle_option orelse default_cycle;
    if (hour12) |twelve| {
        hour_cycle = if (twelve)
            (if (default_cycle == .h11 or default_cycle == .h12) default_cycle else .h12)
        else
            (if (default_cycle == .h23 or default_cycle == .h24) default_cycle else .h23);
    }
    // The pattern generator's hour letter comes from the locale's hc keyword, as requested.
    const generator_hour: u8 = if (extension_cycle) |cycle| cycle.letter() else 'h';
    const system = CalendarSystem.of_name(resolved.values[0]);

    // The time zone.
    const zone_option = try object.get(rt, options, define.key_of(rt, "timeZone"), options);
    var zone_text: Text = .{};
    var zone_unnamed = false;
    var fixed: ?time_zone.TimeZone.Fixed = null;
    if (zoned) |given| {
        if (zone_option != undefined_value) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Invalid time zone specified: ");
            errors.append_string(rt, &message, given.id);
            return errors.throw_built(rt, .type_error, &message);
        }
        var writer: std.Io.Writer = .fixed(&zone_text.bytes);
        time_zone.write_id(&writer, given.zone) catch unreachable;
        zone_text.len = writer.buffered().len;
    } else if (zone_option != undefined_value) {
        const zone_string = try conversions.to_string(rt, zone_option);
        var buffer: [64]u8 = undefined;
        const units = string.units_of(rt, zone_string);
        const length = string.units_length(units);
        var valid = length <= buffer.len;
        if (valid) {
            for (0..length) |index| {
                const unit = string.unit_at(units, index);
                if (unit > 0x7f) valid = false else buffer[index] = @intCast(unit);
            }
        }
        const zone = if (valid) zone_named(buffer[0..length]) else null;
        if (zone) |found| {
            var writer: std.Io.Writer = .fixed(&zone_text.bytes);
            time_zone.write_id(&writer, found) catch unreachable;
            zone_text.len = writer.buffered().len;
        } else {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Invalid time zone specified: ");
            errors.append_string(rt, &message, zone_string);
            return errors.throw_built(rt, .range_error, &message);
        }
    } else {
        const host = host_time_zone.of(rt);
        var buffer: [64]u8 = undefined;
        if (host.intl_id(&buffer)) |id| {
            zone_text = Text.of(id);
        } else {
            zone_unnamed = true;
        }
        if (host.zone == .fixed) {
            fixed = host.zone.fixed;
        }
    }

    // The components.
    var skeleton: Text = .{};
    var named: Text = .{};
    var has_date = false;
    var has_time = false;
    var has_hour = false;
    var any_component = false;
    for (components) |component| {
        const raw = try object.get(rt, options, define.key_of(rt, component.name), options);
        if (raw == undefined_value) continue;
        const text = try conversions.to_string(rt, raw);
        const index = for (component.values, 0..) |value, position| {
            if (string.equals_latin1(rt, text, value)) break position;
        } else {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Value ");
            errors.append_string(rt, &message, text);
            errors.append_text(rt, &message, " out of range for " ++ owner ++ " options property ");
            errors.append_text(rt, &message, component.name);
            return errors.throw_built(rt, .range_error, &message);
        };
        any_component = true;
        named.append(component.letters);
        const letters = component.skeletons[index];
        if (std.mem.eql(u8, component.name, "hour")) {
            skeleton.append_repeated(hour_cycle.letter(), letters.len);
            has_hour = true;
        } else {
            skeleton.append(letters);
        }
        switch (component.kind) {
            .date => has_date = true,
            .time => has_time = true,
            .other => {},
        }
    }
    const fraction_raw = try object.get(rt, options, define.key_of(rt, "fractionalSecondDigits"), options);
    if (try number_format.default_number_option(rt, fraction_raw, 1, 3, null, "fractionalSecondDigits")) |digits| {
        skeleton.append_repeated('S', digits);
        named.append_byte('S');
        has_time = true;
        any_component = true;
    }
    var has_zone_name = false;
    if (try intl.get_string_option(rt, options, "timeZoneName", &time_zone_names, owner)) |index| {
        skeleton.append(time_zone_skeletons[index]);
        named.append("zOv");
        any_component = true;
        has_zone_name = true;
    }
    _ = try intl.get_string_option(rt, options, "formatMatcher", &.{ "basic", "best fit" }, owner);
    const date_style = try intl.get_string_option(rt, options, "dateStyle", &style_names, owner);
    const time_style = try intl.get_string_option(rt, options, "timeStyle", &style_names, owner);

    var pattern: Text = .{};
    var interval_cycle: ?HourCycle = null;
    if (date_style != null or time_style != null) {
        if (any_component) return errors.throw_type_error(rt, "Invalid option : option");
        if (required == .date and time_style != null) return errors.throw_type_error(rt, "Invalid option : timeStyle");
        if (required == .time and date_style != null) return errors.throw_type_error(rt, "Invalid option : dateStyle");
        pattern = style_pattern(date_style, time_style, extension_cycle != null, hour_cycle, generator_hour, system);
        if (time_style != null) interval_cycle = hour_cycle;
    } else {
        // ToDateTimeOptions' defaults.
        const need_defaults = switch (required) {
            .date => !has_date,
            .time => !has_time,
            .any => !has_date and !has_time,
        };
        if (need_defaults and (defaults == .date or defaults == .all)) skeleton.append("yMd");
        if (need_defaults and (defaults == .time or defaults == .all)) {
            skeleton.append(switch (hour_cycle) {
                .h11 => "Kms",
                .h12 => "hms",
                .h23 => "Hms",
                .h24 => "kms",
            });
            // An hour that only the defaults add keeps the locale's own hour cycle, as V8 does:
            // the skeleton's letter picks 12 or 24 hours, and the pattern isn't rewritten.
        }
        if (need_defaults and zoned != null and !has_zone_name) skeleton.append("z");
        if (has_hour) interval_cycle = hour_cycle;
        const best = date_pattern.best_pattern(skeleton.slice(), generator_hour, .{ .match_hour_length = true, .calendar = system });
        pattern = date_pattern.replace_hour_cycle(best.slice(), interval_cycle);
    }

    // The hc keyword stays in the locale unless the options asked for an hour cycle and the format
    // has no hour option or uses another cycle.
    var locale_buffer: [128]u8 = undefined;
    var locale = resolved.locale();
    if (extension_cycle) |cycle| {
        if ((hour12 != null or hour_cycle_option != null) and interval_cycle != cycle) {
            locale = remove_keyword(&locale_buffer, locale, "hc");
        }
    }
    const fields = intl.fields_of(made);
    fields[field.locale] = string.string_from_latin1(rt, locale);
    fields[field.calendar] = string.string_from_latin1(rt, resolved.values[0]);
    fields[field.numbering_system] = string.string_from_latin1(rt, resolved.values[2]);
    if (!zone_unnamed) {
        fields[field.time_zone] = string.string_from_latin1(rt, zone_text.slice());
    }
    if (fixed) |zone| {
        fields[field.fixed_offset] = value_module.from_number(@floatFromInt(zone.seconds));
        if (zone.zone) |index| fields[field.fixed_name] = value_module.from_number(@floatFromInt(index));
    }
    fields[field.pattern] = string.string_from_wtf8(rt, pattern.slice());
    if (date_style) |index| fields[field.date_style] = value_module.from_number(@floatFromInt(index));
    if (time_style) |index| fields[field.time_style] = value_module.from_number(@floatFromInt(index));
    const interval_hour: u8 = if (interval_cycle) |cycle| cycle.letter() else generator_hour;
    fields[field.interval_hour] = value_module.from_number(@floatFromInt(interval_hour));
    fields[field.named_fields] = string.string_from_latin1(rt, named.slice());
    fields[field.generator_hour] = value_module.from_number(@floatFromInt(generator_hour));
    return made;
}

//
// The pattern of a dateStyle, a timeStyle or both: the calendar's, with the time written in the
// hour cycle asked for, joined by English's Gregorian glue. An ISO 8601 time pattern such as
// "HH:mm" in a 12-hour locale goes through the generator with the hour letter swapped, which
// keeps its two-digit hour ("hh:mm a"), as ICU does.
//
pub fn style_pattern(date_style: ?usize, time_style: ?usize, locale_has_cycle: bool, hour_cycle: HourCycle, generator_hour: u8, system: CalendarSystem) Text {
    std.debug.assert(date_style != null or time_style != null);
    const data = system.data();
    var time: Text = .{};
    if (time_style) |index| {
        std.debug.assert(index < 4);
        if (locale_has_cycle) {
            const skeletons = [_][]const u8{ "jmmsszzzz", "jmmssz", "jmmss", "jmm" };
            time = date_pattern.best_pattern(skeletons[index], generator_hour, .{ .calendar = system });
        } else {
            time = Text.of(data.patterns[index]);
        }
        if (date_pattern.hour_cycle_of(time.slice()) != hour_cycle) {
            const skeleton = date_pattern.skeleton_of(time.slice());
            const replaced = date_pattern.replace_skeleton_hour_cycle(skeleton.slice(), hour_cycle);
            const best = date_pattern.best_pattern(replaced.slice(), generator_hour, .{ .match_hour_length = true, .calendar = system });
            time = date_pattern.replace_hour_cycle(best.slice(), hour_cycle);
        }
    }
    const date_text: ?[]const u8 = if (date_style) |index| data.patterns[4 + index] else null;
    if (date_text) |text| {
        if (time_style == null) return Text.of(text);
        return date_pattern.format(@import("intl-date-table.zig").at_time[date_style.?], &.{ time.slice(), text });
    }
    return time;
}

//
// The calendar system a format resolved to.
//
pub fn system_of(rt: *Runtime, made: Value) CalendarSystem {
    const name = intl.fields_of(made)[field.calendar];
    std.debug.assert(value_module.is_string(name));
    if (string.equals_latin1(rt, name, "iso8601")) return .iso8601;
    return .gregory;
}

//
// Intl.DateTimeFormat.supportedLocalesOf(locales, options).
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return intl.supported_locales_of(rt, call, owner ++ ".supportedLocalesOf");
}

fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try object.create_data_property_or_throw(rt, target, define.key_of(rt, name), value);
}

fn put_text(rt: *Runtime, target: Value, name: []const u8, text: []const u8) Thrown!void {
    try put(rt, target, name, string.string_from_latin1(rt, text));
}

//
// A format's pattern, as UTF-8 owned by the caller.
//
fn pattern_of(rt: *Runtime, made: Value) []u8 {
    return intl.utf8_of(rt, intl.fields_of(made)[field.pattern]);
}

//
// Intl.DateTimeFormat.prototype.resolvedOptions(): the options as V8 reads them back from the
// pattern.
//
pub fn resolved_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try unwrap(rt, call.this);
    const fields = intl.fields_of(made);
    const gpa = runtime_state.system_allocator(rt);
    const pattern = pattern_of(rt, made);
    defer gpa.free(pattern);
    const result = object.create_plain_object(rt);
    try put(rt, result, "locale", fields[field.locale]);
    try put(rt, result, "calendar", fields[field.calendar]);
    try put(rt, result, "numberingSystem", fields[field.numbering_system]);
    try put(rt, result, "timeZone", fields[field.time_zone]);
    if (date_pattern.hour_cycle_of(pattern)) |cycle| {
        try put_text(rt, result, "hourCycle", hour_cycle_names[@intFromEnum(cycle)]);
        try put(rt, result, "hour12", value_module.from_boolean(cycle == .h11 or cycle == .h12));
    }
    const styled = fields[field.date_style] != undefined_value or fields[field.time_style] != undefined_value;
    if (!styled) {
        for (pattern_items) |item| {
            for (item.pairs) |pair| {
                if (std.mem.indexOf(u8, pattern, pair[0]) != null) {
                    try put_text(rt, result, item.name, pair[1]);
                    break;
                }
            }
        }
        const digits = std.mem.count(u8, pattern, "S");
        if (digits > 0) try put(rt, result, "fractionalSecondDigits", value_module.from_number(@floatFromInt(digits)));
        for (time_zone_items) |pair| {
            if (std.mem.indexOf(u8, pattern, pair[0]) != null) {
                try put_text(rt, result, "timeZoneName", pair[1]);
                break;
            }
        }
    } else {
        if (fields[field.date_style] != undefined_value) try put_text(rt, result, "dateStyle", style_names[index_at(fields, field.date_style)]);
        if (fields[field.time_style] != undefined_value) try put_text(rt, result, "timeStyle", style_names[index_at(fields, field.time_style)]);
    }
    return result;
}

fn index_at(fields: []const Value, index: usize) usize {
    return @intFromFloat(value_module.to_number_unchecked(fields[index]));
}

//
// The time value a date argument gives: Date.now() for undefined, else ToNumber then TimeClip,
// with a RangeError for NaN.
//
fn time_value_of(rt: *Runtime, value: Value) Thrown!f64 {
    if (value == undefined_value) return date.now(rt);
    const time = date.time_clip(try conversions.to_number(rt, value));
    if (std.math.isNan(time)) return errors.throw_range_error(rt, "Invalid time value");
    return time;
}

//
// Writes a time value with a format's pattern.
//
pub fn format_time(rt: *Runtime, made: Value, time: f64, output: *date_format.Output) void {
    const gpa = runtime_state.system_allocator(rt);
    const pattern = pattern_of(rt, made);
    defer gpa.free(pattern);
    date_format.format(output, pattern, time, zone_of(rt, made), system_of(rt, made));
}

//
// The fields a Temporal type writes through an Intl.DateTimeFormat (V8's PatternKind).
//
pub const TemporalKind = enum { plain_date, plain_date_time, plain_time, plain_year_month, plain_month_day, instant, zoned_date_time };

//
// The skeleton letters that write the same field as a letter of V8's tables, or 0
// (EqualventSkeletonchar).
//
fn equivalent_letter(letter: u8) u8 {
    return switch (letter) {
        'L' => 'M',
        'h', 'H', 'k', 'K' => 'j',
        'O', 'v' => 'z',
        else => 0,
    };
}

fn holds(letters: []const u8, letter: u8) bool {
    return std.mem.indexOfScalar(u8, letters, letter) != null;
}

//
// AdjustDateTimeStyleFormat: the fields of a dateStyle and timeStyle pattern that the type has.
//
fn adjust_style(best: []const u8, allowed: []const u8) Text {
    var result: Text = .{};
    for (best) |letter| {
        var found = holds(allowed, letter);
        for (allowed) |also| {
            found = found or equivalent_letter(also) == letter;
        }
        if (found) result.append_byte(letter);
    }
    return result;
}

const any_fields = "EcGyMLdhHkKjmsBbaS";
const date_fields = "EcGyMLd";
const time_fields = "hHkKjmsBbaS";

//
// What GetDateTimeFormat asks of the options for a type: the fields it writes, those it adds when
// the options name none of them, and whether the era, the hour cycle and every other option stay.
//
const TemporalFields = struct {
    required: []const u8,
    defaults: []const u8,
    inherit_all: bool = false,
    copy_era: bool = false,
    copy_hour: bool = false,
    zoned: bool = false,

    fn of(kind: TemporalKind) TemporalFields {
        return switch (kind) {
            .plain_date => .{ .required = date_fields, .defaults = "yMd", .copy_era = true },
            .plain_year_month => .{ .required = "GyML", .defaults = "yM", .copy_era = true },
            .plain_month_day => .{ .required = "MLd", .defaults = "Md" },
            .plain_time => .{ .required = time_fields, .defaults = "jms", .copy_hour = true },
            .plain_date_time => .{ .required = any_fields, .defaults = "yMdjms", .copy_era = true, .copy_hour = true },
            .instant => .{ .required = any_fields, .defaults = "yMdjms", .inherit_all = true },
            .zoned_date_time => .{ .required = any_fields, .defaults = "yMdjms", .inherit_all = true, .zoned = true },
        };
    }
};

//
// GetDateTimeFormat: the skeleton of the fields a Temporal type writes, empty when the options
// name only fields the type does not have. An era is one of the required fields in V8's tables,
// so the options that give an era alone get no others.
//
fn temporal_skeleton(options: []const u8, named: []const u8, fields: TemporalFields) Text {
    var result: Text = .{};
    if (fields.inherit_all) {
        result.append(options);
    } else {
        for (options) |letter| {
            if (fields.copy_era and letter == 'G') result.append_byte(letter);
        }
        for (options) |letter| {
            if (fields.copy_hour and holds("hHkK", letter)) result.append_byte(letter);
        }
    }
    var any_present = false;
    for (named) |letter| {
        any_present = any_present or !holds("GzOv", letter);
    }
    var need_defaults = true;
    var last: u8 = 0;
    for (options) |letter| {
        if (holds(fields.required, letter)) {
            if (last != letter) {
                var kept: Text = .{};
                for (result.slice()) |present| {
                    if (present != letter) kept.append_byte(present);
                }
                result = kept;
            }
            result.append_byte(letter);
            need_defaults = false;
        }
        last = letter;
    }
    if (need_defaults) {
        if (any_present and !fields.inherit_all) return .{};
        result.append(fields.defaults);
        if (fields.zoned and std.mem.indexOfAny(u8, result.slice(), "zOv") == null) result.append_byte('z');
    }
    return result;
}

//
// The pattern a Temporal type is written with (GetSimpleDateTimeForTemporal): the pattern
// generator's for the fields of the format that the type has, or null when it has none of them.
//
fn temporal_pattern(rt: *Runtime, made: Value, kind: TemporalKind) ?Text {
    const gpa = runtime_state.system_allocator(rt);
    const pattern = pattern_of(rt, made);
    defer gpa.free(pattern);
    const best = date_pattern.skeleton_of(pattern);
    const fields = intl.fields_of(made);
    const skeleton = if (fields[field.date_style] != undefined_value or fields[field.time_style] != undefined_value)
        switch (kind) {
            .plain_date => adjust_style(best.slice(), date_fields),
            .plain_year_month => adjust_style(best.slice(), "GyML"),
            .plain_month_day => adjust_style(best.slice(), "MLd"),
            .plain_time => adjust_style(best.slice(), time_fields),
            .plain_date_time => adjust_style(best.slice(), any_fields),
            .instant, .zoned_date_time => best,
        }
    else blk: {
        // The fields the options named, without those the constructor added (OrigionalOptions).
        var named_buffer: [64]u8 = undefined;
        const named = latin1_of(rt, fields[field.named_fields], &named_buffer);
        var options: Text = .{};
        for (best.slice()) |letter| {
            if (holds(named, letter)) options.append_byte(letter);
        }
        break :blk temporal_skeleton(options.slice(), named, .of(kind));
    };
    if (skeleton.len == 0) return null;
    const hour_letter: u8 = @intCast(index_at(fields, field.generator_hour));
    return date_pattern.best_pattern(skeleton.slice(), hour_letter, .{ .calendar = system_of(rt, made) });
}

//
// Writes a Temporal value's moment with the fields its type has: a plain type's wall clock in
// UTC, whatever zone the options name, and a moment in the format's own zone. A TypeError when
// the options name only fields the type does not have.
//
pub fn temporal_string(rt: *Runtime, made: Value, time: f64, kind: TemporalKind) Thrown!Value {
    std.debug.assert(std.math.isFinite(time));
    const pattern = temporal_pattern(rt, made, kind) orelse {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid argument for Temporal [object Temporal.");
        errors.append_text(rt, &message, switch (kind) {
            .plain_date => "PlainDate]",
            .plain_date_time => "PlainDateTime]",
            .plain_time => "PlainTime]",
            .plain_year_month => "PlainYearMonth]",
            .plain_month_day => "PlainMonthDay]",
            .instant, .zoned_date_time => "Instant]",
        });
        return errors.throw_built(rt, .type_error, &message);
    };
    const zone = switch (kind) {
        .instant, .zoned_date_time => zone_of(rt, made),
        else => time_zone.utc(),
    };
    var output: date_format.Output = undefined;
    date_format.format(&output, pattern.slice(), time, zone, system_of(rt, made));
    return string.string_from_wtf8(rt, output.slice());
}

//
// Whether the options gave a timeStyle.
//
pub fn has_time_style(made: Value) bool {
    return intl.fields_of(made)[field.time_style] != undefined_value;
}

//
// The format getter: a function bound to the format, made once.
//
pub fn format_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try unwrap(rt, call.this);
    const fields = intl.fields_of(made);
    if (fields[field.bound_format] == undefined_value) {
        const bound = define.create_function(rt, bound_format, string.string_from_latin1(rt, ""), 1);
        define.slots_of(bound)[0] = made;
        intl.fields_of(made)[field.bound_format] = bound;
    }
    return intl.fields_of(made)[field.bound_format];
}

fn bound_format(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = define.slots_of(call.callee)[0];
    const time = try time_value_of(rt, argument(call, 0));
    var output: date_format.Output = undefined;
    format_time(rt, made, time, &output);
    return string.string_from_wtf8(rt, output.slice());
}

//
// The type of a part V8 gives for a pattern field.
//
fn part_type(id: u8) []const u8 {
    return switch (id) {
        0 => "era",
        1, 20 => "year",
        30 => "yearName",
        2, 26 => "month",
        3 => "day",
        4, 5, 15, 16 => "hour",
        6 => "minute",
        7 => "second",
        8 => "fractionalSecond",
        9, 19, 25 => "weekday",
        14, 35, 36 => "dayPeriod",
        17, 23, 24, 29, 31, 32, 33 => "timeZoneName",
        34 => "relatedYear",
        else => "literal",
    };
}

const Source = enum { shared, start_range, end_range };
const source_names = [_][]const u8{ "shared", "startRange", "endRange" };

fn make_part(rt: *Runtime, kind: []const u8, text: []const u8, source: ?Source) Thrown!Value {
    const made = object.create_plain_object(rt);
    try put_text(rt, made, "type", kind);
    try put(rt, made, "value", string.string_from_wtf8(rt, text));
    if (source) |which| try put_text(rt, made, "source", source_names[@intFromEnum(which)]);
    return made;
}

//
// The source of the text from begin to end: the start or end date when one of the range's spans
// holds it, else shared (V8's SourceTracker).
//
fn source_of(spans: ?[2]date_interval.Span, begin: usize, end: usize) Source {
    const found = spans orelse return .shared;
    for (found) |span| {
        if (span.begin <= begin and begin <= span.end and span.begin <= end and end <= span.end) {
            return if (span.value == 0) .start_range else .end_range;
        }
    }
    return .shared;
}

//
// Turns written text into parts: each field, with the literal text between them.
//
fn parts_of(rt: *Runtime, output: *const date_format.Output, with_source: bool, spans: ?[2]date_interval.Span) Thrown!Value {
    const parts = array.create_array(rt, 0);
    const text = output.slice();
    var previous: usize = 0;
    for (output.field_parts()) |part| {
        if (part.begin > previous) {
            const source: ?Source = if (with_source) source_of(spans, previous, part.begin) else null;
            array.append(rt, parts, try make_part(rt, "literal", text[previous..part.begin], source));
        }
        const source: ?Source = if (with_source) source_of(spans, part.begin, part.end) else null;
        array.append(rt, parts, try make_part(rt, part_type(part.id), text[part.begin..part.end], source));
        previous = part.end;
    }
    if (previous < text.len) {
        const source: ?Source = if (with_source) source_of(spans, previous, text.len) else null;
        array.append(rt, parts, try make_part(rt, "literal", text[previous..], source));
    }
    return parts;
}

//
// Intl.DateTimeFormat.prototype.formatToParts(date).
//
pub fn format_to_parts(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try intl.require_service(rt, call.this, .intl_date_time_format, owner ++ ".prototype.formatToParts");
    const time = try time_value_of(rt, argument(call, 0));
    var output: date_format.Output = undefined;
    format_time(rt, made, time, &output);
    return parts_of(rt, &output, false, null);
}

const Range = struct {
    output: date_format.Output,
    spans: ?[2]date_interval.Span,
};

//
// FormatDateTimeRange's common steps: the two time values (a TypeError for undefined, a
// RangeError for NaN) written with the format's interval patterns, or the start written alone
// when the two look the same.
//
fn format_range_common(rt: *Runtime, call: *const NativeCall, range: *Range, comptime method: []const u8) Thrown!void {
    const made = try intl.require_service(rt, call.this, .intl_date_time_format, owner ++ ".prototype." ++ method);
    const start = argument(call, 0);
    const end = argument(call, 1);
    if (start == undefined_value or end == undefined_value) return errors.throw_type_error(rt, "Invalid time value");
    const x = date.time_clip(try conversions.to_number(rt, start));
    const y = date.time_clip(try conversions.to_number(rt, end));
    if (std.math.isNan(x) or std.math.isNan(y)) return errors.throw_range_error(rt, "Invalid time value");
    const gpa = runtime_state.system_allocator(rt);
    const pattern = pattern_of(rt, made);
    defer gpa.free(pattern);
    const zone = zone_of(rt, made);
    const hour_letter: u8 = @intCast(index_at(intl.fields_of(made), field.interval_hour));
    const skeleton = date_pattern.skeleton_of(pattern);
    const system = system_of(rt, made);
    const interval = date_interval.IntervalFormat.init(skeleton.slice(), hour_letter, system);
    const first_index = interval.format_range(&range.output, date_format.calendar_in(x, zone, system), date_format.calendar_in(y, zone, system));
    range.spans = date_interval.spans_of(&range.output, first_index);
    if (range.spans == null) date_format.format(&range.output, pattern, x, zone, system);
}

//
// Intl.DateTimeFormat.prototype.formatRange(startDate, endDate).
//
pub fn format_range(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var range: Range = undefined;
    try format_range_common(rt, call, &range, "formatRange");
    return string.string_from_wtf8(rt, range.output.slice());
}

//
// Intl.DateTimeFormat.prototype.formatRangeToParts(startDate, endDate).
//
pub fn format_range_to_parts(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var range: Range = undefined;
    try format_range_common(rt, call, &range, "formatRangeToParts");
    return parts_of(rt, &range.output, true, range.spans);
}

test {
    _ = @import("intl-date-time-format.test.zig");
}
