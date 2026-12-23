//
// Built-in area: Intl.RelativeTimeFormat (ECMA-402 17). Writes a number of seconds, minutes,
// hours, days, weeks, months, quarters or years from now the way English does, as node 26 does:
// "in 3 days" and "3 days ago", the shorter units of the short and narrow styles, and with
// numeric "auto" the words English has for some values, such as "yesterday" and "next month".
// The number itself is written by NumberFormat's default English pattern. jsn has English data
// only (intl.zig), so every locale gets these patterns.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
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
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const owner = "Intl.RelativeTimeFormat";

//
// The fields of a RelativeTimeFormat.
//
pub const field = struct {
    pub const locale = 0;
    pub const numbering_system = 1;
    pub const style = 2;
    pub const numeric = 3;
    pub const count = 4;
};

const style_names = [_][]const u8{ "long", "short", "narrow" };
const numeric_names = [_][]const u8{ "always", "auto" };

pub const Unit = enum(u8) { second, minute, hour, day, week, month, quarter, year };
const unit_names = [_][]const u8{ "second", "minute", "hour", "day", "week", "month", "quarter", "year" };

//
// What English writes after the number, by unit then style: for a number whose plural category
// is one, and for any other. The narrow forms have no space.
//
const UnitText = struct { one: []const u8, other: []const u8 };
const unit_texts = [8][3]UnitText{
    .{ .{ .one = " second", .other = " seconds" }, .{ .one = " sec.", .other = " sec." }, .{ .one = "s", .other = "s" } },
    .{ .{ .one = " minute", .other = " minutes" }, .{ .one = " min.", .other = " min." }, .{ .one = "m", .other = "m" } },
    .{ .{ .one = " hour", .other = " hours" }, .{ .one = " hr.", .other = " hr." }, .{ .one = "h", .other = "h" } },
    .{ .{ .one = " day", .other = " days" }, .{ .one = " day", .other = " days" }, .{ .one = "d", .other = "d" } },
    .{ .{ .one = " week", .other = " weeks" }, .{ .one = " wk.", .other = " wk." }, .{ .one = "w", .other = "w" } },
    .{ .{ .one = " month", .other = " months" }, .{ .one = " mo.", .other = " mo." }, .{ .one = "mo", .other = "mo" } },
    .{ .{ .one = " quarter", .other = " quarters" }, .{ .one = " qtr.", .other = " qtrs." }, .{ .one = "q", .other = "q" } },
    .{ .{ .one = " year", .other = " years" }, .{ .one = " yr.", .other = " yr." }, .{ .one = "y", .other = "y" } },
};

//
// The words numeric "auto" uses for a value that rounds to -1, 0 or 1, by unit then style, or
// null where English has none and writes the number.
//
const Phrases = struct { last: ?[]const u8 = null, this: ?[]const u8 = null, next: ?[]const u8 = null };

fn phrases_for(unit: Unit, long: bool) Phrases {
    return switch (unit) {
        .second => .{ .this = "now" },
        .minute => .{ .this = "this minute" },
        .hour => .{ .this = "this hour" },
        .day => .{ .last = "yesterday", .this = "today", .next = "tomorrow" },
        .week => if (long) .{ .last = "last week", .this = "this week", .next = "next week" } else .{ .last = "last wk.", .this = "this wk.", .next = "next wk." },
        .month => if (long) .{ .last = "last month", .this = "this month", .next = "next month" } else .{ .last = "last mo.", .this = "this mo.", .next = "next mo." },
        .quarter => if (long) .{ .last = "last quarter", .this = "this quarter", .next = "next quarter" } else .{ .last = "last qtr.", .this = "this qtr.", .next = "next qtr." },
        .year => if (long) .{ .last = "last year", .this = "this year", .next = "next year" } else .{ .last = "last yr.", .this = "this yr.", .next = "next yr." },
    };
}

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "RelativeTimeFormat", 0, prototype, 0);
    _ = define.define_method(rt, constructor, "supportedLocalesOf", supported_locales_of, 1);
    _ = define.define_method(rt, prototype, "resolvedOptions", resolved_options, 0);
    _ = define.define_method(rt, prototype, "format", format, 2);
    _ = define.define_method(rt, prototype, "formatToParts", format_to_parts, 2);
    define.define_string_tag(rt, prototype, owner);
    define.set_intrinsic(rt, .intl_relative_time_format_prototype, prototype);
    return constructor;
}

