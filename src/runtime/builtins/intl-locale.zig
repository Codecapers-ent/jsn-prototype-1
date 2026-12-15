//
// Built-in area: Intl.Locale (ECMA-402 14). A Locale holds one canonical language tag. The
// constructor checks the tag, applies the options for its language, script and region and its
// Unicode extension keywords, and canonicalizes the result; the getters read the parts back;
// maximize and minimize add and remove likely subtags; and the get methods report the calendars,
// collations, hour cycles, numbering systems, time zones, text direction and week that CLDR gives
// the locale. intl-locale-data.zig looks the data up in tables generated from node, so Intl.Locale
// knows every language, script and region, though jsn's other services speak English only.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const locale_data = @import("intl-locale-data.zig");
const locale_tag = @import("intl-locale-tag.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const Base = locale_data.Base;
const NativeCall = define.NativeCall;
const NativeBody = define.NativeBody;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// The fields of a Locale.
//
pub const field = struct {
    pub const locale = 0;
    pub const count = 1;
};

const hour_cycle_names = [_][]const u8{ "h11", "h12", "h23", "h24" };
const case_first_names = [_][]const u8{ "upper", "lower", "false" };
const weekday_names = [_][]const u8{ "mon", "tue", "wed", "thu", "fri", "sat", "sun" };

const empty_message = "First argument to Intl.Locale constructor can't be empty or missing";
const incorrect_message = "Incorrect locale information provided";

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "Locale", 1, prototype, 0);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_method(rt, prototype, "maximize", maximize, 0);
    _ = define.define_method(rt, prototype, "minimize", minimize, 0);
    define.define_getter(rt, prototype, define.key_of(rt, "language"), base_getter(.language), null);
    define.define_getter(rt, prototype, define.key_of(rt, "script"), base_getter(.script), null);
    define.define_getter(rt, prototype, define.key_of(rt, "region"), base_getter(.region), null);
    define.define_getter(rt, prototype, define.key_of(rt, "baseName"), base_getter(.base_name), null);
    define.define_getter(rt, prototype, define.key_of(rt, "calendar"), keyword_getter("ca", "calendar"), null);
    define.define_getter(rt, prototype, define.key_of(rt, "caseFirst"), keyword_getter("kf", "caseFirst"), null);
    define.define_getter(rt, prototype, define.key_of(rt, "collation"), keyword_getter("co", "collation"), null);
    define.define_getter(rt, prototype, define.key_of(rt, "firstDayOfWeek"), keyword_getter("fw", "firstDayOfWeek"), null);
    define.define_getter(rt, prototype, define.key_of(rt, "hourCycle"), keyword_getter("hc", "hourCycle"), null);
    define.define_getter(rt, prototype, define.key_of(rt, "numeric"), numeric_getter, null);
    define.define_getter(rt, prototype, define.key_of(rt, "numberingSystem"), keyword_getter("nu", "numberingSystem"), null);
    _ = define.define_method(rt, prototype, "getCalendars", get_calendars, 0);
    _ = define.define_method(rt, prototype, "getCollations", get_collations, 0);
    _ = define.define_method(rt, prototype, "getHourCycles", get_hour_cycles, 0);
    _ = define.define_method(rt, prototype, "getNumberingSystems", get_numbering_systems, 0);
    _ = define.define_method(rt, prototype, "getTimeZones", get_time_zones, 0);
    _ = define.define_method(rt, prototype, "getTextInfo", get_text_info, 0);
    _ = define.define_method(rt, prototype, "getWeekInfo", get_week_info, 0);
    define.define_string_tag(rt, prototype, "Intl.Locale");
    define.set_intrinsic(rt, .intl_locale_prototype, prototype);
    return constructor;
}

//
// The locale tag of a Locale object, or null for any other value.
//
pub fn tag_of(value: Value) ?Value {
    if (!object_layout.is_class(value, .intl_locale)) return null;
    return intl.fields_of(value)[field.locale];
}

fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// new Intl.Locale(tag, options).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return intl.throw_requires_new(rt, "Locale");
    }
    const tag_argument = argument(call, 0);
    if (!value_module.is_string(tag_argument) and !value_module.is_object(tag_argument)) {
        return errors.throw_type_error(rt, empty_message);
    }
    const made = try intl.create_service_object(rt, .intl_locale, call.new_target, .intl_locale_prototype, field.count);
    const tag = tag_of(tag_argument) orelse try conversions.to_string(rt, tag_argument);
    const options = try intl.coerce_options(rt, argument(call, 1));
    if (string.units_length(string.units_of(rt, tag)) == 0) {
        return errors.throw_range_error(rt, empty_message);
    }
    const gpa = runtime_state.system_allocator(rt);
    const bytes = intl.utf8_of(rt, tag);
    defer gpa.free(bytes);
    var canonical = try canonicalize(rt, bytes);
    defer gpa.free(canonical);
    const with_base = try apply_base_options(rt, canonical, options);
    if (with_base) |replaced| {
        gpa.free(canonical);
        canonical = replaced;
    }
    var keywords: KeywordOptions = .{};
    try read_keyword_options(rt, options, &keywords);
    const final = try apply_keywords(rt, canonical, &keywords);
    defer gpa.free(final);
    intl.fields_of(made)[field.locale] = string.string_from_latin1(rt, final);
    // ICU's Locale replaces bh and tw even alone, though canonicalization keeps them.
    var parts = parts_of(final);
    if (locale_data.subtag_language_alias(parts.base.language())) |replacement| {
        var buffer: [3]u8 = undefined;
        parts.base.set_language(locale_data.decode_language(replacement, &buffer));
        const replaced = join(rt, &parts.base, parts.variants, parts.rest);
        defer gpa.free(replaced);
        intl.fields_of(made)[field.locale] = string.string_from_latin1(rt, replaced);
    }
    return made;
}

//
// Canonicalizes tag text, or throws V8's RangeError for a tag that does not parse.
//
fn canonicalize(rt: *Runtime, bytes: []const u8) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    return locale_tag.canonicalize(gpa, bytes) catch |failure| switch (failure) {
        error.OutOfMemory => out_of_memory(rt),
        error.InvalidTag, error.Unsupported => return errors.throw_range_error(rt, incorrect_message),
    };
}

//
// The language, script, region and variants of a canonical tag's base name.
//
const Parts = struct {
    base: Base,
    variants: []const u8,
    rest: []const u8,
};

fn parts_of(canonical: []const u8) Parts {
    const base_name = locale_tag.base_name(canonical);
    var parts: Parts = .{ .base = .{}, .variants = "", .rest = canonical[base_name.len..] };
    var iterator = std.mem.splitScalar(u8, base_name, '-');
    parts.base.set_language(iterator.next().?);
    var position: usize = parts.base.language_length;
    while (iterator.next()) |subtag| {
        if (parts.base.script_length == 0 and parts.base.region_length == 0 and locale_tag.is_script_subtag(subtag)) {
            parts.base.set_script(subtag);
        } else if (parts.base.region_length == 0 and locale_tag.is_region_subtag(subtag)) {
            parts.base.set_region(subtag);
        } else {
            parts.variants = base_name[position..];
            break;
        }
        position += 1 + subtag.len;
    }
    return parts;
}

//
// Writes a base, its variants and the rest of a tag, owned by the caller.
//
fn join(rt: *Runtime, base: *const Base, variants: []const u8, rest: []const u8) []u8 {
    const gpa = runtime_state.system_allocator(rt);
    var output: std.Io.Writer.Allocating = .init(gpa);
    base.write(&output.writer) catch out_of_memory(rt);
    output.writer.writeAll(variants) catch out_of_memory(rt);
    output.writer.writeAll(rest) catch out_of_memory(rt);
    return output.toOwnedSlice() catch out_of_memory(rt);
}

//
// Reads a string option as UTF-8, owned by the caller, or null when it is undefined.
//
fn text_option(rt: *Runtime, options: Value, comptime name: []const u8) Thrown!?[]u8 {
    const text = try intl.get_text_option(rt, options, name);
    if (text == undefined_value) return null;
    return intl.utf8_of(rt, text);
}

//
// ApplyOptionsToTag: the language, script and region options replace those of the tag, which is
// canonicalized again. Returns the new tag, or null when no option was given.
//
fn apply_base_options(rt: *Runtime, canonical: []const u8, options: Value) Thrown!?[]u8 {
    const gpa = runtime_state.system_allocator(rt);
    const language = try text_option(rt, options, "language");
    defer if (language) |text| gpa.free(text);
    if (language) |text| {
        if (!locale_tag.is_language_subtag(text)) return errors.throw_range_error(rt, incorrect_message);
    }
    const script = try text_option(rt, options, "script");
    defer if (script) |text| gpa.free(text);
    if (script) |text| {
        if (!locale_tag.is_script_subtag(text)) return errors.throw_range_error(rt, incorrect_message);
    }
    const region = try text_option(rt, options, "region");
    defer if (region) |text| gpa.free(text);
    if (region) |text| {
        if (!locale_tag.is_region_subtag(text)) return errors.throw_range_error(rt, incorrect_message);
    }
    if (language == null and script == null and region == null) return null;
    var parts = parts_of(canonical);
    if (language) |text| parts.base.set_language(text);
    if (script) |text| parts.base.set_script(text);
    if (region) |text| parts.base.set_region(text);
    const joined = join(rt, &parts.base, parts.variants, parts.rest);
    defer gpa.free(joined);
    return try canonicalize(rt, joined);
}

