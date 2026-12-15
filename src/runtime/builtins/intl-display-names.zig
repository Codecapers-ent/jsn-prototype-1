//
// Built-in area: Intl.DisplayNames (ECMA-402 12). Names a language, region, script, currency,
// calendar or date field in English, as node 26 does: "American English" for en-US (or
// "English (United States)" with languageDisplay "standard"), "UK" for GB in the short style,
// "Gregorian Calendar" for gregory. The names come from node's own ICU data through the generated
// intl-display-names-table.zig and intl-currency-table.zig. jsn has English data only (intl.zig),
// so every locale gets these names.
//
// A language tag is named the way ICU's LocaleDisplayNames does it: the language's name, then the
// names of its script, region and variants in parentheses, each with its own parentheses made
// brackets. With languageDisplay "dialect" a language with its script and region, or with its
// script, or with its region, can have a name of its own ("Simplified Chinese", "Flemish"), and
// that part leaves the parentheses. A code with no name is written as itself, unless fallback is
// "none", when of() gives undefined.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const currency_table = @import("intl-currency-table.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const locale_tag = @import("intl-locale-tag.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const table = @import("intl-display-names-table.zig");
const value_module = @import("../value.zig");

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const owner = "Intl.DisplayNames";

//
// The fields of a DisplayNames.
//
pub const field = struct {
    pub const locale = 0;
    pub const style = 1;
    pub const kind = 2;
    pub const fallback = 3;
    pub const language_display = 4;
    pub const count = 5;
};

pub const Style = enum(u8) { long, short, narrow };
pub const Kind = enum(u8) { language, region, script, currency, calendar, date_time_field };
pub const Fallback = enum(u8) { code, none };
pub const LanguageDisplay = enum(u8) { dialect, standard };

const style_names = [_][]const u8{ "long", "short", "narrow" };
const kind_names = [_][]const u8{ "language", "region", "script", "currency", "calendar", "dateTimeField" };
const fallback_names = [_][]const u8{ "code", "none" };
const language_display_names = [_][]const u8{ "dialect", "standard" };

//
// The date fields and their names in each style.
//
const date_time_fields = [_][]const u8{ "era", "year", "quarter", "month", "weekOfYear", "weekday", "day", "dayPeriod", "hour", "minute", "second", "timeZoneName" };
const date_time_field_names = [3][12][]const u8{
    .{ "era", "year", "quarter", "month", "week", "day of the week", "day", "AM/PM", "hour", "minute", "second", "time zone" },
    .{ "era", "yr.", "qtr.", "mo.", "wk.", "day of wk.", "day", "AM/PM", "hr.", "min.", "sec.", "zone" },
    .{ "era", "yr", "qtr", "mo", "wk", "day of wk.", "day", "AM/PM", "hr", "min", "sec", "zone" },
};

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "DisplayNames", 2, prototype, 0);
    _ = define.define_method(rt, constructor, "supportedLocalesOf", supported_locales_of, 1);
    _ = define.define_method(rt, prototype, "resolvedOptions", resolved_options, 0);
    _ = define.define_method(rt, prototype, "of", of, 1);
    define.define_string_tag(rt, prototype, owner);
    define.set_intrinsic(rt, .intl_display_names_prototype, prototype);
    return constructor;
}

//
// new Intl.DisplayNames(locales, options).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return intl.throw_requires_new(rt, "DisplayNames");
    }
    const made = try intl.create_service_object(rt, .intl_display_names, call.new_target, .intl_display_names_prototype, field.count);
    const gpa = runtime_state.system_allocator(rt);
    var requested = try intl.canonicalize_locale_list(rt, argument(call, 0));
    defer requested.deinit(gpa);
    if (argument(call, 1) == undefined_value) {
        return errors.throw_type_error(rt, "invalid_argument");
    }
    const options = try intl.get_options_object(rt, argument(call, 1));
    try intl.read_locale_matcher(rt, options, owner);
    const resolved = intl.resolve_locale(&requested, &.{});
    const style = try intl.get_string_option(rt, options, "style", &style_names, owner) orelse 0;
    const kind = try intl.get_string_option(rt, options, "type", &kind_names, owner) orelse {
        return errors.throw_type_error(rt, "invalid_argument");
    };
    const fallback = try intl.get_string_option(rt, options, "fallback", &fallback_names, owner) orelse 0;
    const language_display = try intl.get_string_option(rt, options, "languageDisplay", &language_display_names, owner) orelse 0;
    const fields = intl.fields_of(made);
    fields[field.locale] = string.string_from_latin1(rt, resolved.locale());
    fields[field.style] = value_module.from_number(@floatFromInt(style));
    fields[field.kind] = value_module.from_number(@floatFromInt(kind));
    fields[field.fallback] = value_module.from_number(@floatFromInt(fallback));
    fields[field.language_display] = value_module.from_number(@floatFromInt(language_display));
    return made;
}