//
// new Intl.RelativeTimeFormat(locales, options).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return intl.throw_requires_new(rt, "RelativeTimeFormat");
    }
    const made = try intl.create_service_object(rt, .intl_relative_time_format, call.new_target, .intl_relative_time_format_prototype, field.count);
    const gpa = runtime_state.system_allocator(rt);
    var requested = try intl.canonicalize_locale_list(rt, argument(call, 0));
    defer requested.deinit(gpa);
    if (argument(call, 1) == value_module.null_value) {
        return errors.throw_type_error(rt, owner ++ " called on null or undefined");
    }
    const options = try intl.coerce_options(rt, argument(call, 1));
    try intl.read_locale_matcher(rt, options, owner);
    const numbering_option = try number_format.read_numbering_system(rt, options);
    const resolved = intl.resolve_locale(&requested, &.{.{ .key = "nu", .supported = &intl.supported_numbering_systems, .option = numbering_option }});
    const style = try intl.get_string_option(rt, options, "style", &style_names, owner) orelse 0;
    const numeric = try intl.get_string_option(rt, options, "numeric", &numeric_names, owner) orelse 0;
    const fields = intl.fields_of(made);
    fields[field.locale] = string.string_from_latin1(rt, resolved.locale());
    fields[field.numbering_system] = string.string_from_latin1(rt, resolved.values[0]);
    fields[field.style] = value_module.from_number(@floatFromInt(style));
    fields[field.numeric] = value_module.from_number(@floatFromInt(numeric));
    return made;
}

//
// Intl.RelativeTimeFormat.supportedLocalesOf(locales, options).
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return intl.supported_locales_of(rt, call, owner ++ ".supportedLocalesOf");
}

fn index_at(fields: []const Value, index: usize) usize {
    return @intFromFloat(value_module.to_number_unchecked(fields[index]));
}

//
// Intl.RelativeTimeFormat.prototype.resolvedOptions().
//
pub fn resolved_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const format_object = try intl.require_service(rt, call.this, .intl_relative_time_format, owner ++ ".prototype.resolvedOptions");
    const fields = intl.fields_of(format_object);
    const result = object.create_plain_object(rt);
    try put(rt, result, "locale", fields[field.locale]);
    try put(rt, result, "style", string.string_from_latin1(rt, style_names[index_at(fields, field.style)]));
    try put(rt, result, "numeric", string.string_from_latin1(rt, numeric_names[index_at(fields, field.numeric)]));
    try put(rt, result, "numberingSystem", fields[field.numbering_system]);
    return result;
}

fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try object.create_data_property_or_throw(rt, target, define.key_of(rt, name), value);
}

//
// SingularRelativeTimeUnit(unit): the unit a name stands for, singular or plural.
//
pub fn parse_unit(text: []const u8) ?Unit {
    for (unit_names, 0..) |name, index| {
        if (std.mem.eql(u8, text, name)) return @enumFromInt(index);
        if (text.len == name.len + 1 and std.mem.startsWith(u8, text, name) and text[name.len] == 's') return @enumFromInt(index);
    }
    return null;
}

//
// What PartitionRelativeTimePattern gives: a fixed phrase, or the number's parts with the text
// before and after them.
//
const Pattern = struct {
    phrase: ?[]const u8 = null,
    before: []const u8 = "",
    number: pattern.Parts = .empty,
    after: []const u8 = "",
    unit: Unit = .second,
};