//
// The Unicode extension keywords the options set, in key order.
//
const KeywordOptions = struct {
    values: [7]?[]u8 = .{null} ** 7,
    const keys = [7][]const u8{ "ca", "co", "fw", "hc", "kf", "kn", "nu" };

    fn deinit(keywords: *KeywordOptions, gpa: std.mem.Allocator) void {
        for (keywords.values) |value| {
            if (value) |text| gpa.free(text);
        }
    }
};

//
// Whether text is a Unicode extension type: subtags of 3 to 8 letters or digits joined by "-".
//
fn is_type(text: []const u8) bool {
    if (text.len == 0) return false;
    var iterator = std.mem.splitScalar(u8, text, '-');
    while (iterator.next()) |subtag| {
        if (subtag.len < 3 or subtag.len > 8) return false;
        for (subtag) |byte| {
            if (!std.ascii.isAlphanumeric(byte)) return false;
        }
    }
    return true;
}

fn lowered(rt: *Runtime, text: []u8) []u8 {
    _ = rt;
    for (text) |*byte| byte.* = std.ascii.toLower(byte.*);
    return text;
}

//
// Reads the options for the Unicode extension keywords in the specification's order, checking
// each value.
//
fn read_keyword_options(rt: *Runtime, options: Value, keywords: *KeywordOptions) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    errdefer keywords.deinit(gpa);
    if (try text_option(rt, options, "calendar")) |text| {
        keywords.values[0] = text;
        if (!is_type(text)) return errors.throw_range_error(rt, incorrect_message);
    }
    if (try text_option(rt, options, "collation")) |text| {
        keywords.values[1] = text;
        if (!is_type(text)) return errors.throw_range_error(rt, incorrect_message);
    }
    if (try text_option(rt, options, "firstDayOfWeek")) |text| {
        keywords.values[2] = text;
        if (text.len == 1 and text[0] >= '0' and text[0] <= '7') {
            const name = weekday_names[if (text[0] == '0') 6 else text[0] - '1'];
            keywords.values[2] = gpa.dupe(u8, name) catch out_of_memory(rt);
            gpa.free(text);
        }
        if (!is_type(keywords.values[2].?)) return errors.throw_range_error(rt, incorrect_message);
    }
    if (try intl.get_string_option(rt, options, "hourCycle", &hour_cycle_names, "locale")) |index| {
        keywords.values[3] = gpa.dupe(u8, hour_cycle_names[index]) catch out_of_memory(rt);
    }
    if (try intl.get_string_option(rt, options, "caseFirst", &case_first_names, "locale")) |index| {
        keywords.values[4] = gpa.dupe(u8, case_first_names[index]) catch out_of_memory(rt);
    }
    if (try intl.get_boolean_option(rt, options, "numeric")) |flag| {
        keywords.values[5] = gpa.dupe(u8, if (flag) "true" else "false") catch out_of_memory(rt);
    }
    if (try text_option(rt, options, "numberingSystem")) |text| {
        keywords.values[6] = text;
        if (!is_type(text)) return errors.throw_range_error(rt, incorrect_message);
    }
    for (&keywords.values) |*value| {
        if (value.*) |text| value.* = lowered(rt, text);
    }
}