//
// Intl.DisplayNames.supportedLocalesOf(locales, options).
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return intl.supported_locales_of(rt, call, owner ++ ".supportedLocalesOf");
}

fn index_at(fields: []const Value, index: usize) usize {
    return @intFromFloat(value_module.to_number_unchecked(fields[index]));
}

//
// Intl.DisplayNames.prototype.resolvedOptions().
//
pub fn resolved_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const names_object = try intl.require_service(rt, call.this, .intl_display_names, owner ++ ".prototype.resolvedOptions");
    const fields = intl.fields_of(names_object);
    const result = object.create_plain_object(rt);
    const kind = index_at(fields, field.kind);
    try put(rt, result, "locale", fields[field.locale]);
    try put(rt, result, "style", string.string_from_latin1(rt, style_names[index_at(fields, field.style)]));
    try put(rt, result, "type", string.string_from_latin1(rt, kind_names[kind]));
    try put(rt, result, "fallback", string.string_from_latin1(rt, fallback_names[index_at(fields, field.fallback)]));
    if (kind == @intFromEnum(Kind.language)) {
        try put(rt, result, "languageDisplay", string.string_from_latin1(rt, language_display_names[index_at(fields, field.language_display)]));
    }
    return result;
}

fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try object.create_data_property_or_throw(rt, target, define.key_of(rt, name), value);
}

//
// The settings of() works from.
//
pub const Settings = struct {
    style: Style = .long,
    kind: Kind = .language,
    fallback: Fallback = .code,
    language_display: LanguageDisplay = .dialect,
};

//
// What of() gives for a code: a name (or the code itself), nothing, or a RangeError.
//
pub const Error = error{ InvalidCode, OutOfMemory };

//
// Intl.DisplayNames.prototype.of(code).
//
pub fn of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const names_object = try intl.require_service(rt, call.this, .intl_display_names, owner ++ ".prototype.of");
    const code = try conversions.to_string(rt, argument(call, 0));
    const fields = intl.fields_of(names_object);
    const settings: Settings = .{
        .style = @enumFromInt(index_at(fields, field.style)),
        .kind = @enumFromInt(index_at(fields, field.kind)),
        .fallback = @enumFromInt(index_at(fields, field.fallback)),
        .language_display = @enumFromInt(index_at(fields, field.language_display)),
    };
    const gpa = runtime_state.system_allocator(rt);
    const bytes = intl.utf8_of(rt, code);
    defer gpa.free(bytes);
    const name = name_of(gpa, &settings, bytes) catch |failure| switch (failure) {
        error.OutOfMemory => runtime_state.fatal(rt, "Fatal: the runtime ran out of memory."),
        error.InvalidCode => return errors.throw_range_error(rt, "invalid_argument"),
    };
    const text = name orelse return undefined_value;
    defer gpa.free(text);
    return string.string_from_wtf8(rt, text);
}

//
// The name of `code` under `settings`, owned by the caller, or null when it has none and the
// fallback is "none".
//
pub fn name_of(gpa: Allocator, settings: *const Settings, code: []const u8) Error!?[]u8 {
    const found: ?[]const u8 = switch (settings.kind) {
        .language => return language_name(gpa, settings, code),
        .region => region: {
            if (!locale_tag.is_region_subtag(code)) return error.InvalidCode;
            const entry = lookup(&table.regions, code) orelse break :region null;
            break :region pick(entry, settings.style);
        },
        .script => script: {
            if (!locale_tag.is_script_subtag(code)) return error.InvalidCode;
            const entry = lookup(&table.scripts, code) orelse break :script null;
            break :script pick(entry, settings.style);
        },
        .currency => try currency_name(code),
        .calendar => calendar: {
            if (!is_calendar_type(code)) return error.InvalidCode;
            const entry = lookup(&table.calendars, code) orelse break :calendar null;
            break :calendar table.text_of(entry.long);
        },
        .date_time_field => date_field: {
            for (date_time_fields, 0..) |name, index| {
                if (std.mem.eql(u8, name, code)) break :date_field date_time_field_names[@intFromEnum(settings.style)][index];
            }
            return error.InvalidCode;
        },
    };
    if (found) |text| return try gpa.dupe(u8, text);
    if (settings.fallback == .none) return null;
    return try gpa.dupe(u8, code);
}