//
// PartitionRelativeTimePattern(relativeTimeFormat, value, unit). `method` names the caller in
// V8's errors.
//
fn partition(rt: *Runtime, arena: Allocator, format_object: Value, call: *const NativeCall, comptime method: []const u8) Thrown!Pattern {
    const number = try conversions.to_number(rt, argument(call, 0));
    const unit_text = try conversions.to_string(rt, argument(call, 1));
    if (!std.math.isFinite(number)) {
        return errors.throw_range_error(rt, "Value need to be finite number for " ++ owner ++ ".prototype." ++ method ++ "()");
    }
    const unit_bytes = intl.utf8_of(rt, unit_text);
    defer runtime_state.system_allocator(rt).free(unit_bytes);
    const unit = parse_unit(unit_bytes) orelse {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid unit argument for " ++ owner ++ ".prototype." ++ method ++ "() '");
        errors.append_string(rt, &message, unit_text);
        errors.append_text(rt, &message, "'");
        return errors.throw_built(rt, .range_error, &message);
    };
    const fields = intl.fields_of(format_object);
    const style = index_at(fields, field.style);
    // ICU writes the magnitude with NumberFormat's defaults; the sign picks the past or future.
    const past = std.math.signbit(number);
    const value = number_format.number_value(rt, arena, @abs(number), 1);
    const settings: pattern.Settings = .{};
    const formatted = pattern.format(arena, &settings, &value) catch out_of_memory(rt);
    // Numeric "auto" uses English's words when the rounded value is -1, 0 or 1.
    if (index_at(fields, field.numeric) == 1) {
        const phrases = phrases_for(unit, style == 0);
        const zero = formatted.digits.len == 0;
        const phrase = if (zero) phrases.this else if (formatted.one) (if (past) phrases.last else phrases.next) else null;
        if (phrase) |text| return .{ .phrase = text, .unit = unit };
    }
    const text = unit_texts[@intFromEnum(unit)][style];
    const unit_words = if (formatted.one) text.one else text.other;
    return .{
        .before = if (past) "" else "in ",
        .number = pattern.parts_of(arena, &formatted) catch out_of_memory(rt),
        .after = if (past) (std.fmt.allocPrint(arena, "{s} ago", .{unit_words}) catch out_of_memory(rt)) else unit_words,
        .unit = unit,
    };
}

fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Intl.RelativeTimeFormat.prototype.format(value, unit).
//
pub fn format(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const format_object = try intl.require_service(rt, call.this, .intl_relative_time_format, owner ++ ".prototype.format");
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const result = try partition(rt, arena, format_object, call, "format");
    if (result.phrase) |phrase| return string.string_from_latin1(rt, phrase);
    var text: std.ArrayList(u8) = .empty;
    text.appendSlice(arena, result.before) catch out_of_memory(rt);
    for (result.number.items) |part| text.appendSlice(arena, part.text) catch out_of_memory(rt);
    text.appendSlice(arena, result.after) catch out_of_memory(rt);
    return string.string_from_wtf8(rt, text.items);
}

//
// Intl.RelativeTimeFormat.prototype.formatToParts(value, unit): the literal text around the
// number, and the number's parts, each with the unit it counts.
//
pub fn format_to_parts(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const format_object = try intl.require_service(rt, call.this, .intl_relative_time_format, owner ++ ".prototype.formatToParts");
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const result = try partition(rt, arena, format_object, call, "formatToParts");
    const parts = array.create_array(rt, 0);
    if (result.phrase) |phrase| {
        array.append(rt, parts, try literal_part(rt, phrase));
        return parts;
    }
    if (result.before.len > 0) array.append(rt, parts, try literal_part(rt, result.before));
    const unit_name = string.string_from_latin1(rt, unit_names[@intFromEnum(result.unit)]);
    for (result.number.items) |part| {
        const made = try number_format.make_part(rt, part, false);
        try put(rt, made, "unit", unit_name);
        array.append(rt, parts, made);
    }
    array.append(rt, parts, try literal_part(rt, result.after));
    return parts;
}

fn literal_part(rt: *Runtime, text: []const u8) Thrown!Value {
    const made = object.create_plain_object(rt);
    try put(rt, made, "type", string.string_from_latin1(rt, "literal"));
    try put(rt, made, "value", string.string_from_wtf8(rt, text));
    return made;
}

test {
    _ = @import("intl-relative-time-format.test.zig");
}