//
// Sets the keywords the options gave in a canonical tag's Unicode extension, replacing any the
// tag had, and canonicalizes the result. Returns a new tag owned by the caller.
//
fn apply_keywords(rt: *Runtime, canonical: []const u8, keywords: *KeywordOptions) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    defer keywords.deinit(gpa);
    var any = false;
    for (keywords.values) |value| any = any or value != null;
    if (!any) return gpa.dupe(u8, canonical) catch out_of_memory(rt);
    const private = std.mem.indexOf(u8, canonical, "-x-") orelse canonical.len;
    const marker = std.mem.indexOf(u8, canonical[0..private], "-u-");
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    const writer = &output.writer;
    var extension_end: usize = undefined;
    if (marker) |start| {
        writer.writeAll(canonical[0 .. start + 2]) catch out_of_memory(rt);
        extension_end = canonical.len;
        var position = start + 3;
        var skipping = false;
        var iterator = std.mem.splitScalar(u8, canonical[start + 3 ..], '-');
        while (iterator.next()) |subtag| {
            if (subtag.len == 1) {
                extension_end = position - 1;
                break;
            }
            if (subtag.len == 2) {
                skipping = false;
                for (KeywordOptions.keys, 0..) |key, index| {
                    if (keywords.values[index] != null and std.mem.eql(u8, key, subtag)) skipping = true;
                }
            }
            if (!skipping) {
                writer.writeByte('-') catch out_of_memory(rt);
                writer.writeAll(subtag) catch out_of_memory(rt);
            }
            position += subtag.len + 1;
        }
    } else {
        writer.writeAll(canonical[0..private]) catch out_of_memory(rt);
        writer.writeAll("-u") catch out_of_memory(rt);
        extension_end = private;
    }
    for (KeywordOptions.keys, 0..) |key, index| {
        if (keywords.values[index]) |value| {
            writer.writeByte('-') catch out_of_memory(rt);
            writer.writeAll(key) catch out_of_memory(rt);
            writer.writeByte('-') catch out_of_memory(rt);
            writer.writeAll(value) catch out_of_memory(rt);
        }
    }
    writer.writeAll(canonical[extension_end..]) catch out_of_memory(rt);
    return canonicalize(rt, output.written());
}

//
// The canonical tag of a Locale receiver, as latin1 bytes copied into `buffer`.
//
fn receiver_tag(rt: *Runtime, call: *const NativeCall, comptime method: []const u8, buffer: *[locale_tag.max_length]u8) Thrown![]const u8 {
    const locale = try intl.require_service(rt, call.this, .intl_locale, method);
    const tag = intl.fields_of(locale)[field.locale];
    const units = string.units_of(rt, tag);
    const length = @min(string.units_length(units), buffer.len);
    for (0..length) |index| buffer[index] = @intCast(string.unit_at(units, index));
    return buffer[0..length];
}

fn text_value(rt: *Runtime, text: []const u8) Value {
    return string.string_from_latin1(rt, text);
}

//
// Intl.Locale.prototype.toString().
//
fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const locale = try intl.require_service(rt, call.this, .intl_locale, "Intl.Locale.prototype.toString");
    return intl.fields_of(locale)[field.locale];
}

//
// Makes a Locale object from a canonical tag.
//
fn create_locale(rt: *Runtime, tag: []const u8) Thrown!Value {
    const made = try intl.create_service_object(rt, .intl_locale, undefined_value, .intl_locale_prototype, field.count);
    intl.fields_of(made)[field.locale] = text_value(rt, tag);
    return made;
}

//
// Intl.Locale.prototype.maximize(): a Locale with the likely subtags added.
//
fn maximize(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.maximize", &buffer);
    const parts = parts_of(tag);
    const maximal = locale_data.maximize(parts.base);
    const joined = join(rt, &maximal, parts.variants, parts.rest);
    defer runtime_state.system_allocator(rt).free(joined);
    return create_locale(rt, joined);
}

//
// Intl.Locale.prototype.minimize(): a Locale with the likely subtags removed.
//
fn minimize(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.minimize", &buffer);
    const parts = parts_of(tag);
    const minimal = locale_data.minimize(parts.base);
    const joined = join(rt, &minimal, parts.variants, parts.rest);
    defer runtime_state.system_allocator(rt).free(joined);
    return create_locale(rt, joined);
}

const BasePart = enum { language, script, region, base_name };

//
// The getters of the language, script, region and base name.
//
fn base_getter(comptime part: BasePart) NativeBody {
    const name = switch (part) {
        .language => "language",
        .script => "script",
        .region => "region",
        .base_name => "baseName",
    };
    return struct {
        fn get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            var buffer: [locale_tag.max_length]u8 = undefined;
            const tag = try receiver_tag(rt, call, "Intl.Locale.prototype." ++ name, &buffer);
            const parts = parts_of(tag);
            const text = switch (part) {
                .language => parts.base.language(),
                .script => parts.base.script(),
                .region => parts.base.region(),
                .base_name => locale_tag.base_name(tag),
            };
            if (text.len == 0) return undefined_value;
            return text_value(rt, text);
        }
    }.get;
}

//
// The getters of the Unicode extension keywords: the keyword's type, "true" for a keyword with no
// type (as V8 gives it), or undefined.
//
fn keyword_getter(comptime key: []const u8, comptime name: []const u8) NativeBody {
    return struct {
        fn get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            var buffer: [locale_tag.max_length]u8 = undefined;
            const tag = try receiver_tag(rt, call, "Intl.Locale.prototype." ++ name, &buffer);
            const value = locale_tag.unicode_keyword(tag, key) orelse return undefined_value;
            return text_value(rt, if (value.len == 0) "true" else value);
        }
    }.get;
}