fn pick(entry: *const table.Name, style: Style) []const u8 {
    return table.text_of(if (style == .long) entry.long else entry.short);
}

//
// The entry for `code` in a table sorted by code.
//
fn lookup(entries: []const table.Name, code: []const u8) ?*const table.Name {
    var low: usize = 0;
    var high: usize = entries.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        switch (std.mem.order(u8, table.text_of(entries[middle].code), code)) {
            .eq => return &entries[middle],
            .lt => low = middle + 1,
            .gt => high = middle,
        }
    }
    return null;
}

//
// A currency's name: the code is checked as three letters and looked up in uppercase.
//
fn currency_name(code: []const u8) Error!?[]const u8 {
    if (code.len != 3) return error.InvalidCode;
    var upper: [3]u8 = undefined;
    for (code, 0..) |byte, index| {
        if (!std.ascii.isAlphabetic(byte)) return error.InvalidCode;
        upper[index] = std.ascii.toUpper(byte);
    }
    for ([_][]const currency_table.Currency{ &currency_table.currencies, &currency_table.other_currencies }) |list| {
        for (list) |entry| {
            if (!std.mem.eql(u8, &entry.code, &upper)) continue;
            const display = currency_table.text_of(entry.display);
            if (std.mem.eql(u8, display, &upper)) return null;
            return display;
        }
    }
    return null;
}

//
// Whether `code` is a Unicode locale type: subtags of three to eight letters and digits.
//
fn is_calendar_type(code: []const u8) bool {
    var parts = std.mem.splitScalar(u8, code, '-');
    while (parts.next()) |part| {
        if (part.len < 3 or part.len > 8) return false;
        for (part) |byte| {
            if (!std.ascii.isAlphanumeric(byte)) return false;
        }
    }
    return true;
}

//
// The parts of a canonical language tag.
//
const Parts = struct {
    language: []const u8,
    script: []const u8 = "",
    region: []const u8 = "",
    variants: []const u8 = "",
};

fn split_canonical(canonical: []const u8) Parts {
    var iterator = std.mem.splitScalar(u8, canonical, '-');
    var parts: Parts = .{ .language = iterator.first() };
    var rest = iterator.rest();
    while (rest.len > 0) {
        const end = std.mem.indexOfScalar(u8, rest, '-') orelse rest.len;
        const subtag = rest[0..end];
        if (parts.script.len == 0 and parts.region.len == 0 and locale_tag.is_script_subtag(subtag)) {
            parts.script = subtag;
        } else if (parts.region.len == 0 and locale_tag.is_region_subtag(subtag)) {
            parts.region = subtag;
        } else {
            parts.variants = rest;
            break;
        }
        rest = if (end == rest.len) "" else rest[end + 1 ..];
    }
    return parts;
}

//
// The name of a language tag, as ICU's LocaleDisplayNames::localeDisplayName writes it.
//
fn language_name(gpa: Allocator, settings: *const Settings, code: []const u8) Error!?[]u8 {
    // V8 refuses a tag whose ICU locale has keywords. ICU makes the one keyword va-posix a posix
    // variant when the tag has no variants, so that tag is named like base-posix.
    const posix_suffix = "-u-va-posix";
    var language_id = code;
    var with_posix: ?[]u8 = null;
    defer if (with_posix) |owned| gpa.free(owned);
    if (code.len > posix_suffix.len and std.ascii.endsWithIgnoreCase(code, posix_suffix)) {
        const base = code[0 .. code.len - posix_suffix.len];
        var parts = std.mem.splitScalar(u8, base, '-');
        _ = parts.first();
        while (parts.next()) |subtag| {
            if (locale_tag.is_variant_subtag(subtag)) return error.InvalidCode;
        }
        with_posix = try std.fmt.allocPrint(gpa, "{s}-posix", .{base});
        language_id = with_posix.?;
    }
    // The code must be a unicode_language_id: no singleton, so no extension or private use.
    var subtags = std.mem.splitScalar(u8, language_id, '-');
    while (subtags.next()) |subtag| {
        if (subtag.len <= 1) return error.InvalidCode;
    }
    const canonical = locale_tag.canonicalize(gpa, language_id) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidCode,
    };
    defer gpa.free(canonical);
    // The canonical form turns the posix variant into a "va" keyword; ICU still names it as a
    // variant.
    const posix_keyword = "-u-va-posix";
    const posix = std.mem.endsWith(u8, canonical, posix_keyword);
    const parts = split_canonical(if (posix) canonical[0 .. canonical.len - posix_keyword.len] else canonical);
    var script = parts.script;
    var region = parts.region;
    const none = settings.fallback == .none;
    const short = settings.style != .long;

    // The language's own name, or its dialect's.
    var language: ?[]const u8 = null;
    if (settings.language_display == .dialect and (script.len > 0 or region.len > 0)) {
        var key_buffer: [32]u8 = undefined;
        const key = if (script.len > 0 and region.len > 0)
            std.fmt.bufPrint(&key_buffer, "{s}_{s}_{s}", .{ parts.language, script, region }) catch ""
        else
            std.fmt.bufPrint(&key_buffer, "{s}_{s}", .{ parts.language, if (script.len > 0) script else region }) catch "";
        if (lookup(&table.dialects, key)) |entry| {
            language = if (short) table.text_of(entry.short) else table.text_of(entry.long);
            script = "";
            region = "";
        }
    }
    if (language == null) {
        if (lookup(&table.languages, parts.language)) |entry| language = pick(entry, settings.style);
    }
    if (language == null) {
        if (none) return null;
        language = if (std.mem.eql(u8, parts.language, "und")) "root" else parts.language;
    }

    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    try output.appendSlice(gpa, language.?);
    var count: usize = 0;
    if (script.len > 0) {
        const name = if (lookup(&table.scripts, script)) |entry| pick(entry, settings.style) else if (none) null else script;
        try append_detail(gpa, &output, &count, name orelse return give_up(gpa, &output));
    }
    if (region.len > 0) {
        const name = if (lookup(&table.regions, region)) |entry| pick(entry, settings.style) else if (none) null else region;
        try append_detail(gpa, &output, &count, name orelse return give_up(gpa, &output));
    }
    if (parts.variants.len > 0 or posix) {
        // ICU looks the variants up as one key, sorted, uppercase and joined by underscores, so
        // only a single variant can have a name.
        var list: [locale_tag.max_subtags][]const u8 = undefined;
        var list_count: usize = 0;
        if (parts.variants.len > 0) {
            var iterator = std.mem.splitScalar(u8, parts.variants, '-');
            while (iterator.next()) |variant| : (list_count += 1) list[list_count] = variant;
        }
        if (posix) {
            list[list_count] = "posix";
            list_count += 1;
        }
        std.mem.sort([]const u8, list[0..list_count], {}, struct {
            fn less(_: void, left: []const u8, right: []const u8) bool {
                return std.mem.order(u8, left, right) == .lt;
            }
        }.less);
        var key_buffer: [locale_tag.max_length]u8 = undefined;
        var key_length: usize = 0;
        for (list[0..list_count], 0..) |variant, index| {
            if (index > 0) {
                key_buffer[key_length] = '_';
                key_length += 1;
            }
            for (variant) |byte| {
                key_buffer[key_length] = std.ascii.toUpper(byte);
                key_length += 1;
            }
        }
        const key = key_buffer[0..key_length];
        const name = if (lookup(&table.variants, key)) |entry| table.text_of(entry.long) else if (none) null else key;
        try append_detail(gpa, &output, &count, name orelse return give_up(gpa, &output));
    }
    if (count > 0) try output.append(gpa, ')');
    return try output.toOwnedSlice(gpa);
}

fn give_up(gpa: Allocator, output: *std.ArrayList(u8)) ?[]u8 {
    output.deinit(gpa);
    return null;
}

//
// Adds one name to the parentheses, with its own parentheses made brackets.
//
fn append_detail(gpa: Allocator, output: *std.ArrayList(u8), count: *usize, name: []const u8) Allocator.Error!void {
    try output.appendSlice(gpa, if (count.* == 0) " (" else ", ");
    for (name) |byte| {
        try output.append(gpa, switch (byte) {
            '(' => '[',
            ')' => ']',
            else => byte,
        });
    }
    count.* += 1;
}

test {
    _ = @import("intl-display-names.test.zig");
}