//
// get Intl.Locale.prototype.numeric: whether the kn keyword is on.
//
fn numeric_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.numeric", &buffer);
    const value = locale_tag.unicode_keyword(tag, "kn") orelse return value_module.false_value;
    return value_module.from_boolean(value.len == 0 or std.mem.eql(u8, value, "true"));
}

//
// An array of strings from comma separated text; empty text gives an empty array.
//
fn list_value(rt: *Runtime, text: []const u8) Value {
    const result = array.create_array(rt, 0);
    if (text.len == 0) return result;
    var iterator = std.mem.splitScalar(u8, text, ',');
    while (iterator.next()) |entry| {
        array.append(rt, result, text_value(rt, entry));
    }
    return result;
}

//
// The array a get method gives for a keyword the tag sets: its type, or "yes" for a keyword with
// no type, as V8 gives it.
//
fn keyword_list(rt: *Runtime, tag: []const u8, key: []const u8) ?Value {
    const value = locale_tag.unicode_keyword(tag, key) orelse return null;
    return list_value(rt, if (value.len == 0) "yes" else value);
}

//
// The region whose facts a locale gets: its own, else its likely one, else none (the world).
//
fn facts_region(parts: *const Parts, buffer: *Base) []const u8 {
    if (parts.base.region_length > 0) return parts.base.region();
    buffer.* = locale_data.maximize(parts.base);
    return buffer.region();
}

fn get_calendars(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.getCalendars", &buffer);
    if (keyword_list(rt, tag, "ca")) |list| return list;
    const parts = parts_of(tag);
    var maximal: Base = .{};
    return list_value(rt, locale_data.text_of(locale_data.region_facts(facts_region(&parts, &maximal)).calendars));
}

fn get_collations(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.getCollations", &buffer);
    if (keyword_list(rt, tag, "co")) |list| return list;
    const parts = parts_of(tag);
    return list_value(rt, locale_data.collations(parts.base));
}

fn get_hour_cycles(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.getHourCycles", &buffer);
    if (keyword_list(rt, tag, "hc")) |list| return list;
    const parts = parts_of(tag);
    var maximal: Base = .{};
    var region = facts_region(&parts, &maximal);
    // und with a script takes the hour cycles of its likely language, as ICU does, and of its
    // likely region when its region is ZZ, which counts as missing there.
    var language = parts.base.language();
    var likely: Base = .{};
    if (std.mem.eql(u8, language, "und") and parts.base.script_length > 0) {
        likely = locale_data.maximize(parts.base);
        language = likely.language();
        if (std.mem.eql(u8, region, "ZZ")) region = likely.region();
    }
    return list_value(rt, locale_data.hour_cycles(language, region));
}

fn get_numbering_systems(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.getNumberingSystems", &buffer);
    if (keyword_list(rt, tag, "nu")) |list| return list;
    const parts = parts_of(tag);
    return list_value(rt, locale_data.numbering_systems(parts.base));
}

fn get_time_zones(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.getTimeZones", &buffer);
    const parts = parts_of(tag);
    if (parts.base.region_length == 0) return undefined_value;
    return list_value(rt, locale_data.text_of(locale_data.region_facts(parts.base.region()).time_zones));
}

fn get_text_info(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.getTextInfo", &buffer);
    const parts = parts_of(tag);
    const script = if (parts.base.script_length > 0) parts.base.script() else locale_data.maximize(parts.base).script();
    const result = object.create_plain_object(rt);
    const direction = if (locale_data.is_right_to_left(script)) "rtl" else "ltr";
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "direction"), text_value(rt, direction));
    return result;
}

fn get_week_info(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [locale_tag.max_length]u8 = undefined;
    const tag = try receiver_tag(rt, call, "Intl.Locale.prototype.getWeekInfo", &buffer);
    const parts = parts_of(tag);
    var maximal: Base = .{};
    const facts = locale_data.region_facts(facts_region(&parts, &maximal));
    var first_day: u8 = facts.first_day;
    if (locale_tag.unicode_keyword(tag, "fw")) |value| {
        for (weekday_names, 1..) |name, day| {
            if (std.mem.eql(u8, name, value)) first_day = @intCast(day);
        }
    }
    const weekend = array.create_array(rt, 2);
    for (1..8) |day| {
        if (facts.weekend & (@as(u8, 1) << @intCast(day)) != 0) {
            array.append(rt, weekend, value_module.from_number(@floatFromInt(day)));
        }
    }
    const result = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "firstDay"), value_module.from_number(@floatFromInt(first_day)));
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "weekend"), weekend);
    return result;
}

test {
    _ = @import("intl-locale.test.zig");
}
